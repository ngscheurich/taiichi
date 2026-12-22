defmodule Taiichi.Runs.RepositoryRules do
  @moduledoc """
  The rules a repository sets for Agents: `AGENTS.md` and `CLAUDE.md` at the
  root of a Run's worktree. An Agent may have edited them, so nothing about
  these files is trusted.
  """

  require Logger

  @files ["AGENTS.md", "CLAUDE.md"]

  @doc """
  Reads the rules in the worktree at `path`, as a list of `{file, body}`. A file
  that repeats the other, or only imports it, is left out. So is one that cannot
  be read or is a symlink out of the worktree, which is logged.
  """
  def read(path) do
    rules = Enum.flat_map(@files, &read_file(path, &1))

    rules
    |> Enum.uniq_by(fn {_file, body} -> body end)
    |> Enum.reject(fn {file, body} ->
      Enum.any?(rules, fn {other, _body} -> other != file and only_imports?(body, other) end)
    end)
  end

  defp read_file(path, file) do
    with {:ok, target} <- resolve(path, file),
         :ok <- check_regular(target),
         {:ok, body} <- File.read(target) do
      # The input is sent as JSON, which must be UTF-8.
      [{file, String.replace_invalid(body)}]
    else
      {:error, :enoent} ->
        []

      {:error, reason} ->
        Logger.warning("Leaving out the repository's rules in #{path}/#{file}: #{reason}")
        []
    end
  end

  defp resolve(path, file) do
    case Path.safe_relative(file, path) do
      {:ok, target} -> {:ok, Path.join(path, target)}
      :error -> {:error, :outside_worktree}
    end
  end

  # Opening a named pipe would block the Run's process. `resolve/2` has followed
  # every symlink it could read, so one that is left is not followed either.
  defp check_regular(target) do
    case File.lstat(target) do
      {:ok, %{type: :regular}} -> :ok
      {:ok, _stat} -> {:error, :not_a_regular_file}
      {:error, reason} -> {:error, reason}
    end
  end

  defp only_imports?(body, file), do: String.trim(body) in ["@#{file}", "@./#{file}"]
end
