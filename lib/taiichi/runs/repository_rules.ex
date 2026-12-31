defmodule Taiichi.Runs.RepositoryRules do
  @moduledoc """
  The rules a repository sets for Agents: `AGENTS.md` and `CLAUDE.md` at the
  root of a Run's worktree or, for a sandboxed Run, of its branch. An Agent may have edited them, so nothing about
  these files is trusted.
  """

  require Logger

  alias Taiichi.Git

  @files ["AGENTS.md", "CLAUDE.md"]

  @max_links 5
  @max_bytes 1_000_000
  @timeout to_timeout(second: 30)

  @doc """
  Reads the rules in the worktree at `path`, as a list of `{file, body}`. A file
  that repeats the other, or only imports it, is left out. So is one that cannot
  be read or is a symlink out of the worktree, which is logged.
  """
  def read(path), do: @files |> Enum.flat_map(&read_file(path, &1)) |> without_repeats()

  @doc "As `read/1`, from what the commit or branch `commit` has in `repo_dir`."
  def read_commit(repo_dir, commit),
    do: @files |> Enum.flat_map(&read_blob(repo_dir, commit, &1)) |> without_repeats()

  defp without_repeats(rules) do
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

  defp read_blob(repo_dir, commit, file) do
    with {:ok, object} <- find_blob(repo_dir, commit, file, @max_links),
         {:ok, body, true} <- cat(repo_dir, object) do
      [{file, String.replace_invalid(body)}]
    else
      {:error, :enoent} ->
        []

      failure ->
        reason = with {:ok, _body, false} <- failure, do: :too_large
        Logger.warning("Leaving out the repository's rules in #{file}: #{inspect(reason)}")
        []
    end
  end

  defp find_blob(repo_dir, commit, file, links) do
    with {:ok, entry} <-
           Git.run(repo_dir, ["ls-tree", "--full-tree", commit, "--", ":(literal)" <> file]) do
      case String.split(entry) do
        [] ->
          {:error, :enoent}

        ["120000", "blob", object | _] when links > 0 ->
          follow(repo_dir, commit, file, object, links)

        ["100" <> _, "blob", object | _] ->
          {:ok, object}

        _directory_or_other ->
          {:error, :not_a_regular_file}
      end
    end
  end

  defp follow(repo_dir, commit, file, object, links) do
    with {:ok, target, true} <- cat(repo_dir, object),
         {:ok, target} <- inside(Path.dirname(file), target),
         do: find_blob(repo_dir, commit, target, links - 1)
  end

  defp inside(dir, target) do
    with :relative <- Path.type(target),
         {:ok, path} <- Path.safe_relative(Path.join(dir, target)) do
      {:ok, path}
    else
      _outside -> {:error, :outside_worktree}
    end
  end

  defp cat(repo_dir, object) do
    opts = [max_bytes: @max_bytes, timeout: @timeout, stderr_to_stdout: true]
    Git.run_limited(repo_dir, ["cat-file", "blob", object], opts)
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
