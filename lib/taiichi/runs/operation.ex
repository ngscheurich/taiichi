defmodule Taiichi.Runs.Operation do
  @moduledoc """
  One entry into a Station during a Run. An Operation is open until it is completed,
  when `completed_at`, its Operator and (for several successors) its Disposition are
  set.
  """
  use Ecto.Schema

  schema "operations" do
    field :station, :string
    field :disposition, :string
    field :completed_at, :utc_datetime

    belongs_to :run, Taiichi.Runs.Run
    belongs_to :operator, Taiichi.Accounts.User
    has_one :artifact, Taiichi.Runs.Artifact

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
