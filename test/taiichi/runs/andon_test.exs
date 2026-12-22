defmodule Taiichi.Runs.AndonTest do
  use Taiichi.DataCase

  import ExUnit.CaptureLog
  import Taiichi.RunsFixtures

  alias Taiichi.{Factories, FakeInference, Runs}

  @moduletag :tmp_dir
  @moduletag :capture_log

  @definition """
  routing:
    start: plan
    stations:
      plan:
        agent: planner
        artifact: required
        next: implement
      implement:
        agent: builder
        next: done
      done: {}
  agents:
    planner:
      prompt: Write a step-by-step plan.
    builder:
      prompt: Implement the plan.
  """

  setup %{tmp_dir: tmp_dir} do
    tmp_dir
    |> agent_project_fixture(@definition)
    |> Map.put(:scope, Taiichi.AccountsFixtures.user_scope_fixture())
  end

  defp andon(run), do: current(run).andon

  test "an Agent that fails stops the Run, which is still stopped after a restart", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    assert andon(run) == nil

    FakeInference.finish(agent, {:shutdown, :boom})

    assert %{cause: cause, stopped_by_id: nil} = andon = andon(run)
    assert cause =~ "boom"
    assert %{status: :active, operations: [%{completed_at: nil}]} = Runs.get_run!(run.id)
    assert Runs.get_operation_by_token(request.mcp_token) == nil

    restart()

    assert andon(run) == andon
    refute_received {:agent_started, _, _}
  end

  @ok {:result, %{error?: false, cost_usd: 0.01, message: "Done."}}
  @overloaded {:result, %{error?: true, cost_usd: 0.01, message: "Overloaded"}}

  for {name, events, draft, reason, cause} <- [
        {"fails", [], "The plan", {:shutdown, :boom}, ":boom"},
        {"crashes", [], "The plan", {:badmatch, :oops}, "crashed: {:badmatch, :oops}"},
        {"reports an error", [@overloaded], "The plan", :normal, "Overloaded"},
        {"reports an error and fails", [@overloaded], nil, {:shutdown, :boom}, "Overloaded"},
        {"exits without a result", [], "The plan", :normal, "without reporting a result"},
        {"exits without its required Artifact", [@ok], nil, :normal, "without submitting"},
        {"submits a blank Artifact", [@ok], " ", :normal, "without submitting"},
        {"fails with bytes that are not text", [], nil, {:shutdown, <<255>>}, "failed"}
      ] do
    @tag events: events, draft: draft, reason: reason, cause: cause
    test "an Agent that #{name} is an Andon with that cause", context do
      run = start_run(context)
      assert_receive {:agent_started, agent, request}
      process = Runs.whereis(run.id)
      if context.draft, do: submit(request, context.draft)

      log =
        capture_log(fn ->
          Enum.each(context.events, &FakeInference.emit(agent, &1))
          FakeInference.finish(agent, context.reason)
        end)

      assert log =~ context.cause
      assert andon(run).cause =~ context.cause
      assert %{status: :active, operations: [%{completed_at: nil}]} = Runs.get_run!(run.id)
      assert Runs.whereis(run.id) == process
      refute_received {:agent_started, _, _}
      assert_person_completes(context, run)
    end
  end

  # Completes the Operation of the Station `plan`, in place of its Agent.
  defp assert_person_completes(context, run) do
    assert {:ok, "implement"} =
             complete_open_operation(context.scope, run.id, %{"artifact" => "Mine"})

    [plan, _implement] = Runs.get_run!(run.id).operations
    assert plan.operator_id == context.scope.user.id
    assert plan.operator_agent == nil
  end

  test "nobody acts on the worktree while something of an earlier Agent still runs", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, _request}
    FakeInference.finish(agent, {:shutdown, :boom})
    andon = andon(run)
    FakeInference.leave_running("4242")

    left_running = {:error, {:agent_left_running, ["4242"]}}
    mine = %{"artifact" => "Mine"}
    assert complete_open_operation(context.scope, run.id, mine) == left_running
    assert Runs.scrap_run(context.scope, run.id) == left_running
    assert andon(run) == andon
    assert File.dir?(run.worktree_path)

    FakeInference.leave_running(nil)
    assert complete_open_operation(context.scope, run.id, mine) == {:ok, "implement"}
    assert_receive {:agent_started, _agent, _request}

    # What the Agent could not be stopped from doing keeps its worktree.
    FakeInference.leave_running("4242")
    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(context.scope, run.id)
    assert File.dir?(run.worktree_path)
  end

  test "an Agent whose worktree git cannot commit is an Andon", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    submit(request, "The plan")
    # Broken, not removed: git would go up to the repository these tests are in.
    File.write!(Path.join(run.worktree_path, ".git"), "nonsense")
    FakeInference.succeed(agent)

    assert andon(run).cause =~ "could not be committed"
  end

  test "an Agent that leaves the Run's branch is an Andon that says how to go on", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    submit(request, "The plan")
    git!(run.worktree_path, ["switch", "--quiet", "--detach"])
    FakeInference.succeed(agent)

    assert andon(run).cause =~ "git switch taiichi/run-#{run.id}"
  end

  test "an Operation's cost adds up its sessions, each of which reports all of its own",
       context do
    run = start_run(context)
    cost = fn -> hd(Runs.get_run!(run.id).operations).cost_usd end
    report = &{:result, %{error?: true, cost_usd: &1, message: "Overloaded"}}

    for {reported, how, total} <- [
          {0.25, :resume, 0.25},
          {0.5, :fresh, 0.5},
          {0.125, :fresh, 0.625},
          {nil, :fresh, 0.625},
          {1.0, :fresh, 1.625}
        ] do
      assert_receive {:agent_started, agent, _request}
      FakeInference.emit(agent, {:session, "a session"})
      FakeInference.emit(agent, report.(reported))
      FakeInference.finish(agent)
      assert cost.() == total
      :ok = Runs.retry_agent(context.scope, run.id, andon(run).id, how)
      assert cost.() == total
    end
  end

  test "an Andon that cannot be stored is tried again, and nobody passes it by", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, _request}
    Runs.subscribe(run.id)

    Repo.query!("""
    CREATE TRIGGER refuse BEFORE INSERT ON andons BEGIN SELECT RAISE(ABORT, 'refused'); END
    """)

    FakeInference.finish(agent, {:shutdown, :boom})

    # Open pages stop showing the Agent as working.
    assert_receive :run_changed
    assert andon(run) == nil
    refute Runs.agent_running?(run.id)
    mine = %{"artifact" => "Mine"}
    assert complete_open_operation(context.scope, run.id, mine) == {:error, :andon_not_stored}

    Repo.query!("DROP TRIGGER refuse")
    assert_receive :run_changed, 5000
    assert andon(run).cause =~ "boom"
    assert complete_open_operation(context.scope, run.id, mine) == {:ok, "implement"}
  end

  test "an Agent that cannot start is an Andon, and does not start on the next boot", context do
    task = Path.join(context.project.task_dir, "fix.md")
    File.rm!(task)
    run = start_run(context)
    assert andon(run).cause =~ "Task's file is missing"

    File.write!(task, "# Fix the login\n")
    restart()

    assert andon(run).cause =~ "Task's file is missing"
    refute_received {:agent_started, _, _}
  end

  test "having no provider is an Andon", context do
    provider = Application.get_env(:taiichi, :inference_provider)
    on_exit(fn -> Application.put_env(:taiichi, :inference_provider, provider) end)
    Application.delete_env(:taiichi, :inference_provider)

    assert_cannot_start(context, "No Inference provider")
  end

  test "a provider that raises is an Andon", context do
    FakeInference.break(fn -> raise "no such program" end)
    assert_cannot_start(context, "no such program")
  end

  test "a provider that returns an error is an Andon", context do
    FakeInference.break(fn -> {:error, :enoent} end)
    assert_cannot_start(context, "enoent")
  end

  test "a missing Task is an Andon", context do
    File.rm!(Path.join(context.project.task_dir, "fix.md"))
    assert_cannot_start(context, "file is missing")
  end

  defp assert_cannot_start(context, cause) do
    log =
      capture_log(fn ->
        run = start_run(context)
        # Answered only after the Run tried to start its Agent.
        assert Runs.current_station(run.id) == {:ok, "plan"}
        assert andon(run).cause =~ cause
        assert %{status: :active, operations: [%{completed_at: nil}]} = Runs.get_run!(run.id)
        assert_person_completes(context, run)

        # The next Agent cannot start either.
        assert Runs.current_station(run.id) == {:ok, "implement"}
        assert andon(run).cause =~ cause
      end)

    assert log =~ cause
    refute_received {:agent_started, _, _}
  end

  test "an Agent interrupted before it had a session is an Andon", context do
    run = start_run(context)
    assert_receive {:agent_started, _agent, _request}

    restart()

    assert andon(run).cause =~ "none to resume"
    refute_received {:agent_started, _, _}
  end

  test "the cause never holds the Agent's token", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    FakeInference.finish(agent, {:shutdown, "401 for Bearer #{request.mcp_token}"})

    assert andon(run).cause =~ "Bearer [MCP token]"
  end

  @inspected """
  routing:
    start: build
    stations:
      build:
        agent: builder
        artifact: required
        inspection: required
        next: done
      done: {}
  agents:
    builder: {}
  """

  defp inspected do
    {:ok, factory} = Factories.create_factory(%{name: "Inspected", definition: @inspected})
    factory
  end

  test "an Agent waiting for an Inspection is no Andon, also after a restart", context do
    run = start_run(%{context | factory: inspected()})
    assert_receive {:agent_started, agent, request}
    FakeInference.emit(agent, {:session, "session-1"})
    submit(request, "Look at this")
    FakeInference.succeed(agent)
    assert andon(run) == nil

    restart()

    assert andon(run) == nil
    assert [%{draft: "Look at this", completed_at: nil}] = Runs.get_run!(run.id).operations
    refute_received {:agent_started, _, _}
  end

  test "an Agent with nothing to inspect is an Andon when an Artifact is required", context do
    run = start_run(%{context | factory: inspected()})
    assert_receive {:agent_started, agent, _request}
    FakeInference.succeed(agent)

    assert andon(run).cause =~ "without submitting"
  end

  defp stop(context, run), do: Runs.stop_agent(context.scope, run.id, current(run).operation_id)

  test "a person stops a running Agent, which is an Andon that names them", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, _request}
    ref = Process.monitor(agent)

    assert stop(context, run) == :ok

    assert_received {:DOWN, ^ref, :process, ^agent, _reason}
    user = context.scope.user
    assert andon(run).cause == "Stopped by #{user.email}."
    assert andon(run).stopped_by_id == user.id

    assert stop(context, run) == {:error, :agent_not_running}
  end

  test "Stop after the Agent finished stops nothing, not even the next Agent", context do
    run = start_run(context)
    assert_receive {:agent_started, planner, request}
    plan_id = current(run).operation_id
    submit(request, "The plan")
    FakeInference.succeed(planner)
    assert_receive {:agent_started, _builder, _request}

    assert Runs.stop_agent(context.scope, run.id, plan_id) == {:error, :stale_operation}
    assert Runs.agent_running?(run.id)
    assert andon(run) == nil
  end

  test "Stop that arrives just before the Agent's normal end wins", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    submit(request, "The plan")
    process = Runs.whereis(run.id)
    id = current(run).operation_id

    :sys.suspend(process)
    stop = Task.async(fn -> Runs.stop_agent(context.scope, run.id, id) end)
    await_message(process)
    FakeInference.emit(agent, {:session, "session-1"})
    FakeInference.succeed(agent)
    :sys.resume(process)

    assert Task.await(stop) == :ok
    assert andon(run).cause =~ "Stopped by"

    # What the Agent had reported by then is kept.
    assert [%{session_id: "session-1", cost_usd: 0.01, draft: "The plan", completed_at: nil}] =
             Runs.get_run!(run.id).operations
  end

  defp await_message(process) do
    if Process.info(process, :message_queue_len) == {:message_queue_len, 0},
      do: await_message(process)
  end

  # A Run stopped by a person, whose Agent had a session and a draft.
  defp stopped_run(context) do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    FakeInference.emit(agent, {:session, "session-1"})
    submit(request, "Half a plan")
    :ok = stop(context, run)
    run
  end

  test "retry resumes the session with the note, in the same Operation", context do
    run = stopped_run(context)
    id = current(run).operation_id

    # Not the person who pressed Stop.
    scope = Taiichi.AccountsFixtures.user_scope_fixture()

    assert Runs.retry_agent(scope, run.id, andon(run).id, :resume, "Mind the tests") == :ok

    assert_receive {:agent_started, agent, request}
    assert request.resume == "session-1"
    assert request.input =~ "Mind the tests"
    assert request.input =~ "`submit_artifact`"
    refute request.input =~ "Fix the login"
    assert Runs.agent_running?(run.id)
    assert andon(run) == nil

    FakeInference.succeed(agent)
    assert [plan, %{station: "implement"}] = Runs.get_run!(run.id).operations
    assert %{id: ^id, operator_agent: "planner", artifact: %{body: "Half a plan"}} = plan
    assert [%{note: "Mind the tests", retried_at: %DateTime{}} = andon] = plan.andons
    assert andon.stopped_by_id == context.scope.user.id
    assert andon.retried_by_id == scope.user.id
  end

  test "retry needs no note", context do
    run = stopped_run(context)
    assert Runs.retry_agent(context.scope, run.id, andon(run).id, :resume, " ") == :ok
    assert_receive {:agent_started, _agent, %{resume: "session-1", input: input}}
    assert input =~ "Continue"
    refute input =~ "note"
  end

  test "retry fresh starts a new session in the worktree as it is, without the draft", context do
    run = stopped_run(context)
    left = Path.join(run.worktree_path, "left.txt")
    File.write!(left, "by the first attempt")

    assert Runs.retry_agent(context.scope, run.id, andon(run).id, :fresh) == :ok

    assert_receive {:agent_started, agent, request}
    assert request.resume == nil
    assert request.input =~ "Fix the login"
    assert File.read!(left) == "by the first attempt"
    assert [%{session_id: nil, draft: nil, andons: [andon]}] = Runs.get_run!(run.id).operations
    assert andon.retried_by_id == context.scope.user.id

    # So the old draft cannot pass for the new attempt's Artifact.
    FakeInference.succeed(agent)
    assert andon(run).cause =~ "without submitting"
  end

  test "without a session, only retry fresh works", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, _request}
    FakeInference.finish(agent, {:shutdown, :boom})
    andon = andon(run)

    assert Runs.retry_agent(context.scope, run.id, andon.id, :resume, "Go on") ==
             {:error, :no_session}

    assert andon(run) == andon
    assert Runs.retry_agent(context.scope, run.id, andon.id, :fresh) == :ok
    assert_receive {:agent_started, _agent, %{resume: nil}}
  end

  test "a session the provider no longer has cannot be retried again", context do
    run = stopped_run(context)
    :ok = Runs.retry_agent(context.scope, run.id, andon(run).id, :resume)
    assert_receive {:agent_started, agent, _request}
    FakeInference.finish(agent, {:shutdown, :session_not_found})

    assert andon(run)
    assert current(run).session_id == nil

    assert Runs.retry_agent(context.scope, run.id, andon(run).id, :resume) ==
             {:error, :no_session}
  end

  test "retries at the same time, or of an earlier Andon, start one Agent", context do
    run = stopped_run(context)
    first = andon(run)

    results =
      [:resume, :fresh]
      |> Enum.map(&Task.async(fn -> Runs.retry_agent(context.scope, run.id, first.id, &1) end))
      |> Task.await_many()

    assert Enum.sort(results) == [:ok, {:error, :stale_andon}]
    assert_receive {:agent_started, agent, _request}
    refute_received {:agent_started, _, _}

    FakeInference.finish(agent, {:shutdown, :boom})
    second = andon(run)
    assert second.id != first.id
    assert Runs.retry_agent(context.scope, run.id, first.id, :fresh) == {:error, :stale_andon}
    refute_received {:agent_started, _, _}
    assert andon(run) == second
  end

  test "a retry that cannot start is another Andon", context do
    run = stopped_run(context)
    FakeInference.break(fn -> {:error, :enoent} end)

    assert Runs.retry_agent(context.scope, run.id, andon(run).id, :resume) == :ok
    assert andon(run).cause =~ "enoent"
  end

  test "a person takes the Operation over, with the Artifact it requires", context do
    run = stopped_run(context)
    andon = andon(run)

    assert complete_open_operation(context.scope, run.id, %{"artifact" => " "}) ==
             {:error, :station_artifact_required}

    assert andon(run) == andon

    assert {:ok, "implement"} =
             complete_open_operation(context.scope, run.id, %{"artifact" => "Mine"})

    [plan, _implement] = Runs.get_run!(run.id).operations
    assert %{operator_agent: nil, artifact: %{body: "Mine"}} = plan
    assert plan.operator_id == context.scope.user.id
    assert andon(run) == nil

    assert_receive {:agent_started, _builder, _request}
    assert Runs.retry_agent(context.scope, run.id, andon.id, :fresh) == {:error, :stale_andon}
    refute_received {:agent_started, _, _}
  end

  test "scrapping a stopped Run ends it", context do
    run = stopped_run(context)
    andon = andon(run)

    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(context.scope, run.id)

    refute File.exists?(run.worktree_path)
    assert andon(run) == nil
    assert Runs.retry_agent(context.scope, run.id, andon.id, :fresh) == {:error, :not_active}
  end
end
