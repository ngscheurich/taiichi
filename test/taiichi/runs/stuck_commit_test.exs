defmodule Taiichi.Runs.StuckCommitTest do
  use Taiichi.DataCase

  import Taiichi.RunsFixtures

  alias Taiichi.{FakeInference, Runs}

  @moduletag :tmp_dir
  @moduletag :capture_log

  @definition """
  routing:
    start: plan
    stations:
      plan:
        agent: planner
        next: check
      check:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  """

  setup %{tmp_dir: tmp_dir} do
    scope = Taiichi.AccountsFixtures.user_scope_fixture()
    context = agent_run_fixture(scope, tmp_dir, @definition)
    Map.put(context, :repo, context.project.repo_dir)
  end

  # Makes each commit run `script`.
  defp hook(repo, script) do
    path = Path.join(repo, ".git/hooks/pre-commit")
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "#!/bin/sh\n" <> script)
    File.chmod!(path, 0o755)
  end

  # A commit that never ends. Returns the process id of what it runs, once it does.
  defp stick(%{repo: repo, tmp_dir: dir}) do
    hook(repo, ~s(echo $$ > "#{dir}/new" && mv "#{dir}/new" "#{dir}/stuck"\nexec sleep 300\n))
    fn -> await_file(Path.join(dir, "stuck")) end
  end

  defp await_file(path) do
    case File.read(path) do
      {:ok, pid} ->
        String.trim(pid)

      {:error, :enoent} ->
        receive do: (:never -> :ok), after: (20 -> :ok)
        await_file(path)
    end
  end

  defp os_alive?(pid), do: match?({_, 0}, System.cmd("ps", ["-p", pid]))

  defp give_up_after(milliseconds) do
    Application.put_env(:taiichi, :commit_timeout, milliseconds)
    on_exit(fn -> Application.delete_env(:taiichi, :commit_timeout) end)
  end

  # `FakeInference` waits for the commit, which does not end.
  defp succeed(agent), do: Task.async(fn -> FakeInference.succeed(agent) end)

  test "an Agent's stuck commit leaves the Run usable, and Stop ends it", context do
    %{run: run, agent: agent, scope: scope} = context
    started = stick(context)
    succeed(agent)
    pid = started.()

    assert Runs.current_station(run.id) == {:ok, "plan"}
    assert Runs.agent_running?(run.id)

    assert Runs.stop_agent(scope, run.id, current(run).operation_id) == :ok
    assert current(run).andon.cause =~ "Stopped by"
    refute Runs.agent_running?(run.id)
    refute os_alive?(pid)
  end

  test "an Agent's commit that takes too long is an Andon", context do
    %{run: run, agent: agent} = context
    Runs.subscribe(run.id)
    give_up_after(300)
    started = stick(context)
    succeed(agent)
    pid = started.()

    assert_receive :run_changed, 5000
    assert current(run).andon.cause =~ "took too long"
    refute os_alive?(pid)
  end

  test "a person's stuck commit can be scrapped", context do
    %{run: run, agent: agent, scope: scope} = context
    FakeInference.succeed(agent)
    {:ok, "check"} = Runs.current_station(run.id)
    started = stick(context)
    completion = Task.async(fn -> complete_open_operation(scope, run.id, %{}) end)
    pid = started.()

    refute Runs.agent_running?(run.id)
    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(scope, run.id)
    assert {:error, :commit_stopped} = Task.await(completion)
    refute os_alive?(pid)
    refute File.exists?(run.worktree_path)
  end

  test "a person's commit that takes too long is an error, and can be tried again", context do
    %{run: run, agent: agent, scope: scope, repo: repo} = context
    FakeInference.succeed(agent)
    {:ok, "check"} = Runs.current_station(run.id)
    give_up_after(300)
    stick(context)

    assert {:error, {:git, message}} = complete_open_operation(scope, run.id, %{})
    assert message =~ "took too long"

    give_up_after(10_000)
    # Nothing answers what a hook asks.
    hook(repo, "cat > /dev/null\nif (: < /dev/tty) 2>/dev/null; then exit 1; fi\n")
    assert complete_open_operation(scope, run.id, %{}) == {:ok, "done"}
  end
end
