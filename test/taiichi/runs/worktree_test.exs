defmodule Taiichi.Runs.WorktreeTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Runs}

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
  """

  @with_agent """
  routing:
    start: plan
    stations:
      plan:
        agent: planner
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  """

  setup %{tmp_dir: tmp_dir} do
    on_exit(&stop_run_processes/0)

    repo = git_repo_fixture(tmp_dir)
    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/nowhere",
        repo_dir: repo,
        default_factory_id: factory.id
      })

    scope = Taiichi.AccountsFixtures.user_scope_fixture()
    %{factory: factory, project: project, repo: repo, scope: scope}
  end

  defp start(%{scope: scope, project: project, factory: factory}) do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    run
  end

  defp branch(run), do: "taiichi/run-#{run.id}"

  test "a Run gets a worktree of repo_dir's HEAD on its own branch", %{repo: repo} = context do
    head = git!(repo, ["rev-parse", "HEAD"])
    path = Runs.get_run!(start(context).id).worktree_path

    refute String.starts_with?(path, repo)
    assert File.read!(Path.join(path, "README.md")) == "hello\n"
    assert git!(path, ["rev-parse", "HEAD"]) == head
    assert "taiichi/run-" <> _ = git!(path, ["branch", "--show-current"])
    assert git!(repo, ["branch", "--show-current"]) == "main"
  end

  test "completing an Operation commits everything, naming the Run, Station and Operator",
       %{repo: repo, scope: scope} = context do
    run = start(context)
    File.write!(Path.join(run.worktree_path, "new.txt"), "new\n")
    File.rm!(Path.join(run.worktree_path, "README.md"))

    {:ok, "implement"} = complete_open_operation(scope, run.id, %{})

    assert git!(run.worktree_path, ["status", "--porcelain"]) == ""
    assert git!(repo, ["ls-tree", "--name-only", branch(run)]) == "new.txt"

    message = git!(repo, ["log", "-1", "--format=%B", branch(run)])
    assert message =~ "Run: #{run.id}"
    assert message =~ "Station: plan"
    assert message =~ "Operator: #{scope.user.email}"
  end

  test "an Operation without changes still gets a commit",
       %{repo: repo, scope: scope} = context do
    run = start(context)
    {:ok, "implement"} = complete_open_operation(scope, run.id, %{})
    assert git!(repo, ["rev-list", "--count", "main..#{branch(run)}"]) == "1"
  end

  test "a failed commit leaves the Operation open", %{scope: scope} = context do
    run = start(context)
    File.rm_rf!(run.worktree_path)

    assert {:error, {:git, _output}} = complete_open_operation(scope, run.id, %{})
    assert Runs.current_station(run.id) == {:ok, "plan"}
  end

  test "completing the Run removes the worktree and keeps the unmerged branch",
       %{repo: repo, scope: scope} = context do
    run = start(context)
    {:ok, "implement"} = complete_open_operation(scope, run.id, %{})
    File.write!(Path.join(run.worktree_path, "last.txt"), "last\n")
    {:ok, "done"} = complete_open_operation(scope, run.id, %{})

    refute File.exists?(run.worktree_path)
    assert git!(repo, ["show", "#{branch(run)}:last.txt"]) == "last"
    refute File.exists?(Path.join(repo, "last.txt"))
    assert git!(repo, ["rev-list", "--count", "main"]) == "1"
  end

  test "scrapping the Run removes a dirty worktree and keeps the branch",
       %{repo: repo, project: project} = context do
    run = start(context)
    File.write!(Path.join(run.worktree_path, "dirty.txt"), "dirty\n")
    # The Project may lose its repo_dir while the Run is active.
    {:ok, _} = Projects.update_project(project, %{repo_dir: ""})

    {:ok, _} = Runs.scrap_run(run.id)

    refute File.exists?(run.worktree_path)
    assert git!(repo, ["branch", "--list", branch(run)]) =~ branch(run)
    refute git!(repo, ["worktree", "list"]) =~ run.worktree_path
  end

  test "a Run whose worktree cannot be created is not started",
       %{project: project, tmp_dir: tmp_dir} = context do
    {:ok, project} = Projects.update_project(project, %{repo_dir: Path.join(tmp_dir, "nope")})

    assert {:error, {:git, _output}} =
             Runs.start_run(context.scope, project, "fix.md", context.factory)

    assert Runs.list_runs(project, "fix.md") == []
  end

  test "a Factory with Agents needs a repo_dir", %{scope: scope, project: project} do
    {:ok, factory} = Factories.create_factory(%{name: "Agents", definition: @with_agent})

    # The Task's file does not exist, so its Agent logs that it cannot start.
    ExUnit.CaptureLog.capture_log(fn ->
      assert {:ok, run} = Runs.start_run(scope, project, "a.md", factory)
      {:ok, "plan"} = Runs.current_station(run.id)
    end)

    {:ok, project} = Projects.update_project(project, %{repo_dir: nil})
    assert Runs.start_run(scope, project, "b.md", factory) == {:error, :repo_dir_required}
    assert Runs.list_runs(project, "b.md") == []
  end
end
