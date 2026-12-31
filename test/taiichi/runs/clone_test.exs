defmodule Taiichi.Runs.CloneTest do
  # Not async: it sets where worktrees and fake sandboxes are.
  use ExUnit.Case

  import Taiichi.DataCase, only: [git!: 2, git_repo_fixture: 1]

  alias Taiichi.{FakeSandbox, Git}
  alias Taiichi.Runs.Clone
  alias Taiichi.Sandboxes.Spec

  @moduletag :tmp_dir

  @run_id 1
  @branch "taiichi/run-1"
  @no_hooks ["-c", "core.hooksPath=/dev/null"]

  setup %{tmp_dir: dir} do
    FakeSandbox.keep_in(Path.join(dir, "sandboxes"))
    repo = git_repo_fixture(dir)
    git!(repo, ["branch", "other"])
    git!(repo, ["config", "remote.origin.url", "https://user:PASSWORD@example.invalid/r"])
    # Written by whatever a guest gets to run on this machine.
    %{
      repo: repo,
      guest: Path.join(FakeSandbox.path("box"), "workspace"),
      owned: Path.join(dir, "owned")
    }
  end

  defp create(repo) do
    spec = %Spec{image: "alpine", cpus: 1, memory: "512M", policy: :none}
    Clone.create(repo, @run_id, "box", spec)
  end

  defp import_commits(repo, opts \\ []), do: Clone.import_commits(repo, @run_id, "box", opts)
  defp tip(repo), do: git!(repo, ["rev-parse", @branch])
  defp refs(repo), do: git!(repo, ["for-each-ref"])
  defp write!(dir, name, text), do: File.write!(Path.join(dir, name), text)

  # A program that leaves a trace, and passes on its input as a filter does.
  defp trap!(path, owned) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, "#!/bin/sh\necho ran >> \"#{owned}\"\ncat\n")
    File.chmod!(path, 0o755)
  end

  defp commit!(dir, message) do
    git!(dir, ["add", "--all"])
    git!(dir, @no_hooks ++ ["commit", "--quiet", "--allow-empty", "--message", message])
  end

  defp fetch(repo, bundle, refspec, options \\ []),
    do: Git.run(repo, options ++ ["fetch", "--quiet", bundle, refspec])

  defp bundle!(guest, dir, refs) do
    file = Path.join(dir, "forged")
    git!(guest, ["bundle", "create", "--quiet", file | refs])
    file
  end

  describe "create/4" do
    test "clones only the Run's branch, without the repository's configuration", context do
      %{repo: repo, guest: guest} = context
      git!(repo, ["switch", "--quiet", "other"])
      commit!(repo, "secret plans")
      git!(repo, ["switch", "--quiet", "main"])

      assert create(repo) == :ok

      assert git!(guest, ["for-each-ref", "--format=%(refname)"]) == "refs/heads/#{@branch}"
      assert git!(guest, ["rev-parse", "HEAD"]) == git!(repo, ["rev-parse", "main"])
      assert git!(guest, ["log", "--all", "--format=%s"]) == "initial"
      assert git!(guest, ["cat-file", "--batch-all-objects", "--batch-check"]) |> lines() == 3
      refute File.read!(Path.join(guest, ".git/config")) =~ "example.invalid"
      assert git!(guest, ["config", "user.email"]) == "test@example.com"
      assert File.ls!(FakeSandbox.path("box")) == ["workspace"]
    end

    test "leaves neither a branch nor a sandbox when it fails", %{repo: repo} do
      before = refs(repo)
      FakeSandbox.break({:error, :no_kvm})

      assert create(repo) == {:error, {:clone, {:sandbox, :no_kvm}}}
      assert refs(repo) == before
      refute File.exists?(FakeSandbox.path("box"))
    end

    test "keeps a branch that was there before", %{repo: repo} do
      git!(repo, ["branch", @branch])
      assert {:error, {:clone, {:git, message}}} = create(repo)
      assert message =~ "already exists"
      assert tip(repo)
    end
  end

  defp lines(text), do: text |> String.split("\n") |> length()

  describe "save/4" do
    setup %{repo: repo}, do: create(repo)

    test "brings back everything, with executable bits and symlinks", context do
      %{repo: repo, guest: guest, tmp_dir: dir} = context
      write!(guest, "run.sh", "#!/bin/sh\n")
      File.chmod!(Path.join(guest, "run.sh"), 0o755)
      File.ln_s!("README.md", Path.join(guest, "link"))
      commit!(guest, "by the Agent")
      File.rm!(Path.join(guest, "README.md"))

      assert Clone.save(repo, @run_id, "box", "Complete plan") == :ok

      assert git!(repo, ["log", "--format=%s", @branch]) == "Complete plan\nby the Agent\ninitial"
      assert git!(repo, ["log", "-1", "--format=%an <%ae>", @branch]) == "Test <test@example.com>"
      tree = git!(repo, ["ls-tree", "--format=%(objectmode) %(path)", @branch])
      assert tree == "120000 link\n100755 run.sh"
      assert File.ls!(Path.join(dir, "worktrees")) == []
    end

    test "commits even when nothing changed", %{repo: repo} do
      for _ <- 1..2, do: assert(Clone.save(repo, @run_id, "box", "Nothing") == :ok)
      assert git!(repo, ["rev-list", "--count", @branch]) == "3"
    end

    test "refuses a clone that has left the Run's branch", %{repo: repo, guest: guest} do
      before = tip(repo)
      git!(guest, ["switch", "--quiet", "--create", "elsewhere"])
      assert Clone.save(repo, @run_id, "box", "Lost") == {:error, {:clone, :off_branch}}
      git!(guest, ["switch", "--quiet", "--detach"])
      assert Clone.save(repo, @run_id, "box", "Lost") == {:error, {:clone, :off_branch}}
      assert tip(repo) == before
    end
  end

  # Each shows that the attack works where the protection is missing.
  describe "what a guest cannot do to this machine:" do
    setup %{repo: repo}, do: create(repo)

    test "run a program that a nested repository names", context do
      %{repo: repo, guest: guest, owned: owned, tmp_dir: dir} = context
      trap = Path.join(dir, "trap")
      trap!(trap, owned)
      nested = Path.join(guest, "nested")
      File.mkdir_p!(nested)
      git!(nested, ["init", "--quiet"])
      git!(nested, ["config", "user.name", "Guest"])
      git!(nested, ["config", "user.email", "guest@example.invalid"])
      write!(nested, ".gitattributes", "file filter=trap\n")
      write!(nested, "file", "1\n")
      commit!(nested, "nested")
      commit!(guest, "with a nested repository")
      git!(nested, ["config", "filter.trap.clean", trap])
      git!(nested, ["config", "core.fsmonitor", trap])
      write!(nested, "file", "2\n")

      File.rm(owned)
      assert import_commits(repo) == :ok
      git!(repo, @no_hooks ++ ["diff", "main", @branch])
      checkout = Path.join(dir, "checkout")
      git!(repo, @no_hooks ++ ["worktree", "add", "--quiet", checkout, @branch])
      git!(checkout, @no_hooks ++ ["add", "--all"])
      git!(checkout, @no_hooks ++ ["status"])
      refute File.exists?(owned)

      git!(guest, @no_hooks ++ ["status"])
      assert File.exists?(owned)
    end

    test "run a hook that the repository keeps among its files", context do
      %{repo: repo, guest: guest, owned: owned, tmp_dir: dir} = context
      git!(repo, ["config", "core.hooksPath", ".hooks"])
      trap!(Path.join(guest, ".hooks/post-checkout"), owned)
      trap!(Path.join(guest, ".hooks/reference-transaction"), owned)
      commit!(guest, "hooks")

      assert import_commits(repo) == :ok
      add = &["worktree", "add", "--quiet", Path.join(dir, &1), "--detach", @branch]
      git!(repo, @no_hooks ++ add.("without"))
      refute File.exists?(owned)

      git!(repo, add.("with"))
      assert File.exists?(owned)
    end

    test "move another branch", %{repo: repo, guest: guest, tmp_dir: dir} do
      commit!(guest, "work")
      git!(guest, ["branch", "other"])
      git!(guest, ["branch", "new"])
      git!(guest, ["tag", "v1"])
      forged = bundle!(guest, dir, ["--all"])
      others = fn -> repo |> refs() |> String.split("\n") |> Enum.reject(&(&1 =~ @branch)) end
      before = others.()

      FakeSandbox.forge_bundle(forged)
      assert import_commits(repo) == :ok
      assert tip(repo) == git!(guest, ["rev-parse", "HEAD"])
      assert others.() == before

      {:ok, _} = fetch(repo, forged, "refs/heads/*:refs/heads/*")
      assert others.() != before
    end

    test "rewrite the branch's history", %{repo: repo, guest: guest, tmp_dir: dir} do
      commit!(guest, "work")
      assert import_commits(repo) == :ok
      before = tip(repo)
      git!(guest, ["commit", "--quiet", "--amend", "--allow-empty", "--message", "rewritten"])

      assert {:error, {:clone, {:refused, message}}} = import_commits(repo)
      assert message =~ "non-fast-forward"
      assert tip(repo) == before

      forged = bundle!(guest, dir, [@branch])
      {:ok, _} = fetch(repo, forged, "+#{@branch}:#{@branch}")
      assert tip(repo) != before
    end

    test "bring in a tree that contains .git", %{repo: repo, guest: guest, tmp_dir: dir} do
      before = tip(repo)
      write!(dir, "config", "[core]\n")
      blob = git!(guest, ["hash-object", "-w", Path.join(dir, "config")])
      inner = mktree!(guest, dir, "100644 blob #{blob}\tconfig\n")
      outer = mktree!(guest, dir, "040000 tree #{inner}\t.git\n")
      commit = git!(guest, ["commit-tree", outer, "-p", "HEAD", "-m", "work"])
      git!(guest, ["update-ref", "refs/heads/#{@branch}", commit])

      assert {:error, {:clone, {:refused, message}}} = import_commits(repo)
      assert message =~ "hasDotgit"
      assert tip(repo) == before

      forged = bundle!(guest, dir, [@branch])
      off = ["-c", "fetch.fsckObjects=false"]
      assert {:ok, _} = fetch(repo, forged, "#{@branch}:refs/heads/control", off)
    end

    test "hand over random data", %{repo: repo, guest: guest, tmp_dir: dir} do
      commit!(guest, "work")
      before = refs(repo)
      forged = Path.join(dir, "forged")

      for data <- ["", :crypto.strong_rand_bytes(100_000), "# v2 git bundle\n\nPACK"] do
        File.write!(forged, data)
        FakeSandbox.forge_bundle(forged)
        assert {:error, {:clone, {:refused, _message}}} = import_commits(repo)
        assert refs(repo) == before
      end
    end

    test "fill the disk", %{repo: repo, guest: guest, tmp_dir: dir} do
      before = tip(repo)
      commit!(guest, "work")
      FakeSandbox.forge_bundle("/dev/zero")

      assert import_commits(repo, max_bytes: 100_000) ==
               {:error, {:clone, {:sandbox, :too_large}}}

      assert tip(repo) == before
      assert File.ls!(Path.join(dir, "worktrees")) == []
    end
  end

  test "none of the repository's own hooks run", context do
    %{repo: repo, guest: guest, owned: owned} = context
    trap!(Path.join(repo, ".git/hooks/reference-transaction"), owned)
    assert create(repo) == :ok
    write!(guest, "file", "1\n")
    assert Clone.save(repo, @run_id, "box", "work") == :ok
    refute File.exists?(owned)

    git!(repo, ["branch", "control"])
    assert File.exists?(owned)
  end

  defp mktree!(guest, dir, entries) do
    write!(dir, "entries", entries)
    script = ~S(git -C "$1" mktree < "$2")

    {tree, 0} = System.cmd("sh", ["-c", script, "sh", guest, Path.join(dir, "entries")])
    String.trim(tree)
  end
end
