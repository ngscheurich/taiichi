defmodule Taiichi.Runs.InspectionTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, FakeInference, Projects, Reviews, Runs}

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
        next: review
      review:
        next: done
      done: {}
  agents:
    planner:
      prompt: Write a step-by-step plan.
  """

  setup %{tmp_dir: tmp_dir} = context do
    FakeInference.observe()
    on_exit(&stop_run_processes/0)
    File.write!(Path.join(tmp_dir, "fix.md"), "# Fix the login\n")

    definition = String.replace(@definition, context[:without] || "nothing", "")
    {:ok, factory} = Factories.create_factory(%{name: "Agents", definition: definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: tmp_dir,
        repo_dir: git_repo_fixture(tmp_dir),
        default_factory_id: factory.id
      })

    scope = Taiichi.AccountsFixtures.user_scope_fixture()
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    assert_receive {:agent_started, agent, request}
    %{run: run, agent: agent, request: request, scope: scope, user: scope.user}
  end

  # Asked after the Run's process, which answers once it has handled what came before.
  defp current(run) do
    Runs.agent_running?(run.id)
    Runs.current_operation(Runs.get_run!(run.id))
  end

  defp inspection(run), do: current(run).inspection

  defp restart do
    stop_run_processes()
    Runs.rebuild_runs()
  end

  defp submit(request, markdown) do
    operation = Runs.get_operation_by_token(request.mcp_token)
    :ok = Runs.store_draft(operation, markdown)
    operation
  end

  # The Agent finishes with `draft`, so its work waits for an Inspection.
  defp finish(%{agent: agent, request: request, run: run}, draft \\ "The plan") do
    FakeInference.emit(agent, {:session, "session-1"})
    if draft, do: submit(request, draft)
    FakeInference.succeed(agent)
    inspection(run)
  end

  defp decide(context, inspection, decision),
    do: Reviews.submit_inspection(context.scope, context.run.id, inspection.id, decision)

  test "an Agent's work waits for an Inspection, also after a restart", context do
    %{run: run, agent: agent, request: request} = context
    assert inspection(run) == nil
    Runs.subscribe(run.id)

    operation = submit(request, "The plan")
    FakeInference.succeed(agent)

    # Stored by the time anyone hears of it.
    assert_receive :run_changed
    assert %{draft: "The plan", decided_at: nil} = waiting = inspection(run)
    assert %{andon: nil} = current(run)
    refute Runs.agent_running?(run.id)

    # Nothing left of the Agent can change what the person sees.
    assert Runs.get_operation_by_token(request.mcp_token) == nil
    :ok = Runs.store_draft(operation, "Too late")
    assert inspection(run) == waiting

    restart()

    assert inspection(run) == waiting
    refute_received {:agent_started, _, _}
  end

  test "approving completes the Operation with the Agent's Artifact", context do
    %{run: run, user: user} = context
    waiting = finish(context)

    assert decide(context, waiting, {:approve, nil}) == {:ok, "review"}

    assert [plan, %{station: "review"}] = Runs.get_run!(run.id).operations
    assert %{operator_agent: "planner", operator_id: nil, artifact: %{body: "The plan"}} = plan
    assert [%{outcome: :approved, edited: false, draft: "The plan"} = decided] = plan.inspections
    assert %{inspector: %{id: id}, decided_at: %DateTime{}} = decided
    assert id == user.id
    assert inspection(run) == nil
    assert git!(run.worktree_path, ["log", "-1", "--format=%B"]) =~ "Operator: planner"
  end

  test "what is approved is the worktree that was shown", context do
    %{run: run} = context
    write = &File.write!(Path.join(run.worktree_path, &1), &2)
    write.("shown.txt", "shown\n")
    waiting = finish(context)
    {:ok, %{tree: shown}} = Runs.diff(Runs.get_run!(run.id))
    write.("later.txt", "unseen\n")

    for decision <- [{:approve, shown}, {:edit_and_approve, "Better", shown}],
        do: assert(decide(context, waiting, decision) == {:error, :worktree_changed})

    assert inspection(run) == waiting
    # Nothing was committed, so the page can show it all again.
    assert {:ok, %{text: text, tree: tree}} = Runs.diff(Runs.get_run!(run.id))
    assert text =~ "+shown"
    assert text =~ "+unseen"
    assert decide(context, waiting, {:approve, tree}) == {:ok, "review"}
    assert git!(run.worktree_path, ["show", "HEAD:later.txt"]) == "unseen"
  end

  test "an edited Artifact is approved, and the Agent stays the Operator", context do
    %{run: run, user: user} = context
    waiting = finish(context)

    assert decide(context, waiting, {:edit_and_approve, "A better plan", nil}) == {:ok, "review"}

    assert [plan, _review] = Runs.get_run!(run.id).operations
    assert %{operator_agent: "planner", operator_id: nil} = plan
    assert plan.artifact.body == "A better plan"
    assert [%{outcome: :approved, edited: true, draft: "The plan"} = decided] = plan.inspections
    assert decided.inspector_id == user.id
  end

  test "an Artifact that was not changed counts as not edited", context do
    waiting = finish(context, "The plan\n\n1. Go")

    # Browsers may send line breaks as CRLF.
    decision = {:edit_and_approve, "The plan\r\n\r\n1. Go", nil}
    assert decide(context, waiting, decision) == {:ok, "review"}

    assert [%{artifact: artifact, inspections: [%{edited: false}]}, _] =
             Runs.get_run!(context.run.id).operations

    assert artifact.body == "The plan\n\n1. Go"
  end

  test "a required Artifact cannot be edited to blank", context do
    waiting = finish(context)

    for blank <- ["", " \n"] do
      assert decide(context, waiting, {:edit_and_approve, blank, nil}) ==
               {:error, :station_artifact_required}
    end

    assert inspection(context.run) == waiting
  end

  @tag without: "      artifact: required\n"
  test "work without an Artifact can be approved where none is required", context do
    assert %{draft: nil} = waiting = finish(context, nil)
    assert decide(context, waiting, {:approve, nil}) == {:ok, "review"}

    assert [%{artifact: nil, inspections: [%{edited: false}]}, _] =
             Runs.get_run!(context.run.id).operations
  end

  test "approvals at the same time, or of an earlier Inspection, count once", context do
    waiting = finish(context)

    results =
      [{:approve, nil}, {:edit_and_approve, "Another plan", nil}]
      |> Enum.map(&Task.async(fn -> decide(context, waiting, &1) end))
      |> Task.await_many()

    assert Enum.sort(results) == [{:error, :stale_inspection}, {:ok, "review"}]
    assert [_plan, %{station: "review"}] = Runs.get_run!(context.run.id).operations
  end

  test "an approval that git cannot commit leaves the Inspection waiting", context do
    waiting = finish(context)
    # Broken, not removed: git would go up to the repository these tests are in.
    File.write!(Path.join(context.run.worktree_path, ".git"), "nonsense")

    assert {:error, {:git, _output}} = decide(context, waiting, {:approve, nil})
    assert inspection(context.run) == waiting
  end

  test "nothing is approved while something of the Agent still runs", context do
    waiting = finish(context)
    FakeInference.leave_running("4242")

    for decision <- [{:approve, nil}, {:take_over, %{"artifact" => "Mine"}}],
        do: assert({:error, {:agent_left_running, _}} = decide(context, waiting, decision))

    assert inspection(context.run) == waiting
  end

  test "taking over records the person as Operator", context do
    %{run: run, user: user, scope: scope} = context
    waiting = finish(context)

    # Only by way of the Inspection, so that it is never left undecided.
    assert complete_open_operation(scope, run.id, %{"artifact" => "Mine"}) ==
             {:error, :inspection_waiting}

    assert decide(context, waiting, {:take_over, %{"artifact" => " "}}) ==
             {:error, :station_artifact_required}

    assert decide(context, waiting, {:take_over, %{"artifact" => "Mine"}}) == {:ok, "review"}

    assert [plan, _review] = Runs.get_run!(run.id).operations
    assert %{operator_agent: nil, artifact: %{body: "Mine"}} = plan
    assert plan.operator_id == user.id

    assert [%{outcome: :taken_over, edited: false, draft: "The plan"} = decided] =
             plan.inspections

    assert decided.inspector_id == user.id
  end

  test "requested changes resume the session, as often as needed, and all is kept", context do
    %{run: run, user: user} = context
    first = finish(context, "Plan one")
    operation_id = current(run).operation_id

    assert decide(context, first, {:request_changes, "Mind the tests"}) == :ok

    assert_receive {:agent_started, agent, request}
    assert request.resume == "session-1"
    assert request.input =~ "Mind the tests"
    assert request.input =~ "`submit_artifact`"
    refute request.input =~ "Fix the login"
    assert Runs.agent_running?(run.id)
    assert %{inspection: nil, andon: nil} = current(run)

    second = finish(%{context | agent: agent, request: request}, "Plan two")
    assert %{draft: "Plan two"} = second
    assert decide(context, second, {:request_changes, "Shorter"}) == :ok
    assert_receive {:agent_started, agent, %{input: input} = request}
    assert input =~ "Shorter"
    third = finish(%{context | agent: agent, request: request}, "Plan three")
    assert decide(context, third, {:approve, nil}) == {:ok, "review"}

    # Not Rework: it is all in one Operation.
    assert [plan, %{station: "review"}] = Runs.get_run!(run.id).operations
    assert %{id: ^operation_id, artifact: %{body: "Plan three"}, andons: []} = plan

    assert Enum.map(plan.inspections, &{&1.draft, &1.outcome, &1.feedback}) == [
             {"Plan one", :changes_requested, "Mind the tests"},
             {"Plan two", :changes_requested, "Shorter"},
             {"Plan three", :approved, nil}
           ]

    assert Enum.all?(plan.inspections, &(&1.inspector_id == user.id))
  end

  test "requesting changes needs feedback and a session to resume", context do
    waiting = finish(context)

    assert decide(context, waiting, {:request_changes, " \n"}) == {:error, :feedback_required}
    assert inspection(context.run) == waiting

    Repo.update_all(Runs.Operation, set: [session_id: nil])
    assert decide(context, waiting, {:request_changes, "More"}) == {:error, :no_session}
    assert inspection(context.run) == waiting
    refute_received {:agent_started, _, _}
  end

  test "a page that shows an earlier draft decides nothing about a later one", context do
    %{run: run} = context
    first = finish(context, "Plan one")

    results =
      ["Mind the tests", "Mind the docs"]
      |> Enum.map(&Task.async(fn -> decide(context, first, {:request_changes, &1}) end))
      |> Task.await_many()

    assert Enum.sort(results) == [:ok, {:error, :stale_inspection}]
    assert_receive {:agent_started, agent, request}
    refute_received {:agent_started, _, _}
    assert decide(context, first, {:approve, nil}) == {:error, :stale_inspection}

    second = finish(%{context | agent: agent, request: request}, "Plan two")

    for decision <- [
          {:approve, nil},
          {:edit_and_approve, "Plan one, edited", nil},
          {:request_changes, "Again"},
          {:take_over, %{"artifact" => "Mine"}}
        ] do
      assert decide(context, first, decision) == {:error, :stale_inspection}
    end

    assert inspection(run) == second
    refute_received {:agent_started, _, _}
  end

  # An Agent resumed with "Mind the tests", after its first draft, "Plan one".
  defp request_changes(context) do
    waiting = finish(context, "Plan one")
    :ok = decide(context, waiting, {:request_changes, "Mind the tests"})
    assert_receive {:agent_started, agent, request}
    %{context | agent: agent, request: request}
  end

  test "an Andon after requested changes keeps the feedback, and leads back to an Inspection",
       context do
    %{run: run} = context
    %{agent: agent} = request_changes(context)
    FakeInference.finish(agent, {:shutdown, :boom})

    assert %{andon: %{id: andon_id}, inspection: nil} = current(run)
    assert Runs.retry_agent(context.scope, run.id, andon_id, :resume, "Try again") == :ok

    assert_receive {:agent_started, agent, %{resume: "session-1"} = request}
    assert request.input =~ "Mind the tests"
    assert request.input =~ "Try again"

    waiting = finish(%{context | agent: agent, request: request}, "Plan two")
    assert %{draft: "Plan two"} = waiting
    assert decide(context, waiting, {:approve, nil}) == {:ok, "review"}
  end

  test "a fresh retry gets the drafts and the feedback its new session cannot know", context do
    %{run: run} = context
    %{agent: agent} = request_changes(context)
    FakeInference.finish(agent, {:shutdown, :session_not_found})
    :ok = Runs.retry_agent(context.scope, run.id, current(run).andon.id, :fresh)

    assert_receive {:agent_started, agent, %{resume: nil} = request}
    assert request.input =~ "Fix the login"
    assert request.input =~ "Plan one"
    assert request.input =~ "Mind the tests"

    # What the earlier session submitted does not pass for this one's.
    FakeInference.succeed(agent)
    assert current(run).andon.cause =~ "without submitting"
  end

  test "an Agent interrupted after requested changes is told the feedback again", context do
    %{run: run} = context
    request_changes(context)

    restart()

    assert_receive {:agent_started, _agent, %{resume: "session-1", input: input}}
    assert input =~ "interrupted"
    assert input =~ "Mind the tests"
    assert %{inspection: nil, andon: nil} = current(run)
  end

  test "scrapping while an Inspection waits ends it", context do
    %{run: run} = context
    waiting = finish(context)

    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(context.scope, run.id)

    assert inspection(run) == nil
    assert decide(context, waiting, {:approve, nil}) == {:error, :not_active}
  end

  test "the diff covers the Operation from its beginning, across rounds and restarts", context do
    %{run: run, agent: agent, request: request} = context
    write = &File.write!(Path.join(run.worktree_path, &1), &2)
    commit = fn -> git!(run.worktree_path, ["commit", "--quiet", "--all", "-m", "mine"]) end

    write.("README.md", "round one\n")
    commit.()
    waiting = finish(%{context | agent: agent, request: request})
    :ok = decide(context, waiting, {:request_changes, "More"})
    assert_receive {:agent_started, _agent, _request}
    restart()
    assert_receive {:agent_started, agent, request}
    write.("two.txt", "round two\n")
    waiting = finish(%{context | agent: agent, request: request})

    assert {:ok, %{text: text, cut?: false}} = Runs.diff(Runs.get_run!(run.id))
    assert text =~ "-hello"
    assert text =~ "+round one"
    assert text =~ "+round two"

    {:ok, "review"} = decide(context, waiting, {:approve, nil})
    assert git!(run.worktree_path, ["status", "--porcelain"]) == ""
  end
end
