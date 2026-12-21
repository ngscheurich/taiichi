defmodule Taiichi.Runs.Inspection do
  @moduledoc """
  A hold on an Operation, for a person to look at what its Agent did. An
  Operation has one Inspection for each time its Agent finished, so with the
  drafts and the feedback in them they are also the history of the Operation.

  `draft` is the Artifact as the Agent left it, or nil when it submitted none.
  It never changes, so it is what the person sees and what they approve. An edited
  Artifact is stored as the Operation's Artifact, and `edited` is then true.

  An Inspection waits until the `inspector` decides (`decided_at`, `outcome`) or
  its Run is scrapped. `feedback` comes with `:changes_requested`.
  """
  use Ecto.Schema

  schema "inspections" do
    field :draft, :string
    field :outcome, Ecto.Enum, values: [:approved, :changes_requested, :taken_over]
    field :feedback, :string
    field :edited, :boolean, default: false
    field :decided_at, :utc_datetime

    belongs_to :operation, Taiichi.Runs.Operation
    belongs_to :inspector, Taiichi.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
