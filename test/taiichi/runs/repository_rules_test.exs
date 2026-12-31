defmodule Taiichi.Runs.RepositoryRulesTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Taiichi.DataCase, only: [git!: 2]

  alias Taiichi.Runs.RepositoryRules

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    worktree = Path.join(tmp_dir, "worktree")
    File.mkdir!(worktree)
    %{worktree: worktree, agents: Path.join(worktree, "AGENTS.md")}
  end

  test "a symlink that points outside the worktree is not followed", context do
    File.write!(Path.join(context.tmp_dir, "secret"), "hunter2")
    File.ln_s!("../secret", context.agents)
    File.write!(Path.join(context.worktree, "CLAUDE.md"), "Use tabs.")

    log =
      capture_log(fn ->
        assert RepositoryRules.read(context.worktree) == [{"CLAUDE.md", "Use tabs."}]
      end)

    assert log =~ "AGENTS.md"
  end

  test "bytes that are not UTF-8 are replaced", context do
    File.write!(context.agents, "Na" <> <<0xEF>> <> "ve rules")
    assert RepositoryRules.read(context.worktree) == [{"AGENTS.md", "Na\uFFFDve rules"}]
  end

  test "anything but a regular file is left out", context do
    File.mkdir!(context.agents)
    {_, 0} = System.cmd("mkfifo", [Path.join(context.worktree, "CLAUDE.md")])

    log = capture_log(fn -> assert RepositoryRules.read(context.worktree) == [] end)

    assert log =~ "AGENTS.md"
    assert log =~ "CLAUDE.md"
  end

  describe "read_commit/2" do
    setup %{worktree: worktree} do
      git!(worktree, ["init", "--quiet", "--initial-branch=main"])
      git!(worktree, ["config", "user.name", "Test"])
      git!(worktree, ["config", "user.email", "test@example.com"])
      :ok
    end

    defp commit!(worktree) do
      git!(worktree, ["add", "--all"])
      git!(worktree, ["commit", "--quiet", "--no-gpg-sign", "--message", "rules"])
    end

    test "reads what is committed, whatever the files are now", context do
      File.write!(context.agents, "Use tabs.")
      commit!(context.worktree)
      File.write!(context.agents, "Use spaces.")

      assert RepositoryRules.read_commit(context.worktree, "main") == [{"AGENTS.md", "Use tabs."}]
    end

    test "follows a symlink inside the repository, once", context do
      File.mkdir!(Path.join(context.worktree, "docs"))
      File.write!(Path.join(context.worktree, "docs/rules.md"), "Use tabs.")
      File.ln_s!("docs/rules.md", context.agents)
      File.ln_s!("AGENTS.md", Path.join(context.worktree, "CLAUDE.md"))
      commit!(context.worktree)

      assert RepositoryRules.read_commit(context.worktree, "main") == [{"AGENTS.md", "Use tabs."}]
    end

    test "leaves out what leads elsewhere, in circles, or to no file", context do
      File.write!(Path.join(context.tmp_dir, "secret"), "hunter2")
      claude = Path.join(context.worktree, "CLAUDE.md")

      for {agents, other} <- [
            {"../secret", Path.join(context.tmp_dir, "secret")},
            {"CLAUDE.md", "AGENTS.md"},
            {"docs", "missing"}
          ] do
        File.rm(context.agents)
        File.rm(claude)
        File.mkdir_p!(Path.join(context.worktree, "docs"))
        File.write!(Path.join(context.worktree, "docs/file"), agents)
        File.ln_s!(agents, context.agents)
        File.ln_s!(other, claude)
        commit!(context.worktree)

        log =
          capture_log(fn ->
            assert RepositoryRules.read_commit(context.worktree, "main") == []
          end)

        assert log =~ "AGENTS.md"
      end
    end
  end
end
