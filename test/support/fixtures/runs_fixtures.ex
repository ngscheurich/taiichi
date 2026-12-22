defmodule Taiichi.RunsFixtures do
  @moduledoc """
  Test helpers for Runs through Factories with Agents, which `Taiichi.FakeInference`
  performs. The tests must not be async.
  """

  import ExUnit.Assertions
  import ExUnit.Callbacks

  alias Taiichi.{DataCase, Factories, FakeInference, Projects, Runs}

  @doc """
  Creates a Factory and a Project with a Git repository and the Task `fix.md`, all
  under `tmp_dir`. Reports Agents to the calling test, and stops Runs after it.
  """
  def agent_project_fixture(tmp_dir, definition, attrs \\ %{}) do
    FakeInference.observe()
    on_exit(&DataCase.stop_run_processes/0)

    task_dir = Path.join(tmp_dir, "tasks")
    File.mkdir_p!(task_dir)
    File.write!(Path.join(task_dir, "fix.md"), "# Fix the login\n\nIt fails on *Mondays*.\n")

    {:ok, factory} = Factories.create_factory(%{name: "Agents", definition: definition})

    {:ok, project} =
      %{
        name: "Taiichi",
        task_dir: task_dir,
        repo_dir: DataCase.git_repo_fixture(tmp_dir),
        default_factory_id: factory.id
      }
      |> Map.merge(attrs)
      |> Projects.create_project()

    %{factory: factory, project: project}
  end

  @doc "Starts a Run of the Task `fix.md` as `scope`."
  def start_run(%{scope: scope, project: project, factory: factory}) do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    run
  end

  @doc """
  Creates what `agent_project_fixture/3` does and starts a Run whose start Station has
  an Agent. Returns them with that `agent` and its `request`.
  """
  def agent_run_fixture(scope, tmp_dir, definition) do
    context = tmp_dir |> agent_project_fixture(definition) |> Map.put(:scope, scope)
    run = start_run(context)
    assert_receive {:agent_started, agent, request}
    Map.merge(context, %{run: run, agent: agent, request: request})
  end

  @doc "Submits an Artifact as the Agent of `request` does. Returns its Operation."
  def submit(request, markdown) do
    operation = Runs.get_operation_by_token(request.mcp_token)
    :ok = Runs.store_draft(operation, markdown)
    operation
  end

  @doc """
  The Run's current Operation, as `Runs.current_operation/1` returns it, once the
  Run's process has handled what came before.
  """
  def current(run) do
    Runs.agent_running?(run.id)
    Runs.current_operation(Runs.get_run!(run.id))
  end

  @doc "Starts every Run's process again, as a restart of Taiichi does."
  def restart do
    DataCase.stop_run_processes()
    Runs.rebuild_runs()
  end
end
