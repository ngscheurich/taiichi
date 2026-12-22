defmodule Taiichi.Notifications do
  @moduledoc """
  Tells a person that a Run needs them, or that it completed, through the
  Notification provider. Phase 2 has only Slack and no registry, so it is fixed here.
  """

  require Logger

  alias Taiichi.{Repo, Tasks}
  alias Taiichi.Notifications.{Notification, Slack}
  alias Taiichi.Runs.Run

  @provider Slack

  @doc """
  Notifies of what happened to the Run at `station`. Call it once per event, after
  the event is persisted.

  It returns at once and never fails, whatever becomes of the notification: a
  process of its own reads the Project and the Task and sends it, once. A failure
  is only logged.
  """
  @spec notify(integer(), String.t(), Notification.event()) :: :ok
  def notify(run_id, station, event) do
    log_failure(run_id, station, fn ->
      if @provider.enabled?() do
        deliver = fn ->
          log_failure(run_id, station, fn -> deliver(run_id, station, event) end)
        end

        {:ok, _pid} = Task.Supervisor.start_child(__MODULE__.TaskSupervisor, deliver)
        :ok
      else
        :ok
      end
    end)
  end

  defp deliver(run_id, station, event) do
    run = Run |> Repo.get!(run_id) |> Repo.preload(:project)
    task = Tasks.get_task(run.project.task_dir, run.task_path)

    @provider.deliver(%Notification{
      event: event,
      run_id: run_id,
      station: station,
      project: run.project.name,
      task: Tasks.title(task, run.task_path)
    })
  end

  defp log_failure(run_id, station, fun) do
    with {:error, reason} <- attempt(fun) do
      Logger.error("Could not notify of Run #{run_id} at #{station}: #{reason}")
      :ok
    end
  end

  # What was raised, and its stacktrace, may hold a secret of the provider, such as
  # a URL that Req refuses. So only its kind is told, and nothing is left to crash.
  defp attempt(fun) do
    fun.()
  catch
    :error, %exception{} -> {:error, inspect(exception)}
    kind, _reason -> {:error, "unexpected #{kind}"}
  end
end
