defmodule Taiichi.Runs.ActivityTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, FakeInference, Projects, Runs}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: build
    stations:
      build:
        agent: builder
        next: polish
      polish:
        agent: builder
        next: done
      done: {}
  agents:
    builder:
      prompt: Build it
  """

  setup %{tmp_dir: tmp_dir} do
    FakeInference.observe()
    on_exit(&stop_run_processes/0)
    File.write!(Path.join(tmp_dir, "fix.md"), "# Fix it\n")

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
    [%{id: operation_id}] = Runs.get_run!(run.id).operations

    %{run: run, agent: agent, request: request, operation_id: operation_id}
  end

  defp emit(agent, activity), do: FakeInference.emit(agent, {:activity, activity})

  test "an Operation keeps its Agent's messages, tool calls and denials, in order", context do
    %{agent: agent, operation_id: operation_id} = context

    emit(agent, {:message, "Reading first."})
    emit(agent, {:tool_call, %{id: "t1", name: "Bash", input: %{"command" => "rm -rf /"}}})
    emit(agent, {:denied, %{id: "t1", name: "Bash", message: "Not allowed"}})
    emit(agent, {:tool_result, %{id: "t1", content: "Not allowed", error?: true}})
    FakeInference.succeed(agent)

    assert_receive {:agent_started, next_agent, _request}
    emit(next_agent, {:message, "Polishing."})

    assert [message, call, denial] = Runs.list_activities(operation_id)
    assert %{kind: :message, body: "Reading first."} = message
    assert %{kind: :tool_call, tool: "Bash"} = call
    assert JSON.decode!(call.body) == %{"command" => "rm -rf /"}
    assert %{kind: :denied, tool: "Bash", body: "Not allowed"} = denial
  end

  test "activity never holds the Agent's MCP token", context do
    %{agent: agent, operation_id: operation_id, request: %{mcp_token: token}} = context

    emit(agent, {:message, "My token is #{token}."})
    emit(agent, {:tool_call, %{id: "t1", name: "Bash", input: %{"command" => "echo #{token}"}}})
    emit(agent, {:denied, %{id: "t1", name: "Bash", message: "No: echo #{token}"}})

    activities = Runs.list_activities(operation_id)
    assert length(activities) == 3
    refute inspect(activities) =~ token
    assert hd(activities).body == "My token is [MCP token]."
    refute inspect(:sys.get_state(Runs.whereis(context.run.id))) =~ token
  end

  test "a long body is cut, saying how much is missing", context do
    emit(context.agent, {:message, String.duplicate("é", 10_250)})

    assert [%{body: body}] = Runs.list_activities(context.operation_id)
    assert body == String.duplicate("é", 10_000) <> "\n[250 more characters not kept]"
  end

  test "activity is listed in pages, from the latest back", context do
    for n <- 1..5, do: emit(context.agent, {:message, "#{n}"})
    bodies = fn activities -> Enum.map(activities, & &1.body) end

    latest = Runs.list_activities(context.operation_id, limit: 2)
    assert bodies.(latest) == ["4", "5"]

    earlier = Runs.list_activities(context.operation_id, limit: 2, before: hd(latest).id)
    assert bodies.(earlier) == ["2", "3"]
  end
end
