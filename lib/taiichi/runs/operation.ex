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
  last wrote it. With both, it has either an open Andon or a waiting Inspection.
  `base_commit` is the worktree's `HEAD` from before its Agent first started, or nil
  when git could not tell. `session_id` is the Agent's, as its provider reported it.
  `cost_usd` adds up its sessions, and `earlier_cost_usd` those before the current one. `resume_count` is how often a restart has resumed the Agent since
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
    field :earlier_cost_usd, :float, default: 0.0
    field :resume_count, :integer, default: 0
    field :base_commit, :string

    belongs_to :run, Taiichi.Runs.Run
    belongs_to :operator, Taiichi.Accounts.User
    has_one :artifact, Taiichi.Runs.Artifact
    has_many :andons, Taiichi.Runs.Andon, preload_order: [asc: :id]
    has_many :inspections, Taiichi.Runs.Inspection, preload_order: [asc: :id]

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc "The changes to an Operation as its Agent starts, or resumes, at `now`."
  def agent_started(now \\ DateTime.utc_now(:second)),
    do: [agent_started_at: now, agent_ended_at: nil]

  @doc "As `agent_started/1`, when a person asked for it. Restarts are counted from there."
  def agent_started_by_person(now \\ DateTime.utc_now(:second)),
    do: agent_started(now) ++ [resume_count: 0]

  @doc """
  The changes to an Operation once its Agent has ended. Whatever is left of the
  Agent can then no longer submit anything.
  """
  def agent_ended(now \\ DateTime.utc_now(:second)), do: [agent_ended_at: now, token_hash: nil]

  @doc """
  The changes to an Operation whose Agent starts over in a new session. It does not
  know the earlier one's draft, which could otherwise pass for its own.
  """
  def fresh_session(%__MODULE__{cost_usd: cost}),
    do: [session_id: nil, draft: nil, earlier_cost_usd: cost || 0.0]

  @doc "The Operation's open Andon, or nil. Needs `andons` preloaded, and an active Run."
  def open_andon(%__MODULE__{completed_at: nil, andons: andons}),
    do: Enum.find(andons, &is_nil(&1.retried_at))

  def open_andon(%__MODULE__{}), do: nil

  @doc "The Inspection the Operation waits for, or nil. Needs `inspections` preloaded, and an active Run."
  def waiting_inspection(%__MODULE__{completed_at: nil, inspections: inspections}),
    do: Enum.find(inspections, &is_nil(&1.decided_at))

  def waiting_inspection(%__MODULE__{}), do: nil

  @doc "The Agent's name or the person's email address; nil while open. Needs `operator` preloaded."
  def operator_name(%__MODULE__{operator_agent: name}) when is_binary(name), do: name
  def operator_name(%__MODULE__{operator: %{email: email}}), do: email
  def operator_name(%__MODULE__{}), do: nil
end
