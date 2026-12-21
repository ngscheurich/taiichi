defmodule Taiichi.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use Taiichi.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias Taiichi.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Taiichi.DataCase
    end
  end

  setup tags do
    Taiichi.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Taiichi.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  @doc """
  Stops every Run process. Run processes live under the application's
  supervisor, not the test's, so tests that start Runs call this `on_exit`.
  """
  def stop_run_processes do
    for {_, pid, _, _} <- DynamicSupervisor.which_children(Taiichi.Runs.Supervisor) do
      DynamicSupervisor.terminate_child(Taiichi.Runs.Supervisor, pid)
    end

    :ok
  end

  @doc """
  Creates a git repository with one commit in `tmp_dir` and returns its path.
  Points `:worktree_root` at `tmp_dir` for the test: the sandbox reuses Run ids,
  so a shared root would collide.
  """
  def git_repo_fixture(tmp_dir) do
    root = Application.get_env(:taiichi, :worktree_root)
    Application.put_env(:taiichi, :worktree_root, Path.join(tmp_dir, "worktrees"))
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:taiichi, :worktree_root, root) end)

    repo = Path.join(tmp_dir, "repo")
    File.mkdir_p!(repo)
    git!(repo, ["init", "--quiet", "--initial-branch=main"])
    git!(repo, ["config", "user.name", "Test"])
    git!(repo, ["config", "user.email", "test@example.com"])
    git!(repo, ["config", "commit.gpgsign", "false"])
    File.write!(Path.join(repo, "README.md"), "hello\n")
    git!(repo, ["add", "-A"])
    git!(repo, ["commit", "--quiet", "-m", "initial"])
    repo
  end

  @doc "Runs git in `dir` and returns its trimmed output."
  def git!(dir, args) do
    {:ok, output} = Taiichi.Git.run(dir, args)
    output
  end

  @doc "Completes the Run's open Operation, whichever it is."
  def complete_open_operation(scope, run_id, params) do
    operation_id = Taiichi.Runs.current_operation(Taiichi.Runs.get_run!(run_id)).operation_id
    Taiichi.Runs.complete_operation(scope, run_id, operation_id, params)
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
