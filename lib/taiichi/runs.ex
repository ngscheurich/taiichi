defmodule Taiichi.Runs do
  @moduledoc """
  Runs of Tasks through Factory Versions. Each active Run has a process
  (`Taiichi.Runs.Server`) found by Run id; the database is the source of truth.
  """

  import Ecto.Query

  require Logger

  alias Ecto.Multi
  alias Taiichi.{Factories, Inference, Notifications, Repo}
  alias Taiichi.Accounts.Scope
  alias Taiichi.Factories.{Definition, Factory}
  alias Taiichi.Projects.Project
  alias Taiichi.Runs.{Activity, Clone, Run, Server, Operation, Worktree}

  @doc """
  Starts a Run of the Task at `task_path` on the Factory's latest Factory
  Version, as the scope's user. The Run and its first Operation (on the `start`
  Station) are persisted before its process starts and before this returns.
  Returns `{:error, reason}` when the process cannot start; the Run stays active
  and a later rebuild retries it.

  A Run of a Project with a `repo_dir` gets its own worktree. Returns
  `{:error, {:git, output}}`, keeping no Run, when git cannot create it, and
  `{:error, :repo_dir_required}` when the Factory has Agents but the Project has
  no `repo_dir`.

  With a `sandbox` section in the Factory, the Run gets a sandbox with a clone instead
  of a worktree, or, keeping no Run, `{:error, {:clone, reason}}`. That may take as long
  as downloading its image does. Returns `{:error, {:not_equipped, reason}}` when Agents
  could not run in one (`Taiichi.Inference.equip/1`). The start goes on when the caller ends meanwhile.
  """
  def start_run(%Scope{user: user}, %Project{} = project, task_path, %Factory{} = factory) do
    version = Factories.latest_version(factory)
    {:ok, definition} = Definition.parse(version.definition)

    if definition.agents != %{} and is_nil(project.repo_dir) do
      {:error, :repo_dir_required}
    else
      with {:ok, spec} <- Inference.equip(definition.sandbox),
           {:ok, run} <- insert_run(user, project, task_path, version, definition),
           do:
             Taiichi.Runs.StartSupervisor
             |> Task.Supervisor.async_nolink(fn -> prepare(run, project, definition, spec) end)
             |> Task.await(:infinity)
    end
  end

  # A process of its own, as a page that is closed must not leave a Run half started.
  defp prepare(run, project, definition, spec) do
    with {:ok, run} <- create_workspace(run, project.repo_dir, spec),
         {:ok, _pid} <- start_process(run.id) do
      notify_arrival(run.id, definition, definition.start)
      {:ok, run}
    end
  end

  defp insert_run(user, project, task_path, version, definition) do
    Multi.new()
    |> Multi.insert(:run, %Run{
      project_id: project.id,
      factory_version_id: version.id,
      task_path: task_path,
      started_by_id: user.id,
      status: if(project.repo_dir, do: :starting, else: :active)
    })
    |> Multi.update(:located, fn %{run: run} ->
      Ecto.Changeset.change(run, workspace(run, project, definition))
    end)
    |> Multi.insert(:operation, fn %{run: run} ->
      %Operation{run_id: run.id, station: definition.start}
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{located: run}} -> {:ok, run}
      {:error, _step, reason, _} -> {:error, reason}
    end
  end

  defp workspace(_run, %{repo_dir: nil}, _definition), do: []
  defp workspace(run, _project, %{sandbox: nil}), do: [worktree_path: Worktree.path(run.id)]

  # Random, as another Taiichi, with a database of its own, may have a Run with the same
  # id on this machine.
  defp workspace(run, _project, _definition) do
    random = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    [sandbox_name: "taiichi-run-#{run.id}-#{random}"]
  end

  # Runs outside the insert's transaction: checking out a large repository would
  # hold SQLite's write lock. The Run is `:starting` until then, so that a crash
  # never leaves an active one without its worktree or sandbox.
  defp create_workspace(run, nil, _spec), do: {:ok, run}

  defp create_workspace(run, repo_dir, spec) do
    created =
      if run.sandbox_name,
        do: Clone.create(repo_dir, run.id, run.sandbox_name, spec),
        else: with({:ok, _output} <- Worktree.create(repo_dir, run.id), do: :ok)

    case created do
      :ok ->
        activate(run)

      {:error, reason} ->
        Repo.delete!(run)
        {:error, reason}
    end
  end

  defp activate(run) do
    run |> Ecto.Changeset.change(status: :active) |> Repo.update()
  rescue
    exception ->
      Logger.error("Could not store the start of Run #{run.id}: #{Exception.message(exception)}")
      # Otherwise `clean_up/0` tries again.
      if remove_left_behind(run) == :ok, do: delete_unstarted(run)
      {:error, :persistence_failed}
  end

  defp delete_unstarted(run),
    do: Repo.delete_all(from r in Run, where: r.id == ^run.id and r.status == :starting)

  @doc """
  Starts a process for each active Run that lacks one. Each process loads its
  Run from the database, so it resumes on its open Operation. A Run whose process
  cannot start is logged and skipped. Then cleans up what a crash left: Runs that
  never got to start, and the worktrees of those that ended. Runs whenever the Runs
  supervisor starts.
  """
  def rebuild_runs do
    for id <- Repo.all(from r in Run, where: r.status == :active, select: r.id) do
      with {:error, reason} <- start_process(id) do
        Logger.error("Could not rebuild the process of Run #{id}: #{inspect(reason)}")
      end
    end

    clean_up()
  end

  defp clean_up do
    left = from r in Run, where: r.status != :active and not is_nil(r.worktree_path)

    for run <- Repo.all(left) do
      removed = if left_behind?(run), do: remove_left_behind(run), else: :ok
      if removed == :ok and run.status == :starting, do: delete_unstarted(run)
    end

    :ok
  end

  # Another Taiichi, with a database of its own, may have a Run with the same id. Its
  # worktree does not fit in time.
  defp left_behind?(run) do
    case Worktree.created_at(run.worktree_path) do
      nil -> false
      created when run.status == :starting -> DateTime.compare(created, run.inserted_at) != :lt
      created -> DateTime.compare(created, run.updated_at) != :gt
    end
  end

  defp remove_left_behind(%{sandbox_name: name} = run) when name != nil do
    with {:error, reason} <- Clone.remove(name) do
      Logger.error("Keeping the sandbox left behind by Run #{run.id}: #{inspect(reason)}")
      :error
    end
  end

  defp remove_left_behind(run) do
    with [] <- Inference.left_running(run.worktree_path),
         {:ok, _output} <- Worktree.remove(run.worktree_path, run.id) do
      :ok
    else
      reason ->
        Logger.error("Keeping the worktree left behind by Run #{run.id}: #{inspect(reason)}")
        :error
    end
  end

  defp start_process(run_id) do
    case DynamicSupervisor.start_child(Taiichi.Runs.Supervisor, {Server, run_id}) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, pid}} ->
        if await_orphan(pid), do: start_process(run_id), else: {:ok, pid}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # A Run's process traps exits, so it can briefly outlive a killed supervisor.
  # Waits for such a process to end and returns true; false for a live one.
  defp await_orphan(pid) do
    if Process.info(pid, :parent) == {:parent, Process.whereis(Taiichi.Runs.Supervisor)} do
      false
    else
      ref = Process.monitor(pid)

      receive do
        {:DOWN, ^ref, :process, ^pid, _reason} -> true
      end
    end
  end

  @doc "Gets a Run with its Operations (oldest first, with Operator, Artifact, Andons and Inspections) and Factory Version."
  def get_run!(id) do
    Run
    |> Repo.get!(id)
    |> Repo.preload(
      operations: [:operator, :artifact, :andons, inspections: :inspector],
      factory_version: :factory
    )
  end

  @doc """
  Subscribes the caller to a Run. It receives:

  - `{:activity, %Activity{}}`: the Run's Agent did something, now stored;
  - `:run_changed`: anything else about the Run may have changed, such as its Station or
    whether an Agent works, so load it again. It may come without a change.
  """
  def subscribe(run_id), do: Phoenix.PubSub.subscribe(Taiichi.PubSub, topic(run_id))

  @doc false
  def broadcast(run_id, message),
    do: Phoenix.PubSub.broadcast(Taiichi.PubSub, topic(run_id), message)

  @doc false
  def notify_arrival(run_id, definition, station) do
    if Definition.performed_by_person?(definition, station),
      do: Notifications.notify(run_id, station, :arrived),
      else: :ok
  end

  defp topic(run_id), do: "run:#{run_id}"

  @doc """
  Lists the latest things the Operation's Agent did, oldest first: at most
  `:limit` (default 100), and only those before the Activity with id `:before`.
  """
  def list_activities(operation_id, opts \\ []) do
    query =
      from a in Activity,
        where: a.operation_id == ^operation_id,
        order_by: [desc: a.id],
        limit: ^Keyword.get(opts, :limit, 100)

    query = if id = opts[:before], do: where(query, [a], a.id < ^id), else: query
    query |> Repo.all() |> Enum.reverse()
  end

  @doc """
  Lists the Runs of the Project's Task at `task_path`, newest first, each with
  its Factory Version and only its latest Operation preloaded.
  """
  def list_runs(%Project{id: project_id}, task_path) do
    runs =
      from r in Run,
        where: r.project_id == ^project_id and r.task_path == ^task_path,
        select: r.id

    latest_operations =
      from v in Operation,
        where:
          v.id in subquery(
            from v in Operation,
              where: v.run_id in subquery(runs),
              group_by: v.run_id,
              select: max(v.id)
          )

    Repo.all(
      from r in Run,
        where: r.project_id == ^project_id and r.task_path == ^task_path,
        order_by: [desc: r.id],
        preload: [operations: ^latest_operations, factory_version: :factory]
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
  Scraps an active Run, for the scope's user, who is not recorded. Its process persists the new status, stops a running
  Agent, removes the worktree or sandbox (discarding uncommitted changes, keeping the branch), replies, then
  stops. Returns `{:error, {:agent_left_running, os_pids}}` while something of an
  earlier Agent still runs, `{:error, {:off_branch, branch, commit}}` when removing the
  worktree would lose commits, and `{:error, :not_active}` when the Run has no process.
  """
  def scrap_run(%Scope{}, run_id), do: call(run_id, :scrap)

  @doc """
  Asks the Run's process for its current Station. Returns `{:ok, station}`, or
  `{:error, :not_active}` when the Run has no process.
  """
  def current_station(run_id), do: call(run_id, :current_station)

  @doc """
  Whether an Agent is working on the Run's open Operation. The Run's process
  answers only after any change under way, including the start of an Agent, so
  load the Run after asking, not before.
  """
  def agent_running?(run_id), do: call(run_id, :agent_running?) == {:ok, true}

  @doc """
  Stops the Agent working on the Run's open Operation, `operation_id`, as the
  scope's user, which is an Andon. The Andon is persisted first; this returns
  once the Agent has ended. Returns `{:error, :stale_operation}` when
  `operation_id` is no longer the open Operation, `{:error, :agent_not_running}`
  when no Agent works on it, and `{:error, :not_active}` when the Run has no process.
  """
  def stop_agent(%Scope{user: user}, run_id, operation_id),
    do: call(run_id, {:stop_agent, user, operation_id})

  @doc """
  Retries the Agent stopped by the Andon `andon_id`, in the same Operation and
  worktree, as the scope's user, whom the Andon records. `:resume` continues its session, with an optional `note` as part of
  the next message. `:fresh` starts a new session, without the draft the earlier
  one submitted; it takes no note.

  Returns `:ok` once that is persisted and the Agent was started; an Agent that
  could not start is another Andon. Returns `{:error, :stale_andon}` when the
  Andon no longer stops the Run, such as after another retry, `{:error, :no_session}`
  when there is none to resume, and `{:error, :not_active}` when the Run has no process.
  """
  def retry_agent(%Scope{user: user}, run_id, andon_id, how, note \\ nil)
      when how in [:resume, :fresh] do
    note = if how == :resume and String.trim(note || "") != "", do: note
    call(run_id, {:retry_agent, user, andon_id, how, note})
  end

  @doc """
  Completes the Run's open Operation, `operation_id`, as the scope's user through the
  Run's process, which persists the transition before replying. Returns
  `{:error, :stale_operation}` when `operation_id` is no longer the open Operation, and
  `{:error, :agent_running}` while an Agent works on it. Returns
  `{:error, :inspection_waiting}` when its Agent's work waits for an Inspection, which
  `decide_inspection/4` decides, and `{:error, {:agent_left_running, os_pids}}` while
  something of an earlier Agent may still write to the worktree. At an agent Station it
  returns `{:error, :andon_not_stored}` unless an Andon stops the Run.
  `params` may carry `"artifact"` (Markdown; blank means none) and
  `"disposition"`, which a Station with several successors requires
  (`:disposition_required`, `:unknown_disposition`); a Rework Disposition also
  requires an Artifact (`:artifact_required`), as does any completion on a
  Station whose `artifact` is `required` (`:station_artifact_required`). Everything
  in the Run's worktree is committed first; when git cannot, returns
  `{:error, {:git, output}}` and the Operation stays open. So it does with
  `{:error, {:off_branch, branch, commit}}` when the worktree is not on the Run's branch,
  and with `{:error, :commit_stopped}` when someone scrapped the Run meanwhile. In a
  sandboxed Run the commits are then fetched into `repo_dir`, and what fails is
  `{:error, {:clone, reason}}`. Returns `{:ok, next_station}`;
  reaching a Final Station, or completing one that is also `start`, completes the Run, removes its worktree and stops its process. Returns
  `{:error, :not_active}` when the Run has no process.
  """
  def complete_operation(%Scope{user: user}, run_id, operation_id, params) do
    call(run_id, {:complete_operation, user, operation_id, params})
  end

  @doc """
  Decides the Inspection `inspection_id` that the Run's open Operation waits for, as
  the scope's user. `decision` is a `t:Taiichi.Reviews.Provider.decision/0`.

  Approving uses the draft that this Inspection holds, whatever was submitted
  since, and returns `{:error, :worktree_changed}` when the worktree is no longer as
  the diff showed it. Approving and taking over return `{:ok, next_station}` and have the errors
  of `complete_operation/4`. Requesting changes returns `:ok` once that is persisted
  and the Agent was started; an Agent that could not start is an Andon.

  Returns `{:error, :stale_inspection}` when it no longer waits, such as after
  another decision, `{:error, :feedback_required}` when the feedback is blank,
  `{:error, :no_session}` when the Agent has none to resume, and
  `{:error, :not_active}` when the Run has no process.
  """
  def decide_inspection(%Scope{user: user}, run_id, inspection_id, decision),
    do: call(run_id, {:decide_inspection, user, inspection_id, decision})

  @doc """
  What changed in the Run's worktree since its latest Operation began, for a Run
  loaded by `get_run!/1`, as `Taiichi.Runs.Worktree.diff/2` returns it, or
  `{:error, :no_base_commit}` when Taiichi does not know where that was, and
  `{:error, :sandboxed}` for a sandboxed Run, which has none to show yet. It runs git
  in the calling process, which can take a while in a large repository.
  """
  def diff(%Run{sandbox_name: name}) when name != nil, do: {:error, :sandboxed}

  def diff(%Run{worktree_path: path, operations: operations}) do
    case List.last(operations).base_commit do
      nil -> {:error, :no_base_commit}
      commit -> Worktree.diff(path, commit)
    end
  end

  @doc """
  Issues a token that lets an Agent act on this Operation alone, through the MCP
  endpoint. Only its hash is stored, so the token cannot be read back; issuing
  another revokes this one. Returns `{:error, :not_open}` when the Operation has
  completed or its Run has ended, which also invalidates the token.
  """
  def issue_operation_token(operation_id) do
    token = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    with :ok <- update_open_operation(operation_id, token_hash: hash_token(token)),
         do: {:ok, token}
  end

  @doc "Gets the open Operation that `token` was issued for, or nil."
  def get_operation_by_token(token) do
    Repo.one(from o in open_operations(), where: o.token_hash == ^hash_token(token))
  end

  defp open_operations do
    active_runs = from r in Run, where: r.status == :active, select: r.id
    from o in Operation, where: is_nil(o.completed_at) and o.run_id in subquery(active_runs)
  end

  # Tokens are looked up by hash, so timing reveals nothing that helps to guess one.
  defp hash_token(token), do: :crypto.hash(:sha256, token)

  @doc """
  Stores `markdown` as the Operation's draft Artifact, replacing any earlier
  draft. Returns `{:error, :not_open}` when the Operation has completed or its
  Run has ended.
  """
  def store_draft(%Operation{id: id}, markdown), do: update_open_operation(id, draft: markdown)

  # Checks and writes in one statement, so a completion cannot slip in between.
  defp update_open_operation(id, changes) do
    case Repo.update_all(from(o in open_operations(), where: o.id == ^id), set: changes) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_open}
    end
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
  Describes the latest Operation of a Run loaded by `get_run!/1`, which is the open
  one while the Run is active, as a map of:

  - `operation_id`, `station` and the Station's `description`;
  - `agent`: the Station's Agent, or nil when a person performs it;
  - `dispositions`: sorted, and `[]` unless the Station has several successors;
  - `rework`: those of them that are Rework;
  - `artifact_required`: whether the Station always requires an Artifact;
  - `session_id`: the Agent's session, or nil when there is none to resume;
  - `draft`: the Artifact its Agent last submitted;
  - `andon` and `inspection`: the Andon that stops the Run and the Inspection that it
    waits for, each nil when there is none, and never both.
  """
  def current_operation(%Run{operations: operations} = run) do
    operation = List.last(operations)
    definition = definition(run)
    visited = MapSet.new(operations, & &1.station)
    dispositions = Definition.dispositions(definition, operation.station)

    %{
      operation_id: operation.id,
      station: operation.station,
      agent: Definition.agent(definition, operation.station),
      description: Map.fetch!(definition.stations, operation.station).description,
      dispositions: dispositions,
      artifact_required: Definition.artifact_required?(definition, operation.station),
      rework: Enum.filter(dispositions, &rework?(definition, visited, operation.station, &1)),
      session_id: operation.session_id,
      draft: operation.draft,
      andon: if(run.status == :active, do: Operation.open_andon(operation)),
      inspection: if(run.status == :active, do: Operation.waiting_inspection(operation))
    }
  end

  @doc """
  Whether choosing `disposition` at `station` is Rework, given the Stations the
  Run has `visited` (including `station`): its target is on every path from
  `start` to `station` (`Definition.rework?/3`), or the Run has already been there.
  """
  def rework?(%Definition{} = definition, visited, station, disposition) do
    case Map.fetch!(definition.stations, station).next do
      %{^disposition => target} ->
        Definition.rework?(definition, station, disposition) or target in visited

      _ ->
        false
    end
  end

  @doc "The ids of a Run's Operations completed with a Rework Disposition, for a Run loaded by `get_run!/1`."
  def rework_operation_ids(%Run{operations: operations} = run) do
    definition = definition(run)

    {ids, _visited} =
      Enum.reduce(operations, {MapSet.new(), MapSet.new()}, fn operation, {ids, visited} ->
        visited = MapSet.put(visited, operation.station)

        if operation.disposition &&
             rework?(definition, visited, operation.station, operation.disposition),
           do: {MapSet.put(ids, operation.id), visited},
           else: {ids, visited}
      end)

    ids
  end

  @doc "The parsed definition of a Run's Factory Version, which must be preloaded."
  def definition(%Run{factory_version: version}) do
    {:ok, definition} = Definition.parse(version.definition)
    definition
  end

  @doc "The Station of the Run's latest Operation, for a Run loaded by `get_run!/1` or `list_runs/2`."
  def latest_station(%Run{operations: operations}), do: List.last(operations).station
end
