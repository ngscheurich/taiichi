defmodule Taiichi.Runs.Andon do
  @moduledoc """
  A stop of a Run because the Agent of its open Operation could not complete it.
  An Operation has one Andon for each time its Agent stopped.

  An Andon is open until its Agent is retried (`retried_at`, by `retried_by`, with
  their `note`), its Operation completes or its Run is scrapped. `stopped_by` is the
  person who pressed Stop, or nil when the Agent stopped by itself.

  `cause` may quote the Agent or its provider, so show it as plain text.
  """
  use Ecto.Schema

  alias Taiichi.Runs.{Clone, Excerpt, Worktree}

  schema "andons" do
    field :cause, :string
    field :retried_at, :utc_datetime
    field :note, :string

    belongs_to :operation, Taiichi.Runs.Operation
    belongs_to :stopped_by, Taiichi.Accounts.User
    belongs_to :retried_by, Taiichi.Accounts.User

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Puts the reason an Agent stopped into words. `provider` describes its own
  failures, and is nil when none was found. `redact` removes secrets from a string.
  """
  def cause(reason, provider, redact) do
    # Redacted before it is cut, so that no part of a secret is left.
    reason |> describe(provider) |> String.replace_invalid() |> redact.() |> Excerpt.cut()
  end

  defp describe({:stopped, user}, _provider), do: "Stopped by #{user.email}."

  defp describe(:interrupted, _provider),
    do: "Taiichi, or this Run's process, restarted while the Agent was working."

  defp describe(:interrupted_without_session, _provider) do
    "Taiichi, or this Run's process, restarted before the Agent had reported its session, " <>
      "so there is none to resume."
  end

  defp describe({:interrupted_again, count}, _provider) do
    "Taiichi, or this Run's process, keeps restarting while the Agent works. " <>
      "It was resumed #{count} times and is not resumed again."
  end

  defp describe(:no_inference_provider, _provider), do: "No Inference provider is configured."
  defp describe(:no_worktree, _provider), do: "This Run has no worktree for an Agent to work in."

  defp describe(:no_agents_in_sandbox, _provider) do
    "This Factory has a `sandbox` section, and Taiichi cannot run Agents in a sandbox yet. " <>
      "Remove the section to run them on this machine, and start a new Run."
  end

  defp describe(:task_not_found, _provider),
    do: "The Task's file is missing from the Task directory, so the Agent could not start."

  defp describe(:station_artifact_required, _provider),
    do: "The Agent finished without submitting the Artifact this Station requires."

  defp describe(:no_result, _provider), do: "The Agent ended without reporting a result."

  defp describe({:agent_error, message}, _provider),
    do: with_detail("The Agent reported an error.", message)

  defp describe({:git, output}, _provider), do: not_committed(output)

  defp describe({:clone, reason}, _provider) do
    with_detail(
      "The Agent finished, but its work could not be brought out of the sandbox.",
      Clone.describe_failure(reason)
    )
  end

  defp describe(:commit_stopped, _provider),
    do: not_committed("The commit was stopped, to scrap the Run.")

  defp describe({:commit_crashed, reason}, _provider),
    do: not_committed("Committing crashed: #{term(reason)}")

  defp describe({:off_branch, branch, commit}, _provider),
    do: not_committed(Worktree.describe_off_branch(branch, commit))

  defp describe({:raised, exception}, _provider),
    do: with_detail("The Agent could not start.", exception)

  defp describe({:not_started, reason}, provider),
    do: with_detail("The Agent could not start.", provider.describe_failure(reason))

  # The Agent may also have said what went wrong before it failed.
  defp describe({:agent_exit, reason, message}, provider),
    do: reason |> describe_exit(provider) |> with_detail(message)

  defp describe(reason, _provider),
    do: with_detail("The Agent finished, but its Operation could not be completed.", term(reason))

  defp not_committed(detail),
    do: with_detail("The Agent finished, but its worktree could not be committed.", detail)

  defp describe_exit({:shutdown, reason}, provider), do: provider.describe_failure(reason)
  defp describe_exit(reason, _provider), do: "The Agent's process crashed: #{term(reason)}"

  # Never shortened: that could cut a secret in two, which would then not be redacted.
  defp term(reason), do: inspect(reason, limit: :infinity, printable_limit: :infinity)

  defp with_detail(text, detail) when detail in [nil, ""], do: text
  defp with_detail(text, detail), do: "#{text}\n\n#{detail}"
end
