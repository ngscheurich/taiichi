defmodule Taiichi.Tasks.Task do
  @moduledoc """
  A Task as read from its provider. `path` identifies it, relative to the
  Project's Task directory. `title` and `description` are read on demand
  and never stored.
  """

  @enforce_keys [:path, :title]
  defstruct [:path, :title, description: ""]

  @type t :: %__MODULE__{path: String.t(), title: String.t(), description: String.t()}
end
