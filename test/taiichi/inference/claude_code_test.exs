defmodule Taiichi.Inference.ClaudeCodeTest do
  # Not async: the stub replaces `claude` for the whole application.
  use ExUnit.Case

  alias Taiichi.FakeSandbox
  alias Taiichi.Inference.{ClaudeCode, Request}
  alias Taiichi.Sandboxes.Spec

  @moduletag :tmp_dir
  @moduletag :capture_log

  # The events come from claude 2.1.353, shortened.
  @connected ~s({"type":"system","subtype":"init","mcp_servers":[{"name":"taiichi","status":"connected"}]})
  @result ~s({"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.25,"result":"Done."})

  setup %{tmp_dir: tmp_dir} do
    Process.flag(:trap_exit, true)
    worktree = Path.join(tmp_dir, "worktree")
    File.mkdir_p!(worktree)
    %{worktree: worktree}
  end

  # Replaces `claude` with a shell script, which runs in the worktree.
  defp stub_claude(tmp_dir, script) do
    path = Path.join(tmp_dir, "claude")
    File.write!(path, "#!/bin/sh\n" <> script)
    File.chmod!(path, 0o755)
    Application.put_env(:taiichi, :claude_executable, path)
    on_exit(fn -> Application.delete_env(:taiichi, :claude_executable) end)
  end

  defp start(worktree, attrs \\ []) do
    request =
      struct!(%Request{worktree_path: worktree, input: "Do it", mcp_token: "s3cret"}, attrs)

    # Not `start_supervised!/1`: the Agent reports to whoever is linked to it.
    {:ok, agent} = ClaudeCode.start_link(request)
    agent
  end

  test "maps an Agent's tools to Claude Code's, and passes its own rules through" do
    assert ClaudeCode.tool_rules(["read_repo"]) == ["Read", "Glob", "Grep"]

    assert ClaudeCode.tool_rules(["read_repo", "write_repo", "Bash(mix test *)"]) ==
             ["Read", "Glob", "Grep", "Edit", "Write", "Bash(mix test *)"]

    assert ClaudeCode.tool_rules(["shell"]) == ["Bash"]
  end

  test "maps every abstract tool that a Factory may name" do
    for tool <- Taiichi.Factories.Definition.abstract_tools(),
        do: refute(tool in ClaudeCode.tool_rules([tool]))
  end

  test "tells an Agent the rules that claude is given, and how to keep to them" do
    text = ClaudeCode.describe_tools(["read_repo", "Bash(mix test *)", "Bash(git log *)"])

    for rule <- ["Read", "Glob", "Grep", "Bash(mix test *)", "Bash(git log *)"],
        do: assert(text =~ "- `#{rule}`\n")

    refute text =~ "read_repo"
    assert text =~ "denied"
    assert text =~ "one command in each call"
  end

  test "tells an Agent about commands only when rules narrow them" do
    for tools <- [["read_repo"], ["shell"], ["shell", "Bash(mix test *)"]],
        do: refute(ClaudeCode.describe_tools(tools) =~ "one command")
  end

  test "tells an Agent without tools that it has none" do
    text = ClaudeCode.describe_tools([])
    assert text =~ "no tools besides `submit_artifact`"
    refute text =~ "permission rules"
  end

  test "hands claude the input in the worktree and reports the session and result", context do
    stub_claude(context.tmp_dir, """
    cat > stdin
    echo '#{@connected}'
    echo '#{@result}'
    """)

    agent = start(context.worktree, input: "Fix “it”\nnow")

    assert_receive {:EXIT, ^agent, :normal}, 5000
    assert_received {:inference, ^agent, {:session, session_id}}
    assert {:ok, _} = Ecto.UUID.cast(session_id)

    assert_received {:inference, ^agent,
                     {:result, %{error?: false, cost_usd: 0.25, message: "Done."}}}

    assert JSON.decode!(File.read!(Path.join(context.worktree, "stdin"))) == %{
             "type" => "user",
             "message" => %{"role" => "user", "content" => "Fix “it”\nnow"}
           }
  end

  # Saves what `claude` was started with in the worktree.
  @recorder """
  for arg in "$@"; do echo "$arg" >> args; done
  env > env
  while [ "$1" != --mcp-config ]; do shift; done
  cat "$2" > config
  ls -ld "$(dirname "$2")" > config_dir
  echo '#{@connected}'
  echo '#{@result}'
  """

  defp record(context, attrs) do
    stub_claude(context.tmp_dir, @recorder)
    agent = start(context.worktree, attrs)
    assert_receive {:EXIT, ^agent, :normal}, 5000
    assert_received {:inference, ^agent, {:session, session_id}}

    read = &File.read!(Path.join(context.worktree, &1))

    %{
      session_id: session_id,
      args: String.split(read.("args"), "\n", trim: false) |> Enum.drop(-1),
      env: read.("env"),
      config: JSON.decode!(read.("config")),
      config_dir: read.("config_dir")
    }
  end

  # As if Taiichi had been started with this variable: erlexec hands on the
  # environment from when it started, not the current one.
  defp start_with_env(name, value) do
    System.put_env(name, value)
    restart_erlexec()

    on_exit(fn ->
      System.delete_env(name)
      restart_erlexec()
    end)
  end

  defp restart_erlexec do
    :ok = Application.stop(:erlexec)
    :ok = Application.start(:erlexec)
  end

  defp following(args, flag), do: Enum.at(args, Enum.find_index(args, &(&1 == flag)) + 1)

  test "confines claude to the Agent's tools and submit_artifact, never prompting", context do
    %{args: args, session_id: session_id} =
      record(context, model: "haiku", tools: ["read_repo", "Bash(mix test *)", "Bash(git log *)"])

    assert following(args, "--model") == "haiku"
    assert following(args, "--session-id") == session_id
    assert following(args, "--permission-mode") == "dontAsk"
    assert "--restricted" in args
    assert "--strict-mcp-config" in args
    assert following(args, "--tools") == "Read,Glob,Grep,Bash"

    assert Enum.drop_while(args, &(&1 != "--allowedTools")) == [
             "--allowedTools",
             "mcp__taiichi__submit_artifact",
             "Read",
             "Glob",
             "Grep",
             "Bash(mix test *)",
             "Bash(git log *)"
           ]
  end

  test "gives an Agent without tools or a model none", context do
    %{args: args} = record(context, [])
    assert following(args, "--tools") == ""
    refute "--model" in args
  end

  test "passes the MCP token only in a private file, removed afterwards", context do
    %{args: args, env: env, config: config, config_dir: config_dir} = record(context, [])

    assert config == %{
             "mcpServers" => %{
               "taiichi" => %{
                 "type" => "http",
                 "url" => "http://127.0.0.1:#{System.get_env("PORT", "4000")}/mcp",
                 "headers" => %{"Authorization" => "Bearer s3cret"}
               }
             }
           }

    refute Enum.any?(args, &(&1 =~ "s3cret"))
    refute env =~ "s3cret"
    assert "drwx------" <> _ = config_dir
    refute File.exists?(Path.dirname(following(args, "--mcp-config")))
  end

  test "copes with more input and output than a pipe holds", context do
    input = String.duplicate("0123456789", 30_000)
    text = String.duplicate("é", 1000)
    line = ~s({"type":"assistant","message":{"content":[{"type":"text","text":"#{text}"}]}})
    File.write!(Path.join(context.worktree, "output"), String.duplicate(line <> "\n", 200))

    stub_claude(context.tmp_dir, """
    echo '#{@connected}'
    cat output
    cat > stdin
    echo '#{@result}'
    """)

    agent = start(context.worktree, input: input)
    assert_receive {:EXIT, ^agent, :normal}, 5000

    stdin = JSON.decode!(File.read!(Path.join(context.worktree, "stdin")))
    assert stdin["message"]["content"] == input

    for _ <- 1..200,
        do: assert_received({:inference, ^agent, {:activity, {:message, ^text}}})

    assert_received {:inference, ^agent, {:result, _}}
  end

  test "fails with what claude said when it exits with an error", context do
    stub_claude(context.tmp_dir, """
    echo '#{@connected}'
    echo 'No conversation found' >&2
    exit 3
    """)

    agent = start(context.worktree)
    assert_receive {:EXIT, ^agent, reason}, 5000
    assert reason == {:shutdown, {:claude_exit, {:status, 3}, "No conversation found"}}
  end

  # A `claude` with a child, which never ends by itself.
  @endless """
  sleep 300 &
  echo "$$ $!" > pids
  echo '#{@connected}'
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Working"}]}}'
  wait
  """

  defp start_endless(context) do
    agent = start(context.worktree)
    assert_receive {:inference, ^agent, {:activity, {:message, "Working"}}}, 5000
    pids = context.worktree |> Path.join("pids") |> File.read!() |> String.split()
    assert Enum.all?(pids, &os_alive?/1)
    {agent, pids}
  end

  defp os_alive?(pid), do: match?({_, 0}, System.cmd("ps", ["-p", pid]))

  test "stopping returns once claude and its children are gone", context do
    stub_claude(context.tmp_dir, @endless)
    {agent, pids} = start_endless(context)

    assert ClaudeCode.stop(agent) == :ok

    refute Enum.any?(pids, &os_alive?/1)
    assert_received {:EXIT, ^agent, _reason}
  end

  test "claude and its children die with the process that started the Agent", context do
    stub_claude(context.tmp_dir, @endless)
    test = self()

    owner =
      spawn(fn ->
        Process.flag(:trap_exit, true)
        send(test, start_endless(context))
        receive do: (:never -> :ok)
      end)

    assert_receive {agent, pids}, 5000
    ref = Process.monitor(agent)
    Process.exit(owner, :kill)
    assert_receive {:DOWN, ^ref, :process, ^agent, _reason}, 5000
    refute Enum.any?(pids, &os_alive?/1)
  end

  for {servers, status} <- [
        {~s([{"name":"taiichi","status":"failed"}]), "failed"},
        {"[]", "missing"}
      ] do
    test "fails when claude reports Taiichi's MCP server as #{status}", context do
      stub_claude(context.tmp_dir, """
      echo $$ > pid
      echo '{"type":"system","subtype":"init","mcp_servers":#{unquote(servers)}}'
      sleep 300
      """)

      agent = start(context.worktree)
      assert_receive {:EXIT, ^agent, reason}, 5000
      assert reason == {:shutdown, {:mcp_not_connected, unquote(status)}}
      refute context.worktree |> Path.join("pid") |> File.read!() |> String.trim() |> os_alive?()
    end
  end

  test "reports messages, tool calls, their results and denials in order", context do
    File.write!(Path.join(context.worktree, "output"), """
    {"type":"system","subtype":"thinking_tokens"}
    not json
    {"type":"assistant","message":{"content":[{"type":"thinking","thinking":""},{"type":"text","text":"Looking."},{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"a"}}]}}
    {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"hello"}]}}
    {"type":"user","message":{"content":"a plain message"}}
    {"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"t2","message":"No."}
    {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t2","is_error":true,"content":[{"type":"text","text":"No"},{"type":"text","text":"way"}]}]}}
    """)

    stub_claude(context.tmp_dir, "echo '#{@connected}'; cat output; echo '#{@result}'")
    agent = start(context.worktree)
    assert_receive {:EXIT, ^agent, :normal}, 5000

    assert activities(agent) == [
             {:message, "Looking."},
             {:tool_call, %{id: "t1", name: "Read", input: %{"file_path" => "a"}}},
             {:tool_result, %{id: "t1", content: "hello", error?: false}},
             {:denied, %{id: "t2", name: "Bash", message: "No."}},
             {:tool_result, %{id: "t2", content: "No\nway", error?: true}}
           ]
  end

  defp activities(agent) do
    receive do
      {:inference, ^agent, {:activity, activity}} -> [activity | activities(agent)]
    after
      0 -> []
    end
  end

  test "reports a failed result, whose cost may be a whole number", context do
    stub_claude(context.tmp_dir, """
    echo '#{@connected}'
    echo '{"type":"result","subtype":"error_during_execution","is_error":true,"total_cost_usd":0,"errors":["Overloaded"]}'
    """)

    agent = start(context.worktree)
    assert_receive {:EXIT, ^agent, :normal}, 5000
    assert_received {:inference, ^agent, {:result, result}}
    assert result === %{error?: true, cost_usd: 0.0, message: "Overloaded"}
  end

  test "resumes a session instead of starting one", context do
    session_id = "11111111-2222-3333-4444-555555555555"
    recorded = record(context, resume: session_id)

    assert recorded.session_id == session_id
    assert following(recorded.args, "--resume") == session_id
    refute "--session-id" in recorded.args
  end

  test "says so when the session to resume does not exist", context do
    # What claude 2.1.353 does.
    stub_claude(context.tmp_dir, """
    echo "No conversation found with session ID: $1" >&2
    exit 1
    """)

    agent = start(context.worktree, resume: Ecto.UUID.generate())
    assert_receive {:EXIT, ^agent, {:shutdown, :session_not_found}}, 5000
  end

  # The first Agent works until the file `release` exists.
  @overlapping """
  case "$*" in
    *--resume*) if [ -e working ]; then touch overlap; fi ;;
    *)
      touch working
      echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Working"}]}}'
      while [ ! -e release ]; do sleep 0.05; done
      rm working
      ;;
  esac
  echo '#{@connected}'
  echo '#{@result}'
  """

  defp start_working(context) do
    stub_claude(context.tmp_dir, @overlapping)
    agent = start(context.worktree)
    assert_receive {:inference, ^agent, {:session, session_id}}
    assert_receive {:inference, ^agent, {:activity, {:message, "Working"}}}, 5000
    on_exit(fn -> File.touch!(Path.join(context.worktree, "release")) end)
    {agent, session_id}
  end

  test "waits to resume a session until the claude still in it has ended", context do
    {earlier, session_id} = start_working(context)

    resumed = start(context.worktree, resume: session_id)
    refute_receive {:inference, ^resumed, {:result, _}}, 700
    File.touch!(Path.join(context.worktree, "release"))

    assert_receive {:EXIT, ^earlier, :normal}, 5000
    assert_receive {:EXIT, ^resumed, :normal}, 5000
    refute File.exists?(Path.join(context.worktree, "overlap"))
  end

  test "gives up while an earlier claude keeps working, also for a fresh session", context do
    {_earlier, session_id} = start_working(context)
    Application.put_env(:taiichi, :claude_wait, 300)
    on_exit(fn -> Application.delete_env(:taiichi, :claude_wait) end)
    # The shell, and at times its `sleep`.
    [pid | _] = ClaudeCode.left_running(context.worktree)

    for resume <- [session_id, nil] do
      later = start(context.worktree, resume: resume)
      assert_receive {:EXIT, ^later, {:shutdown, {:worktree_in_use, [^pid | _]}}}, 5000
    end

    refute File.exists?(Path.join(context.worktree, "overlap"))
    assert pid in ClaudeCode.left_running(context.worktree)
    assert ClaudeCode.left_running(context.worktree <> "0") == []
  end

  test "a fresh session waits until the claude before it has ended", context do
    {earlier, _session_id} = start_working(context)

    fresh = start(context.worktree)
    refute_receive {:inference, ^fresh, {:session, _}}, 700
    File.touch!(Path.join(context.worktree, "release"))

    assert_receive {:EXIT, ^earlier, :normal}, 5000
    assert_receive {:inference, ^fresh, {:session, _}}, 5000
    assert_receive {:EXIT, ^fresh, :normal}, 5000
  end

  # As claude runs a Bash command: in a session of its own.
  @detached """
  setsid sleep 300 &
  echo $! > pids
  echo '#{@connected}'
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Working"}]}}'
  """

  for {how, last} <- [{"is killed", "kill -KILL $$"}, {"finishes", "echo '#{@result}'"}] do
    test "a command outside claude's process group ends when claude #{how}", context do
      stub_claude(context.tmp_dir, @detached <> unquote(last))
      agent = start(context.worktree)
      assert_receive {:EXIT, ^agent, _reason}, 5000

      pid = context.worktree |> Path.join("pids") |> File.read!() |> String.trim()
      refute os_alive?(pid)
      assert ClaudeCode.left_running(context.worktree) == []
    end
  end

  test "describes its failures for a person" do
    for {reason, texts} <- [
          {{:claude_exit, {:status, 3}, "Overloaded"}, ["status 3", "Overloaded"]},
          {{:claude_exit, {:signal, :sigkill, false}, ""}, ["signal sigkill"]},
          {{:claude_exit, :noproc, ""}, ["noproc"]},
          {{:mcp_not_connected, "failed"}, ["MCP", "failed"]},
          {{:not_found, "claude"}, ["`claude`", "not found"]},
          {{:not_started, "no such directory"}, ["no such directory"]},
          {:session_not_found, ["session", "no longer"]},
          {{:worktree_in_use, ["12", "34"]}, ["still working", "12, 34"]}
        ],
        text <- texts do
      assert ClaudeCode.describe_failure(reason) =~ text
    end
  end

  test "uses the login, not an API key that Taiichi happens to have", context do
    start_with_env("ANTHROPIC_API_KEY", "sk-test")

    refute record(context, []).env =~ "ANTHROPIC_API_KEY"
  end

  test "keeps claude from replacing an @path in the input with that file", context do
    env = record(context, []).env
    assert "CLAUDE_CODE_DISABLE_ATTACHMENTS=1" in String.split(env, "\n")
  end

  test "does not show the Agent the Slack webhook URL", context do
    start_with_env("TAIICHI_SLACK_WEBHOOK_URL", "https://hooks.slack.test/secret")

    refute record(context, []).env =~ "hooks.slack.test"
  end

  test "removes the MCP token's file once claude has read it", context do
    stub_claude(context.tmp_dir, """
    while [ "$1" != --mcp-config ]; do shift; done
    echo "$2" > config_path
    #{@endless}
    """)

    {agent, _pids} = start_endless(context)
    path = context.worktree |> Path.join("config_path") |> File.read!() |> String.trim()

    assert path =~ "mcp.json"
    refute File.exists?(path)
    ClaudeCode.stop(agent)
  end

  # A hard kill of Taiichi leaves the file of an Agent that was just starting.
  test "cleans up the MCP configs of a Taiichi that is gone, but of no other", context do
    tmp = System.get_env("TMPDIR")
    System.put_env("TMPDIR", context.tmp_dir)

    on_exit(fn ->
      if tmp, do: System.put_env("TMPDIR", tmp), else: System.delete_env("TMPDIR")
    end)

    stub_claude(context.tmp_dir, """
    while [ "$1" != --mcp-config ]; do shift; done
    dirname "$2" > config_dir
    echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Working"}]}}'
    sleep 300
    """)

    agent = start(context.worktree)
    assert_receive {:inference, ^agent, {:activity, {:message, "Working"}}}, 5000
    ours = context.worktree |> Path.join("config_dir") |> File.read!() |> String.trim()
    assert ours =~ System.pid()

    {gone, 0} = System.cmd("sh", ["-c", "echo $$"])
    port = Port.open({:spawn_executable, "/bin/sleep"}, args: ["300"])
    {:os_pid, running} = Port.info(port, :os_pid)
    on_exit(fn -> System.cmd("kill", ["#{running}"], stderr_to_stdout: true) end)

    left = String.replace(ours, System.pid(), String.trim(gone))
    others = String.replace(ours, System.pid(), "#{running}")
    unknown = Path.join(context.tmp_dir, "taiichi-mcp-" <> Ecto.UUID.generate())

    for dir <- [left, others, unknown] do
      File.mkdir!(dir)
      File.write!(Path.join(dir, "mcp.json"), "{}")
    end

    ClaudeCode.clean_up()

    refute File.exists?(left)
    assert File.exists?(others)
    assert File.exists?(unknown)

    # A new Taiichi may get the process id of the one before it, as in a container.
    refute File.exists?(ours)
    ClaudeCode.stop(agent)
  end

  test "fails when claude is not installed", context do
    Application.put_env(:taiichi, :claude_executable, "no-such-claude")
    on_exit(fn -> Application.delete_env(:taiichi, :claude_executable) end)

    agent = start(context.worktree)
    assert_receive {:EXIT, ^agent, {:shutdown, {:not_found, "no-such-claude"}}}, 5000
  end

  test "does not show the Agent the login that sandboxes use", context do
    start_with_env("CLAUDE_CODE_OAUTH_TOKEN", "sk-test")

    refute record(context, []).env =~ "CLAUDE_CODE_OAUTH_TOKEN"
  end

  describe "in a sandbox" do
    setup %{tmp_dir: tmp_dir} do
      FakeSandbox.keep_in(Path.join(tmp_dir, "sandboxes"))
      token = System.get_env("CLAUDE_CODE_OAUTH_TOKEN")
      System.put_env("CLAUDE_CODE_OAUTH_TOKEN", "sk-test")

      on_exit(fn ->
        if token,
          do: System.put_env("CLAUDE_CODE_OAUTH_TOKEN", token),
          else: System.delete_env("CLAUDE_CODE_OAUTH_TOKEN")
      end)
    end

    # Creates the sandbox `box`. Returns what a request for it has.
    defp sandbox(context, script) do
      stub_claude(context.tmp_dir, script)
      {:ok, needs} = ClaudeCode.sandbox_needs()

      section = %{
        image: "debian",
        cpus: 1,
        memory: "1G",
        policy: :none,
        allow: [],
        host_ports: [],
        secrets: %{}
      }

      spec = Spec.new(section, needs)
      :ok = FakeSandbox.create("box", spec)
      File.mkdir_p!(Path.join(FakeSandbox.path("box"), "workspace"))
      [worktree_path: "/workspace", sandbox: {"box", spec}]
    end

    defp port, do: TaiichiWeb.Endpoint.config(:http)[:port]

    defp in_guest(file), do: Path.join([FakeSandbox.path("box"), "workspace", file])

    test "needs its own program, Anthropic, the MCP endpoint, and a login", context do
      stub_claude(context.tmp_dir, "")
      File.ln_s!(Path.join(context.tmp_dir, "claude"), Path.join(context.tmp_dir, "link"))
      Application.put_env(:taiichi, :claude_executable, Path.join(context.tmp_dir, "link"))

      assert ClaudeCode.sandbox_needs() ==
               {:ok,
                %{
                  allow: ["api.anthropic.com"],
                  host_ports: [port()],
                  secrets: %{
                    "CLAUDE_CODE_OAUTH_TOKEN" => %{
                      from_env: "CLAUDE_CODE_OAUTH_TOKEN",
                      allow: ["api.anthropic.com"]
                    }
                  },
                  files: %{"/usr/local/bin/claude" => Path.join(context.tmp_dir, "claude")}
                }}

      System.put_env("CLAUDE_CODE_OAUTH_TOKEN", "")
      assert ClaudeCode.sandbox_needs() == {:error, :no_token}
      assert ClaudeCode.describe_failure(:no_token) =~ "claude setup-token"
    end

    test "runs with the same arguments and input, between two restarts", context do
      attrs = sandbox(context, "cat > stdin\n" <> @recorder)
      agent = start(context.worktree, [tools: ["read_repo"], model: "haiku"] ++ attrs)

      assert_receive {:EXIT, ^agent, :normal}, 5000
      assert_received {:inference, ^agent, {:session, session_id}}
      assert_received {:inference, ^agent, {:result, %{error?: false}}}
      assert FakeSandbox.restarts("box") == 2

      assert File.read!(in_guest("stdin")) =~ "Do it"
      args = in_guest("args") |> File.read!() |> String.split("\n")

      assert ["--session-id", ^session_id] =
               args |> Enum.drop_while(&(&1 != "--session-id")) |> Enum.take(2)

      assert "Read,Glob,Grep" in args
      assert File.read!(in_guest("env")) =~ "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1"

      assert %{"mcpServers" => %{"taiichi" => server}} =
               JSON.decode!(File.read!(in_guest("config")))

      assert server["url"] == "http://host.example.com:#{port()}/mcp"
      assert server["headers"] == %{"Authorization" => "Bearer s3cret"}
    end

    test "stopping restarts the sandbox, and only then may another Agent start", context do
      attrs = sandbox(context, "touch started\n" <> @endless)
      first = start(context.worktree, attrs)
      await(fn -> File.exists?(in_guest("started")) end)
      Application.put_env(:taiichi, :claude_wait, 300)
      on_exit(fn -> Application.delete_env(:taiichi, :claude_wait) end)

      second = start(context.worktree, attrs)
      assert_receive {:EXIT, ^second, {:shutdown, :sandbox_in_use}}, 5000
      assert FakeSandbox.restarts("box") == 1

      ClaudeCode.stop(first)
      assert FakeSandbox.restarts("box") == 2

      third = start(context.worktree, attrs)
      await(fn -> FakeSandbox.restarts("box") == 3 end)
      ClaudeCode.stop(third)
    end

    test "says so when the sandbox does not start", context do
      attrs = sandbox(context, "")
      FakeSandbox.break({:error, :broken})
      agent = start(context.worktree, attrs)

      assert_receive {:EXIT, ^agent, {:shutdown, reason}}, 5000
      assert ClaudeCode.describe_failure(reason) =~ "The fake sandbox failed: :broken"
      refute_received {:inference, ^agent, {:session, _}}
    end
  end

  defp await(fun) do
    if !fun.() do
      receive do: (:never -> :ok), after: (20 -> :ok)
      await(fun)
    end
  end
end
