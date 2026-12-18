defmodule Taiichi.Runs do
  @moduledoc """
  Runs of Tasks through Factory Versions. Each active Run has a process
  (`Taiichi.Runs.Server`) found by Run id; the database is the source of truth.
  """

  import Ecto.Query

  require Logger

  alias Ecto.Multi
  alias Taiichi.{Factories, Repo}
  alias Taiichi.Accounts.Scope
  alias Taiichi.Factories.{Definition, Factory}
  alias Taiichi.Projects.Project
  alias Taiichi.Runs.{Run, Server, Visit}

  @doc """
  Starts a Run of the Task at `task_path` on the Factory's latest Factory
  Version. The Run and its first Visit (on the `start` Node) are persisted
  before its process starts and before this returns. Returns `{:error, reason}`
  when the process cannot start; the Run stays active and a later rebuild
  retries it.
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
        with {:ok, _pid} <- start_process(run.id), do: {:ok, run}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  @doc """
  Starts a process for each active Run that lacks one. Each process loads its
  Run from the database, so it resumes on its open Visit. A Run whose process
  cannot start is logged and skipped. Runs whenever the Runs supervisor starts.
  """
  def rebuild_runs do
    for id <- Repo.all(from r in Run, where: r.status == :active, select: r.id) do
      with {:error, reason} <- start_process(id) do
        Logger.error("Could not rebuild the process of Run #{id}: #{inspect(reason)}")
      end
    end

    :ok
  end

  defp start_process(run_id) do
    case DynamicSupervisor.start_child(Taiichi.Runs.Supervisor, {Server, run_id}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "Gets a Run with its Visits (oldest first, with Actor and Artifact) and Factory Version."
  def get_run!(id) do
    Run
    |> Repo.get!(id)
    |> Repo.preload(visits: [:actor, :artifact], factory_version: :factory)
  end

  @doc """
  Lists the Runs of the Project's Task at `task_path`, newest first, each with
  its Factory Version and only its latest Visit preloaded.
  """
  def list_runs(%Project{id: project_id}, task_path) do
    runs =
      from r in Run,
        where: r.project_id == ^project_id and r.task_path == ^task_path,
        select: r.id

    latest_visits =
      from v in Visit,
        where:
          v.id in subquery(
            from v in Visit,
              where: v.run_id in subquery(runs),
              group_by: v.run_id,
              select: max(v.id)
          )

    Repo.all(
      from r in Run,
        where: r.project_id == ^project_id and r.task_path == ^task_path,
        order_by: [desc: r.id],
        preload: [visits: ^latest_visits, factory_version: :factory]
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
  def abandon_run(run_id), do: call(run_id, :abandon)

  @doc """
  Asks the Run's process for its current Node. Returns `{:ok, node}`, or
  `{:error, :not_active}` when the Run has no process.
  """
  def current_node(run_id), do: call(run_id, :current_node)

  @doc """
  Completes the Run's open Visit, `visit_id`, as the scope's user through the
  Run's process, which persists the transition before replying. Returns
  `{:error, :stale_visit}` when `visit_id` is no longer the open Visit.
  `params` may carry `"artifact"` (Markdown; blank means none) and
  `"outcome"`, which a Node with several successors requires
  (`:outcome_required`, `:unknown_outcome`); the rejection Outcome also
  requires an Artifact (`:artifact_required`). Returns `{:ok, next_node}`;
  reaching a Terminal Node completes the Run and stops its process. Returns
  `{:error, :not_active}` when the Run has no process.
  """
  def complete_visit(%Scope{user: user}, run_id, visit_id, params) do
    call(run_id, {:complete_visit, user.id, visit_id, params})
  end

  # Calls the Run's process. A process that is missing, or that stops while
  # answering, means the Run is no longer active.
  defp call(run_id, request) do
    :gen_statem.call(Server.via(run_id), request)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> {:error, :not_active}
    :exit, {{:shutdown, _}, _} -> {:error, :not_active}
  end

  @doc """
  The current step of a Run loaded by `get_run!/1`: its open (latest) Visit's
  id and Node, with that Node's description and its Outcomes (sorted; `[]`
  unless it has several successors).
  """
  def current_step(%Run{visits: visits, factory_version: version}) do
    visit = List.last(visits)
    {:ok, definition} = Definition.parse(version.definition)

    %{
      visit_id: visit.id,
      node: visit.node,
      description: definition.nodes[visit.node].description,
      outcomes: Definition.outcomes(definition, visit.node)
    }
  end

  @doc "The Node of the Run's latest Visit, for a Run loaded by `get_run!/1` or `list_runs/2`."
  def latest_node(%Run{visits: visits}), do: List.last(visits).node
end
