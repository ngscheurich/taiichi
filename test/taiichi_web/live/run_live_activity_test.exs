defmodule TaiichiWeb.RunLiveActivityTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest
  import Taiichi.DataCase, only: [complete_open_operation: 3]
  import Taiichi.RunsFixtures

  alias Taiichi.{FakeInference, Runs}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: plan
    stations:
      plan:
        agent: planner
        next: build
      build:
        agent: builder
        next: check
      check:
        next: ship
      ship:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
    builder:
      prompt: Build it
  """

  setup :register_and_log_in_user

  setup %{tmp_dir: tmp_dir, scope: scope},
    do: agent_run_fixture(scope, tmp_dir, @definition)

  defp emit(agent, activity), do: FakeInference.emit(agent, {:activity, activity})

  test "shows activity as it arrives, and to someone who opens the Run later", context do
    %{conn: conn, run: run, agent: agent} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")

    emit(agent, {:message, "Reading first."})
    emit(agent, {:tool_call, %{id: "t1", name: "Bash", input: %{"command" => "rm -rf /"}}})
    emit(agent, {:denied, %{id: "t1", name: "Bash", message: "Not allowed"}})

    {:ok, later, _html} = live(conn, ~p"/runs/#{run}")

    for view <- [view, later] do
      assert has_element?(view, ".activity-message", "Reading first.")
      assert has_element?(view, ".activity-message + .activity-tool_call", "rm -rf /")
      assert has_element?(view, ".activity-tool_call + .activity-denied", "Not allowed")
    end
  end

  test "names the Run's branch, also once its worktree is gone", context do
    %{conn: conn, run: run, scope: scope} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    assert has_element?(view, "#run-branch", "taiichi/run-#{run.id}")

    {:ok, _run} = Runs.scrap_run(scope, run.id)
    refute File.exists?(run.worktree_path)
    assert has_element?(view, "#run-status", "scrapped")
    assert has_element?(view, "#run-branch", "taiichi/run-#{run.id}")
  end

  test "says that an Agent is starting until it does something", context do
    %{conn: conn, run: run, agent: planner} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    assert has_element?(view, "#activity-empty", "starting")

    FakeInference.succeed(planner)
    assert_receive {:agent_started, _builder, _request}
    assert has_element?(view, "#activity-station", "build")
    assert has_element?(view, "#activity-empty", "starting")

    # The planner finished without doing anything.
    [plan | _] = Runs.get_run!(run.id).operations
    view |> element("#show-activity-#{plan.id}") |> render_click()
    assert has_element?(view, "#activity-empty", "No activity")
  end

  test "shows whatever an Agent writes as text, never as HTML", context do
    %{conn: conn, run: run, agent: agent} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    evil = "<img src=x onerror=alert(1)> **bold**"

    emit(agent, {:message, evil})
    emit(agent, {:tool_call, %{id: "t1", name: evil, input: %{"path" => evil}}})
    emit(agent, {:denied, %{id: "t1", name: evil, message: evil}})

    assert has_element?(view, ".activity-message", evil)
    refute has_element?(view, "#activity-list img")
    refute has_element?(view, "#activity-list strong")
  end

  test "follows the Run to its next Operation, and to its end", context do
    %{conn: conn, run: run, agent: planner, user: user, scope: scope} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    emit(planner, {:message, "Planning."})
    FakeInference.succeed(planner)

    assert_receive {:agent_started, builder, _request}
    assert has_element?(view, "#run-station", "build")
    assert has_element?(view, "#operations .operation-operator", "planner")
    refute has_element?(view, "#activity-list", "Planning.")

    emit(builder, {:message, "Building."})
    assert has_element?(view, "#activity-list", "Building.")
    FakeInference.succeed(builder)

    # A person's Station: the last Agent's activity stays in view.
    assert has_element?(view, "#run-station", "check")
    assert has_element?(view, "#activity-list", "Building.")

    {:ok, "ship"} = complete_open_operation(scope, run.id, %{})
    assert has_element?(view, "#operations .operation-operator", user.email)
    {:ok, "done"} = complete_open_operation(scope, run.id, %{})
    assert has_element?(view, "#run-status", "completed")
    refute has_element?(view, "#scrap-run")
  end

  test "a Run scrapped elsewhere shows it", %{conn: conn, run: run, scope: scope} do
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    {:ok, _run} = Runs.scrap_run(scope, run.id)
    assert has_element?(view, "#run-status", "scrapped")
  end

  test "offers the completion form only once no Agent is running", context do
    %{conn: conn, run: run, agent: agent} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    assert has_element?(view, "#agent-running", "planner")
    refute has_element?(view, "#complete-operation-form")

    ExUnit.CaptureLog.capture_log(fn -> FakeInference.finish(agent, {:shutdown, :broken}) end)
    refute has_element?(view, "#agent-running")
    view |> form("#complete-operation-form") |> render_submit()

    assert has_element?(view, "#run-station", "build")
    assert has_element?(view, "#agent-running", "builder")
    refute has_element?(view, "#complete-operation-form")
  end

  test "a Run's process that restarts without its Agent shows it", context do
    %{conn: conn, run: run} = context
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    assert has_element?(view, "#agent-running")

    ExUnit.CaptureLog.capture_log(fn ->
      pid = Runs.whereis(run.id)
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
      # Answers once the supervisor has restarted the Run's process.
      DynamicSupervisor.which_children(Taiichi.Runs.Supervisor)
      assert {:ok, "plan"} = Runs.current_station(run.id)
    end)

    refute has_element?(view, "#agent-running")
    assert has_element?(view, "#complete-operation-form")
  end

  test "text typed into the completion form survives live updates", context do
    %{conn: conn, run: run, agent: planner, scope: scope} = context
    FakeInference.succeed(planner)
    assert_receive {:agent_started, builder, _request}
    FakeInference.succeed(builder)

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    view |> form("#complete-operation-form", operation: %{artifact: "Half a"}) |> render_change()
    Runs.broadcast(run.id, :run_changed)
    assert has_element?(view, "#complete-operation-form textarea", "Half a")

    # It was meant for `check`, so the next Operation does not get it.
    {:ok, "ship"} = complete_open_operation(scope, run.id, %{})
    assert has_element?(view, "#run-station", "ship")
    refute has_element?(view, "#complete-operation-form textarea", "Half a")
  end

  test "the activity of an earlier Operation can be shown", context do
    %{conn: conn, run: run, agent: planner} = context
    emit(planner, {:message, "Planning."})
    FakeInference.succeed(planner)
    assert_receive {:agent_started, builder, _request}
    emit(builder, {:message, "Building."})
    [plan, build] = Runs.get_run!(run.id).operations

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    view |> element("#show-activity-#{plan.id}") |> render_click()
    assert has_element?(view, "#activity-list", "Planning.")

    # It stays while the Run goes on.
    emit(builder, {:message, "Still building."})
    FakeInference.succeed(builder)
    assert has_element?(view, "#run-station", "check")
    assert has_element?(view, "#activity-list", "Planning.")
    refute has_element?(view, "#activity-list", "uilding.")

    view |> element("#show-activity-#{build.id}") |> render_click()
    assert has_element?(view, "#activity-list", "Still building.")

    [_, _, check] = Runs.get_run!(run.id).operations
    refute has_element?(view, "#show-activity-#{check.id}")
  end

  test "a long activity shows its latest part, and earlier parts on request", context do
    %{conn: conn, run: run, agent: agent} = context
    for n <- 1..150, do: emit(agent, {:message, "Message #{n}."})

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    refute has_element?(view, "#activity-list", "Message 50.")
    assert has_element?(view, "#activity-list", "Message 51.")

    view |> element("#show-earlier-activity") |> render_click()
    refute has_element?(view, "#show-earlier-activity")

    shown = view |> element("#activity-list") |> render() |> LazyHTML.from_fragment()
    messages = shown |> LazyHTML.query(".activity-message") |> Enum.map(&LazyHTML.text/1)
    assert Enum.map(messages, &String.trim/1) == for(n <- 1..150, do: "Message #{n}.")
  end
end
