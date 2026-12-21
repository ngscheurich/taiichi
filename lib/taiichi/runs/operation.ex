defmodule Taiichi.Runs.Operation do
  @moduledoc """
  One entry into a Station during a Run. An Operation is open until it is completed,
  when `completed_at`, its Operator and (for several successors) its Disposition are
  set.

  `draft` is the Artifact (Markdown) an Agent has submitted so far; it becomes an
  Artifact only on completion. `token_hash` identifies the one token that may
  submit it.

  The Operator is a person (`operator`) or an Agent (`operator_agent`, its name).
  `agent_started_at` is set just before an Agent is first started on the
  Operation and never cleared, so on an open Operation it says that one was
  started, not that one is running. `session_id` and `cost_usd` are the Agent's,
  as its provider reported them.
  """
  use Ecto.Schema

  schema "operations" do
    field :station, :string
    field :disposition, :string
    field :completed_at, :utc_datetime
    field :draft, :string
    field :token_hash, :binary, redact: true
    field :operator_agent, :string
    field :agent_started_at, :utc_datetime
    field :session_id, :string
    field :cost_usd, :float

    belongs_to :run, Taiichi.Runs.Run
    belongs_to :operator, Taiichi.Accounts.User
    has_one :artifact, Taiichi.Runs.Artifact

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "The Agent's name or the person's email address; nil while open. Needs `operator` preloaded."
  def operator_name(%__MODULE__{operator_agent: name}) when is_binary(name), do: name
  def operator_name(%__MODULE__{operator: %{email: email}}), do: email
  def operator_name(%__MODULE__{}), do: nil
end
