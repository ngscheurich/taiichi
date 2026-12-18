defmodule Taiichi.Runs do
  @moduledoc """
  Runs of Tasks through Factory Versions. Each active Run has a process
  (`Taiichi.Runs.Server`) found by Run id; the database is the source of truth.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Taiichi.{Factories, Repo}
  alias Taiichi.Accounts.User
  alias Taiichi.Factories.{Definition, Factory}
  alias Taiichi.Projects.Project
  alias Taiichi.Runs.{Run, Server, Visit}

  @doc """
  Starts a Run of the Task at `task_path` on the Factory's latest Factory
  Version. The Run and its first Visit (on the `start` Node) are persisted
  before its process starts and before this returns.
  """
  def start_run(%Project{} = project, task_path, %Factory{} = factory) do
    version = Factories.latest_version(factory)
    {:ok, definition} = Definition.parse(version.definition)

    Multi.new()
    |> Multi.insert(:run, %Run{
      project_id: project.id,
      factory_version_id: version.id,
      task_path: task_path
    })
    |> Multi.insert(:visit, fn %{run: run} -> %Visit{run_id: run.id, node: definition.start} end)
    |> Repo.transaction()
    |> case do
      {:ok, %{run: run}} ->
        {:ok, _pid} = DynamicSupervisor.start_child(Taiichi.Runs.Supervisor, {Server, run.id})
        {:ok, run}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  @doc """
  Starts a process for each active Run that lacks one. Each process loads its
  Run from the database, so it resumes on its open Visit. Called on boot.
  """
  def rebuild_runs do
    for id <- Repo.all(from r in Run, where: r.status == "active", select: r.id),
        whereis(id) == nil do
      {:ok, _pid} = DynamicSupervisor.start_child(Taiichi.Runs.Supervisor, {Server, id})
    end

    :ok
  end

  @doc "Gets a Run with its Visits (oldest first, with Actor and Artifact) and Factory Version."
  def get_run!(id) do
    Run
    |> Repo.get!(id)
    |> Repo.preload(visits: [:actor, :artifact], factory_version: :factory)
  end

  @doc "Lists the Runs of the Project's Task at `task_path`, newest first."
  def list_runs(%Project{id: project_id}, task_path) do
    Repo.all(
      from r in Run,
        where: r.project_id == ^project_id and r.task_path == ^task_path,
        order_by: [desc: r.id],
        preload: [:visits, factory_version: :factory]
    )
  end

  @doc "Returns the pid of the Run's process, or nil."
  def whereis(run_id) do
    case Registry.lookup(Taiichi.Runs.Registry, run_id) do
      [{pid, _}] -> pid
      [] -> nil
    end
  end

  @doc """
  Abandons an active Run. Its process persists the abandonment, replies, then
  stops. Returns `{:error, :not_active}` when the Run has no process.
  """
  def abandon_run(run_id) do
    :gen_statem.call(Server.via(run_id), :abandon)
  catch
    :exit, {:noproc, _} -> {:error, :not_active}
  end

  @doc "Asks the Run's process for its current Node."
  def current_node(run_id), do: :gen_statem.call(Server.via(run_id), :current_node)

  @doc """
  Completes the Run's open Visit as `actor` through the Run's process, which
  persists the transition before replying. `params` may carry `"artifact"`
  (Markdown; blank means none) and `"outcome"`, which a Node with several
  successors requires (`:outcome_required`, `:unknown_outcome`); the
  `rejected` Outcome also requires an Artifact (`:artifact_required`). Returns `{:ok, next_node}`; reaching a
  Terminal Node completes the Run and stops its process. Returns
  `{:error, :not_active}` when the Run has no process.
  """
  def complete_visit(run_id, %User{} = actor, params) do
    :gen_statem.call(Server.via(run_id), {:complete_visit, actor.id, params})
  catch
    :exit, {:noproc, _} -> {:error, :not_active}
    :exit, {:normal, _} -> {:error, :not_active}
  end

  @doc """
  The current Node of a Run loaded by `get_run!/1` or `list_runs/2`: the Node
  of its latest Visit, with that Node's description and its Outcomes (sorted;
  `[]` unless it has several successors).
  """
  def current(%Run{visits: visits, factory_version: version}) do
    node = List.last(visits).node
    {:ok, definition} = Definition.parse(version.definition)
    %{description: description, next: next} = definition.nodes[node]
    outcomes = if is_map(next), do: next |> Map.keys() |> Enum.sort(), else: []
    %{node: node, description: description, outcomes: outcomes}
  end
end
