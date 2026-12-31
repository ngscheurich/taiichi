defmodule Taiichi.Git do
  @moduledoc """
  Runs the `git` command line, through `Taiichi.Command`: nothing can answer git, nor
  a hook or a signing program it runs. `Taiichi.Command.cancel/1` stops it.
  """

  alias Taiichi.Command

  # The first three are set when Taiichi itself is started from a git hook; they
  # would redirect every command to that hook's repository. The others would have
  # something ask on a terminal.
  @env [
    {"GIT_DIR", nil},
    {"GIT_INDEX_FILE", nil},
    {"GIT_WORK_TREE", nil},
    {"GPG_TTY", nil},
    {"GIT_TERMINAL_PROMPT", "0"}
  ]

  @timeout to_timeout(minute: 5)

  @doc """
  Runs git with `args` in `dir`. Returns `{:ok, output}`, trimmed, or
  `{:error, {:git, output}}` when git exits with an error or takes longer than
  `:timeout` milliseconds, by default five minutes.
  """
  def run(dir, args, opts \\ []) do
    opts = [max_bytes: :infinity, stderr_to_stdout: true, timeout: opts[:timeout] || @timeout]
    with {:ok, output, true} <- run_limited(dir, args, opts), do: {:ok, String.trim(output)}
  end

  @doc """
  Runs git with `args` in `dir`, for output that may be endless or a command that
  may hang. Returns `{:ok, output, complete?}` with at most `:max_bytes` of its output
  as it is: git is stopped at that point. Returns `{:error, {:git, output}}` when it
  exits with an error or takes longer than `:timeout` milliseconds.

  `:env` is a list of `{name, value}`. What git says on stderr goes to the output with
  `:stderr_to_stdout`, or to the file `:stderr`, from which an error then tells it.
  """
  def run_limited(dir, args, opts) do
    stderr = if opts[:stderr_to_stdout], do: :merge, else: opts[:stderr]

    limits =
      Keyword.take(opts, [:max_bytes, :timeout]) ++
        [env: @env ++ Keyword.get(opts, :env, []), stderr: stderr]

    with {:error, failure} <- Command.run("git", ["-C", dir | args], limits),
         do: {:error, {:git, failure |> describe() |> with_stderr(opts[:stderr])}}
  end

  defp describe(:canceled), do: "git was stopped."

  defp describe({:timeout, output}),
    do: String.trim("git took too long and was stopped.\n\n" <> output)

  defp describe({:exit, status, output}) do
    case String.trim(output) do
      "" -> "git ended with status #{status}."
      output -> output
    end
  end

  defp with_stderr(output, nil), do: output

  defp with_stderr(output, file) do
    case File.read(file) do
      {:ok, stderr} when stderr != "" -> stderr |> String.replace_invalid() |> String.trim()
      _nothing -> output
    end
  end
end
