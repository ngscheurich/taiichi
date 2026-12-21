defmodule Taiichi.Runs.Server do
  @moduledoc """
  The process for one active Run, registered in `Taiichi.Runs.Registry` by Run
  id and supervised by `Taiichi.Runs.Supervisor`.

  A `:gen_statem` whose state is the current Station's name, so each transition
  to a new Operation is a state change. It loads everything from the database in
  `init/1`, so a restart (or a rebuild) needs only the Run id. Every
  transition must be persisted before it is acknowledged.

  Arriving at an agent Station starts its Agent through the Inference provider,
  as a linked process. The Agent's clean exit completes the Operation with its
  draft, unless the Station asks for an Inspection. Any other end leaves the
  Operation open for a person. A Run's process that restarts does not start an
  Agent for an Operation that already had one.
  """
  @behaviour :gen_statem

  # Queued on every arrival at a Station, ahead of any other event.
  @start_agent {:next_event, :internal, :start_agent}

  import Ecto.Query

  require Logger

  alias Taiichi.Factories.Definition
  alias Ecto.Multi
  alias Taiichi.{Inference, Projects, Repo, Runs, Tasks}
  alias Taiichi.Runs.{Activity, AgentInput, Artifact, Operation, RepositoryRules, Run, Worktree}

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
       agent: nil
     }, [@start_agent]}
  end

  @impl true
  def handle_event(:internal, :start_agent, station, data) do
    case Definition.agent(data.definition, station) do
      nil -> :keep_state_and_data
      name -> start_agent(data, station, name)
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
    case complete(data, station, operator, params) do
      {:ok, next, transition} -> reply(transition, {:reply, from, {:ok, next}})
      {:error, reason} -> {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event(:info, {:inference, pid, event}, _station, %{agent: %{pid: pid}} = data) do
    handle_agent_event(event, data)
  end

  def handle_event(:info, {:EXIT, pid, reason}, station, %{agent: %{pid: pid} = agent} = data) do
    data = %{data | agent: nil}

    with :ok <- check_finished(reason, agent.result),
         false <- Definition.inspection_required?(data.definition, station),
         {:ok, _next, transition} <- complete_with_draft(data, station, agent.name) do
      transition
    else
      # The draft waits for an Inspection.
      true ->
        Runs.broadcast(data.run_id, :run_changed)
        {:keep_state, data}

      {:error, reason} ->
        log_stopped(data, station, agent.name, reason)
        Runs.broadcast(data.run_id, :run_changed)
        {:keep_state, data}
    end
  end

  # The end of a port (from running git) and anything from an earlier Agent.
  def handle_event(:info, _message, _station, _data), do: :keep_state_and_data

  def handle_event({:call, from}, :scrap, _station, data) do
    scrap = fn ->
      Run |> Repo.get!(data.run_id) |> Ecto.Changeset.change(status: :scrapped) |> Repo.update()
    end

    case persist(scrap) do
      {:ok, run} ->
        stop_agent(data)
        remove_worktree(data)
        Runs.broadcast(data.run_id, :run_changed)
        {:stop_and_reply, :normal, [{:reply, from, {:ok, run}}]}

      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  # Whatever goes wrong is only logged: a crash here would restart the Run's
  # process into the same failure.
  defp start_agent(data, station, name) do
    with :ok <- check_not_started(data),
         {:ok, provider} <- Inference.fetch_provider(),
         {:ok, request} <- build_request(data, station, name),
         {:ok, _} <- store_on_operation(data, agent_started_at: DateTime.utc_now(:second)),
         {:ok, pid} <- provider.start_link(request) do
      # A function, so that a crash report of this state does not show the token.
      redact = &String.replace(&1, request.mcp_token, "[MCP token]")

      {:keep_state,
       %{data | agent: %{pid: pid, provider: provider, name: name, result: nil, redact: redact}}}
    else
      {:error, reason} ->
        log_stopped(data, station, name, reason)
        :keep_state_and_data
    end
  catch
    kind, reason ->
      log_stopped(data, station, name, Exception.format(kind, reason, __STACKTRACE__))
      :keep_state_and_data
  end

  # After a restart, the Operation may already have had an Agent. Starting
  # another could repeat work, so that is left to a person.
  defp check_not_started(data) do
    if Repo.get!(Operation, data.operation_id).agent_started_at,
      do: {:error, :already_started},
      else: :ok
  end

  defp stop_agent(%{agent: nil}), do: :ok

  defp stop_agent(%{agent: %{pid: pid, provider: provider}} = data) do
    provider.stop(pid)
  catch
    kind, reason ->
      Logger.error(
        "Killing the Agent of Run #{data.run_id}, which could not be stopped: " <>
          Exception.format(kind, reason, __STACKTRACE__)
      )

      Process.exit(pid, :kill)
  end

  defp build_request(%{worktree_path: nil}, _station, _name), do: {:error, :no_worktree}

  defp build_request(data, station, name) do
    agent = data.definition.agents[name]
    operations = Runs.get_run!(data.run_id).operations
    rules = RepositoryRules.read(data.worktree_path)

    with {:ok, task} <- get_task(data),
         {:ok, token} <- Runs.issue_operation_token(data.operation_id) do
      {:ok,
       %Inference.Request{
         worktree_path: data.worktree_path,
         input: AgentInput.build(data.definition, station, task, operations, rules),
         mcp_token: token,
         model: agent.model,
         tools: agent.tools
       }}
    end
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
    if result.cost_usd, do: store_on_operation(data, cost_usd: result.cost_usd)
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

  defp check_finished(:normal, %{error?: false}), do: :ok
  defp check_finished(:normal, nil), do: {:error, :no_result}
  defp check_finished(:normal, result), do: {:error, {:agent_error, result.message}}
  defp check_finished(reason, _result), do: {:error, {:agent_exit, reason}}

  defp complete_with_draft(data, station, name) do
    draft = Repo.get!(Operation, data.operation_id).draft
    complete(data, station, {:agent, name}, %{"artifact" => draft})
  end

  # The Operation stays open and the Run active, for a person to complete or scrap.
  defp log_stopped(data, station, name, reason) do
    Logger.error(
      "Agent #{name} did not complete #{station} in Run #{data.run_id} " <>
        "(Operation #{data.operation_id}): " <>
        if(is_binary(reason), do: reason, else: inspect(reason))
    )
  end

  defp store_on_operation(data, changes) do
    persist(fn ->
      {:ok,
       Repo.update_all(from(o in Operation, where: o.id == ^data.operation_id), set: changes)}
    end)
  end

  # Completes the open Operation as `operator`: a `%User{}` or `{:agent, name}`.
  # Returns the Station that follows and the `:gen_statem` transition to it.
  defp complete(data, station, operator, params) do
    with {:ok, next, disposition} <- next_station(data, station, params),
         :ok <- commit_worktree(data, station, operator),
         final? = Definition.final?(data.definition, next),
         {:ok, %{next_operation: operation}} <-
           persist_completion(data, operator, params, {disposition, next}, final?) do
      if final?, do: remove_worktree(data)
      Runs.broadcast(data.run_id, :run_changed)

      if final? do
        {:ok, next, {:stop, :normal}}
      else
        data = %{data | operation_id: operation.id, visited: MapSet.put(data.visited, next)}
        {:ok, next, {:next_state, next, data, [@start_agent]}}
      end
    end
  end

  defp reply({:stop, reason}, reply), do: {:stop_and_reply, reason, [reply]}

  defp reply({:next_state, next, data, actions}, reply),
    do: {:next_state, next, data, [reply | actions]}

  defp commit_worktree(%{worktree_path: nil}, _station, _operator), do: :ok

  defp commit_worktree(data, station, operator) do
    message = """
    Complete #{station} in Run #{data.run_id}

    Run: #{data.run_id}
    Station: #{station}
    Operator: #{operator_name(operator)}
    """

    with {:ok, _output} <- Worktree.commit(data.worktree_path, message), do: :ok
  end

  defp operator_name({:agent, name}), do: name
  defp operator_name(user), do: user.email

  defp operator_fields({:agent, name}), do: [operator_agent: name]
  defp operator_fields(user), do: [operator_id: user.id]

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
  defp persist_completion(data, operator, params, {disposition, next}, final?) do
    now = DateTime.utc_now(:second)
    completed = [completed_at: now] ++ operator_fields(operator)

    Multi.new()
    |> Multi.update_all(:operation, from(v in Operation, where: v.id == ^data.operation_id),
      set: [disposition: disposition] ++ completed
    )
    |> insert_artifact(data.operation_id, params["artifact"])
    |> Multi.insert(
      :next_operation,
      struct!(%Operation{run_id: data.run_id, station: next}, if(final?, do: completed, else: []))
    )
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
