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

    {:ok, _} = Runs.scrap_run(context.scope, run.id)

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

  for {where, args} <- [
        {"a detached HEAD", ["switch", "--quiet", "--detach"]},
        {"another branch", ["switch", "--quiet", "-c", "elsewhere"]}
      ] do
    test "work on #{where} is neither committed past the Run's branch nor lost", context do
      %{scope: scope, repo: repo} = context
      run = start(context)
      path = run.worktree_path
      git!(path, unquote(args))
      File.write!(Path.join(path, "work.txt"), "work\n")
      git!(path, ["add", "work.txt"])
      git!(path, ["commit", "--quiet", "-m", "Work"])
      commit = git!(path, ["rev-parse", "HEAD"])

      assert {:error, {:off_branch, branch, _where}} =
               complete_open_operation(scope, run.id, %{})

      assert branch == branch(run)
      assert {:error, {:off_branch, ^branch, _where}} = Runs.scrap_run(context.scope, run.id)
      assert Runs.current_station(run.id) == {:ok, "plan"}
      assert File.exists?(Path.join(path, "work.txt"))

      # What the message says to do.
      git!(path, ["switch", "--quiet", branch])
      git!(path, ["merge", "--quiet", commit])
      assert complete_open_operation(scope, run.id, %{}) == {:ok, "implement"}
      assert git!(repo, ["show", "#{branch}:work.txt"]) == "work"
    end
  end

  @tag :capture_log
  test "a worktree left behind with commits on no branch is kept", context do
    run = start(context)
    stop_run_processes()
    git!(run.worktree_path, ["switch", "--quiet", "--detach"])
    git!(run.worktree_path, ["commit", "--quiet", "--allow-empty", "-m", "Work"])
    Repo.update!(Ecto.Changeset.change(run, status: :scrapped))

    Runs.rebuild_runs()

    assert File.dir?(run.worktree_path)
  end

  # As if Taiichi had been killed while git still checked the worktree out.
  defp crash_while_starting(context) do
    end_caller_while_starting(context)

    for pid <- Task.Supervisor.children(Taiichi.Runs.StartSupervisor) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    end
  end

  defp end_caller_while_starting(%{repo: repo, tmp_dir: tmp_dir} = context) do
    hook = Path.join(repo, ".git/hooks/post-checkout")
    File.mkdir_p!(Path.dirname(hook))
    File.write!(hook, "#!/bin/sh\ntouch '#{tmp_dir}/checked-out'\nexec sleep 1\n")
    File.chmod!(hook, 0o755)
    {pid, ref} = spawn_monitor(fn -> start(context) end)
    await_file(Path.join(tmp_dir, "checked-out"))
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    File.rm!(hook)
  end

  defp await_file(path) do
    if !File.exists?(path) do
      receive do: (:never -> :ok), after: (20 -> :ok)
      await_file(path)
    end
  end

  test "a Run goes on starting when whoever asked for it has gone", context do
    end_caller_while_starting(context)
    [task] = Task.Supervisor.children(Taiichi.Runs.StartSupervisor)
    ref = Process.monitor(task)
    assert_receive {:DOWN, ^ref, :process, ^task, :normal}, 5000

    assert [%{status: :active} = run] = Runs.list_runs(context.project, "fix.md")
    assert Runs.current_station(run.id) == {:ok, "plan"}
  end

  test "a Run whose start a crash cut short is cleaned up on boot", context do
    crash_while_starting(context)
    assert [run] = Runs.list_runs(context.project, "fix.md")
    refute run.status == :active
    assert Runs.scrap_run(context.scope, run.id) == {:error, :not_active}

    Runs.rebuild_runs()

    assert Runs.list_runs(context.project, "fix.md") == []
    refute git!(context.repo, ["worktree", "list"]) =~ "run-"
    assert File.dir?(start(context).worktree_path)
  end

  @tag :capture_log
  test "a Run that cannot be stored as started leaves nothing behind", context do
    Repo.query!("""
    CREATE TRIGGER refuse BEFORE UPDATE ON runs WHEN NEW.status = 'active'
    BEGIN SELECT RAISE(ABORT, 'refused'); END
    """)

    assert {:error, _reason} =
             Runs.start_run(context.scope, context.project, "fix.md", context.factory)

    Repo.query!("DROP TRIGGER refuse")
    assert Runs.list_runs(context.project, "fix.md") == []
    refute git!(context.repo, ["worktree", "list"]) =~ "run-"
  end

  test "a worktree left behind by a crash as its Run ended is removed on boot", context do
    run = start(context)
    path = run.worktree_path
    stop_run_processes()
    Repo.update!(Ecto.Changeset.change(run, status: :completed))

    Runs.rebuild_runs()

    refute File.exists?(path)
    assert git!(context.repo, ["branch", "--list", branch(run)]) =~ branch(run)
  end

  test "a worktree made after the Run at its path had ended is another Taiichi's", context do
    run = start(context)
    stop_run_processes()
    ended = DateTime.add(DateTime.utc_now(:second), -60)
    Repo.update!(Ecto.Changeset.change(run, status: :completed, updated_at: ended))

    Runs.rebuild_runs()

    assert File.dir?(run.worktree_path)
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
