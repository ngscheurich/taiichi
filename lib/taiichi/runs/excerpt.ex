defmodule Taiichi.Runs.Excerpt do
  @moduledoc """
  Limits how much text from an Agent or its provider is stored. An Agent that
  writes a file, for one, sends all of it.
  """

  # Characters to keep.
  @max_length 10_000

  @doc "Returns `text`, cut when long, with a last line that says how much is missing."
  def cut(text) do
    case String.split_at(text, @max_length) do
      {text, ""} -> text
      {kept, rest} -> kept <> "\n[#{String.length(rest)} more characters not kept]"
    end
  end
end
