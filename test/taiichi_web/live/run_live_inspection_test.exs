defmodule TaiichiWeb.RunLiveInspectionTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest
  import Taiichi.DataCase, only: [git_repo_fixture: 1]

  alias Taiichi.{Factories, FakeInference, Projects, Runs}

  @moduletag :tmp_dir
  @moduletag :capture_log

  @definition """
  routing:
    start: plan
    stations:
      plan:
        agent: planner
        artifact: required
        inspection: required
        next: check
      check:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  """

  setup :register_and_log_in_user

  setup %{conn: conn, tmp_dir: dir, scope: scope} do
    FakeInference.observe()
    on_exit(&Taiichi.DataCase.stop_run_processes/0)
    File.write!(Path.join(dir, "fix.md"), "# Fix the widget\n")

    {:ok, factory} = Factories.create_factory(%{name: "Agents", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: dir,
        repo_dir: git_repo_fixture(dir),
        default_factory_id: factory.id
      })

    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    assert_receive {:agent_started, agent, request}
    FakeInference.emit(agent, {:session, "session-1"})
    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    %{run: run, agent: agent, request: request, view: view}
  end

  defp click(view, selector), do: view |> element(selector) |> render_click()

  # The Agent finishes with `draft`, and every page shows the Inspection.
  defp finish(%{agent: agent, request: request, view: view}, draft \\ "The plan") do
    :ok = request.mcp_token |> Runs.get_operation_by_token() |> Runs.store_draft(draft)
    FakeInference.succeed(agent)
    render_async(view, 5000)
  end

  defp next_agent(context) do
    assert_receive {:agent_started, agent, request}
    %{context | agent: agent, request: request}
  end

  defp inspection_id(run), do: Runs.current_operation(Runs.get_run!(run.id)).inspection.id

  test "shows the draft and the diff as plain text, in every tab", context do
    %{conn: conn, run: run, view: view} = context
    {:ok, other, _html} = live(conn, ~p"/runs/#{run}")
    refute has_element?(view, "#inspection")
    File.write!(Path.join(run.worktree_path, "new.html"), "<img src=x onerror=alert(1)>\n")

    finish(context, "**The** <img src=x> plan")

    {:ok, later, _html} = live(conn, ~p"/runs/#{run}")

    for view <- [view, other, later] do
      render_async(view, 5000)
      assert has_element?(view, "#inspection-draft", "**The** <img src=x> plan")
      assert has_element?(view, "#inspection-diff", "+<img src=x onerror=alert(1)>")
      refute has_element?(view, "#inspection img")
      refute has_element?(view, "#agent-running")
      refute has_element?(view, "#andon")
      refute has_element?(view, "#inspection-diff-cut")
    end
  end

  test "says that a long diff is cut, or that there is none", context do
    %{run: run, view: view} = context
    big = Path.join(run.worktree_path, "big.txt")
    File.write!(big, String.duplicate("line\n", 100_000))
    finish(context)

    assert has_element?(view, "#inspection-diff", "big.txt")
    assert has_element?(view, "#inspection-diff-cut")

    File.rm!(big)
    view |> form("#request-changes-form", feedback: %{feedback: "Drop it"}) |> render_submit()
    finish(next_agent(context))

    assert has_element?(view, "#inspection-diff-empty")
  end

  test "says why there is no diff, and approves all the same", context do
    %{view: view} = context
    Taiichi.Repo.update_all(Taiichi.Runs.Operation, set: [base_commit: nil])
    finish(context)
    assert has_element?(view, "#inspection-diff-error", "no record of the commit")

    click(view, "#approve")
    assert has_element?(view, "#run-station", "check")
  end

  test "approves the Agent's Artifact", context do
    %{view: view, run: run, user: user} = context
    finish(context)

    click(view, "#approve")

    assert has_element?(view, "#run-station", "check")
    refute has_element?(view, "#inspection")
    assert has_element?(view, "#operations .operation-operator", "planner")
    assert has_element?(view, ".operation-inspection .inspection-inspector", user.email)
    refute has_element?(view, ".inspection-edited")
    assert hd(Runs.get_run!(run.id).operations).artifact.body == "The plan"
  end

  test "shows the diff again instead of approving changes made since", context do
    %{view: view, run: run} = context
    finish(context)
    assert has_element?(view, "#inspection-diff-empty")
    File.write!(Path.join(run.worktree_path, "later.txt"), "unseen\n")

    click(view, "#approve")
    assert has_element?(view, "#flash-error", "has changed")
    render_async(view, 5000)
    assert has_element?(view, "#inspection-diff", "+unseen")

    view |> form("#edit-and-approve-form", edit: %{artifact: "Better"}) |> render_submit()
    assert has_element?(view, "#run-station", "check")
  end

  test "approves nothing before its diff is shown", context do
    %{view: view, run: run, agent: agent, request: request, tmp_dir: dir} = context
    # Staging this file waits for the file `go`.
    attributes = Path.join(dir, "repo/.git/info/attributes")
    File.mkdir_p!(Path.dirname(attributes))
    File.write!(attributes, "slow.txt filter=slow\n")
    filter = ~s(while [ ! -e "#{dir}/go" ]; do sleep 0.05; done; cat)
    Taiichi.DataCase.git!(run.worktree_path, ["config", "filter.slow.clean", filter])
    File.write!(Path.join(run.worktree_path, "slow.txt"), "slow\n")
    :ok = request.mcp_token |> Runs.get_operation_by_token() |> Runs.store_draft("The plan")
    FakeInference.succeed(agent)

    assert has_element?(view, "#inspection-diff-loading")
    assert has_element?(view, "#approve[disabled]")
    render_click(view, "approve", %{"inspection-id" => to_string(inspection_id(run))})
    assert has_element?(view, "#flash-error", "Wait")
    assert has_element?(view, "#inspection")

    File.touch!(Path.join(dir, "go"))
    render_async(view, 5000)
    click(view, "#approve")
    assert has_element?(view, "#run-station", "check")
  end

  test "approves an edited Artifact, beside the Agent's last draft", context do
    %{view: view} = context
    finish(context)
    assert has_element?(view, "#edit-and-approve-form textarea", "The plan")

    view |> form("#edit-and-approve-form", edit: %{artifact: " "}) |> render_submit()
    assert has_element?(view, "#flash-error", "needs an Artifact")
    assert has_element?(view, "#inspection")

    view |> form("#edit-and-approve-form", edit: %{artifact: "Better"}) |> render_submit()
    assert has_element?(view, "#run-station", "check")
    assert has_element?(view, "#operations .operation-operator", "planner")
    assert has_element?(view, ".operation-artifact", "Better")
    assert has_element?(view, ".operation-inspection .inspection-draft", "The plan")
    assert has_element?(view, ".operation-inspection .inspection-edited")
  end

  test "requests changes, and keeps every draft and all feedback in order", context do
    %{conn: conn, run: run, view: view} = context
    {:ok, other, _html} = live(conn, ~p"/runs/#{run}")
    finish(context, "Plan one")

    view |> form("#request-changes-form", feedback: %{feedback: " "}) |> render_submit()
    assert has_element?(view, "#flash-error", "Say what to change")
    refute_received {:agent_started, _, _}

    view |> form("#request-changes-form", feedback: %{feedback: "Mind *it*"}) |> render_submit()
    context = next_agent(context)
    assert context.request.input =~ "Mind *it*"

    for view <- [view, other] do
      assert has_element?(view, "#agent-running")
      refute has_element?(view, "#inspection")
      assert has_element?(view, ".inspection-draft", "Plan one")
      assert has_element?(view, ".inspection-feedback", "Mind *it*")
    end

    finish(context, "Plan two")
    assert has_element?(view, "#inspection-draft", "Plan two")
    # Not what was typed for the earlier draft.
    refute has_element?(view, "#request-changes-form textarea", "Mind")
    assert has_element?(view, "#edit-and-approve-form textarea", "Plan two")

    view |> form("#request-changes-form", feedback: %{feedback: "Shorter"}) |> render_submit()
    finish(next_agent(context), "Plan three")
    click(view, "#approve")

    texts =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query(".inspection-draft, .inspection-feedback")
      |> Enum.map(&LazyHTML.text/1)

    assert texts == ["Plan one", "Mind *it*", "Plan two", "Shorter"]
    assert has_element?(view, ".operation-artifact", "Plan three")
  end

  test "takes the Operation over", context do
    %{view: view, run: run, user: user} = context
    finish(context)
    assert has_element?(view, "#inspection-worktree", run.worktree_path)

    view |> form("#complete-operation-form", operation: %{artifact: ""}) |> render_submit()
    assert has_element?(view, "#flash-error", "needs an Artifact")

    view |> form("#complete-operation-form", operation: %{artifact: "Mine"}) |> render_submit()
    assert has_element?(view, "#run-station", "check")
    assert has_element?(view, "#operations .operation-operator", user.email)
    # A Station for a person has the ordinary form.
    assert has_element?(view, "#complete-operation-form")
    view |> form("#complete-operation-form") |> render_submit()
    assert has_element?(view, "#run-status", "completed")
  end

  test "scraps the Run", context do
    %{view: view} = context
    finish(context)
    click(view, "#scrap-inspected-run")
    assert has_element?(view, "#run-status", "scrapped")
    refute has_element?(view, "#inspection")
  end

  test "what is being typed survives live updates", context do
    %{view: view, run: run} = context
    finish(context)
    view |> form("#edit-and-approve-form", edit: %{artifact: "Half an"}) |> render_change()
    view |> form("#request-changes-form", feedback: %{feedback: "Half a"}) |> render_change()
    view |> form("#complete-operation-form", operation: %{artifact: "Half my"}) |> render_change()

    Runs.broadcast(run.id, :run_changed)

    assert has_element?(view, "#edit-and-approve-form textarea", "Half an")
    assert has_element?(view, "#request-changes-form textarea", "Half a")
    assert has_element?(view, "#complete-operation-form textarea", "Half my")
    assert has_element?(view, "#inspection-diff-empty")
  end

  test "a page that is out of date decides nothing", context do
    %{view: view, run: run} = context
    finish(context, "Plan one")
    first = to_string(inspection_id(run))
    view |> form("#request-changes-form", feedback: %{feedback: "More"}) |> render_submit()
    context = next_agent(context)

    # While the Agent works, then while its next draft waits.
    decide_out_of_date(view, first)
    finish(context, "Plan two")
    decide_out_of_date(view, first)

    assert has_element?(view, "#inspection-draft", "Plan two")
    refute_received {:agent_started, _, _}
  end

  # Tries every decision on the Inspection `id`, which no longer waits.
  defp decide_out_of_date(view, id) do
    render_click(view, "approve", %{"inspection-id" => id})
    edit = %{"inspection_id" => id, "artifact" => "Edited"}
    render_submit(view, "edit_and_approve", %{"edit" => edit})
    feedback = %{"inspection_id" => id, "feedback" => "Again"}
    render_submit(view, "request_changes", %{"feedback" => feedback})
    mine = %{"inspection_id" => id, "operation_id" => "1", "artifact" => "Mine"}
    render_submit(view, "complete", %{"operation" => mine})
    render_click(view, "approve", %{"inspection-id" => "nonsense"})
    assert has_element?(view, "#flash-info", "Showing the latest")
  end
end
