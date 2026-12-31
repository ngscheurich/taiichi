defmodule Taiichi.Inference.ClaudeCode do
  @moduledoc """
  The Inference provider that runs an Agent as a `claude -p` process. On this machine
  it uses the login of the user running Taiichi.

  A GenServer stands for the Agent. It runs `claude` through erlexec in a process
  group of its own, writes the input to its stdin and turns its stream-json
  output into `Taiichi.Inference.Provider` events.

  `claude` runs each Bash command in a session of its own, outside that group. So
  everything it starts inherits a variable (`@marker`) that names the worktree, by
  which `left_running/1` finds what is left. A process that clears its environment
  escapes this. Tested only on Linux.

  In a sandbox it uses the token in Taiichi's own `CLAUDE_CODE_OAUTH_TOKEN`, made by
  `claude setup-token`, which the guest never sees. The program is this machine's, so
  the image needs the same C library. The sandbox is restarted before each Agent and
  after it, which ends whatever is left there, and one Agent at a time holds its name in
  the registry `Taiichi.Inference.SandboxRegistry`.
  """
  @behaviour Taiichi.Inference.Provider

  use GenServer

  require Logger

  alias Taiichi.Inference.Request
  alias Taiichi.Sandboxes

  # Of stderr, the most to report when `claude` fails.
  @kept_stderr_chars 2000

  @marker "TAIICHI_AGENT_OF"

  # Begins the name of a private directory for an MCP config.
  @config_dir "taiichi-mcp-"

  @token "CLAUDE_CODE_OAUTH_TOKEN"
  @api_host "api.anthropic.com"

  # Any of the first three would replace the login, and the first two bill an API
  # account. The last is a secret that the Agent has no use for.
  @withheld [
    {"ANTHROPIC_API_KEY", false},
    {"ANTHROPIC_AUTH_TOKEN", false},
    {@token, false},
    {"TAIICHI_SLACK_WEBHOOK_URL", false}
  ]

  # In a sandbox.
  @guest_program "/usr/local/bin/claude"
  @guest_config "/taiichi-mcp.json"

  @tools %{
    "read_repo" => ["Read", "Glob", "Grep"],
    "write_repo" => ["Edit", "Write"],
    "shell" => ["Bash"]
  }

  # Between SIGTERM and SIGKILL. On SIGTERM `claude` ends its own Bash commands.
  @kill_timeout_seconds 10

  # To wait for an earlier `claude` in the worktree, and between looks. Longer
  # than it takes one to be ended by @kill_timeout_seconds.
  @wait to_timeout(second: 20)
  @poll to_timeout(millisecond: 200)

  @impl Taiichi.Inference.Provider
  def start_link(%Request{} = request), do: GenServer.start_link(__MODULE__, {request, self()})

  @impl Taiichi.Inference.Provider
  def stop(agent), do: GenServer.stop(agent, :normal, :infinity)

  # The name of a config's directory has the id of the Taiichi that made it. At boot, one
  # with this Taiichi's own id is from an earlier process with the same id. An id that
  # something else has taken over since only keeps the directory until a later boot.
  @impl Taiichi.Inference.Provider
  def clean_up do
    for dir <- Path.wildcard(Path.join(System.tmp_dir!(), @config_dir <> "*")),
        [_, pid] <- [Regex.run(~r/^#{@config_dir}(\d+)-[0-9a-f-]{36}$/, Path.basename(dir))],
        pid == System.pid() or not running?(pid),
        do: File.rm_rf(dir)

    :ok
  end

  defp running?(pid), do: match?({_, 0}, System.cmd("ps", ["-p", pid]))

  @impl Taiichi.Inference.Provider
  def left_running(worktree_path), do: find_processes([mark(worktree_path)])

  @impl Taiichi.Inference.Provider
  def sandbox_needs do
    with {:ok, program} <- find_program(),
         :ok <- check_token() do
      # `msb` mounts the file itself, not what a symlink leads to.
      {path, 0} = System.cmd("realpath", [program])

      {:ok,
       %{
         allow: [@api_host],
         host_ports: [mcp_port()],
         secrets: %{@token => %{from_env: @token, allow: [@api_host]}},
         files: %{@guest_program => String.trim(path)}
       }}
    end
  end

  defp check_token,
    do: if(System.get_env(@token) in [nil, ""], do: {:error, :no_token}, else: :ok)

  defp find_program do
    name = Application.get_env(:taiichi, :claude_executable, "claude")

    case System.find_executable(name) do
      nil -> {:error, {:not_found, name}}
      program -> {:ok, program}
    end
  end

  # An Agent that is only refused tends to give up on what it may do.
  @impl Taiichi.Inference.Provider
  def describe_tools([]) do
    "You have no tools besides `submit_artifact`, so work from this text alone."
  end

  def describe_tools(tools) do
    rules = tool_rules(tools)

    """
    Besides `submit_artifact`, you may use the tools that these permission rules allow:

    #{Enum.map_join(rules, "\n", &"- `#{&1}`")}

    Any other call is denied at once. Nobody is asked, so do not wait for an approval. \
    A denial is only about that one call: the rules still hold after it, so go on with \
    what they allow. If your work needs something that they do not allow, do the rest \
    and say what is missing.\
    """ <> describe_commands(rules)
  end

  # `claude` checks each part of a command, so one part that no rule covers has all of
  # it denied.
  defp describe_commands(rules) do
    commands = Enum.filter(rules, &String.starts_with?(&1, "Bash("))

    if commands == [] or "Bash" in rules do
      ""
    else
      """


      The rule `#{hd(commands)}` allows the commands that match what is in the \
      parentheses, where `*` stands for anything. Run one command in each call, just as \
      a rule has it: no `&&`, `;`, pipe, redirection or heredoc, and no `cd`, as you are \
      already in your worktree. An allowed command is denied too when it is joined to \
      one that is not allowed.\
      """
    end
  end

  @impl Taiichi.Inference.Provider
  def describe_failure({:not_found, name}), do: "The program `#{name}` was not found."

  def describe_failure(:no_token) do
    "Agents in a sandbox need a Claude login of their own. Run `claude setup-token`, set " <>
      "`#{@token}` to the token, and restart Taiichi."
  end

  def describe_failure({:sandbox, reason}),
    do: "The sandbox could not be used.\n\n#{Sandboxes.describe_failure(reason)}"

  def describe_failure(:sandbox_in_use),
    do: "An earlier claude is still being ended in the sandbox. Retry in a moment."

  def describe_failure({:not_started, reason}), do: "claude did not start: #{inspect(reason)}"

  def describe_failure({:mcp_not_connected, status}),
    do: "claude could not connect to Taiichi's MCP endpoint (#{status})."

  def describe_failure({:worktree_in_use, pids}) do
    "An earlier claude, or something it started, is still working in the worktree " <>
      "(process #{Enum.join(pids, ", ")}). Retry once it has ended, or end it yourself."
  end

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
      worktree_path: request.worktree_path,
      sandbox: request.sandbox,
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
    program = if request.sandbox, do: {:ok, @guest_program}, else: find_program()

    case program do
      {:ok, program} -> launch_alone(program, request, state, now() + wait())
      {:error, reason} -> {:stop, {:shutdown, reason}, state}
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
    {:noreply, %{state | stderr: String.slice(state.stderr <> chunk, -@kept_stderr_chars..-1//1)}}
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
    if state.os_pid && not state.group_gone?, do: stop_claude(state.os_pid)
    if state.os_pid, do: end_left_running(state)
    remove_mcp_config(state)
  end

  defp end_left_running(%{sandbox: nil} = state), do: kill_left_running(state.worktree_path)

  defp end_left_running(%{sandbox: {name, spec}}) do
    with {:error, reason} <- Sandboxes.restart(name, spec) do
      Logger.error(
        "Could not end what claude left running in the sandbox #{name}: " <>
          Sandboxes.describe_failure(reason)
      )
    end
  end

  # When Taiichi or a Run's process dies, its `claude` ends a little later. Two in
  # one worktree would mix up their work, and in one session also their conversation.
  defp launch_alone(executable, request, state, deadline) do
    case claim(request) do
      :ok ->
        launch(executable, request, state)

      {:error, reason} ->
        if now() >= deadline do
          {:stop, {:shutdown, reason}, state}
        else
          message = {:launch_alone, executable, request, deadline}
          Process.send_after(self(), message, @poll)
          {:noreply, state}
        end
    end
  end

  defp claim(%{sandbox: nil} = request) do
    case find_processes([mark(request.worktree_path) | in_session(request.resume)]) do
      [] -> :ok
      pids -> {:error, {:worktree_in_use, pids}}
    end
  end

  # Held until this process has ended, and so has restarted the sandbox.
  defp claim(%{sandbox: {name, _spec}}) do
    case Registry.register(Taiichi.Inference.SandboxRegistry, name, nil) do
      {:ok, _owner} -> :ok
      {:error, {:already_registered, _pid}} -> {:error, :sandbox_in_use}
    end
  end

  # Of a person who has opened the session, which no mark shows.
  defp in_session(nil), do: []
  defp in_session(session_id), do: ["--session-id #{session_id}", "--resume #{session_id}"]

  defp mark(worktree_path), do: "#{@marker}=#{worktree_id(worktree_path)}"

  # `ps` shows an environment as one line, in which a path would have no clear end.
  defp worktree_id(path),
    do: :crypto.hash(:sha256, path) |> Base.encode16(case: :lower) |> binary_part(0, 32)

  # The ids of the processes with one of `texts` in their arguments or environment.
  defp find_processes(texts) do
    {processes, 0} = System.cmd("ps", ~w(axeww -o pid=,args=))

    for line <- String.split(processes, "\n"),
        String.contains?(line, texts),
        do: line |> String.split(" ", trim: true) |> hd()
  end

  # Again and again, as one of them may just have started another.
  defp kill_left_running(worktree_path, tries \\ 20) do
    case left_running(worktree_path) do
      [] ->
        :ok

      pids when tries == 0 ->
        Logger.error("Could not end what claude left running: process #{Enum.join(pids, ", ")}")

      pids ->
        System.cmd("kill", ["-KILL" | pids], stderr_to_stdout: true)
        Process.sleep(50)
        kill_left_running(worktree_path, tries - 1)
    end
  end

  defp wait, do: Application.get_env(:taiichi, :claude_wait, @wait)

  defp now, do: System.monotonic_time(:millisecond)

  defp launch(executable, request, state) do
    session_id = request.resume || Ecto.UUID.generate()
    {config_dir, config} = write_mcp_config(request)
    state = %{state | config_dir: config_dir}

    with {:ok, config} <- ready_sandbox(request.sandbox, config),
         {:ok, command, place} <-
           command(request, [executable | args(request, session_id, config)]) do
      emit(state, {:session, session_id})
      run(command, place, request, state)
    else
      {:error, reason} -> {:stop, {:shutdown, {:sandbox, reason}}, state}
    end
  end

  # Returns where `claude` finds its MCP config.
  defp ready_sandbox(nil, config), do: {:ok, config}

  defp ready_sandbox({name, spec}, config) do
    with :ok <- Sandboxes.restart(name, spec),
         :ok <- Sandboxes.copy_in(name, config, @guest_config),
         do: {:ok, @guest_config}
  end

  # Keeps `claude` from putting the file's contents where the input says `@path`.
  @env [{"CLAUDE_CODE_DISABLE_ATTACHMENTS", "1"}]

  defp command(%{sandbox: nil} = request, command) do
    env = [{@marker, worktree_id(request.worktree_path)} | @env]
    {:ok, command, [{:cd, request.worktree_path}, {:env, @withheld ++ env}]}
  end

  # Without the second variable it also reports to hosts that a sandbox may not reach.
  defp command(%{sandbox: {name, _spec}} = request, command) do
    env = [{"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "1"} | @env]

    with {:ok, command} <- Sandboxes.command(name, command, dir: request.worktree_path, env: env),
         do: {:ok, command, [{:env, @withheld}]}
  end

  defp run(command, place, request, state) do
    options =
      [
        :stdin,
        :stdout,
        :stderr,
        {:group, 0},
        :kill_group,
        :notify_group_exit,
        {:kill_timeout, @kill_timeout_seconds}
      ] ++ place

    case :exec.run_link(command, options) do
      {:ok, os_process, os_pid} ->
        message = %{type: "user", message: %{role: "user", content: request.input}}
        :ok = :exec.send(os_pid, JSON.encode!(message) <> "\n")
        :ok = :exec.send(os_pid, :eof)
        {:noreply, %{state | os_process: os_process, os_pid: os_pid}}

      {:error, reason} ->
        {:stop, {:shutdown, {:not_started, reason}}, state}
    end
  end

  @doc """
  The Claude Code tool rules for an Agent's `tools`: each abstract name expands
  to its Claude Code tools, and a provider-native rule passes through as is.
  """
  @spec tool_rules([String.t()]) :: [String.t()]
  def tool_rules(tools) do
    tools
    |> Enum.flat_map(&Map.get(@tools, &1, [&1]))
    |> Enum.uniq()
  end

  # `--tools` is what exists and `--allowedTools` what may run without asking;
  # `dontAsk` denies the rest. `--restricted` keeps the user's own settings from
  # allowing more, and file tools inside the worktree. `--allowedTools` takes
  # every argument after it, so it comes last.
  defp args(request, session_id, config) do
    rules = tool_rules(request.tools)
    names = rules |> Enum.map(&hd(String.split(&1, "("))) |> Enum.uniq()

    ~w(-p --verbose --input-format stream-json --output-format stream-json) ++
      ~w(--restricted --strict-mcp-config --permission-mode dontAsk) ++
      if(request.model, do: ["--model", request.model], else: []) ++
      [if(request.resume, do: "--resume", else: "--session-id"), session_id] ++
      ["--mcp-config", config] ++
      ["--tools", Enum.join(names, ",")] ++
      ["--allowedTools", "mcp__taiichi__submit_artifact" | rules]
  end

  # Other users can read a process's arguments, so the token goes in a file. The
  # directory is made private before the file exists.
  defp write_mcp_config(%{mcp_token: token, sandbox: sandbox}) do
    name = "#{@config_dir}#{System.pid()}-#{Ecto.UUID.generate()}"
    dir = Path.join(System.tmp_dir!(), name)
    File.mkdir!(dir)
    File.chmod!(dir, 0o700)

    config = %{
      mcpServers: %{
        taiichi: %{
          type: "http",
          url: mcp_url(sandbox),
          headers: %{Authorization: "Bearer #{token}"}
        }
      }
    }

    path = Path.join(dir, "mcp.json")
    File.write!(path, JSON.encode!(config))
    # For a guest whose user is not root, to which it is copied as it is.
    File.chmod!(path, 0o644)
    {dir, path}
  end

  # Agents run on this machine, whatever public URL the endpoint has.
  defp mcp_url(sandbox) do
    host = if sandbox, do: Sandboxes.host_name(), else: "127.0.0.1"
    "http://#{host}:#{mcp_port()}/mcp"
  end

  defp mcp_port, do: TaiichiWeb.Endpoint.config(:http)[:port]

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
      :timer.seconds(@kill_timeout_seconds + 10) ->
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
