defmodule Taiichi.Runs.Activity do
  @moduledoc """
  One thing an Agent did during an Operation, for people to follow: a message, a
  tool call, or the denial of one. `tool` names the tool, and is nil for a
  message. `body` is the message, the tool's input as JSON, or why it was denied,
  cut when long.

  It comes from the Agent, so it may contain anything: show it as plain text.
  """
  use Ecto.Schema

  # Characters of a body to keep. An Agent that writes a file sends all of it.
  @max_length 10_000

  schema "activities" do
    field :kind, Ecto.Enum, values: [:message, :tool_call, :denied]
    field :tool, :string
    field :body, :string

    belongs_to :operation, Taiichi.Runs.Operation

    timestamps(type: :utc_datetime, updated_at: false)
  end

  @doc """
  Builds the Activity for what an Inference provider reported, or returns nil
  for a tool's result, which is not kept. `redact` removes secrets from a string.
  """
  def from_event({:message, text}, redact), do: build(:message, nil, text, redact)

  def from_event({:tool_call, %{name: name, input: input}}, redact),
    do: build(:tool_call, name, Jason.encode!(input, pretty: true), redact)

  def from_event({:denied, %{name: name, message: message}}, redact),
    do: build(:denied, name, message || "", redact)

  def from_event({:tool_result, _result}, _redact), do: nil

  defp build(kind, tool, body, redact) do
    %__MODULE__{kind: kind, tool: tool && redact.(tool), body: body |> redact.() |> cut()}
  end

  defp cut(body) do
    case String.split_at(body, @max_length) do
      {body, ""} -> body
      {kept, rest} -> kept <> "\n[#{String.length(rest)} more characters not kept]"
    end
  end
end
