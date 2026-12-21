defmodule Taiichi.Runs.RepositoryRulesTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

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
end
