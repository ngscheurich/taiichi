defmodule Taiichi.Runs.Operation do
  @moduledoc """
  One entry into a Station during a Run. An Operation is open until it is completed,
  when `completed_at`, its Operator and (for several successors) its Disposition are
  set.

  `draft` is the Artifact (Markdown) an Agent has submitted so far; it becomes an
  Artifact only on completion. `token_hash` identifies the one token that may
  submit it.

  The Operator is a person (`operator`) or an Agent (`operator_agent`, its name).
  `agent_started_at` is set just before an Agent is started or retried on the
  Operation, and `agent_ended_at` once Taiichi has handled its end. An open
  Operation with the first but not the second had an Agent at work when Taiichi
  last wrote it. With both, it has an open Andon or its Agent finished and waits
  for an Inspection. `session_id` and `cost_usd` are the Agent's, as its provider
  reported them. `resume_count` is how often a restart has resumed the Agent since
  it was started or a person retried it.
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
    field :agent_ended_at, :utc_datetime
    field :session_id, :string
    field :cost_usd, :float
    field :resume_count, :integer, default: 0

    belongs_to :run, Taiichi.Runs.Run
    belongs_to :operator, Taiichi.Accounts.User
    has_one :artifact, Taiichi.Runs.Artifact
    has_many :andons, Taiichi.Runs.Andon, preload_order: [asc: :id]

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "The Operation's open Andon, or nil. Needs `andons` preloaded, and an active Run."
  def open_andon(%__MODULE__{completed_at: nil, andons: andons}),
    do: Enum.find(andons, &is_nil(&1.retried_at))

  def open_andon(%__MODULE__{}), do: nil

  @doc "The Agent's name or the person's email address; nil while open. Needs `operator` preloaded."
  def operator_name(%__MODULE__{operator_agent: name}) when is_binary(name), do: name
  def operator_name(%__MODULE__{operator: %{email: email}}), do: email
  def operator_name(%__MODULE__{}), do: nil
end
