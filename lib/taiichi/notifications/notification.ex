defmodule Taiichi.Notifications.Notification do
  @moduledoc """
  Something that happened to a Run, for a person to hear of. `project` and `task`
  are their name and title.
  """

  @enforce_keys [:event, :run_id, :station, :project, :task]
  defstruct @enforce_keys

  @typedoc """
  - `:arrived`: the Run arrived at a Station that a person performs.
  - `:inspection_waiting`: the work of the Agent with this name waits for an Inspection.
  - `:andon`: an Andon stopped the Run. The cause is without secrets, but may be
    long and quote the Agent.
  - `:completed`: the Run reached a Final Station.
  """
  @type event ::
          :arrived
          | {:inspection_waiting, agent :: String.t()}
          | {:andon, cause :: String.t()}
          | :completed

  @type t :: %__MODULE__{
          event: event(),
          run_id: integer(),
          station: String.t(),
          project: String.t(),
          task: String.t()
        }
end
