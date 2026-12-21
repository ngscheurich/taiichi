defmodule Taiichi.Git do
  @moduledoc "Runs the `git` command line."

  # Set when Taiichi itself is started from a git hook; they would redirect
  # every command to that hook's repository.
  @unset [{"GIT_DIR", nil}, {"GIT_INDEX_FILE", nil}, {"GIT_WORK_TREE", nil}]

  @doc """
  Runs git with `args` in `dir`. Returns `{:ok, output}`, trimmed, or
  `{:error, {:git, output}}` when git exits with an error.
  """
  def run(dir, args) do
    case System.cmd("git", ["-C", dir | args], stderr_to_stdout: true, env: @unset) do
      {output, 0} -> {:ok, String.trim(output)}
      {output, _status} -> {:error, {:git, String.trim(output)}}
    end
  end
end
