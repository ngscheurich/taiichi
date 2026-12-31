defmodule TaiichiWeb.RunLiveTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Taiichi.{Factories, Projects, Runs}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: plan
    stations:
      plan:
        description: Put together an approach
        next: done
      done: {}
  """

  setup :register_and_log_in_user

  setup %{tmp_dir: dir} do
    on_exit(&Taiichi.DataCase.stop_run_processes/0)

    {:ok, simple} = Factories.create_factory(%{name: "Simple", definition: @definition})
    {:ok, other} = Factories.create_factory(%{name: "Other", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{name: "Taiichi", task_dir: dir, default_factory_id: simple.id})

    File.write!(Path.join(dir, "fix.md"), "# Fix the widget\n")

    %{project: project, simple: simple, other: other}
  end

  test "the Task page preselects the Project's default Factory", %{
    conn: conn,
    project: project,
    simple: simple
  } do
    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")

    assert has_element?(view, "#start-run-form option[value='#{simple.id}'][selected]")
  end

  test "starting a Run opens the Run view on the start Station", %{
    conn: conn,
    project: project,
    other: other
  } do
    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")

    view |> form("#start-run-form", run: %{factory_id: other.id}) |> render_submit()
    {path, _flash} = assert_redirect(view, 5000)
    {:ok, view, _html} = live(conn, path)

    assert has_element?(view, "#run-station", "plan")
    assert has_element?(view, "#run-station-description", "Put together an approach")
    refute has_element?(view, "#task-missing")

    [run] = Runs.list_runs(project, "fix.md")
    assert run.factory_version.factory_id == other.id
    assert Runs.whereis(run.id)
  end

  test "the Task page lists concurrent Runs through different Factories", %{
    conn: conn,
    project: project,
    simple: simple,
    other: other,
    scope: scope
  } do
    {:ok, a} = Runs.start_run(scope, project, "fix.md", simple)
    {:ok, b} = Runs.start_run(scope, project, "fix.md", other)

    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")

    assert has_element?(view, "#runs-#{a.id} a[href='/runs/#{a.id}']", "Simple")
    assert has_element?(view, "#runs-#{b.id} a[href='/runs/#{b.id}']", "Other")
  end

  test "the Run view warns when the Task file is missing and stays usable", %{
    conn: conn,
    project: project,
    simple: simple,
    tmp_dir: dir,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", simple)
    File.rm!(Path.join(dir, "fix.md"))

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

    assert has_element?(view, "#task-missing")
    assert has_element?(view, "#run-station", "plan")
  end

  test "completing Operations shows the timeline with Artifacts and completes the Run", %{
    conn: conn,
    project: project,
    simple: simple,
    user: user,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", simple)
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

    view
    |> form("#complete-operation-form", operation: %{artifact: "Use a **hammer**."})
    |> render_submit()

    [plan, done] = Runs.get_run!(run.id).operations
    assert plan.operator_id == user.id

    assert has_element?(view, "#run-station", "done")
    assert has_element?(view, "#run-status", "completed")
    refute has_element?(view, "#complete-operation-form")
    assert has_element?(view, "#operations-#{plan.id} .operation-station", "plan")
    assert has_element?(view, "#operations-#{plan.id} .operation-operator", user.email)
    assert has_element?(view, "#operations-#{plan.id} .operation-artifact strong", "hammer")
    assert has_element?(view, "#operations-#{done.id} .operation-station", "done")
    assert has_element?(view, "#operations > :first-child#operations-#{plan.id}")
  end

  test "scrapping a Run from the Run view shows it scrapped on the Task page", %{
    conn: conn,
    project: project,
    simple: simple,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", simple)

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    view |> element("#scrap-run") |> render_click()

    assert has_element?(view, "#run-status", "scrapped")
    refute has_element?(view, "#scrap-run")
    refute Runs.whereis(run.id)

    {:ok, task_view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")
    assert has_element?(task_view, "#runs-#{run.id}", "scrapped")
  end

  describe "the Phase 1 goal Factory" do
    @goal """
    routing:
      start: plan

      stations:
        plan:
          description: Put together an implementation approach
          next: implement

        implement:
          description: Write the code and tests
          next: review

        review:
          description: Review the changes locally
          next:
            approved: done
            rejected: implement

        done:
          description: The change is finished
    """

    setup %{project: project, scope: scope} do
      {:ok, goal} = Factories.create_factory(%{name: "Goal", definition: @goal})
      {:ok, run} = Runs.start_run(scope, project, "fix.md", goal)
      %{run: run}
    end

    test "a review needs a Disposition, and Rework needs an Artifact", %{
      conn: conn,
      run: run
    } do
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      refute has_element?(view, "#complete-operation-form input[name='operation[disposition]']")

      complete(view, %{artifact: "Plan"})
      complete(view, %{artifact: "Code"})

      assert has_element?(
               view,
               "#complete-operation-form input[name='operation[disposition]'][value='approved']"
             )

      assert has_element?(
               view,
               "#complete-operation-form input[name='operation[disposition]'][value='rejected']"
             )

      complete(view, %{artifact: "Looks fine"})
      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#run-station", "review")

      complete(view, %{disposition: "rejected", artifact: ""})
      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#run-station", "review")
      assert [_, _, %{completed_at: nil}] = Runs.get_run!(run.id).operations
    end

    test "a Station whose artifact is required refuses a blank one", %{
      conn: conn,
      project: project,
      scope: scope
    } do
      definition = """
      routing:
        start: plan
        stations:
          plan:
            artifact: required
            next: done
          done:
      """

      {:ok, factory} = Factories.create_factory(%{name: "Required", definition: definition})
      {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

      complete(view, %{artifact: ""})
      assert has_element?(view, "#flash-error", "This Station needs an Artifact.")
      assert has_element?(view, "#run-station", "plan")

      complete(view, %{artifact: "The plan"})
      assert has_element?(view, "#run-status", "completed")
    end

    test "submitting an Operation completed elsewhere refreshes the Run instead", %{
      conn: conn,
      run: run
    } do
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      [plan] = Runs.get_run!(run.id).operations

      elsewhere = Taiichi.AccountsFixtures.user_scope_fixture()
      {:ok, "implement"} = Taiichi.DataCase.complete_open_operation(elsewhere, run.id, %{})

      # Sent before the page showed that the Run had moved on.
      view
      |> form("#complete-operation-form", operation: %{artifact: "Stale plan"})
      |> render_submit(%{operation: %{operation_id: plan.id}})

      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#run-station", "implement")

      assert [%{artifact: nil}, %{station: "implement", completed_at: nil}] =
               Runs.get_run!(run.id).operations
    end

    test "is taken from plan to done through a Rework loop", %{
      conn: conn,
      run: run,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      refute has_element?(view, "#operations .operation-artifact")

      complete(view, %{artifact: "Use a hammer."})
      assert has_element?(view, "#run-station", "implement")
      assert has_element?(view, "#operations .operation-artifact", "Use a hammer.")

      complete(view, %{artifact: "Hammered it."})
      assert has_element?(view, "#run-station", "review")
      assert has_element?(view, "#operations .operation-artifact", "Use a hammer.")
      assert has_element?(view, "#operations .operation-artifact", "Hammered it.")

      complete(view, %{disposition: "rejected", artifact: "Tests are missing."})
      assert has_element?(view, "#run-station", "implement")
      assert has_element?(view, "#operations .operation-artifact", "Tests are missing.")

      complete(view, %{artifact: "Added tests."})
      complete(view, %{disposition: "approved", artifact: ""})

      assert has_element?(view, "#run-status", "completed")
      refute has_element?(view, "#complete-operation-form")

      run = Runs.get_run!(run.id)
      assert run.status == :completed
      assert Runs.whereis(run.id) == nil

      assert Enum.map(run.operations, &{&1.station, &1.disposition}) == [
               {"plan", nil},
               {"implement", nil},
               {"review", "rejected"},
               {"implement", nil},
               {"review", "approved"},
               {"done", nil}
             ]

      assert Enum.all?(run.operations, &(&1.completed_at && &1.operator_id == user.id))

      assert Enum.map(run.operations, &(&1.artifact && &1.artifact.body)) ==
               ["Use a hammer.", "Hammered it.", "Tests are missing.", "Added tests.", nil, nil]

      [_, _, rejected, _, approved, _] = run.operations
      assert has_element?(view, "#operations-#{rejected.id} .operation-disposition", "rejected")
      assert has_element?(view, "#operations-#{approved.id} .operation-disposition", "approved")
    end
  end

  defp complete(view, params) do
    view |> form("#complete-operation-form", operation: params) |> render_submit()
  end

  describe "a Factory with an Agent and a person-run Station" do
    @mixed """
    routing:
      start: check
      stations:
        check:
          next: build
        build:
          agent: builder
          next: done
        done: {}
    agents:
      builder:
        prompt: Build it
    """

    setup do
      {:ok, mixed} = Factories.create_factory(%{name: "Mixed", definition: @mixed})
      %{mixed: mixed}
    end

    test "is refused without a repo_dir", %{conn: conn, project: project, mixed: mixed} do
      {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")
      view |> form("#start-run-form", run: %{factory_id: mixed.id}) |> render_submit()
      render_async(view, 5000)

      assert has_element?(view, "#flash-error", "repository directory")
      assert Runs.list_runs(project, "fix.md") == []
    end

    test "shows the worktree path at the person-run Station only", %{
      conn: conn,
      project: project,
      mixed: mixed,
      scope: scope,
      tmp_dir: dir
    } do
      {:ok, project} =
        Projects.update_project(project, %{repo_dir: Taiichi.DataCase.git_repo_fixture(dir)})

      {:ok, run} = Runs.start_run(scope, project, "fix.md", mixed)
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      assert has_element?(view, "#run-worktree", run.worktree_path)

      view |> form("#complete-operation-form") |> render_submit()
      assert has_element?(view, "#run-station", "build")
      refute has_element?(view, "#run-worktree")
    end

    test "names the branch, its repository and the worktree, and says when it is removed", %{
      conn: conn,
      project: project,
      mixed: mixed,
      scope: scope,
      tmp_dir: dir
    } do
      repo_dir = Taiichi.DataCase.git_repo_fixture(dir)
      {:ok, project} = Projects.update_project(project, %{repo_dir: repo_dir})

      {:ok, run} = Runs.start_run(scope, project, "fix.md", mixed)
      branch = "taiichi/run-#{run.id}"

      {:ok, task_view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")
      assert has_element?(task_view, "#runs-#{run.id} [data-run-branch]", branch)

      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      assert has_element?(view, "#run-location #run-branch", branch)
      assert has_element?(view, "#run-location #run-repo", repo_dir)
      assert has_element?(view, "#run-location #run-worktree-path", run.worktree_path)

      view |> element("#scrap-run") |> render_click()
      assert has_element?(view, "#run-status", "scrapped")
      assert has_element?(view, "#run-location #run-branch", branch)
      assert has_element?(view, "#run-worktree-removed")
      refute has_element?(view, "#run-worktree-path")

      # A worktree that outlives its Run, as when git cannot remove it.
      File.mkdir_p!(run.worktree_path)
      on_exit(fn -> File.rm_rf(run.worktree_path) end)
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      assert has_element?(view, "#run-location #run-worktree-path", run.worktree_path)
      assert has_element?(view, "#run-worktree-left")
    end

    test "names the Agent as Operator", %{
      conn: conn,
      project: project,
      mixed: mixed,
      scope: scope,
      tmp_dir: dir
    } do
      Taiichi.FakeInference.observe()

      {:ok, project} =
        Projects.update_project(project, %{repo_dir: Taiichi.DataCase.git_repo_fixture(dir)})

      {:ok, run} = Runs.start_run(scope, project, "fix.md", mixed)
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      view |> form("#complete-operation-form") |> render_submit()
      assert_receive {:agent_started, agent, _request}

      Taiichi.FakeInference.succeed(agent)
      [_check, build, _done] = Runs.get_run!(run.id).operations
      assert has_element?(view, "#operations-#{build.id} .operation-operator", "builder")
    end
  end
end
