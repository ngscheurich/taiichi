defmodule Taiichi.Runs.AgentInput do
  @moduledoc "Writes the Markdown an Agent receives when it starts an Operation."

  alias Taiichi.Factories.Definition
  alias Taiichi.Runs.Operation
  alias Taiichi.Tasks.Task

  @doc """
  The input for the Agent named by `station`, working on `task`. `operations`
  are the Run's so far, oldest first, with Operator, Artifact and Inspections
  preloaded. The last is the open one: its Inspections are new to this session.
  `rules` are the repository's, from `Taiichi.Runs.RepositoryRules.read/1`, and `tools`
  is what the Agent's tools allow, from its Inference provider.
  """
  def build(%Definition{} = definition, station, %Task{} = task, operations, rules, tools) do
    %{agent: name, description: station_description} = Map.fetch!(definition.stations, station)
    agent = definition.agents[name]

    [
      "You are the Agent `#{name}`, working at the Station `#{station}`.",
      agent.description,
      section("Instructions", agent.prompt),
      section("This Station", station_description),
      section("Your Artifact", artifact_instructions(definition, station)),
      section("Your tools", tools),
      repository_rules(rules),
      "# Task\n\n# #{task.title}\n\n#{task.description}"
      | artifacts(operations) ++ requested_changes(List.last(operations))
    ]
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  @doc """
  The message that resumes the session of an Agent whose work a person inspected
  and wants changed, with their `feedback`.
  """
  def request_changes(%Definition{} = definition, station, feedback) do
    [
      "A person inspected your work at the Station `#{station}` and requests changes. " <>
        "Make them, then finish again. The Artifact you submitted is kept, so submit " <>
        "the whole of it again if it changes.",
      section("Their feedback", feedback),
      section("Your Artifact", artifact_instructions(definition, station))
    ]
    |> Enum.join("\n\n")
  end

  @doc """
  The message that resumes the session of an Agent after an Andon, with the
  person's `note`. `feedback` is from the last Inspection of this Operation, whose
  message the Agent may never have read. Either may be nil.
  """
  def resume(%Definition{} = definition, station, feedback, note) do
    [
      "You stopped before your work at the Station `#{station}` was complete. " <>
        "Continue where you left off.",
      last_feedback(feedback),
      section("A note from a person", note),
      section("Your Artifact", artifact_instructions(definition, station))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  @doc """
  The message that resumes the session of an Agent that a restart of Taiichi
  interrupted. `feedback` is from the last Inspection and `note` from the last retry,
  or nil: the restart may have come before the Agent read them.
  """
  def resume_interrupted(%Definition{} = definition, station, feedback, note) do
    [
      "Taiichi restarted and interrupted your work at the Station `#{station}`. " <>
        "Your worktree is as you left it, but a command that was running was cut off. " <>
        "Check its state, then continue where you left off.",
      last_feedback(feedback),
      section("The last note from a person, which you may have seen", note),
      section("Your Artifact", artifact_instructions(definition, station))
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp artifact_instructions(definition, station) do
    rule =
      if Definition.artifact_required?(definition, station),
        do: "This Station requires an Artifact.",
        else: "This Station may produce an Artifact, for later Stations to read."

    "#{rule} Submit it with the `submit_artifact` tool before you finish. " <>
      "Only what you submit is kept; your final message is not."
  end

  defp repository_rules(rules) do
    for {file, body} <- rules, do: section("The repository's rules, from `#{file}`", body)
  end

  defp artifacts(operations) do
    for %{artifact: %{body: body}} = operation <- operations do
      disposition = if operation.disposition, do: ", Disposition `#{operation.disposition}`"

      section(
        "Artifact from `#{operation.station}`, by #{Operation.operator_name(operation)}#{disposition}",
        body
      )
    end
  end

  # Only a fresh retry finds any: an earlier session did this work.
  defp requested_changes(operation) do
    for {%{outcome: :changes_requested} = inspection, n} <-
          Enum.with_index(operation.inspections, 1) do
      [
        section("Draft #{n} of your Artifact, by an earlier session", inspection.draft),
        section("What a person wants changed after draft #{n}", inspection.feedback)
      ]
    end
  end

  defp last_feedback(feedback) do
    section(
      "The last changes a person requested after inspecting your work, which you may have seen",
      feedback
    )
  end

  defp section(_title, nil), do: nil
  defp section(title, body), do: "# #{title}\n\n#{body}"
end
