defmodule Taiichi.Runs.Supervision do
  @moduledoc """
  Supervises the Run processes' `DynamicSupervisor` (`Taiichi.Runs.Supervisor`)
  followed by a Task that rebuilds every active Run's process. With
  `:rest_for_one`, a restart of the `DynamicSupervisor`, which takes down every
  Run's process, also reruns the rebuild.

  The rebuild is off when the `:rebuild_runs` application setting is false, as
  in test, where the SQL sandbox is not checked out at boot.
  """
  use Supervisor

  def start_link(arg), do: Supervisor.start_link(__MODULE__, arg, name: __MODULE__)

  @impl true
  def init(_arg) do
    children = [
      {DynamicSupervisor, name: Taiichi.Runs.Supervisor, strategy: :one_for_one},
      Supervisor.child_spec({Task, &rebuild_runs/0}, id: :rebuild_runs, restart: :transient)
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp rebuild_runs do
    if Application.get_env(:taiichi, :rebuild_runs, true), do: Taiichi.Runs.rebuild_runs()
  end
end
