defmodule Taiichi.Inference.ClaudeCode do
  @moduledoc """
  The Inference provider that runs an Agent as a `claude -p` process, using the
  login of the user running Taiichi.

  A GenServer stands for the Agent. It runs `claude` through erlexec in a process
  group of its own, writes the input to its stdin and turns its stream-json
  output into `Taiichi.Inference.Provider` events.
  """
  @behaviour Taiichi.Inference.Provider

  use GenServer

  require Logger

  alias Taiichi.Factories.Definition
  alias Taiichi.Inference.Request

  # Characters of stderr to report when `claude` fails.
  @kept_stderr 2000

  # Seconds between SIGTERM and SIGKILL. On SIGTERM `claude` ends its own Bash
  # commands, which run outside its process group; killed, it leaves them behind.
  @kill_timeout 10

  # Milliseconds to wait for an earlier `claude` in the session to resume, and
  # between looks. Longer than it takes one to be ended by @kill_timeout.
  @session_wait 20_000
  @session_poll 200

  @impl Taiichi.Inference.Provider
  def start_link(%Request{} = request), do: GenServer.start_link(__MODULE__, {request, self()})

  @impl Taiichi.Inference.Provider
  def stop(agent), do: GenServer.stop(agent, :normal, :infinity)

  @impl Taiichi.Inference.Provider
  def describe_failure({:not_found, name}), do: "The program `#{name}` was not found."
  def describe_failure({:not_started, reason}), do: "claude did not start: #{inspect(reason)}"

  def describe_failure({:mcp_not_connected, status}),
    do: "claude could not connect to Taiichi's MCP endpoint (#{status})."

  def describe_failure(:session_in_use),
    do: "Another claude process is still working in the Agent's session."

  def describe_failure(:session_not_found), do: "claude no longer has the Agent's session."

  def describe_failure({:claude_exit, how, stderr}) do
    ended =
      case how do
        {:status, status} -> "claude exited with status #{status}."
        {:signal, signal, _core?} -> "claude was ended by the signal #{signal}."
        reason -> "claude ended: #{inspect(reason)}"
      end

    if stderr == "", do: ended, else: "#{ended}\n\n#{stderr}"
  end

  def describe_failure(reason), do: inspect(reason)

  @impl GenServer
  def init({request, owner}) do
    Process.flag(:trap_exit, true)

    state = %{
      owner: owner,
      resume?: request.resume != nil,
      os_process: nil,
      os_pid: nil,
      group_gone?: false,
      exit: nil,
      buffer: "",
      stderr: "",
      config_dir: nil
    }

    {:ok, state, {:continue, {:launch, request}}}
  end

  @impl GenServer
  def handle_continue({:launch, request}, state) do
    name = Application.get_env(:taiichi, :claude_executable, "claude")

    case System.find_executable(name) do
      nil -> {:stop, {:shutdown, {:not_found, name}}, state}
      executable -> launch_alone(executable, request, state, now() + session_wait())
    end
  end

  @impl GenServer
  def handle_info({:launch_alone, executable, request, deadline}, state),
    do: launch_alone(executable, request, state, deadline)

  def handle_info({:stdout, os_pid, chunk}, %{os_pid: os_pid} = state) do
    {lines, [rest]} = (state.buffer <> chunk) |> String.split("\n") |> Enum.split(-1)
    state = %{state | buffer: rest}

    case Enum.find_value(lines, &handle_line(&1, state)) do
      nil -> {:noreply, state}
      failure -> {:stop, {:shutdown, failure}, state}
    end
  end

  def handle_info({:stderr, os_pid, chunk}, %{os_pid: os_pid} = state) do
    {:noreply, %{state | stderr: String.slice(state.stderr <> chunk, -@kept_stderr..-1//1)}}
  end

  # `claude` exited. Its output comes from this same process, so it has all arrived.
  def handle_info({:EXIT, os_process, reason}, %{os_process: os_process} = state) do
    maybe_finish(%{state | exit: reason})
  end

  # Nothing `claude` started in its process group is left. This may overtake the
  # exit above.
  def handle_info({:group_exit, os_pid, _result}, %{os_pid: os_pid} = state) do
    maybe_finish(%{state | group_gone?: true})
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, state) do
    if state.os_pid && !state.group_gone?, do: stop_claude(state.os_pid)
    remove_mcp_config(state)
  end

  # When Taiichi or a Run's process dies, its `claude` ends a little later. Two in
  # one session would work in the same worktree and mix up their conversation.
  defp launch_alone(executable, request, state, deadline) do
    cond do
      is_nil(request.resume) or not session_in_use?(request.resume) ->
        launch(executable, request, state)

      now() >= deadline ->
        {:stop, {:shutdown, :session_in_use}, state}

      true ->
        message = {:launch_alone, executable, request, deadline}
        Process.send_after(self(), message, @session_poll)
        {:noreply, state}
    end
  end

  # Session ids are unique, so the arguments of a process identify it, also one
  # that an earlier Taiichi started.
  defp session_in_use?(session_id) do
    {processes, 0} = System.cmd("ps", ~w(-A -ww -o args=))
    String.contains?(processes, ["--session-id #{session_id}", "--resume #{session_id}"])
  end

  defp session_wait, do: Application.get_env(:taiichi, :claude_session_wait, @session_wait)

  defp now, do: System.monotonic_time(:millisecond)

  defp launch(executable, request, state) do
    session_id = request.resume || Ecto.UUID.generate()
    emit(state, {:session, session_id})
    state = %{state | config_dir: write_mcp_config(request.mcp_token)}

    options = [
      :stdin,
      :stdout,
      :stderr,
      {:group, 0},
      :kill_group,
      :notify_group_exit,
      {:kill_timeout, @kill_timeout},
      {:cd, request.worktree_path},
      # Either of the first two would replace the login and bill an API account. The
      # last is a secret that the Agent has no use for.
      {:env,
       [
         {"ANTHROPIC_API_KEY", false},
         {"ANTHROPIC_AUTH_TOKEN", false},
         {"TAIICHI_SLACK_WEBHOOK_URL", false}
       ]}
    ]

    case :exec.run_link([executable | args(request, session_id, state.config_dir)], options) do
      {:ok, os_process, os_pid} ->
        message = %{type: "user", message: %{role: "user", content: request.input}}
        :ok = :exec.send(os_pid, JSON.encode!(message) <> "\n")
        :ok = :exec.send(os_pid, :eof)
        {:noreply, %{state | os_process: os_process, os_pid: os_pid}}

      {:error, reason} ->
        {:stop, {:shutdown, {:not_started, reason}}, state}
    end
  end

  # `--tools` is what exists and `--allowedTools` what may run without asking;
  # `dontAsk` denies the rest. `--restricted` keeps the user's own settings from
  # allowing more, and file tools inside the worktree. `--allowedTools` takes
  # every argument after it, so it comes last.
  defp args(request, session_id, config_dir) do
    rules = Definition.claude_code_tools(request.tools)
    names = rules |> Enum.map(&hd(String.split(&1, "("))) |> Enum.uniq()

    ~w(-p --verbose --input-format stream-json --output-format stream-json) ++
      ~w(--restricted --strict-mcp-config --permission-mode dontAsk) ++
      if(request.model, do: ["--model", request.model], else: []) ++
      [if(request.resume, do: "--resume", else: "--session-id"), session_id] ++
      ["--mcp-config", mcp_config_path(config_dir)] ++
      ["--tools", Enum.join(names, ",")] ++
      ["--allowedTools", "mcp__taiichi__submit_artifact" | rules]
  end

  # Other users can read a process's arguments, so the token goes in a file. The
  # directory is made private before the file exists.
  defp write_mcp_config(token) do
    dir = Path.join(System.tmp_dir!(), "taiichi-mcp-#{Ecto.UUID.generate()}")
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)

    config = %{
      mcpServers: %{
        taiichi: %{
          type: "http",
          url: mcp_url(),
          headers: %{Authorization: "Bearer #{token}"}
        }
      }
    }

    File.write!(mcp_config_path(dir), JSON.encode!(config))
    dir
  end

  defp mcp_config_path(dir), do: Path.join(dir, "mcp.json")

  # Agents run on this machine, whatever public URL the endpoint has.
  defp mcp_url, do: "http://127.0.0.1:#{TaiichiWeb.Endpoint.config(:http)[:port]}/mcp"

  defp remove_mcp_config(%{config_dir: nil}), do: :ok
  defp remove_mcp_config(%{config_dir: dir}), do: File.rm_rf(dir)

  defp maybe_finish(%{exit: nil} = state), do: {:noreply, state}
  defp maybe_finish(%{group_gone?: false} = state), do: {:noreply, state}
  defp maybe_finish(%{exit: :normal} = state), do: {:stop, :normal, state}

  defp maybe_finish(%{exit: {:exit_status, status}} = state) do
    # Only the message tells this from any other failure.
    if state.resume? and state.stderr =~ "No conversation found with session ID" do
      {:stop, {:shutdown, :session_not_found}, state}
    else
      {:stop, {:shutdown, {:claude_exit, :exec.status(status), String.trim(state.stderr)}}, state}
    end
  end

  # erlexec itself ended.
  defp maybe_finish(%{exit: reason} = state) do
    {:stop, {:shutdown, {:claude_exit, reason, String.trim(state.stderr)}}, state}
  end

  defp stop_claude(os_pid) do
    # Not found when it has just exited, while its group is still being ended.
    _ = :exec.stop(os_pid)

    receive do
      {:group_exit, ^os_pid, _result} -> :ok
    after
      :timer.seconds(@kill_timeout + 10) ->
        Logger.error("Could not confirm the end of the claude process #{os_pid} and its children")
    end
  end

  # Returns why the Agent must not go on, or nil.
  defp handle_line(line, state) do
    case JSON.decode(line) do
      {:ok, event} -> handle_event(event, state)
      {:error, _} -> nil
    end
  end

  # Without Taiichi's MCP server, `claude` works on, cannot submit anything and
  # still exits cleanly.
  defp handle_event(%{"type" => "system", "subtype" => "init"} = event, state) do
    case Enum.find(event["mcp_servers"] || [], &(&1["name"] == "taiichi")) do
      %{"status" => "connected"} ->
        # `claude` has read it. Waiting for the end could leave it behind in a crash.
        remove_mcp_config(state)
        nil

      server ->
        {:mcp_not_connected, server["status"] || "missing"}
    end
  end

  defp handle_event(%{"type" => "assistant", "message" => %{"content" => content}}, state) do
    for block <- content, do: report_block(block, state)
    nil
  end

  defp handle_event(%{"type" => "user", "message" => %{"content" => content}}, state)
       when is_list(content) do
    for block <- content, do: report_block(block, state)
    nil
  end

  defp handle_event(%{"type" => "system", "subtype" => "permission_denied"} = event, state) do
    denial = %{id: event["tool_use_id"], name: event["tool_name"], message: event["message"]}
    emit(state, {:activity, {:denied, denial}})
    nil
  end

  defp handle_event(%{"type" => "result"} = event, state) do
    result = %{
      error?: event["is_error"],
      cost_usd: event["total_cost_usd"] && event["total_cost_usd"] / 1,
      message: event["result"] || Enum.join(event["errors"] || [], "\n")
    }

    emit(state, {:result, result})
    nil
  end

  defp handle_event(_event, _state), do: nil

  defp report_block(%{"type" => "text", "text" => text}, state) do
    emit(state, {:activity, {:message, text}})
  end

  defp report_block(%{"type" => "tool_use"} = block, state) do
    call = %{id: block["id"], name: block["name"], input: block["input"]}
    emit(state, {:activity, {:tool_call, call}})
  end

  defp report_block(%{"type" => "tool_result"} = block, state) do
    result = %{
      id: block["tool_use_id"],
      content: text(block["content"]),
      error?: block["is_error"] == true
    }

    emit(state, {:activity, {:tool_result, result}})
  end

  defp report_block(_block, _state), do: :ok

  defp text(content) when is_binary(content), do: content

  defp text(blocks) do
    Enum.map_join(blocks || [], "\n", &(&1["text"] || "[#{&1["type"]}]"))
  end

  defp emit(state, event), do: send(state.owner, {:inference, self(), event})
end
