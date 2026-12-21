defmodule Taiichi.Runs.Server do
  @moduledoc """
  The process for one active Run, registered in `Taiichi.Runs.Registry` by Run
  id and supervised by `Taiichi.Runs.Supervisor`.

  A `:gen_statem` whose state is the current Station's name, so each transition
  to a new Operation is a state change. It loads everything from the database in
  `init/1`, so a restart (or a rebuild) needs only the Run id. Every
  transition must be persisted before it is acknowledged.
  """
  @behaviour :gen_statem

  import Ecto.Query

  require Logger

  alias Taiichi.Factories.Definition
  alias Ecto.Multi
  alias Taiichi.{Repo, Runs}
  alias Taiichi.Runs.{Artifact, Run, Operation, Worktree}

  def child_spec(run_id) do
    %{id: {__MODULE__, run_id}, start: {__MODULE__, :start_link, [run_id]}, restart: :transient}
  end

  def start_link(run_id), do: :gen_statem.start_link(via(run_id), __MODULE__, run_id, [])

  def via(run_id), do: {:via, Registry, {Taiichi.Runs.Registry, run_id}}

  @impl true
  def callback_mode, do: :handle_event_function

  @impl true
  def init(run_id) do
    run = Repo.get!(Run, run_id) |> Repo.preload(:factory_version)
    {:ok, definition} = Definition.parse(run.factory_version.definition)

    operation =
      Repo.one!(from v in Operation, where: v.run_id == ^run_id, order_by: [desc: v.id], limit: 1)

    visited =
      MapSet.new(Repo.all(from v in Operation, where: v.run_id == ^run_id, select: v.station))

    {:ok, operation.station,
     %{
       run_id: run_id,
       definition: definition,
       operation_id: operation.id,
       visited: visited,
       worktree_path: run.worktree_path
     }}
  end

  @impl true
  def handle_event({:call, from}, :current_station, station, _data) do
    {:keep_state_and_data, [{:reply, from, {:ok, station}}]}
  end

  def handle_event(
        {:call, from},
        {:complete_operation, _operator, operation_id, _params},
        _station,
        data
      )
      when operation_id != data.operation_id do
    {:keep_state_and_data, [{:reply, from, {:error, :stale_operation}}]}
  end

  def handle_event(
        {:call, from},
        {:complete_operation, operator, _operation_id, params},
        station,
        data
      ) do
    with {:ok, next, disposition} <- next_station(data, station, params),
         :ok <- commit_worktree(data, station, operator),
         final? = Definition.final?(data.definition, next),
         {:ok, %{next_operation: operation}} <-
           persist_completion(data, operator.id, params, {disposition, next}, final?) do
      if final? do
        remove_worktree(data)
        {:stop_and_reply, :normal, [{:reply, from, {:ok, next}}]}
      else
        data = %{data | operation_id: operation.id, visited: MapSet.put(data.visited, next)}
        {:next_state, next, data, [{:reply, from, {:ok, next}}]}
      end
    else
      {:error, reason} -> {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, :scrap, _station, data) do
    scrap = fn ->
      Run |> Repo.get!(data.run_id) |> Ecto.Changeset.change(status: :scrapped) |> Repo.update()
    end

    case persist(scrap) do
      {:ok, run} ->
        remove_worktree(data)
        {:stop_and_reply, :normal, [{:reply, from, {:ok, run}}]}

      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  defp commit_worktree(%{worktree_path: nil}, _station, _operator), do: :ok

  defp commit_worktree(data, station, operator) do
    message = """
    Complete #{station} in Run #{data.run_id}

    Run: #{data.run_id}
    Station: #{station}
    Operator: #{operator.email}
    """

    with {:ok, _output} <- Worktree.commit(data.worktree_path, message), do: :ok
  end

  # The Run has already ended, so a worktree git cannot remove is only logged.
  defp remove_worktree(%{worktree_path: nil}), do: :ok

  defp remove_worktree(data) do
    with {:error, {:git, output}} <- Worktree.remove(data.worktree_path) do
      Logger.error("Could not remove the worktree of Run #{data.run_id}: #{output}")
    end
  end

  # A Station with several successors needs a known Disposition; a Rework
  # Disposition, or any exit from a Station whose Artifact is required, also
  # needs an Artifact.
  defp next_station(data, station, params) do
    result =
      case data.definition.stations[station].next do
        next when is_binary(next) -> {:ok, next, nil}
        next -> pick_disposition(data, station, next, params)
      end

    with {:ok, _next, _disposition} <- result do
      if Definition.artifact_required?(data.definition, station) and blank?(params["artifact"]),
        do: {:error, :station_artifact_required},
        else: result
    end
  end

  defp pick_disposition(data, station, next, params) do
    disposition = params["disposition"]

    cond do
      blank?(disposition) ->
        {:error, :disposition_required}

      not Map.has_key?(next, disposition) ->
        {:error, :unknown_disposition}

      Runs.rework?(data.definition, data.visited, station, disposition) and
          blank?(params["artifact"]) ->
        {:error, :artifact_required}

      true ->
        {:ok, next[disposition], disposition}
    end
  end

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  # Runs a write, turning a raised database error into `{:error, reason}` so
  # the process keeps its state and the caller gets an answer.
  defp persist(fun) do
    case fun.() do
      {:ok, result} -> {:ok, result}
      {:error, _step, reason, _changes} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  rescue
    exception ->
      Logger.error(
        "Run persistence failed: " <> Exception.format(:error, exception, __STACKTRACE__)
      )

      {:error, :persistence_failed}
  end

  # Completes the open Operation, stores its Artifact and opens an Operation on `next`.
  # A Final Station's Operation is completed on arrival and completes the Run.
  defp persist_completion(data, operator_id, params, {disposition, next}, final?) do
    now = DateTime.utc_now(:second)
    completed = [completed_at: now, operator_id: operator_id, disposition: disposition]

    Multi.new()
    |> Multi.update_all(:operation, from(v in Operation, where: v.id == ^data.operation_id),
      set: completed
    )
    |> insert_artifact(data.operation_id, params["artifact"])
    |> Multi.insert(:next_operation, %Operation{
      run_id: data.run_id,
      station: next,
      completed_at: if(final?, do: now),
      operator_id: if(final?, do: operator_id)
    })
    |> then(fn multi ->
      if final? do
        Multi.update_all(multi, :run, from(r in Run, where: r.id == ^data.run_id),
          set: [status: :completed, updated_at: now]
        )
      else
        multi
      end
    end)
    |> then(&persist(fn -> Repo.transaction(&1) end))
  end

  defp insert_artifact(multi, operation_id, body) when is_binary(body) do
    if String.trim(body) == "" do
      multi
    else
      Multi.insert(multi, :artifact, %Artifact{operation_id: operation_id, body: body})
    end
  end

  defp insert_artifact(multi, _operation_id, _body), do: multi
end
