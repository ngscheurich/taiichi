defmodule TaiichiWeb.RunLiveTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Taiichi.{Factories, Projects, Runs}

  @moduletag :tmp_dir

  @definition """
  start: plan
  nodes:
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

  test "starting a Run opens the Run view on the start Node", %{
    conn: conn,
    project: project,
    other: other
  } do
    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")

    {:ok, view, _html} =
      view
      |> form("#start-run-form", run: %{factory_id: other.id})
      |> render_submit()
      |> follow_redirect(conn)

    assert has_element?(view, "#run-node", "plan")
    assert has_element?(view, "#run-node-description", "Put together an approach")
    refute has_element?(view, "#task-missing")

    [run] = Runs.list_runs(project, "fix.md")
    assert run.factory_version.factory_id == other.id
    assert Runs.whereis(run.id)
  end

  test "the Task page lists concurrent Runs through different Factories", %{
    conn: conn,
    project: project,
    simple: simple,
    other: other
  } do
    {:ok, a} = Runs.start_run(project, "fix.md", simple)
    {:ok, b} = Runs.start_run(project, "fix.md", other)

    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")

    assert has_element?(view, "#runs-#{a.id} a[href='/runs/#{a.id}']", "Simple")
    assert has_element?(view, "#runs-#{b.id} a[href='/runs/#{b.id}']", "Other")
  end

  test "the Run view warns when the Task file is missing and stays usable", %{
    conn: conn,
    project: project,
    simple: simple,
    tmp_dir: dir
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", simple)
    File.rm!(Path.join(dir, "fix.md"))

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

    assert has_element?(view, "#task-missing")
    assert has_element?(view, "#run-node", "plan")
  end

  test "completing Visits shows the timeline with Artifacts and completes the Run", %{
    conn: conn,
    project: project,
    simple: simple,
    user: user
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", simple)
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

    view
    |> form("#complete-visit-form", visit: %{artifact: "Use a **hammer**."})
    |> render_submit()

    [plan, done] = Runs.get_run!(run.id).visits
    assert plan.actor_id == user.id

    assert has_element?(view, "#run-node", "done")
    assert has_element?(view, "#run-status", "completed")
    refute has_element?(view, "#complete-visit-form")
    assert has_element?(view, "#visits-#{plan.id} .visit-node", "plan")
    assert has_element?(view, "#visits-#{plan.id} .visit-actor", user.email)
    assert has_element?(view, "#visits-#{plan.id} .visit-artifact", "Use a **hammer**.")
    assert has_element?(view, "#visits-#{done.id} .visit-node", "done")
    assert has_element?(view, "#visits > :first-child#visits-#{plan.id}")
  end

  test "abandoning a Run from the Run view shows it abandoned on the Task page", %{
    conn: conn,
    project: project,
    simple: simple
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", simple)

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    view |> element("#abandon-run") |> render_click()

    assert has_element?(view, "#run-status", "abandoned")
    refute has_element?(view, "#abandon-run")
    refute Runs.whereis(run.id)

    {:ok, task_view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")
    assert has_element?(task_view, "#runs-#{run.id}", "abandoned")
  end

  describe "the Phase 1 goal Factory" do
    @goal """
    start: plan

    nodes:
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

    setup %{project: project} do
      {:ok, goal} = Factories.create_factory(%{name: "Goal", definition: @goal})
      {:ok, run} = Runs.start_run(project, "fix.md", goal)
      %{run: run}
    end

    test "a review needs an Outcome, and a rejection needs an Artifact", %{conn: conn, run: run} do
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      refute has_element?(view, "#complete-visit-form input[name='visit[outcome]']")

      complete(view, %{artifact: "Plan"})
      complete(view, %{artifact: "Code"})

      assert has_element?(
               view,
               "#complete-visit-form input[name='visit[outcome]'][value='approved']"
             )

      assert has_element?(
               view,
               "#complete-visit-form input[name='visit[outcome]'][value='rejected']"
             )

      complete(view, %{artifact: "Looks fine"})
      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#run-node", "review")

      complete(view, %{outcome: "rejected", artifact: ""})
      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#run-node", "review")
      assert [_, _, %{completed_at: nil}] = Runs.get_run!(run.id).visits
    end

    test "submitting a Visit completed elsewhere refreshes the Run instead", %{
      conn: conn,
      run: run
    } do
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

      elsewhere = Taiichi.AccountsFixtures.user_scope_fixture()
      {:ok, "implement"} = Taiichi.DataCase.complete_open_visit(elsewhere, run.id, %{})

      complete(view, %{artifact: "Stale plan"})

      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#run-node", "implement")

      assert [%{artifact: nil}, %{node: "implement", completed_at: nil}] =
               Runs.get_run!(run.id).visits
    end

    test "is taken from plan to done through a rejection loop", %{
      conn: conn,
      run: run,
      user: user
    } do
      {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
      refute has_element?(view, "#visits .visit-artifact")

      complete(view, %{artifact: "Use a hammer."})
      assert has_element?(view, "#run-node", "implement")
      assert has_element?(view, "#visits .visit-artifact", "Use a hammer.")

      complete(view, %{artifact: "Hammered it."})
      assert has_element?(view, "#run-node", "review")
      assert has_element?(view, "#visits .visit-artifact", "Use a hammer.")
      assert has_element?(view, "#visits .visit-artifact", "Hammered it.")

      complete(view, %{outcome: "rejected", artifact: "Tests are missing."})
      assert has_element?(view, "#run-node", "implement")
      assert has_element?(view, "#visits .visit-artifact", "Tests are missing.")

      complete(view, %{artifact: "Added tests."})
      complete(view, %{outcome: "approved", artifact: ""})

      assert has_element?(view, "#run-status", "completed")
      refute has_element?(view, "#complete-visit-form")

      run = Runs.get_run!(run.id)
      assert run.status == :completed
      assert Runs.whereis(run.id) == nil

      assert Enum.map(run.visits, &{&1.node, &1.outcome}) == [
               {"plan", nil},
               {"implement", nil},
               {"review", "rejected"},
               {"implement", nil},
               {"review", "approved"},
               {"done", nil}
             ]

      assert Enum.all?(run.visits, &(&1.completed_at && &1.actor_id == user.id))

      assert Enum.map(run.visits, &(&1.artifact && &1.artifact.body)) ==
               ["Use a hammer.", "Hammered it.", "Tests are missing.", "Added tests.", nil, nil]

      [_, _, rejected, _, approved, _] = run.visits
      assert has_element?(view, "#visits-#{rejected.id} .visit-outcome", "rejected")
      assert has_element?(view, "#visits-#{approved.id} .visit-outcome", "approved")
    end
  end

  defp complete(view, params) do
    view |> form("#complete-visit-form", visit: params) |> render_submit()
  end
end
