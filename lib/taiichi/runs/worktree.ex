defmodule Taiichi.Runs.Worktree do
  @moduledoc """
  The git worktree a Run works in, on its own branch of the Project's
  `repo_dir`. Worktrees live under the `:worktree_root` application setting,
  by default `worktrees` in Taiichi's user data directory.
  """

  alias Taiichi.Git

  def path(run_id), do: Path.join(root(), "run-#{run_id}")

  def branch(run_id), do: "taiichi/run-#{run_id}"

  @doc "Creates the Run's worktree and branch from the current `HEAD` of `repo_dir`."
  def create(repo_dir, run_id) do
    Git.run(repo_dir, ["worktree", "add", "-b", branch(run_id), path(run_id), "HEAD"])
  end

  @doc """
  Commits everything in the worktree at `path`. The commit may be empty, so
  every Operation has one.
  """
  def commit(path, message) do
    with {:ok, _} <- Git.run(path, ["add", "--all"]) do
      Git.run(path, ["commit", "--quiet", "--allow-empty", "--message", message])
    end
  end

  @doc "Removes the worktree at `path`, discarding uncommitted changes. Its branch stays."
  def remove(path), do: Git.run(path, ["worktree", "remove", "--force", path])

  defp root do
    Application.get_env(:taiichi, :worktree_root) ||
      Path.join(:filename.basedir(:user_data, "taiichi"), "worktrees")
  end
end
