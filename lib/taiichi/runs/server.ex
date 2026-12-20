defmodule Taiichi.Runs.Server do
  @moduledoc """
  The process for one active Run, registered in `Taiichi.Runs.Registry` by Run
  id and supervised by `Taiichi.Runs.Supervisor`.

  A `:gen_statem` whose state is the current Node's name, so each transition
  to a new Operation is a state change. It loads everything from the database in
  `init/1`, so a restart (or a rebuild) needs only the Run id. Every
  transition must be persisted before it is acknowledged.
  """
  @behaviour :gen_statem

  import Ecto.Query

  require Logger

  alias Taiichi.Factories.Definition
  alias Ecto.Multi
  alias Taiichi.Repo
  alias Taiichi.Runs.{Artifact, Run, Operation}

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

    {:ok, operation.node, %{run_id: run_id, definition: definition, operation_id: operation.id}}
  end

  @impl true
  def handle_event({:call, from}, :current_node, node, _data) do
    {:keep_state_and_data, [{:reply, from, {:ok, node}}]}
  end

  def handle_event(
        {:call, from},
        {:complete_operation, _actor_id, operation_id, _params},
        _node,
        data
      )
      when operation_id != data.operation_id do
    {:keep_state_and_data, [{:reply, from, {:error, :stale_operation}}]}
  end

  def handle_event(
        {:call, from},
        {:complete_operation, actor_id, _operation_id, params},
        node,
        data
      ) do
    with {:ok, next, outcome} <- next_node(data.definition, node, params),
         terminal? = Definition.terminal?(data.definition, next),
         {:ok, %{next_operation: operation}} <-
           persist_completion(data, actor_id, params, {outcome, next}, terminal?) do
      if terminal? do
        {:stop_and_reply, :normal, [{:reply, from, {:ok, next}}]}
      else
        {:next_state, next, %{data | operation_id: operation.id}, [{:reply, from, {:ok, next}}]}
      end
    else
      {:error, reason} -> {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, :abandon, _node, data) do
    abandon = fn ->
      Run |> Repo.get!(data.run_id) |> Ecto.Changeset.change(status: :abandoned) |> Repo.update()
    end

    case persist(abandon) do
      {:ok, run} -> {:stop_and_reply, :normal, [{:reply, from, {:ok, run}}]}
      {:error, reason} -> {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  # A Node with several successors needs a known Outcome; a rejection also
  # needs an Artifact.
  defp next_node(definition, node, params) do
    case definition.nodes[node].next do
      next when is_binary(next) -> {:ok, next, nil}
      next -> pick_outcome(next, params)
    end
  end

  defp pick_outcome(next, params) do
    outcome = params["outcome"]

    cond do
      blank?(outcome) ->
        {:error, :outcome_required}

      not Map.has_key?(next, outcome) ->
        {:error, :unknown_outcome}

      Definition.rejection?(outcome) and blank?(params["artifact"]) ->
        {:error, :artifact_required}

      true ->
        {:ok, next[outcome], outcome}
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

  # Completes the open Operation, stores its Artifact and opens a Operation on `next`.
  # A Terminal Node's Operation is completed on arrival and completes the Run.
  defp persist_completion(data, actor_id, params, {outcome, next}, terminal?) do
    now = DateTime.utc_now(:second)
    completed = [completed_at: now, actor_id: actor_id, outcome: outcome]

    Multi.new()
    |> Multi.update_all(:operation, from(v in Operation, where: v.id == ^data.operation_id),
      set: completed
    )
    |> insert_artifact(data.operation_id, params["artifact"])
    |> Multi.insert(:next_operation, %Operation{
      run_id: data.run_id,
      node: next,
      completed_at: if(terminal?, do: now),
      actor_id: if(terminal?, do: actor_id)
    })
    |> then(fn multi ->
      if terminal? do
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
