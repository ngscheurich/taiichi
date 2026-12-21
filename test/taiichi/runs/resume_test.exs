defmodule Taiichi.Runs.ResumeTest do
  use Taiichi.DataCase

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
        next: review
      review: {next: done}
      done: {}
  agents:
    planner:
      prompt: Write a step-by-step plan.
  """

  setup %{tmp_dir: tmp_dir} do
    reset_restart_budget()
    on_exit(&reset_restart_budget/0)
    FakeInference.observe()
    on_exit(&stop_run_processes/0)
    File.write!(Path.join(tmp_dir, "fix.md"), "# Fix the login\n")
    {:ok, factory} = Factories.create_factory(%{name: "Agents", definition: @definition})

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
    %{run: run, agent: agent, request: request, scope: scope}
  end

  # The Runs supervisor accepts 3 restarts in 5 seconds, whichever test they are of.
  defp reset_restart_budget do
    :ok = Supervisor.terminate_child(Taiichi.Runs.Supervision, Taiichi.Runs.Supervisor)
    {:ok, _} = Supervisor.restart_child(Taiichi.Runs.Supervision, Taiichi.Runs.Supervisor)
  end

  defp restart do
    stop_run_processes()
    Runs.rebuild_runs()
  end

  # Asked after the Run's process, which answers once it has handled what came before.
  defp andon(run) do
    Runs.agent_running?(run.id)
    Runs.current_operation(Runs.get_run!(run.id)).andon
  end

  defp submit(request, markdown) do
    :ok = request.mcp_token |> Runs.get_operation_by_token() |> Runs.store_draft(markdown)
  end

  test "an Agent that was working resumes its session and completes its Operation", context do
    %{run: run, agent: agent, request: request} = context
    FakeInference.emit(agent, {:session, "session-1"})
    submit(request, "Half a plan")

    restart()

    assert_receive {:agent_started, resumed, new_request}
    assert new_request.resume == "session-1"
    assert new_request.input =~ "interrupted"
    assert new_request.input =~ "`submit_artifact`"
    refute new_request.input =~ "Fix the login"
    assert andon(run) == nil

    # The new token replaces the old one, and the draft is kept.
    assert Runs.get_operation_by_token(request.mcp_token) == nil
    assert %{draft: "Half a plan"} = Runs.get_operation_by_token(new_request.mcp_token)

    FakeInference.succeed(resumed)

    assert [plan, %{station: "review"}] = Runs.get_run!(run.id).operations
    assert %{operator_agent: "planner", artifact: %{body: "Half a plan"}, andons: []} = plan
  end

  test "an Agent that ends because the machine shuts down resumes afterwards", context do
    %{run: run, agent: agent} = context
    FakeInference.emit(agent, {:session, "session-1"})
    # systemd sends SIGTERM to Taiichi and `claude` at once.
    Application.put_env(:taiichi, :stopping?, true)
    on_exit(fn -> Application.delete_env(:taiichi, :stopping?) end)
    FakeInference.finish(agent, {:shutdown, :sigterm})
    assert andon(run) == nil
    Application.delete_env(:taiichi, :stopping?)

    restart()

    assert_receive {:agent_started, _agent, %{resume: "session-1"}}
    assert andon(run) == nil
  end

  test "an Agent interrupted again and again is an Andon, until a person retries it", context do
    %{run: run, agent: agent} = context
    FakeInference.emit(agent, {:session, "session-1"})

    for _ <- 1..2 do
      restart()
      assert_receive {:agent_started, _agent, %{resume: "session-1"}}
    end

    restart()

    assert andon(run).cause =~ "resumed 2 times"
    refute_received {:agent_started, _, _}

    :ok = Runs.retry_agent(context.scope, run.id, andon(run).id, :resume)
    assert_receive {:agent_started, _agent, _request}
    restart()
    assert_receive {:agent_started, _agent, %{resume: "session-1"}}
    assert andon(run) == nil
  end

  test "the message repeats the note of the last retry, which the Agent may have missed",
       context do
    %{run: run, agent: agent} = context
    FakeInference.emit(agent, {:session, "session-1"})
    FakeInference.finish(agent, {:shutdown, :boom})
    :ok = Runs.retry_agent(context.scope, run.id, andon(run).id, :resume, "Mind the tests")
    assert_receive {:agent_started, _agent, _request}

    restart()

    assert_receive {:agent_started, _agent, %{input: input}}
    assert input =~ "interrupted"
    assert input =~ "Mind the tests"
  end

  test "an Agent that a person stopped stays stopped", context do
    %{run: run, agent: agent, scope: scope} = context
    FakeInference.emit(agent, {:session, "session-1"})

    :ok =
      Runs.stop_agent(scope, run.id, Runs.current_operation(Runs.get_run!(run.id)).operation_id)

    restart()

    assert andon(run).cause =~ "Stopped by"
    refute_received {:agent_started, _, _}
  end

  test "an Agent that crashes its Run's process each time does not take other Runs down",
       context do
    %{run: run, agent: agent} = context
    FakeInference.emit(agent, {:session, "session-1"})
    supervisor = Process.whereis(Taiichi.Runs.Supervisor)

    Process.exit(Runs.whereis(run.id), :kill)
    assert_receive {:agent_started, _agent, %{resume: "session-1"}}
    Process.exit(Runs.whereis(run.id), :kill)
    assert_receive {:agent_started, _agent, %{resume: "session-1"}}

    Runs.subscribe(run.id)
    Process.exit(Runs.whereis(run.id), :kill)
    # The first when the process is back, the second for the Andon.
    assert_receive :run_changed
    assert_receive :run_changed

    assert andon(run).cause =~ "keeps restarting"
    assert Process.whereis(Taiichi.Runs.Supervisor) == supervisor
  end
end
