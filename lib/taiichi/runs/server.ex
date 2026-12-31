defmodule Taiichi.Runs.Server do
  @moduledoc """
  The process for one active Run, registered in `Taiichi.Runs.Registry` by Run
  id and supervised by `Taiichi.Runs.Supervisor`.

  A `:gen_statem` whose state is the current Station's name, so each transition
  to a new Operation is a state change. It loads everything from the database in
  `init/1`, so a restart (or a rebuild) needs only the Run id. Every
  transition must be persisted, by `Taiichi.Runs.Persistence`, before it is
  acknowledged.

  Completing an Operation first commits the worktree, which can take as long as the
  repository's hooks do. A task does that, and the state is `{:completing, station}`
  meanwhile: questions, Stop and Scrap are answered, and anything else waits. A
  sandboxed Run commits in its clone and fetches the commits (`Taiichi.Runs.Clone`).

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

  # Until an Andon that could not be stored is tried again.
  @andon_retry to_timeout(second: 1)

  # Queued on every arrival at a Station, ahead of any other event.
  @start_agent {:next_event, :internal, :start_agent}

  require Logger

  alias Taiichi.Factories.Definition
  alias Taiichi.{Command, Inference, Notifications, Projects, Runs, Tasks}

  alias Taiichi.Runs.{
    Activity,
    AgentInput,
    Andon,
    Clone,
    Inspection,
    Operation,
    Persistence,
    RepositoryRules,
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
    run = Persistence.get_run!(run_id)
    {:ok, definition} = Definition.parse(run.factory_version.definition)

    operation = Persistence.latest_operation!(run_id)
    visited = Persistence.visited_stations(run_id)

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
       sandbox_name: run.sandbox_name,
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

    {:next_state, station, data, actions} =
      fail(data, station, data.completion.by, :commit_stopped)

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
      :ok -> finish_completion(data, station, completion)
      {:error, reason} -> fail(data, station, completion.by, reason)
    end
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        {:completing, station},
        %{completion: %{commit: %{ref: ref}} = completion} = data
      ) do
    fail(data, station, completion.by, {:commit_crashed, reason})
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
    with nil <- Persistence.waiting_inspection(data.operation_id),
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
    with %Andon{id: ^andon_id} = andon <- Persistence.open_andon(data.operation_id),
         {:ok, session} <- session_to_retry(data, how),
         {:ok, _} <- Persistence.retry_andon(andon, user, how, note) do
      # Whoever loads the Run now first waits for the Agent to have started.
      Runs.broadcast(data.run_id, :run_changed)
      feedback = Persistence.last_feedback(data.operation_id)
      message = session && {session, AgentInput.resume(data.definition, station, feedback, note)}
      {:keep_state, start_agent(data, station, name, message), [{:reply, from, :ok}]}
    else
      {:error, reason} -> {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
      _none_or_another -> {:keep_state_and_data, [{:reply, from, {:error, :stale_andon}}]}
    end
  end

  # Decided once, so a second request finds another Inspection or none.
  def handle_event({:call, from}, {:decide_inspection, user, id, decision}, station, data) do
    case Persistence.waiting_inspection(data.operation_id) do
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
    with :ok <- check_left_running(data),
         :ok <- check_saved(data),
         {:ok, run} <- Persistence.scrap_run(data.run_id) do
      stop_agent(data)
      # Stopping an Agent may fail, and it may still have waited for an earlier one.
      case check_left_running(%{data | agent: nil}) do
        :ok ->
          remove_workspace(data)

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
         {:ok, _} <- Persistence.request_changes(data.operation_id, decided) do
      Runs.broadcast(data.run_id, :run_changed)
      message = {session, AgentInput.request_changes(data.definition, station, feedback)}
      data = start_agent(data, station, Definition.agent(data.definition, station), message)
      {:keep_state, data, [{:reply, from, :ok}]}
    else
      true -> fail(data, station, {:caller, from}, :feedback_required)
      {:error, reason} -> fail(data, station, {:caller, from}, reason)
    end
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

  # On arrival, or when the Run's process has restarted.
  defp arrive(data, station, name) do
    operation = Persistence.get_operation!(data.operation_id)

    cond do
      Persistence.open_andon(data.operation_id) ->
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
  defp store_base_commit(data, %{base_commit: nil}) do
    head =
      cond do
        data.sandbox_name -> Clone.head(repo_dir(data), data.run_id)
        data.worktree_path -> Worktree.head(data.worktree_path)
        true -> :none
      end

    case head do
      {:ok, commit} ->
        Persistence.update_operation(data.operation_id, base_commit: commit)

      {:error, reason} ->
        Logger.error(
          "Could not tell where Operation #{data.operation_id} begins: #{inspect(reason)}"
        )

      :none ->
        :ok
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
    case Persistence.update_operation(data.operation_id, resume_count: operation.resume_count + 1) do
      {:ok, _} ->
        feedback = Persistence.last_feedback(data.operation_id)
        note = Persistence.last_note(data.operation_id)
        message = AgentInput.resume_interrupted(data.definition, station, feedback, note)
        start_agent(data, station, name, {operation.session_id, message})

      {:error, _reason} ->
        raise_andon(data, station, :interrupted)
        data
    end
  end

  # Starts an Agent and returns the data that holds it. `resume` is
  # `{session_id, message}`, or nil for a fresh session. Whatever goes wrong is an
  # Andon: a crash here would restart the Run's process into the same failure.
  defp start_agent(data, station, name, resume \\ nil) do
    with {:ok, provider} <- Inference.fetch_provider(),
         {:ok, request} <- build_request(data, station, name, provider, resume) do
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
    with {:ok, _} <- Persistence.update_operation(data.operation_id, Operation.agent_started()),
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
    if Definition.agent(data.definition, station) &&
         is_nil(Persistence.open_andon(data.operation_id)),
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
    case Persistence.insert_andon(andon, session(reason)) do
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

  defp session({:agent_exit, {:shutdown, :session_not_found}, _message}), do: :lost
  defp session(_reason), do: :kept

  defp session_to_retry(_data, :fresh), do: {:ok, nil}

  defp session_to_retry(data, :resume) do
    case Persistence.get_operation!(data.operation_id).session_id do
      nil -> {:error, :no_session}
      session_id -> {:ok, session_id}
    end
  end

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

  defp build_request(
         %{worktree_path: nil, sandbox_name: nil},
         _station,
         _name,
         _provider,
         _resume
       ),
       do: {:error, :no_worktree}

  defp build_request(data, station, name, provider, resume) do
    agent = data.definition.agents[name]

    with {:ok, spec} <- Inference.equip(data.definition.sandbox),
         {:ok, session_id, input} <-
           build_input(data, station, provider.describe_tools(agent.tools), resume),
         {:ok, token} <- Runs.issue_operation_token(data.operation_id) do
      {:ok,
       %Inference.Request{
         worktree_path: data.worktree_path || Clone.dir(),
         sandbox: spec && {data.sandbox_name, spec},
         input: input,
         resume: session_id,
         mcp_token: token,
         model: agent.model,
         tools: agent.tools
       }}
    end
  end

  # A resumed session already has everything but the message.
  defp build_input(_data, _station, _tools, {session_id, message}),
    do: {:ok, session_id, message}

  defp build_input(data, station, tools, nil) do
    operations = Runs.get_run!(data.run_id).operations
    rules = repository_rules(data)

    with {:ok, task} <- get_task(data),
         do:
           {:ok, nil, AgentInput.build(data.definition, station, task, operations, rules, tools)}
  end

  defp repository_rules(%{sandbox_name: nil} = data), do: RepositoryRules.read(data.worktree_path)

  defp repository_rules(data),
    do: RepositoryRules.read_commit(repo_dir(data), Worktree.branch(data.run_id))

  defp repo_dir(data), do: Projects.get_project!(data.project_id).repo_dir

  defp get_task(data) do
    project = Projects.get_project!(data.project_id)

    with {:error, :not_found} <- Tasks.get_task(project.task_dir, data.task_path),
         do: {:error, :task_not_found}
  end

  defp handle_agent_event({:session, session_id}, data) do
    Persistence.update_operation(data.operation_id, session_id: session_id)
    :keep_state_and_data
  end

  defp handle_agent_event({:result, result}, data) do
    # Of its whole session, so it replaces what the same session reported before.
    if result.cost_usd do
      earlier = Persistence.get_operation!(data.operation_id).earlier_cost_usd
      Persistence.update_operation(data.operation_id, cost_usd: earlier + result.cost_usd)
    end

    {:keep_state, put_in(data.agent.result, result)}
  end

  defp handle_agent_event({:activity, event}, data) do
    with %Activity{} = activity <- Activity.from_event(event, data.agent.redact),
         activity = %{activity | operation_id: data.operation_id},
         {:ok, activity} <- Persistence.insert_activity(activity) do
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
  # waits is told here.
  defp hold_for_inspection(data, station, name) do
    case Persistence.insert_inspection(data.operation_id) do
      {:ok, _} ->
        Runs.broadcast(data.run_id, :run_changed)
        Notifications.notify(data.run_id, station, {:inspection_waiting, name})

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp draft(data), do: Persistence.get_operation!(data.operation_id).draft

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

        if data.worktree_path || data.sandbox_name do
          commit = commit_work(data, station, operator, tree)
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

    case Persistence.complete_operation(data.run_id, data.operation_id, completion, final?) do
      {:ok, changes} ->
        if final?, do: remove_workspace(data)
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

  defp commit_work(data, station, operator, tree) do
    message = """
    Complete #{station} in Run #{data.run_id}

    Run: #{data.run_id}
    Station: #{station}
    Operator: #{operator_name(operator)}
    """

    if data.sandbox_name do
      repo_dir = repo_dir(data)
      Task.async(fn -> Clone.save(repo_dir, data.run_id, data.sandbox_name, message) end)
    else
      Task.async(fn ->
        with {:ok, _output} <-
               Worktree.commit(data.worktree_path, data.run_id, message, tree),
             do: :ok
      end)
    end
  end

  # Returns once git and its hooks have ended.
  defp cancel_commit(%{commit: commit}) do
    Command.cancel(commit.pid)
    Task.yield(commit, to_timeout(second: 10)) || Task.shutdown(commit, :brutal_kill)
  end

  defp operator_name({:agent, name}), do: name
  defp operator_name(user), do: user.email

  # The Run has already ended, so what cannot be removed is only logged.
  defp remove_workspace(%{sandbox_name: name} = data) when name != nil do
    with {:error, reason} <- Clone.remove(name) do
      Logger.error("Could not remove the sandbox of Run #{data.run_id}: #{inspect(reason)}")
    end
  end

  defp remove_workspace(%{worktree_path: nil}), do: :ok

  defp remove_workspace(data) do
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
      case Map.fetch!(data.definition.stations, station).next do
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
end
