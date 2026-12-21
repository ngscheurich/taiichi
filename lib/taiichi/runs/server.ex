defmodule Taiichi.Runs.Server do
  @moduledoc """
  The process for one active Run, registered in `Taiichi.Runs.Registry` by Run
  id and supervised by `Taiichi.Runs.Supervisor`.

  A `:gen_statem` whose state is the current Station's name, so each transition
  to a new Operation is a state change. It loads everything from the database in
  `init/1`, so a restart (or a rebuild) needs only the Run id. Every
  transition must be persisted before it is acknowledged.

  Completing an Operation first commits the worktree, which can take as long as the
  repository's hooks do. A task does that, and the state is `{:completing, station}`
  meanwhile: questions, Stop and Scrap are answered, and anything else waits.

  Arriving at an agent Station starts its Agent through the Inference provider,
  as a linked process. The Agent's clean exit completes the Operation with its
  draft, unless the Station asks for an Inspection: the Operation then stays open
  (`hold_for_inspection/3`) until a person decides. Any other end is an Andon
  (`raise_andon/5`): the Operation stays open and the Run stopped until a person
  retries the Agent, completes the Operation or scraps the Run.

  A Run's process that restarts starts the Agent of an Operation that never had
  one, and resumes the session of an Agent that was at work, at most
  `@max_resumes` times until a person retries it. All interrupted Agents resume
  at once on boot, each with the memory its provider needs.
  """
  @behaviour :gen_statem

  # How often an Operation's Agent is resumed without a person asking. A third
  # restart in quick succession is the last that `Taiichi.Runs.Supervisor`
  # accepts, so an Agent that takes its Run's process down each time is stopped
  # before it takes down every other Run's.
  @max_resumes 2

  # Milliseconds until an Andon that could not be stored is tried again.
  @andon_retry 1000

  # Queued on every arrival at a Station, ahead of any other event.
  @start_agent {:next_event, :internal, :start_agent}

  import Ecto.Query

  require Logger

  alias Taiichi.Factories.Definition
  alias Ecto.Multi
  alias Taiichi.{Git, Inference, Notifications, Projects, Repo, Runs, Tasks}

  alias Taiichi.Runs.{
    Activity,
    AgentInput,
    Andon,
    Artifact,
    Inspection,
    Operation,
    RepositoryRules,
    Run,
    Worktree
  }

  def child_spec(run_id) do
    %{id: {__MODULE__, run_id}, start: {__MODULE__, :start_link, [run_id]}, restart: :transient}
  end

  def start_link(run_id), do: :gen_statem.start_link(via(run_id), __MODULE__, run_id, [])

  def via(run_id), do: {:via, Registry, {Taiichi.Runs.Registry, run_id}}

  @impl true
  def callback_mode, do: :handle_event_function

  @impl true
  def init(run_id) do
    Process.flag(:trap_exit, true)
    run = Repo.get!(Run, run_id) |> Repo.preload(:factory_version)
    {:ok, definition} = Definition.parse(run.factory_version.definition)

    operation =
      Repo.one!(from v in Operation, where: v.run_id == ^run_id, order_by: [desc: v.id], limit: 1)

    visited =
      MapSet.new(Repo.all(from v in Operation, where: v.run_id == ^run_id, select: v.station))

    # An earlier process may have died, and its Agent with it.
    Runs.broadcast(run_id, :run_changed)

    {:ok, operation.station,
     %{
       run_id: run_id,
       definition: definition,
       operation_id: operation.id,
       visited: visited,
       project_id: run.project_id,
       task_path: run.task_path,
       worktree_path: run.worktree_path,
       agent: nil,
       completion: nil
     }, [@start_agent]}
  end

  @impl true
  def handle_event({:call, from}, :current_station, {:completing, station}, _data) do
    {:keep_state_and_data, [{:reply, from, {:ok, station}}]}
  end

  # For whoever follows the Run, an Agent works until its work is committed.
  def handle_event({:call, from}, :agent_running?, {:completing, _station}, data) do
    {:keep_state_and_data, [{:reply, from, {:ok, by_agent?(data.completion)}}]}
  end

  def handle_event(
        {:call, from},
        {:stop_agent, user, id},
        {:completing, station},
        %{operation_id: id, completion: %{by: {:agent, _}} = completion} = data
      ) do
    cancel_commit(completion)
    data = %{data | completion: nil}
    answer = raise_andon(data, station, {:stopped, user})
    {:next_state, station, data, [{:reply, from, answer}]}
  end

  # Scrapping goes on as if the commit had failed.
  def handle_event({:call, from}, :scrap, {:completing, station}, data) do
    cancel_commit(data.completion)
    reason = {:git, "The commit was stopped, to scrap the Run."}
    {:next_state, station, data, actions} = fail(data, station, data.completion.by, reason)
    {:next_state, station, data, actions ++ [{:next_event, {:call, from}, :scrap}]}
  end

  def handle_event(
        :info,
        {ref, result},
        {:completing, station},
        %{completion: %{commit: %{ref: ref}} = completion} = data
      ) do
    Process.demonitor(ref, [:flush])

    case result do
      {:ok, _output} -> finish_completion(data, station, completion)
      {:error, reason} -> fail(data, station, completion.by, reason)
    end
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        {:completing, station},
        %{completion: %{commit: %{ref: ref}} = completion} = data
      ) do
    fail(data, station, completion.by, {:git, "Committing crashed: #{inspect(reason)}"})
  end

  def handle_event(:info, _message, {:completing, _station}, _data), do: :keep_state_and_data

  def handle_event({:call, _from}, _request, {:completing, _station}, _data),
    do: {:keep_state_and_data, :postpone}

  def handle_event(:internal, :start_agent, station, data) do
    case Definition.agent(data.definition, station) do
      nil -> :keep_state_and_data
      name -> arrive(data, station, name)
    end
  end

  def handle_event({:call, from}, :current_station, station, _data) do
    {:keep_state_and_data, [{:reply, from, {:ok, station}}]}
  end

  def handle_event({:call, from}, :agent_running?, _station, data) do
    {:keep_state_and_data, [{:reply, from, {:ok, data.agent != nil}}]}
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

  def handle_event({:call, from}, {:complete_operation, _, _, _}, _station, %{agent: %{}}) do
    {:keep_state_and_data, [{:reply, from, {:error, :agent_running}}]}
  end

  def handle_event(
        {:call, from},
        {:complete_operation, operator, _operation_id, params},
        station,
        data
      ) do
    # An Inspection is decided by its id, so that a page which does not show it
    # cannot complete the Operation past it.
    with nil <- waiting_inspection(data),
         :ok <- check_andon_stored(data, station),
         :ok <- check_left_running(data) do
      complete(data, station, {:caller, from}, operator, params)
    else
      %Inspection{} -> fail(data, station, {:caller, from}, :inspection_waiting)
      {:error, reason} -> fail(data, station, {:caller, from}, reason)
    end
  end

  def handle_event(:info, {:inference, pid, event}, _station, %{agent: %{pid: pid}} = data) do
    handle_agent_event(event, data)
  end

  def handle_event(:info, {:EXIT, pid, reason}, station, %{agent: %{pid: pid} = agent} = data) do
    data = %{data | agent: nil}

    with :ok <- check_finished(reason, agent.result),
         :ok <- check_draft(data, station) do
      hand_over(data, station, agent)
    else
      {:error, reason} ->
        # What stops Taiichi may stop its Agents too, such as a shutdown of the machine.
        # Left as it is, the Operation has an Agent to resume on the next boot.
        if stopping?(),
          do: {:keep_state, data},
          else: fail(data, station, {:agent, agent}, reason)
    end
  end

  def handle_event({:call, from}, {:stop_agent, _user, operation_id}, _station, data)
      when operation_id != data.operation_id do
    {:keep_state_and_data, [{:reply, from, {:error, :stale_operation}}]}
  end

  def handle_event({:call, from}, {:stop_agent, _, _}, _station, %{agent: nil}) do
    {:keep_state_and_data, [{:reply, from, {:error, :agent_not_running}}]}
  end

  # That a person asked is stored first: how the Agent then ends does not tell.
  # From here on Stop wins, even over a normal end already on its way.
  def handle_event({:call, from}, {:stop_agent, user, _operation_id}, station, data) do
    case raise_andon(data, station, {:stopped, user}) do
      :ok ->
        stop_agent(data)
        take_last_events(data)
        {:keep_state, %{data | agent: nil}, [{:reply, from, :ok}]}

      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, {:retry_agent, user, andon_id, how, note}, station, data) do
    name = Definition.agent(data.definition, station)

    # An Andon is retried once, so a second request finds another one or none.
    with %Andon{id: ^andon_id} = andon <- open_andon(data),
         {:ok, session} <- session_to_retry(data, how),
         {:ok, _} <- persist_retry(data, andon, user, how, note) do
      # Whoever loads the Run now first waits for the Agent to have started.
      Runs.broadcast(data.run_id, :run_changed)
      feedback = last_feedback(data)
      message = session && {session, AgentInput.resume(data.definition, station, feedback, note)}
      {:keep_state, start_agent(data, station, name, message), [{:reply, from, :ok}]}
    else
      {:error, reason} -> {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
      _none_or_another -> {:keep_state_and_data, [{:reply, from, {:error, :stale_andon}}]}
    end
  end

  # Decided once, so a second request finds another Inspection or none.
  def handle_event({:call, from}, {:decide_inspection, user, id, decision}, station, data) do
    case waiting_inspection(data) do
      %Inspection{id: ^id} = inspection -> decide(data, station, from, inspection, user, decision)
      _none_or_another -> fail(data, station, {:caller, from}, :stale_inspection)
    end
  end

  # Nothing else can have happened to the Operation: only an Andon or an Inspection
  # lets a person act on it, short of scrapping the Run.
  def handle_event(:info, {:store_andon, andon, reason}, station, data) do
    store_and_announce(data, station, andon, reason)
    :keep_state_and_data
  end

  # The end of a port (from running git) and anything from an earlier Agent.
  def handle_event(:info, _message, _station, _data), do: :keep_state_and_data

  def handle_event({:call, from}, :scrap, _station, data) do
    scrap = fn ->
      Run |> Repo.get!(data.run_id) |> Ecto.Changeset.change(status: :scrapped) |> Repo.update()
    end

    with :ok <- check_left_running(data),
         :ok <- check_saved(data),
         {:ok, run} <- persist(scrap) do
      stop_agent(data)
      # Stopping an Agent may fail, and it may still have waited for an earlier one.
      case check_left_running(%{data | agent: nil}) do
        :ok ->
          remove_worktree(data)

        {:error, reason} ->
          Logger.error("Keeping the worktree of Run #{data.run_id}: #{inspect(reason)}")
      end

      Runs.broadcast(data.run_id, :run_changed)
      {:stop_and_reply, :normal, [{:reply, from, {:ok, run}}]}
    else
      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  defp decide(data, station, from, inspection, user, {:approve, tree}) do
    decided = decided(inspection, user, outcome: :approved)
    params = artifact(inspection.draft)
    complete_inspected(data, station, from, agent(data, station), params, decided, tree)
  end

  # Browsers may send line breaks as CRLF, which is no edit.
  defp decide(data, station, from, inspection, user, {:edit_and_approve, markdown, tree}) do
    markdown = String.replace(markdown, "\r\n", "\n")

    if markdown == String.replace(inspection.draft || "", "\r\n", "\n") do
      decide(data, station, from, inspection, user, {:approve, tree})
    else
      decided = decided(inspection, user, outcome: :approved, edited: true)
      params = artifact(markdown)
      complete_inspected(data, station, from, agent(data, station), params, decided, tree)
    end
  end

  defp decide(data, station, from, inspection, user, {:take_over, params}) do
    decided = decided(inspection, user, outcome: :taken_over)
    complete_inspected(data, station, from, user, params, decided)
  end

  # The feedback is persisted before the Agent resumes, so that whatever goes wrong
  # then does not lose it.
  defp decide(data, station, from, inspection, user, {:request_changes, feedback}) do
    decided = decided(inspection, user, outcome: :changes_requested, feedback: feedback)

    with false <- blank?(feedback),
         {:ok, session} <- session_to_retry(data, :resume),
         {:ok, _} <- persist_changes_requested(data, decided) do
      Runs.broadcast(data.run_id, :run_changed)
      message = {session, AgentInput.request_changes(data.definition, station, feedback)}
      data = start_agent(data, station, Definition.agent(data.definition, station), message)
      {:keep_state, data, [{:reply, from, :ok}]}
    else
      true -> fail(data, station, {:caller, from}, :feedback_required)
      {:error, reason} -> fail(data, station, {:caller, from}, reason)
    end
  end

  # In one step, so that the Operation always either waits for an Inspection or has
  # an Agent at work.
  defp persist_changes_requested(data, decided) do
    started = [
      agent_started_at: DateTime.utc_now(:second),
      agent_ended_at: nil,
      resume_count: 0
    ]

    Multi.new()
    |> Multi.update(:inspection, decided)
    |> Multi.update_all(:operation, open_operation(data), set: started)
    |> then(&persist(fn -> Repo.transaction(&1) end))
  end

  defp artifact(markdown), do: %{"artifact" => markdown}

  defp agent(data, station), do: {:agent, Definition.agent(data.definition, station)}

  defp decided(inspection, user, changes) do
    changes = [inspector_id: user.id, decided_at: DateTime.utc_now(:second)] ++ changes
    Ecto.Changeset.change(inspection, changes)
  end

  defp complete_inspected(data, station, from, operator, params, decided, tree \\ nil) do
    case check_left_running(data) do
      :ok -> complete(data, station, {:caller, from}, operator, params, decided, tree)
      {:error, reason} -> fail(data, station, {:caller, from}, reason)
    end
  end

  # A person must not commit or remove a worktree that something of an earlier Agent,
  # such as one from before a crash, may still write to.
  defp check_left_running(%{agent: nil, worktree_path: path} = data)
       when path != nil and data.definition.agents != %{} do
    case Inference.left_running(path) do
      [] -> :ok
      pids -> {:error, {:agent_left_running, pids}}
    end
  end

  defp check_left_running(_data), do: :ok

  defp waiting_inspection(data) do
    Repo.one(
      from i in Inspection, where: i.operation_id == ^data.operation_id and is_nil(i.decided_at)
    )
  end

  # On arrival, or when the Run's process has restarted.
  defp arrive(data, station, name) do
    operation = Repo.get!(Operation, data.operation_id)

    cond do
      open_andon(data) ->
        :keep_state_and_data

      is_nil(operation.agent_started_at) ->
        store_base_commit(data, operation)
        {:keep_state, start_agent(data, station, name)}

      # Its Agent finished, and its work waits for an Inspection.
      operation.agent_ended_at ->
        :keep_state_and_data

      # Its Agent died with the process before this one.
      true ->
        {:keep_state, resume_interrupted(data, station, name, operation)}
    end
  end

  # Before the Agent can commit anything. The Operation before this one has
  # committed everything, so what differs from here is this Operation's work.
  defp store_base_commit(%{worktree_path: path} = data, %{base_commit: nil}) when path != nil do
    case Worktree.head(path) do
      {:ok, commit} ->
        store_on_operation(data, base_commit: commit)

      {:error, {:git, output}} ->
        Logger.error("Could not tell where Operation #{data.operation_id} begins: #{output}")
    end
  end

  defp store_base_commit(_data, _operation), do: :ok

  # Without a session there is nothing to resume, and a fresh start is left to a
  # person: Taiichi cannot tell what the lost session did, and starting fresh
  # discards the draft. The provider reports the session before it does any work,
  # so this is rare.
  defp resume_interrupted(data, station, _name, %{session_id: nil}) do
    raise_andon(data, station, :interrupted_without_session)
    data
  end

  defp resume_interrupted(data, station, _name, %{resume_count: count})
       when count >= @max_resumes do
    raise_andon(data, station, {:interrupted_again, count})
    data
  end

  # Counted before the Agent starts, so that no crash goes uncounted.
  defp resume_interrupted(data, station, name, operation) do
    case store_on_operation(data, resume_count: operation.resume_count + 1) do
      {:ok, _} ->
        feedback = last_feedback(data)
        note = last_note(data)
        message = AgentInput.resume_interrupted(data.definition, station, feedback, note)
        start_agent(data, station, name, {operation.session_id, message})

      {:error, _reason} ->
        raise_andon(data, station, :interrupted)
        data
    end
  end

  # What the person who last requested changes wrote. An Agent that has not finished
  # since may not have read it.
  defp last_feedback(data) do
    Repo.one(
      from i in Inspection,
        where: i.operation_id == ^data.operation_id and i.outcome == :changes_requested,
        order_by: [desc: i.id],
        limit: 1,
        select: i.feedback
    )
  end

  defp last_note(data) do
    Repo.one(
      from a in Andon,
        where: a.operation_id == ^data.operation_id,
        order_by: [desc: a.id],
        limit: 1,
        select: a.note
    )
  end

  # Starts an Agent and returns the data that holds it. `resume` is
  # `{session_id, message}`, or nil for a fresh session. Whatever goes wrong is an
  # Andon: a crash here would restart the Run's process into the same failure.
  defp start_agent(data, station, name, resume \\ nil) do
    with {:ok, provider} <- Inference.fetch_provider(),
         {:ok, request} <- build_request(data, station, name, resume) do
      # A function, so that a crash report of this state does not show the token.
      redact = &String.replace(&1, request.mcp_token, "[MCP token]")

      case launch(data, provider, request) do
        {:ok, pid} ->
          agent = %{pid: pid, provider: provider, name: name, result: nil, redact: redact}
          %{data | agent: agent}

        {:error, reason} ->
          raise_andon(data, station, reason, provider, redact)
          data
      end
    else
      {:error, reason} ->
        raise_andon(data, station, reason)
        data
    end
  catch
    kind, reason ->
      raise_andon(data, station, raised(kind, reason, __STACKTRACE__))
      data
  end

  defp launch(data, provider, request) do
    started = [agent_started_at: DateTime.utc_now(:second), agent_ended_at: nil]

    with {:ok, _} <- store_on_operation(data, started),
         {:error, reason} <- provider.start_link(request),
         do: {:error, {:not_started, reason}}
  catch
    kind, reason -> {:error, raised(kind, reason, __STACKTRACE__)}
  end

  defp raised(kind, reason, stacktrace),
    do: {:raised, Exception.format_banner(kind, reason, stacktrace)}

  # Without an Agent at work, a person completes the Operation of an agent Station
  # only from an Andon (or an Inspection, which has a way of its own).
  defp check_andon_stored(data, station) do
    if Definition.agent(data.definition, station) && is_nil(open_andon(data)),
      do: {:error, :andon_not_stored},
      else: :ok
  end

  # Stops the Run, with the cause persisted before anyone hears of it. Whoever
  # should know of an Andon is told here. One that cannot be stored is tried again,
  # unless its Agent still works, as when Stop fails. Until then the Operation looks
  # like one with an Agent at work, which is resumed when this process restarts.
  defp raise_andon(data, station, reason, provider \\ nil, redact \\ & &1) do
    andon = %Andon{
      operation_id: data.operation_id,
      cause: Andon.cause(reason, provider, redact),
      stopped_by_id: with({:stopped, user} <- reason, do: user.id, else: (_ -> nil))
    }

    if !andon.stopped_by_id do
      Logger.error(
        "Andon at #{station} in Run #{data.run_id} (Operation #{data.operation_id}): " <>
          andon.cause
      )
    end

    store_and_announce(data, station, andon, reason)
  end

  defp store_and_announce(data, station, andon, reason) do
    case store_andon(data, andon, reason) do
      {:ok, _} ->
        Runs.broadcast(data.run_id, :run_changed)
        # The person's email address stays in Taiichi.
        cause =
          with {:stopped, _user} <- reason, do: "Stopped by a person.", else: (_ -> andon.cause)

        Notifications.notify(data.run_id, station, {:andon, cause})

      {:error, error} ->
        if is_nil(data.agent) do
          Process.send_after(self(), {:store_andon, andon, reason}, @andon_retry)
          Runs.broadcast(data.run_id, :run_changed)
        end

        {:error, error}
    end
  end

  # Whatever is left of the Agent can no longer submit anything.
  defp store_andon(data, andon, reason) do
    ended = [agent_ended_at: DateTime.utc_now(:second), token_hash: nil]
    ended = if session_lost?(reason), do: [session_id: nil] ++ ended, else: ended

    Multi.new()
    |> Multi.insert(:andon, andon)
    |> Multi.update_all(:operation, open_operation(data), set: ended)
    |> then(&persist(fn -> Repo.transaction(&1) end))
  end

  defp session_lost?({:agent_exit, {:shutdown, :session_not_found}, _message}), do: true
  defp session_lost?(_reason), do: false

  defp session_to_retry(_data, :fresh), do: {:ok, nil}

  defp session_to_retry(data, :resume) do
    case Repo.get!(Operation, data.operation_id).session_id do
      nil -> {:error, :no_session}
      session_id -> {:ok, session_id}
    end
  end

  # In one step, so that the Operation never looks like one that waits for an
  # Inspection. A fresh session does not know the earlier one's draft, which
  # could otherwise pass for its own.
  defp persist_retry(data, andon, user, how, note) do
    now = DateTime.utc_now(:second)
    started = [agent_started_at: now, agent_ended_at: nil, resume_count: 0]
    cost = Repo.get!(Operation, data.operation_id).cost_usd || 0.0
    retried = [retried_at: now, retried_by_id: user.id, note: note]
    fresh = [session_id: nil, draft: nil, earlier_cost_usd: cost]
    started = if how == :fresh, do: fresh ++ started, else: started

    Multi.new()
    |> Multi.update(:andon, Ecto.Changeset.change(andon, retried))
    |> Multi.update_all(:operation, open_operation(data), set: started)
    |> then(&persist(fn -> Repo.transaction(&1) end))
  end

  defp open_andon(data) do
    Repo.one(
      from a in Andon, where: a.operation_id == ^data.operation_id and is_nil(a.retried_at)
    )
  end

  defp open_operation(data), do: from(o in Operation, where: o.id == ^data.operation_id)

  defp stop_agent(%{agent: nil}), do: :ok

  defp stop_agent(%{agent: %{pid: pid, provider: provider}} = data) do
    provider.stop(pid)
  catch
    kind, reason ->
      # It may have just ended by itself.
      if Process.alive?(pid) do
        Logger.error(
          "Killing the Agent of Run #{data.run_id}, which could not be stopped: " <>
            Exception.format(kind, reason, __STACKTRACE__)
        )

        Process.exit(pid, :kill)
      end
  end

  # What a stopped Agent had reported, such as the session that a retry resumes.
  defp take_last_events(%{agent: %{pid: pid}} = data) do
    receive do
      {:inference, ^pid, event} ->
        handle_agent_event(event, data)
        take_last_events(data)
    after
      0 -> :ok
    end
  end

  defp build_request(%{worktree_path: nil}, _station, _name, _resume),
    do: {:error, :no_worktree}

  defp build_request(data, station, name, resume) do
    agent = data.definition.agents[name]

    with {:ok, session_id, input} <- build_input(data, station, resume),
         {:ok, token} <- Runs.issue_operation_token(data.operation_id) do
      {:ok,
       %Inference.Request{
         worktree_path: data.worktree_path,
         input: input,
         resume: session_id,
         mcp_token: token,
         model: agent.model,
         tools: agent.tools
       }}
    end
  end

  # A resumed session already has everything but the message.
  defp build_input(_data, _station, {session_id, message}), do: {:ok, session_id, message}

  defp build_input(data, station, nil) do
    operations = Runs.get_run!(data.run_id).operations
    rules = RepositoryRules.read(data.worktree_path)

    with {:ok, task} <- get_task(data),
         do: {:ok, nil, AgentInput.build(data.definition, station, task, operations, rules)}
  end

  defp get_task(data) do
    project = Projects.get_project!(data.project_id)

    with {:error, :not_found} <- Tasks.get_task(project.task_dir, data.task_path),
         do: {:error, :task_not_found}
  end

  defp handle_agent_event({:session, session_id}, data) do
    store_on_operation(data, session_id: session_id)
    :keep_state_and_data
  end

  defp handle_agent_event({:result, result}, data) do
    # Of its whole session, so it replaces what the same session reported before.
    if result.cost_usd do
      earlier = Repo.get!(Operation, data.operation_id).earlier_cost_usd
      store_on_operation(data, cost_usd: earlier + result.cost_usd)
    end

    {:keep_state, put_in(data.agent.result, result)}
  end

  defp handle_agent_event({:activity, event}, data) do
    with %Activity{} = activity <- Activity.from_event(event, data.agent.redact),
         activity = %{activity | operation_id: data.operation_id},
         {:ok, activity} <- persist(fn -> Repo.insert(activity) end) do
      Runs.broadcast(data.run_id, {:activity, activity})
    end

    :keep_state_and_data
  end

  # A test cannot stop the system, so it uses the setting.
  defp stopping? do
    Application.get_env(:taiichi, :stopping?, false) or
      match?({:stopping, _progress}, :init.get_status())
  end

  defp check_finished(:normal, %{error?: false}), do: :ok
  defp check_finished(:normal, nil), do: {:error, :no_result}
  defp check_finished(:normal, result), do: {:error, {:agent_error, result.message}}

  defp check_finished(reason, %{error?: true, message: message}),
    do: {:error, {:agent_exit, reason, message}}

  defp check_finished(reason, _result), do: {:error, {:agent_exit, reason, nil}}

  # An Inspection needs the Artifact as much as a completion does.
  defp check_draft(data, station) do
    if Definition.artifact_required?(data.definition, station) and blank?(draft(data)),
      do: {:error, :station_artifact_required},
      else: :ok
  end

  # The Agent's work completes its Operation, or first waits for an Inspection.
  defp hand_over(data, station, agent) do
    if Definition.inspection_required?(data.definition, station) do
      case hold_for_inspection(data, station, agent.name) do
        :ok -> {:keep_state, data}
        {:error, reason} -> fail(data, station, {:agent, agent}, reason)
      end
    else
      params = artifact(draft(data))
      complete(data, station, {:agent, agent}, {:agent, agent.name}, params)
    end
  end

  # Persisted before anyone hears of it. Whoever should know that an Inspection
  # waits is told here. The token goes first, and the draft is read in the same
  # transaction: nothing the Agent left behind can then submit another one.
  defp hold_for_inspection(data, station, name) do
    ended = [agent_ended_at: DateTime.utc_now(:second), token_hash: nil]

    Multi.new()
    |> Multi.update_all(:operation, open_operation(data), set: ended)
    |> Multi.insert(:inspection, fn _changes ->
      %Inspection{operation_id: data.operation_id, draft: draft(data)}
    end)
    |> then(&persist(fn -> Repo.transaction(&1) end))
    |> case do
      {:ok, _} ->
        Runs.broadcast(data.run_id, :run_changed)
        Notifications.notify(data.run_id, station, {:inspection_waiting, name})

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp draft(data), do: Repo.get!(Operation, data.operation_id).draft

  defp store_on_operation(data, changes) do
    persist(fn ->
      {:ok, Repo.update_all(open_operation(data), set: changes)}
    end)
  end

  # Completes the open Operation as `operator`: a `%User{}` or `{:agent, name}`.
  # `by` is who hears whether that worked: `{:caller, from}` gets a reply, and
  # `{:agent, agent}` an Andon if it did not. `inspected` is the changeset that
  # decides its Inspection, if it had one, and `tree` what the person saw. Returns the `:gen_statem` transition, as
  # `finish_completion/3` and `fail/4` do.
  defp complete(data, station, by, operator, params, inspected \\ nil, tree \\ nil) do
    case next_station(data, station, params) do
      {:ok, next, disposition} ->
        completion = %{
          by: by,
          operator: operator,
          params: params,
          inspected: inspected,
          disposition: disposition,
          next: next
        }

        if data.worktree_path do
          commit = commit_worktree(data, station, operator, tree)
          data = %{data | completion: Map.put(completion, :commit, commit)}
          {:next_state, {:completing, station}, data}
        else
          finish_completion(data, station, completion)
        end

      {:error, reason} ->
        fail(data, station, by, reason)
    end
  end

  defp finish_completion(data, station, %{next: next} = completion) do
    final? = is_nil(next) or Definition.final?(data.definition, next)
    next = next || station

    case persist_completion(data, completion, final?) do
      {:ok, changes} ->
        if final?, do: remove_worktree(data)
        Runs.broadcast(data.run_id, :run_changed)

        replies =
          with {:caller, from} <- completion.by,
               do: [{:reply, from, {:ok, next}}],
               else: ({:agent, _} -> [])

        if final? do
          Notifications.notify(data.run_id, next, :completed)
          {:stop_and_reply, :normal, replies}
        else
          Runs.notify_arrival(data.run_id, data.definition, next)
          visited = MapSet.put(data.visited, next)

          data = %{
            data
            | operation_id: changes.next_operation.id,
              visited: visited,
              completion: nil
          }

          {:next_state, next, data, replies ++ [@start_agent]}
        end

      {:error, reason} ->
        fail(data, station, completion.by, reason)
    end
  end

  defp fail(data, station, {:caller, from}, reason) do
    {:next_state, station, %{data | completion: nil}, [{:reply, from, {:error, reason}}]}
  end

  defp fail(data, station, {:agent, agent}, reason) do
    data = %{data | completion: nil}
    raise_andon(data, station, reason, agent.provider, agent.redact)
    {:next_state, station, data, []}
  end

  defp by_agent?(%{by: {by, _}}), do: by == :agent

  defp commit_worktree(data, station, operator, tree) do
    message = """
    Complete #{station} in Run #{data.run_id}

    Run: #{data.run_id}
    Station: #{station}
    Operator: #{operator_name(operator)}
    """

    Task.async(fn -> Worktree.commit(data.worktree_path, data.run_id, message, tree) end)
  end

  # Returns once git and its hooks have ended.
  defp cancel_commit(%{commit: commit}) do
    Git.cancel(commit.pid)
    Task.yield(commit, to_timeout(second: 10)) || Task.shutdown(commit, :brutal_kill)
  end

  defp operator_name({:agent, name}), do: name
  defp operator_name(user), do: user.email

  defp operator_fields({:agent, name}), do: [operator_agent: name]
  defp operator_fields(user), do: [operator_id: user.id]

  # The Run has already ended, so a worktree git cannot remove is only logged.
  defp remove_worktree(%{worktree_path: nil}), do: :ok

  defp remove_worktree(data) do
    with {:error, reason} <- Worktree.remove(data.worktree_path, data.run_id) do
      Logger.error("Could not remove the worktree of Run #{data.run_id}: #{inspect(reason)}")
    end
  end

  # Only commits known to be at risk count: a worktree that git cannot read must not
  # keep its Run from being scrapped. That one is not removed.
  defp check_saved(%{worktree_path: nil}), do: :ok

  defp check_saved(data) do
    with {:error, {:git, _output}} <- Worktree.check_saved(data.worktree_path, data.run_id),
         do: :ok
  end

  # A Station with several successors needs a known Disposition; a Rework
  # Disposition, or any exit from a Station whose Artifact is required, also
  # needs an Artifact.
  defp next_station(data, station, params) do
    # A Final Station has an open Operation only as the first of its Run.
    result =
      case data.definition.stations[station].next do
        nil -> {:ok, nil, nil}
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
  defp persist_completion(data, %{next: next} = completion, final?) do
    now = DateTime.utc_now(:second)
    completed = [completed_at: now] ++ operator_fields(completion.operator)

    Multi.new()
    |> Multi.update_all(:operation, from(v in Operation, where: v.id == ^data.operation_id),
      set: [disposition: completion.disposition] ++ completed
    )
    |> insert_artifact(data.operation_id, completion.params["artifact"])
    |> decide_inspection(completion.inspected)
    |> then(fn multi ->
      operation = %Operation{run_id: data.run_id, station: next}
      operation = if final?, do: struct!(operation, completed), else: operation
      if next, do: Multi.insert(multi, :next_operation, operation), else: multi
    end)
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
end
