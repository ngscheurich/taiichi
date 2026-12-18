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
  alias Taiichi.Runs.{Run, Visit}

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

  def handle_event({:call, from}, :abandon, _node, data) do
    {:ok, run} =
      Run |> Repo.get!(data.run_id) |> Ecto.Changeset.change(status: "abandoned") |> Repo.update()

    {:stop_and_reply, :normal, [{:reply, from, {:ok, run}}]}
  end
end
