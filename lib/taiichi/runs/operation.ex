defmodule Taiichi.Runs.Operation do
  @moduledoc """
  One entry into a Node during a Run. A Operation is open until it is completed,
  when `completed_at`, its Actor and (for several successors) its Outcome are
  set.
  """
  use Ecto.Schema

  schema "operations" do
    field :node, :string
    field :outcome, :string
    field :completed_at, :utc_datetime

    belongs_to :run, Taiichi.Runs.Run
    belongs_to :actor, Taiichi.Accounts.User
    has_one :artifact, Taiichi.Runs.Artifact

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
