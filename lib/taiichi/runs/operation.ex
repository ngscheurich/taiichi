defmodule Taiichi.Runs.Operation do
  @moduledoc """
  One entry into a Station during a Run. An Operation is open until it is completed,
  when `completed_at`, its Operator and (for several successors) its Disposition are
  set.

  `draft` is the Artifact (Markdown) an Agent has submitted so far; it becomes an
  Artifact only on completion. `token_hash` identifies the one token that may
  submit it.
  """
  use Ecto.Schema

  schema "operations" do
    field :station, :string
    field :disposition, :string
    field :completed_at, :utc_datetime
    field :draft, :string
    field :token_hash, :binary, redact: true

    belongs_to :run, Taiichi.Runs.Run
    belongs_to :operator, Taiichi.Accounts.User
    has_one :artifact, Taiichi.Runs.Artifact

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
