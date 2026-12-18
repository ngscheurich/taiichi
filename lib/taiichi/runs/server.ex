defmodule Taiichi.Runs.Server do
  @moduledoc """
  The process for one active Run, registered in `Taiichi.Runs.Registry` by Run
  id and supervised by `Taiichi.Runs.Supervisor`.

  A `:gen_statem` whose state is the current Node's name, so each transition
  to a new Visit is a state change. It loads everything from the database in
  `init/1`, so a restart (or a rebuild on boot) needs only the Run id. Every
  transition must be persisted before it is acknowledged.
  """
  @behaviour :gen_statem

  import Ecto.Query

  alias Taiichi.Factories.Definition
  alias Taiichi.Repo
  alias Ecto.Multi
  alias Taiichi.Runs.{Artifact, Run, Visit}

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

    visit =
      Repo.one!(from v in Visit, where: v.run_id == ^run_id, order_by: [desc: v.id], limit: 1)

    {:ok, visit.node, %{run_id: run_id, definition: definition, visit_id: visit.id}}
  end

  @impl true
  def handle_event({:call, from}, :current_node, node, _data) do
    {:keep_state_and_data, [{:reply, from, node}]}
  end

  def handle_event({:call, from}, {:complete_visit, actor_id, params}, node, data) do
    case next_node(data.definition.nodes[node].next, params) do
      {:ok, next, outcome} ->
        terminal? = data.definition.nodes[next].next == nil

        {:ok, %{next_visit: visit}} =
          persist_completion(data, actor_id, params, {outcome, next}, terminal?)

        if terminal? do
          {:stop_and_reply, :normal, [{:reply, from, {:ok, next}}]}
        else
          {:next_state, next, %{data | visit_id: visit.id}, [{:reply, from, {:ok, next}}]}
        end

      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, :abandon, _node, data) do
    {:ok, run} =
      Run |> Repo.get!(data.run_id) |> Ecto.Changeset.change(status: "abandoned") |> Repo.update()

    {:stop_and_reply, :normal, [{:reply, from, {:ok, run}}]}
  end

  # A Node with several successors needs a known Outcome; `rejected` also
  # needs an Artifact.
  defp next_node(next, _params) when is_binary(next), do: {:ok, next, nil}

  defp next_node(next, params) when is_map(next) do
    outcome = params["outcome"]

    cond do
      blank?(outcome) -> {:error, :outcome_required}
      not Map.has_key?(next, outcome) -> {:error, :unknown_outcome}
      outcome == "rejected" and blank?(params["artifact"]) -> {:error, :artifact_required}
      true -> {:ok, next[outcome], outcome}
    end
  end

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  # Completes the open Visit, stores its Artifact and opens a Visit on `next`.
  # A Terminal Node's Visit is completed on arrival and completes the Run.
  defp persist_completion(data, actor_id, params, {outcome, next}, terminal?) do
    now = DateTime.utc_now(:second)
    completed = [completed_at: now, actor_id: actor_id, outcome: outcome]

    Multi.new()
    |> Multi.update_all(:visit, from(v in Visit, where: v.id == ^data.visit_id), set: completed)
    |> insert_artifact(data.visit_id, params["artifact"])
    |> Multi.insert(:next_visit, %Visit{
      run_id: data.run_id,
      node: next,
      completed_at: if(terminal?, do: now),
      actor_id: if(terminal?, do: actor_id)
    })
    |> then(fn multi ->
      if terminal? do
        Multi.update_all(multi, :run, from(r in Run, where: r.id == ^data.run_id),
          set: [status: "completed", updated_at: now]
        )
      else
        multi
      end
    end)
    |> Repo.transaction()
  end

  defp insert_artifact(multi, visit_id, body) when is_binary(body) do
    if String.trim(body) == "" do
      multi
    else
      Multi.insert(multi, :artifact, %Artifact{visit_id: visit_id, body: body})
    end
  end

  defp insert_artifact(multi, _visit_id, _body), do: multi
end
