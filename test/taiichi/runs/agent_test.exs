defmodule Taiichi.Runs.AgentTest do
  use Taiichi.DataCase

  import ExUnit.CaptureLog
  import Taiichi.RunsFixtures

  alias Taiichi.{Factories, FakeInference, Runs}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: plan
    stations:
      plan:
        description: Put together an approach
        agent: planner
        artifact: required
        next: implement
      implement:
        description: Write the code and tests
        agent: builder
        next: review
      review:
        next:
          approved: done
          rejected: implement
      done: {}
  agents:
    planner:
      description: Reads the Task
      prompt: Write a step-by-step plan.
      model: claude-haiku
      tools: [read_repo, "Bash(mix test *)"]
    builder:
      prompt: Implement the plan.
  """

  setup %{tmp_dir: tmp_dir} do
    tmp_dir
    |> agent_project_fixture(@definition)
    |> Map.put(:scope, Taiichi.AccountsFixtures.user_scope_fixture())
  end

  test "a Run starts the start Station's Agent in its worktree", context do
    run = start_run(context)

    assert_receive {:agent_started, _agent, request}
    assert request.worktree_path == run.worktree_path
    assert request.model == "claude-haiku"
    assert request.tools == ["read_repo", "Bash(mix test *)"]
    assert request.resume == nil
    assert %{station: "plan"} = Runs.get_operation_by_token(request.mcp_token)

    for text <- [
          "Reads the Task",
          "Write a step-by-step plan.",
          "Put together an approach",
          "# Fix the login",
          "It fails on *Mondays*."
        ],
        do: assert(request.input =~ text)
  end

  test "the input says how to submit an Artifact, and whether one is required", context do
    start_run(context)
    assert_receive {:agent_started, agent, request}
    assert request.input =~ "`submit_artifact`"
    assert request.input =~ "requires an Artifact"

    submit(request, "The plan")
    FakeInference.succeed(agent)

    assert_receive {:agent_started, _agent, request}
    assert request.input =~ "`submit_artifact`"
    refute request.input =~ "requires an Artifact"
  end

  test "an Agent that completes its Operation has ended, and can submit nothing more", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    submit(request, "The plan")
    FakeInference.succeed(agent)

    assert [%{station: "plan"} = operation, _implement] = Runs.get_run!(run.id).operations
    assert operation.agent_ended_at
    assert operation.token_hash == nil
  end

  test "the input says what the Agent's tools allow, in its provider's words", context do
    start_run(context)
    assert_receive {:agent_started, agent, request}

    assert request.input =~
             "# Your tools\n\nThe fake Agent may use: read_repo, Bash(mix test *)."

    submit(request, "The plan")
    FakeInference.succeed(agent)

    assert_receive {:agent_started, _agent, request}
    assert request.input =~ "# Your tools\n\nThe fake Agent may use: nothing."
  end

  test "the input has the repository's rules, as they are when the Agent starts", context do
    commit_to_repo(context, fn repo ->
      File.write!(Path.join(repo, "AGENTS.md"), "Use tabs.")
      File.write!(Path.join(repo, "CLAUDE.md"), "@AGENTS.md\n\nRun the linter.")
    end)

    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    assert request.input =~ "# The repository's rules, from `AGENTS.md`\n\nUse tabs."
    assert request.input =~ "# The repository's rules, from `CLAUDE.md`\n\n@AGENTS.md"
    assert request.input =~ "Run the linter."

    File.write!(Path.join(run.worktree_path, "AGENTS.md"), "Use spaces.")
    submit(request, "The plan")
    FakeInference.succeed(agent)

    assert_receive {:agent_started, _agent, request}
    assert request.input =~ "Use spaces."
    refute request.input =~ "Use tabs."
  end

  for {name, agents, claude} <- [
        {"CLAUDE.md is a symlink to AGENTS.md", "Use tabs.", {:link, "AGENTS.md"}},
        {"AGENTS.md is a symlink to CLAUDE.md", {:link, "CLAUDE.md"}, "Use tabs."},
        {"CLAUDE.md only imports AGENTS.md", "Use tabs.", "@AGENTS.md\n"},
        {"AGENTS.md only imports CLAUDE.md", "@./CLAUDE.md\n", "Use tabs."}
      ] do
    @tag agents: agents, claude: claude
    test "the input has the repository's rules once when #{name}", context do
      commit_to_repo(context, fn repo ->
        for {file, content} <- [{"AGENTS.md", context.agents}, {"CLAUDE.md", context.claude}] do
          case content do
            {:link, target} -> File.ln_s!(target, Path.join(repo, file))
            body -> File.write!(Path.join(repo, file), body)
          end
        end
      end)

      start_run(context)
      assert_receive {:agent_started, _agent, request}
      assert length(String.split(request.input, "The repository's rules")) == 2
      assert request.input =~ "Use tabs."
    end
  end

  test "a clean exit completes the Operation with the draft, as the Agent", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, request}

    submit(request, "The plan")
    FakeInference.emit(agent, {:session, "session-1"})

    FakeInference.emit(
      agent,
      {:result, %{error?: false, cost_usd: 0.25, message: "All done, bye"}}
    )

    FakeInference.finish(agent)

    assert [plan, %{station: "implement", completed_at: nil}] = Runs.get_run!(run.id).operations
    assert plan.completed_at
    assert plan.artifact.body == "The plan"
    assert plan.operator_agent == "planner"
    assert plan.operator_id == nil
    assert plan.session_id == "session-1"
    assert plan.cost_usd == 0.25

    assert git!(run.worktree_path, ["log", "-1", "--format=%B"]) =~ "Operator: planner"
  end

  test "a person cannot complete an Operation while its Agent is running", context do
    run = start_run(context)
    assert_receive {:agent_started, _agent, _request}

    assert complete_open_operation(context.scope, run.id, %{"artifact" => "Mine"}) ==
             {:error, :agent_running}

    assert [%{completed_at: nil}] = Runs.get_run!(run.id).operations
  end

  test "scrapping a Run stops its Agent", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, _request}
    ref = Process.monitor(agent)

    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(context.scope, run.id)

    assert_received {:DOWN, ^ref, :process, ^agent, _reason}
    refute File.exists?(run.worktree_path)
  end

  test "a Run whose process dies takes its Agent along and does not start another", context do
    run = start_run(context)
    assert_receive {:agent_started, agent, _request}
    ref = Process.monitor(agent)

    log =
      capture_log(fn ->
        stop_run_processes()
        assert_receive {:DOWN, ^ref, :process, ^agent, _reason}
        Runs.rebuild_runs()
        assert Runs.current_station(run.id) == {:ok, "plan"}
      end)

    refute_received {:agent_started, _, _}
    assert log =~ "none to resume"

    assert {:ok, "implement"} =
             complete_open_operation(context.scope, run.id, %{"artifact" => "Mine"})

    assert_receive {:agent_started, _agent, _request}
  end

  test "Rework starts a fresh session with every earlier Artifact", context do
    run = start_run(context)
    assert_receive {:agent_started, planner, plan_request}
    submit(plan_request, "The plan")
    FakeInference.succeed(planner)

    assert_receive {:agent_started, builder, request}
    assert request.input =~ "The plan"
    FakeInference.emit(builder, {:session, "first"})
    submit(request, "What I built")
    FakeInference.succeed(builder)

    {:ok, "implement"} =
      complete_open_operation(context.scope, run.id, %{
        "disposition" => "rejected",
        "artifact" => "Tests are missing"
      })

    assert_receive {:agent_started, again, request}
    assert again != builder
    assert request.resume == nil

    assert [plan, built, review] =
             Enum.map(
               ["The plan", "What I built", "Tests are missing"],
               &(request.input |> :binary.match(&1) |> elem(0))
             )

    assert plan < built and built < review
    assert request.input =~ "rejected"

    FakeInference.emit(again, {:session, "second"})
    sessions = Enum.map(Runs.get_run!(run.id).operations, & &1.session_id)
    assert sessions == [nil, "first", nil, "second"]
  end

  @straight """
  routing:
    start: build
    stations:
      build:
        agent: builder
        next: done
      done: {}
  agents:
    builder: {}
  """

  test "Agents of several Runs work at once, each completing its own Run", context do
    {:ok, factory} = Factories.create_factory(%{name: "Straight", definition: @straight})
    [one, two] = for _ <- 1..2, do: start_run(%{context | factory: factory})
    assert_receive {:agent_started, agent_one, _request}
    assert_receive {:agent_started, _agent_two, _request}

    FakeInference.succeed(agent_one)

    assert %{status: :completed, operations: [_build, done]} = Runs.get_run!(one.id)
    assert done.operator_agent == "builder"
    assert Runs.whereis(one.id) == nil
    assert %{status: :active} = Runs.get_run!(two.id)
  end

  test "an Agent at a Station with an Inspection leaves the Operation open", context do
    definition = String.replace(@straight, "next: done", "inspection: required\n      next: done")
    {:ok, factory} = Factories.create_factory(%{name: "Inspected", definition: definition})
    run = start_run(%{context | factory: factory})
    assert_receive {:agent_started, agent, request}
    submit(request, "Look at this")

    log = capture_log(fn -> FakeInference.succeed(agent) end)

    assert log == ""
    assert [%{completed_at: nil, draft: "Look at this"}] = Runs.get_run!(run.id).operations
  end

  defp commit_to_repo(%{project: %{repo_dir: repo}}, change) do
    change.(repo)
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "--quiet", "-m", "change"])
  end
end
