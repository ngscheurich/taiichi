defmodule TaiichiWeb.RunLiveAndonTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest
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
        artifact: required
        next: check
      check:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  """

  setup :register_and_log_in_user

  setup %{conn: conn, tmp_dir: tmp_dir, scope: scope} do
    context = agent_run_fixture(scope, tmp_dir, @definition)
    {:ok, view, _html} = live(conn, ~p"/runs/#{context.run}")
    Map.put(context, :view, view)
  end

  defp click(view, selector), do: view |> element(selector) |> render_click()

  defp stop_with_session(%{agent: agent, view: view}) do
    FakeInference.emit(agent, {:session, "session-1"})
    click(view, "#stop-agent")
  end

  test "Stop shows the Andon in place of the running Agent, in every tab", context do
    %{conn: conn, run: run, view: view, user: user} = context
    {:ok, other, _html} = live(conn, ~p"/runs/#{run}")
    refute has_element?(view, "#andon")

    stop_with_session(context)

    {:ok, later, _html} = live(conn, ~p"/runs/#{run}")

    for view <- [view, other, later] do
      assert has_element?(view, "#andon-cause", "Stopped by #{user.email}")
      refute has_element?(view, "#agent-running")
      refute has_element?(view, "#stop-agent")
      assert has_element?(view, "#run-status", "active")
      assert has_element?(view, "#andon #retry-form")
      assert has_element?(view, "#andon #retry-fresh")
      assert has_element?(view, "#andon #complete-operation-form")
      assert has_element?(view, "#andon #scrap-stopped-run")
    end
  end

  test "a retry shows in every tab", context do
    %{conn: conn, run: run, view: view} = context
    stop_with_session(context)
    {:ok, other, _html} = live(conn, ~p"/runs/#{run}")

    click(view, "#retry-fresh")

    assert has_element?(other, "#agent-running")
    refute has_element?(other, "#andon")
  end

  test "retries with a note", context do
    %{view: view} = context
    stop_with_session(context)

    view |> form("#retry-form", retry: %{note: "Mind the tests"}) |> render_submit()

    assert_receive {:agent_started, _agent, %{resume: "session-1", input: input}}
    assert input =~ "Mind the tests"
    assert has_element?(view, "#agent-running")
    refute has_element?(view, "#andon")
    refute has_element?(view, "#complete-operation-form")
  end

  test "offers only a fresh session when there is none to resume", context do
    %{view: view, agent: agent} = context
    FakeInference.finish(agent, {:shutdown, :boom})
    assert has_element?(view, "#andon")
    refute has_element?(view, "#retry-form")

    click(view, "#retry-fresh")

    assert_receive {:agent_started, _agent, %{resume: nil}}
    assert has_element?(view, "#agent-running")
  end

  test "a person takes the Operation over, with its required Artifact", context do
    %{view: view, run: run, user: user} = context
    stop_with_session(context)

    view |> form("#complete-operation-form", operation: %{artifact: ""}) |> render_submit()
    assert has_element?(view, "#flash-error", "needs an Artifact")
    assert has_element?(view, "#andon")

    view |> form("#complete-operation-form", operation: %{artifact: "Mine"}) |> render_submit()
    assert has_element?(view, "#run-station", "check")
    refute has_element?(view, "#andon")
    # A Station for a person has the ordinary form.
    assert has_element?(view, "#complete-operation-form")
    assert hd(Runs.get_run!(run.id).operations).operator_id == user.id
  end

  test "says which process keeps the Operation from being completed or scrapped", context do
    %{view: view} = context
    stop_with_session(context)
    FakeInference.leave_running("4242")

    view |> form("#complete-operation-form", operation: %{artifact: "Mine"}) |> render_submit()
    assert has_element?(view, "#flash-error", "4242")
    click(view, "#scrap-stopped-run")
    assert has_element?(view, "#flash-error", "4242")
    assert has_element?(view, "#andon")
  end

  test "offers no way past an Andon that is not stored yet", context do
    %{view: view, agent: agent} = context

    Taiichi.Repo.query!("""
    CREATE TRIGGER refuse BEFORE INSERT ON andons BEGIN SELECT RAISE(ABORT, 'refused'); END
    """)

    FakeInference.finish(agent, {:shutdown, :boom})

    assert has_element?(view, "#andon-pending")
    refute has_element?(view, "#agent-running")
    refute has_element?(view, "#complete-operation-form")
    Taiichi.Repo.query!("DROP TRIGGER refuse")
  end

  test "shows the draft that was submitted, for a person to go on from", context do
    %{view: view, run: run, request: request} = context
    submit(request, "Half <b>a plan</b>")
    stop_with_session(context)

    assert has_element?(view, "#andon-draft", "Half <b>a plan</b>")
    assert has_element?(view, "#complete-operation-form textarea", "Half <b>a plan</b>")

    # The next Andon has the next draft, unless the person has written something.
    view |> form("#retry-form") |> render_submit()
    assert_receive {:agent_started, agent, request}
    submit(request, "Most of a plan")
    FakeInference.finish(agent, {:shutdown, :boom})
    assert has_element?(view, "#complete-operation-form textarea", "Most of a plan")

    view |> form("#complete-operation-form", operation: %{artifact: "Mine"}) |> render_change()
    click(view, "#retry-fresh")
    assert_receive {:agent_started, agent, _request}
    FakeInference.finish(agent, {:shutdown, :boom})
    refute has_element?(view, "#andon-draft")
    view |> form("#complete-operation-form") |> render_submit()
    assert hd(Runs.get_run!(run.id).operations).artifact.body == "Mine"
  end

  test "scraps the stopped Run", context do
    %{view: view} = context
    stop_with_session(context)
    click(view, "#scrap-stopped-run")
    assert has_element?(view, "#run-status", "scrapped")
    refute has_element?(view, "#andon")
  end

  test "shows the cause as text, without the Agent's token", context do
    %{view: view, agent: agent, request: request} = context
    message = "<img src=x> **bold** #{request.mcp_token}"
    FakeInference.emit(agent, {:result, %{error?: true, cost_usd: nil, message: message}})
    FakeInference.finish(agent)

    assert has_element?(view, "#andon-cause", "<img src=x> **bold** [MCP token]")
    refute has_element?(view, "#andon-cause img")
    # The whole page, as the token must be nowhere in it.
    refute render(view) =~ request.mcp_token
  end

  test "a note and an Artifact being typed survive live updates", context do
    %{view: view, run: run} = context
    stop_with_session(context)
    view |> form("#retry-form", retry: %{note: "Half a note"}) |> render_change()
    view |> form("#complete-operation-form", operation: %{artifact: "Half a"}) |> render_change()

    Runs.broadcast(run.id, :run_changed)

    assert has_element?(view, "#retry-form textarea", "Half a note")
    assert has_element?(view, "#complete-operation-form textarea", "Half a")

    # The note was for this Andon, so the next one does not get it.
    view |> form("#retry-form") |> render_submit()
    assert_receive {:agent_started, agent, _request}
    FakeInference.finish(agent, {:shutdown, :boom})
    assert has_element?(view, "#retry-form")
    refute has_element?(view, "#retry-form textarea", "Half a note")
  end

  test "clicks from a page that is out of date change nothing", context do
    %{view: view, run: run, scope: scope} = context
    stop_with_session(context)
    andon_id = current(run).andon.id
    :ok = Runs.retry_agent(scope, run.id, andon_id, :resume)
    assert_receive {:agent_started, agent, _request}

    render_click(view, "retry_fresh", %{"andon-id" => to_string(andon_id)})
    render_submit(view, "retry", %{"retry" => %{"andon_id" => to_string(andon_id), "note" => ""}})
    render_click(view, "retry_fresh", %{"andon-id" => "nonsense"})
    refute_received {:agent_started, _, _}
    assert has_element?(view, "#agent-running")

    # Stop for an Operation that has completed.
    plan_id = current(run).operation_id
    ref = Process.monitor(agent)
    :ok = Runs.stop_agent(scope, run.id, plan_id)
    assert_receive {:DOWN, ^ref, :process, ^agent, _reason}
    render_click(view, "stop", %{"operation-id" => to_string(plan_id)})
    assert has_element?(view, "#andon")
  end
end
