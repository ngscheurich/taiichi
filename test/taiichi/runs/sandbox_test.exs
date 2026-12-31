defmodule Taiichi.Runs.SandboxTest do
  use Taiichi.DataCase

  import Taiichi.RunsFixtures

  alias Taiichi.{FakeInference, FakeSandbox, Runs}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: plan
    stations:
      plan:
        next: implement
      implement:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  sandbox: {image: alpine, cpus: 1, memory: 512M, policy: none}
  """

  @agent_first String.replace(@definition, "  plan:\n", "  plan:\n      agent: planner\n")

  setup %{tmp_dir: dir} = context do
    FakeSandbox.keep_in(Path.join(dir, "sandboxes"))
    definition = Map.get(context, :definition, @definition)
    scope = Taiichi.AccountsFixtures.user_scope_fixture()
    context = Map.put(agent_project_fixture(dir, definition), :scope, scope)
    Map.put(context, :repo, context.project.repo_dir)
  end

  defp branch(run), do: "taiichi/run-#{run.id}"
  defp guest(run, file), do: Path.join([FakeSandbox.path(run.sandbox_name), "workspace", file])

  test "a Run works in a sandbox of its own instead of a worktree", context do
    run = start_run(context)
    other = start_run(context)

    assert %{status: :active, worktree_path: nil, sandbox_name: "taiichi-run-" <> _} = run
    assert other.sandbox_name != run.sandbox_name
    assert File.read!(guest(run, "README.md")) == "hello\n"
    assert git!(context.repo, ["worktree", "list"]) |> String.split("\n") |> length() == 1
  end

  test "each Operation's work reaches the branch, and the sandbox goes with the Run", context do
    %{repo: repo, scope: scope} = context
    run = start_run(context)

    File.write!(guest(run, "plan.txt"), "plan\n")
    assert complete_open_operation(scope, run.id, %{}) == {:ok, "implement"}
    assert git!(repo, ["show", "#{branch(run)}:plan.txt"]) == "plan"
    assert git!(repo, ["log", "-1", "--format=%B", branch(run)]) =~ "Station: plan"

    restart()
    File.write!(guest(run, "code.txt"), "code\n")
    assert complete_open_operation(scope, run.id, %{}) == {:ok, "done"}
    assert Runs.get_run!(run.id).status == :completed
    assert git!(repo, ["show", "#{branch(run)}:code.txt"]) == "code"
    refute File.exists?(FakeSandbox.path(run.sandbox_name))
  end

  test "scrapping removes the sandbox and keeps the branch", %{repo: repo} = context do
    run = start_run(context)
    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(context.scope, run.id)
    refute File.exists?(FakeSandbox.path(run.sandbox_name))
    assert git!(repo, ["rev-parse", branch(run)]) == git!(repo, ["rev-parse", "main"])
  end

  test "a sandbox that cannot be made leaves no Run", context do
    %{scope: scope, project: project, factory: factory} = context
    FakeSandbox.break({:error, :no_kvm})

    assert Runs.start_run(scope, project, "fix.md", factory) ==
             {:error, {:clone, {:sandbox, :no_kvm}}}

    assert Runs.list_runs(project, "fix.md") == []
  end

  test "the Operation stays open when its work cannot be imported", context do
    %{repo: repo, scope: scope, tmp_dir: dir} = context
    run = start_run(context)
    before = git!(repo, ["rev-parse", branch(run)])
    File.write!(Path.join(dir, "forged"), "no bundle")
    FakeSandbox.forge_bundle(Path.join(dir, "forged"))

    assert {:error, {:clone, {:refused, _}}} = complete_open_operation(scope, run.id, %{})
    assert Runs.current_station(run.id) == {:ok, "plan"}
    assert git!(repo, ["rev-parse", branch(run)]) == before
  end

  test "a Run cannot start where its Agents could not", context do
    %{scope: scope, project: project, factory: factory} = context
    Application.put_env(:taiichi, :fake_sandbox_needs, {:error, :no_login})
    on_exit(fn -> Application.delete_env(:taiichi, :fake_sandbox_needs) end)

    assert Runs.start_run(scope, project, "fix.md", factory) ==
             {:error, {:not_equipped, :no_login}}

    assert Runs.list_runs(project, "fix.md") == []
  end

  describe "an Agent" do
    @describetag definition: @agent_first

    test "works in the sandbox, and its work reaches the branch", context do
      File.write!(Path.join(context.repo, "AGENTS.md"), "Use tabs.\n")
      git!(context.repo, ["add", "--all"])
      git!(context.repo, ["commit", "--quiet", "--message", "rules"])
      # Not committed, so not in the clone either.
      File.write!(Path.join(context.repo, "CLAUDE.md"), "Use spaces.\n")

      run = start_run(context)
      assert_receive {:agent_started, agent, request}
      assert %{worktree_path: "/workspace", sandbox: {name, spec}} = request
      assert name == run.sandbox_name
      assert %{image: "alpine", policy: :none, allow: ["fake.example.com"]} = spec
      assert request.input =~ "Use tabs."
      refute request.input =~ "Use spaces."

      File.write!(guest(run, "plan.txt"), "plan\n")
      submit(request, "The plan")
      FakeInference.emit(agent, {:session, "s1"})
      FakeInference.emit(agent, {:activity, {:message, "Planning"}})
      FakeInference.succeed(agent)

      assert Runs.current_station(run.id) == {:ok, "implement"}
      assert git!(context.repo, ["show", "#{branch(run)}:plan.txt"]) == "plan"
      assert git!(context.repo, ["log", "-1", "--format=%B", branch(run)]) =~ "Operator: planner"

      assert [operation, _next] = Runs.get_run!(run.id).operations
      assert %{session_id: "s1", cost_usd: 0.01, artifact: %{body: "The plan"}} = operation
      assert operation.base_commit == git!(context.repo, ["rev-parse", "main"])
      assert [_message] = Runs.list_activities(operation.id)
    end

    @tag :capture_log
    test "whose commits are refused stops the Run, and a retry works there too", context do
      run = start_run(context)
      assert_receive {:agent_started, agent, _request}
      git!(guest(run, ""), ["commit", "--quiet", "--amend", "--message", "rewritten"])
      FakeInference.succeed(agent)

      andon = current(run).andon
      assert andon.cause =~ "Git refused the commits from the sandbox"
      assert andon.cause =~ "non-fast-forward"

      assert Runs.retry_agent(context.scope, run.id, andon.id, :fresh) == :ok
      assert_receive {:agent_started, _agent, %{sandbox: {name, _spec}}}
      assert name == run.sandbox_name
    end
  end
end
