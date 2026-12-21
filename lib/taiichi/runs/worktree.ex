defmodule Taiichi.Runs.Worktree do
  @moduledoc """
  The git worktree a Run works in, on its own branch of the Project's
  `repo_dir`. Worktrees live under the `:worktree_root` application setting,
  by default `worktrees` in Taiichi's user data directory.
  """

  alias Taiichi.Git

  # Enough for a person to read, and little enough for a page to show.
  @max_diff_bytes 200_000
  @diff_timeout to_timeout(second: 30)

  def path(run_id), do: Path.join(root(), "run-#{run_id}")

  def branch(run_id), do: "taiichi/run-#{run_id}"

  @doc "Creates the Run's worktree and branch from the current `HEAD` of `repo_dir`."
  def create(repo_dir, run_id) do
    Git.run(repo_dir, ["worktree", "add", "-b", branch(run_id), path(run_id), "HEAD"])
  end

  @doc """
  Commits everything in the worktree at `path`. The commit may be empty, so
  every Operation has one. The repository's hooks may take their time: each of git's
  steps has as long as the `:commit_timeout` application setting says, in
  milliseconds, or five minutes. `Taiichi.Git.cancel/1` ends it early.
  """
  def commit(path, message) do
    opts = [timeout: Application.get_env(:taiichi, :commit_timeout)]

    with {:ok, _} <- Git.run(path, ["add", "--all"], opts) do
      Git.run(path, ["commit", "--quiet", "--allow-empty", "--message", message], opts)
    end
  end

  @doc "The commit that is the worktree's `HEAD`."
  def head(path), do: Git.run(path, ["rev-parse", "--verify", "HEAD^{commit}"])

  @doc """
  What `commit/2` would now store that commit `base` does not have, as a summary for
  each file and a patch: commits made since, uncommitted changes and untracked files.

  Neither the worktree, its index nor its repository changes: git stages everything in
  a copy of the index and writes to a directory that is removed afterwards.

  Returns `{:ok, %{text: text, cut?: cut?}}`, or `{:error, {:git, output}}`. An Agent
  wrote what is in it, so never show `text` as anything but plain text. It is valid
  UTF-8, with a replacement character for other bytes and for characters that
  would hide or reorder text. `cut?` says that it stops at `:max_bytes`.
  """
  def diff(path, base, opts \\ []) do
    max = Keyword.get(opts, :max_bytes, @max_diff_bytes)
    # On the worktree's own disk, as it can grow as large as the changes.
    temporary = Path.join(Path.dirname(path), ".diff-#{Ecto.UUID.generate()}")

    try do
      with {:ok, env} <- copy_index(path, temporary),
           limits = [env: env, timeout: @diff_timeout],
           {:ok, _warnings, true} <-
             Git.run_limited(
               path,
               git_options() ++ ["add", "--all"],
               [max_bytes: 1_000_000, stderr_to_stdout: true] ++ limits
             ),
           {:ok, output, complete?} <-
             Git.run_limited(path, git_options() ++ diff_args(base), [max_bytes: max] ++ limits) do
        {:ok, %{text: plain_text(output), cut?: not complete?}}
      else
        {:ok, _warnings, false} -> {:error, {:git, "git add printed too many warnings."}}
        {:error, reason} -> {:error, reason}
      end
    after
      File.rm_rf(temporary)
    end
  end

  # The repository's own objects are readable through `alternates`.
  defp copy_index(path, temporary) do
    git_path = &Git.run(path, ["rev-parse", "--path-format=absolute", "--git-path", &1])

    with {:ok, index} <- git_path.("index"),
         {:ok, objects} <- git_path.("objects") do
      File.mkdir_p!(Path.join(temporary, "objects/info"))
      File.chmod!(temporary, 0o700)
      File.write!(Path.join(temporary, "objects/info/alternates"), objects <> "\n")
      # Without a copy, git starts from an empty index.
      File.cp(index, Path.join(temporary, "index"))

      {:ok,
       [
         {"GIT_INDEX_FILE", Path.join(temporary, "index")},
         {"GIT_OBJECT_DIRECTORY", Path.join(temporary, "objects")}
       ]}
    end
  end

  # No hooks, and no warnings about line endings.
  defp git_options,
    do: ~w(-c core.hooksPath=/dev/null -c core.safecrlf=false -c core.quotePath=false)

  # The user's settings and the worktree's attributes could name programs to run.
  defp diff_args(base) do
    ~w(diff --cached --no-color --no-ext-diff --no-textconv --stat --patch
       --src-prefix=a/ --dst-prefix=b/) ++ [base, "--"]
  end

  defp plain_text(output) do
    output
    |> String.replace_invalid()
    |> String.replace("\r\n", "\n")
    # Control characters, and those that change the direction of text.
    |> String.replace(
      ~r/[\x{00}-\x{08}\x{0B}-\x{1F}\x{7F}-\x{9F}\x{202A}-\x{202E}\x{2066}-\x{2069}]/u,
      "\uFFFD"
    )
  end

  @doc "When the worktree at `path` was made, or nil when there is none."
  def created_at(path) do
    case File.stat(Path.join(path, ".git"), time: :posix) do
      {:ok, %{mtime: seconds}} -> DateTime.from_unix!(seconds)
      {:error, _reason} -> nil
    end
  end

  @doc "Removes the worktree at `path`, discarding uncommitted changes. Its branch stays."
  def remove(path), do: Git.run(path, ["worktree", "remove", "--force", path])

  defp root do
    Application.get_env(:taiichi, :worktree_root) ||
      Path.join(:filename.basedir(:user_data, "taiichi"), "worktrees")
  end
end
