defmodule Taiichi.Runs.Run do
  @moduledoc """
  One pass of a Task through one Routing Revision. `status` is `:active`,
  `:completed` or `:scrapped`. The Task is stored only as its path; its
  title and description are read on demand.
  """
  use Ecto.Schema

  schema "runs" do
    field :task_path, :string
    field :status, Ecto.Enum, values: [:active, :completed, :scrapped], default: :active

    belongs_to :project, Taiichi.Projects.Project
    belongs_to :routing_revision, Taiichi.Factories.RoutingRevision
    has_many :operations, Taiichi.Runs.Operation, preload_order: [asc: :id]

    timestamps(type: :utc_datetime)
  end
end
