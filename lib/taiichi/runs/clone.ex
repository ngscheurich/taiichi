defmodule Taiichi.Runs.Clone do
  @moduledoc """
  The clone of the Project's repository that a sandboxed Run works in, inside its
  sandbox and on the Run's own branch.

  Commits cross between the two only as Git bundles. Git on this machine never runs in
  a directory that the guest can write to, as such a directory can name programs for
  Git to run, and it runs without hooks.

  An error is `{:clone, reason}`, which `describe_failure/1` puts into words.
  """

  alias Taiichi.{Git, Sandboxes}
  alias Taiichi.Runs.Worktree

  @dir "/workspace"
  @seed "/taiichi-seed.bundle"
  @bundle "#{@dir}/.git/taiichi.bundle"

  @timeout to_timeout(minute: 5)
  @max_bundle_bytes 500_000_000

  @doc "Where the clone is in the guest."
  def dir, do: @dir

  @doc "The last commit that the Run's branch in `repo_dir` has."
  def head(repo_dir, run_id),
    do: host_git(repo_dir, ["rev-parse", "--verify", ref(run_id) <> "^{commit}"])

  defp ref(run_id), do: "refs/heads/" <> Worktree.branch(run_id)

  @doc """
  Creates the Run's branch from the current `HEAD` of `repo_dir`, the sandbox `name` as
  `spec` says, and a clone in it that holds nothing but that
  branch. Commits there are made in the name that Git uses in `repo_dir`. When
  anything fails, neither the branch nor the sandbox is left.
  """
  def create(repo_dir, run_id, name, spec) do
    branch = Worktree.branch(run_id)

    with {:ok, author} <- author(repo_dir),
         {:ok, _output} <- host_git(repo_dir, ["branch", "--no-track", branch, "HEAD"]) do
      with :ok <- sandbox(Sandboxes.create(name, spec)),
           :ok <- clone(repo_dir, name, branch, author) do
        :ok
      else
        {:error, reason} ->
          remove(name)
          host_git(repo_dir, ["branch", "--delete", "--force", branch])
          {:error, reason}
      end
    end
  end

  defp author(repo_dir) do
    with {:ok, author} <- host_git(repo_dir, ["var", "GIT_AUTHOR_IDENT"]) do
      [_, name, email] = Regex.run(~r/\A(.*) <(.*)> \d+ [+-]\d+\z/s, author)
      {:ok, {name, email}}
    end
  end

  # The image's own user may be another than root, who alone can write to `/`.
  defp clone(repo_dir, name, branch, {author, email}) do
    root = [dir: "/", user: "0"]
    make_dir = ~S(mkdir -p "$1" && chown "$2" "$1")

    with :ok <- copy_seed(repo_dir, name, branch),
         {:ok, user} <- guest(name, ["id", "-u"], dir: "/"),
         {:ok, _} <- guest(name, ["sh", "-c", make_dir, "sh", @dir, user], root),
         {:ok, _} <-
           guest(name, ["git", "clone", "--quiet", "--branch", branch, @seed, @dir], dir: "/"),
         {:ok, _} <- guest(name, ["git", "remote", "remove", "origin"]),
         {:ok, _} <- guest(name, ["git", "config", "user.name", author]),
         {:ok, _} <- guest(name, ["git", "config", "user.email", email]),
         {:ok, _} <- guest(name, ["rm", @seed], root),
         do: :ok
  end

  defp copy_seed(repo_dir, name, branch) do
    in_temporary_dir(fn dir ->
      seed = Path.join(dir, "seed")

      with {:ok, _} <-
             host_git(repo_dir, ["bundle", "create", "--quiet", seed, "refs/heads/#{branch}"]) do
        File.chmod!(seed, 0o644)
        sandbox(Sandboxes.copy_in(name, seed, @seed))
      end
    end)
  end

  @doc """
  Commits everything in the clone, even when nothing changed, and fetches the commits
  that the Run's branch in `repo_dir` does not have.

  Returns `{:error, {:clone, :off_branch}}` when the clone is not on the Run's branch.
  The commit may take as long as the `:commit_timeout` application setting says.
  `Taiichi.Command.cancel/1` ends it early.
  """
  def save(repo_dir, run_id, name, message) do
    with :ok <- commit(run_id, name, message), do: import_commits(repo_dir, run_id, name)
  end

  defp commit(run_id, name, message) do
    opts = [timeout: Application.get_env(:taiichi, :commit_timeout) || @timeout]

    with :ok <- check_on_branch(run_id, name),
         {:ok, _} <- guest(name, ["git", "add", "--all"], opts),
         {:ok, _} <-
           guest(name, ["git", "commit", "--quiet", "--allow-empty", "--message", message], opts),
         do: :ok
  end

  defp check_on_branch(run_id, name) do
    expected = ref(run_id)

    case guest(name, ["git", "rev-parse", "--symbolic-full-name", "HEAD"]) do
      {:ok, ^expected} -> :ok
      {:ok, _elsewhere} -> {:error, {:clone, :off_branch}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Fetches the Run's branch from the clone into `repo_dir`, and nothing else that the
  guest may offer. Refuses commits that Git finds malformed or that do not build on
  what the branch already has, and more than `:max_bytes`, by default 500 MB.
  """
  def import_commits(repo_dir, run_id, name, opts \\ []) do
    ref = ref(run_id)
    max = Keyword.get(opts, :max_bytes, @max_bundle_bytes)

    in_temporary_dir(fn dir ->
      bundle = Path.join(dir, "bundle")

      with {:ok, base} <- head(repo_dir, run_id),
           {:ok, _} <-
             guest(name, ["git", "bundle", "create", "--quiet", @bundle, ref, "^" <> base]),
           {:ok, _} <- guest(name, ["cat", @bundle], into: bundle, max_bytes: max),
           {:ok, _} <- guest(name, ["rm", "-f", @bundle]) do
        fetch(repo_dir, bundle, ref)
      end
    end)
  end

  defp fetch(repo_dir, bundle, ref) do
    args =
      ~w(-c fetch.fsckObjects=true fetch --no-tags --no-prune --no-write-fetch-head
         --no-recurse-submodules) ++ [bundle, "#{ref}:#{ref}"]

    case host_git(repo_dir, args) do
      {:ok, _output} -> :ok
      {:error, {:clone, {:git, output}}} -> {:error, {:clone, {:refused, output}}}
    end
  end

  @doc "Removes the sandbox `name`, with whatever was not saved. The Run's branch stays."
  def remove(name), do: sandbox(Sandboxes.remove(name))

  @doc "Says for a person what the reason in `{:clone, reason}` means."
  def describe_failure({:git, output}), do: output
  def describe_failure({:sandbox, reason}), do: Sandboxes.describe_failure(reason)

  def describe_failure(:off_branch),
    do: "The clone in the sandbox is no longer on the Run's branch, so its commits could be lost."

  def describe_failure({:refused, output}),
    do:
      "Git refused the commits from the sandbox, and the Run's branch is as it was.\n\n#{output}"

  defp guest(name, command, opts \\ []) do
    opts = Keyword.merge([dir: @dir, timeout: @timeout], opts)

    with {:ok, output} <- sandbox(Sandboxes.exec(name, command, opts)),
         do: {:ok, String.trim(output)}
  end

  defp sandbox({:error, reason}), do: {:error, {:clone, {:sandbox, reason}}}
  defp sandbox(done), do: done

  defp host_git(repo_dir, args) do
    with {:error, reason} <- Git.run(repo_dir, ["-c", "core.hooksPath=/dev/null" | args]),
         do: {:error, {:clone, reason}}
  end

  # Beside the worktrees, as a bundle can be as large as the repository.
  defp in_temporary_dir(fun) do
    dir = Path.join(Worktree.root(), ".bundle-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)

    try do
      fun.(dir)
    after
      File.rm_rf(dir)
    end
  end
end
