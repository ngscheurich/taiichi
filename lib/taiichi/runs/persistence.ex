defmodule Taiichi.Runs.Persistence do
  @moduledoc """
  What the process of a Run (`Taiichi.Runs.Server`) reads and writes in the database.

  Each write is one transaction, so that a crash never leaves an Operation between
  two states. It returns `{:ok, result}`, or `{:error, reason}` even when the
  database raises, so that the process keeps its state and can answer its caller.
  Nobody is told of a write here: the process does that, once it is persisted.
  """

  import Ecto.Query

  require Logger

  alias Ecto.Multi
  alias Taiichi.Repo
  alias Taiichi.Runs.{Andon, Artifact, Inspection, Operation, Run}

  @doc "Gets a Run with its Factory Version."
  def get_run!(run_id), do: Run |> Repo.get!(run_id) |> Repo.preload(:factory_version)

  def latest_operation!(run_id) do
    Repo.one!(from o in Operation, where: o.run_id == ^run_id, order_by: [desc: o.id], limit: 1)
  end

  @doc "The Stations that the Run has arrived at."
  def visited_stations(run_id),
    do: MapSet.new(Repo.all(from o in Operation, where: o.run_id == ^run_id, select: o.station))

  def get_operation!(operation_id), do: Repo.get!(Operation, operation_id)

  @doc "The Andon that nobody has retried yet, or nil."
  def open_andon(operation_id) do
    Repo.one(from a in Andon, where: a.operation_id == ^operation_id and is_nil(a.retried_at))
  end

  @doc "The Inspection that nobody has decided yet, or nil."
  def waiting_inspection(operation_id) do
    Repo.one(
      from i in Inspection, where: i.operation_id == ^operation_id and is_nil(i.decided_at)
    )
  end

  @doc """
  What the person who last requested changes wrote, or nil. An Agent that has not
  finished since may not have read it.
  """
  def last_feedback(operation_id) do
    Repo.one(
      from i in Inspection,
        where: i.operation_id == ^operation_id and i.outcome == :changes_requested,
        order_by: [desc: i.id],
        limit: 1,
        select: i.feedback
    )
  end

  @doc "The note of the latest Andon, or nil."
  def last_note(operation_id) do
    Repo.one(
      from a in Andon,
        where: a.operation_id == ^operation_id,
        order_by: [desc: a.id],
        limit: 1,
        select: a.note
    )
  end

  def update_operation(operation_id, changes),
    do: persist(fn -> {:ok, Repo.update_all(operation(operation_id), set: changes)} end)

  def insert_activity(activity), do: persist(fn -> Repo.insert(activity) end)

  @doc """
  Stores an Andon, with the end of its Agent. `session` is `:lost` when its
  provider no longer has the session, so that nobody is offered to resume it, and
  `:kept` otherwise.
  """
  def insert_andon(%Andon{operation_id: operation_id} = andon, session)
      when session in [:kept, :lost] do
    ended = Operation.agent_ended()
    ended = if session == :lost, do: [session_id: nil] ++ ended, else: ended

    Multi.new()
    |> Multi.insert(:andon, andon)
    |> Multi.update_all(:operation, operation(operation_id), set: ended)
    |> transact()
  end

  @doc """
  Closes the Andon as `user` retries its Agent, by `:resume` or `:fresh`. The
  Operation never looks like one that waits for an Inspection.
  """
  def retry_andon(%Andon{operation_id: operation_id} = andon, user, how, note) do
    now = DateTime.utc_now(:second)
    started = Operation.agent_started_by_person(now)
    fresh = Operation.fresh_session(get_operation!(operation_id))
    started = if how == :fresh, do: fresh ++ started, else: started
    retried = [retried_at: now, retried_by_id: user.id, note: note]

    Multi.new()
    |> Multi.update(:andon, Ecto.Changeset.change(andon, retried))
    |> Multi.update_all(:operation, operation(operation_id), set: started)
    |> transact()
  end

  @doc """
  Has the Operation wait for an Inspection of its draft. The token goes first, and
  the draft is read in the same transaction: nothing the Agent left behind can then
  submit another one.
  """
  def insert_inspection(operation_id) do
    Multi.new()
    |> Multi.update_all(:operation, operation(operation_id), set: Operation.agent_ended())
    |> Multi.insert(:inspection, fn _changes ->
      %Inspection{operation_id: operation_id, draft: get_operation!(operation_id).draft}
    end)
    |> transact()
  end

  @doc """
  Stores that a person requested changes, which `decided` is the changeset of. The
  Operation always either waits for an Inspection or has an Agent at work.
  """
  def request_changes(operation_id, decided) do
    Multi.new()
    |> Multi.update(:inspection, decided)
    |> Multi.update_all(:operation, operation(operation_id),
      set: Operation.agent_started_by_person()
    )
    |> transact()
  end

  @doc """
  Completes the Run's Operation as `completion` says, stores its Artifact and opens an
  Operation on the `next` Station, if any, which the result has as `next_operation`.
  With `final?`, that one is completed on arrival and completes the Run.

  `completion` has the `operator` (a `%User{}` or `{:agent, name}`), the `params`, the
  `disposition`, and as `inspected` the changeset that decides the Inspection, or nil.
  """
  def complete_operation(run_id, operation_id, %{next: next} = completion, final?) do
    now = DateTime.utc_now(:second)
    completed = [completed_at: now] ++ operator_fields(completion.operator)

    Multi.new()
    |> Multi.update_all(:operation, operation(operation_id),
      set: [disposition: completion.disposition] ++ completed ++ agent_ended(completion, now)
    )
    |> insert_artifact(operation_id, completion.params["artifact"])
    |> decide_inspection(completion.inspected)
    |> then(fn multi ->
      operation = %Operation{run_id: run_id, station: next}
      operation = if final?, do: struct!(operation, completed), else: operation
      if next, do: Multi.insert(multi, :next_operation, operation), else: multi
    end)
    |> then(fn multi ->
      if final? do
        Multi.update_all(multi, :run, from(r in Run, where: r.id == ^run_id),
          set: [status: :completed, updated_at: now]
        )
      else
        multi
      end
    end)
    |> transact()
  end

  def scrap_run(run_id) do
    persist(fn ->
      Run |> Repo.get!(run_id) |> Ecto.Changeset.change(status: :scrapped) |> Repo.update()
    end)
  end

  defp operation(id), do: from(o in Operation, where: o.id == ^id)

  # An Agent whose work was inspected, or that a person took over from, ended before.
  defp agent_ended(%{operator: {:agent, _}, inspected: nil}, now), do: Operation.agent_ended(now)
  defp agent_ended(_completion, _now), do: []

  defp operator_fields({:agent, name}), do: [operator_agent: name]
  defp operator_fields(user), do: [operator_id: user.id]

  defp decide_inspection(multi, nil), do: multi
  defp decide_inspection(multi, inspected), do: Multi.update(multi, :inspection, inspected)

  defp insert_artifact(multi, operation_id, body) when is_binary(body) do
    if String.trim(body) == "" do
      multi
    else
      Multi.insert(multi, :artifact, %Artifact{operation_id: operation_id, body: body})
    end
  end

  defp insert_artifact(multi, _operation_id, _body), do: multi

  defp transact(multi), do: persist(fn -> Repo.transaction(multi) end)

  defp persist(fun) do
    case fun.() do
      {:ok, result} -> {:ok, result}
      {:error, _name, reason, _changes} -> {:error, reason}
      {:error, reason} -> {:error, reason}
    end
  rescue
    exception ->
      Logger.error(
        "Run persistence failed: " <> Exception.format(:error, exception, __STACKTRACE__)
      )

      {:error, :persistence_failed}
  end
end
