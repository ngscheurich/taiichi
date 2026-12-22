defmodule Taiichi.Runs.WorktreeDiffTest do
  # Not async: `git_repo_fixture/1` changes a setting.
  use ExUnit.Case

  import Taiichi.DataCase, only: [git_repo_fixture: 1, git!: 2]

  alias Taiichi.Runs.Worktree

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    repo = git_repo_fixture(tmp_dir)
    {:ok, _} = Worktree.create(repo, 1)
    path = Worktree.path(1)
    {:ok, base} = Worktree.head(path)
    %{path: path, base: base}
  end

  defp write(path, file, body) do
    file = Path.join(path, file)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, body)
  end

  test "covers commits, staged and unstaged changes, and untracked files", context do
    %{path: path, base: base} = context
    write(path, "committed.txt", "by the Agent itself\n")
    git!(path, ["add", "committed.txt"])
    git!(path, ["commit", "--quiet", "-m", "mine"])
    write(path, "staged.txt", "staged\n")
    git!(path, ["add", "staged.txt"])
    write(path, "README.md", "hello\nchanged\n")
    write(path, "new/untracked.txt", "untracked\n")
    write(path, ".gitignore", "ignored.txt\n")
    write(path, "ignored.txt", "secret\n")

    assert {:ok, %{text: text, cut?: false}} = Worktree.diff(path, base)

    for line <- ["+by the Agent itself", "+staged", "+changed", "+untracked"],
        do: assert(text =~ line)

    refute text =~ "secret"
  end

  # Everything git keeps for this worktree and its repository, and the files in it.
  defp snapshot(path) do
    git_dirs =
      for dir <- ["--git-dir", "--git-common-dir"],
          do: git!(path, ["rev-parse", "--path-format=absolute", dir])

    for dir <- [path | git_dirs],
        file <- Path.wildcard(Path.join(dir, "**"), match_dot: true),
        File.regular?(file),
        into: %{},
        do: {file, {File.read!(file), File.stat!(file).mtime}}
  end

  test "changes neither the worktree, its index nor its repository", context do
    %{path: path, base: base, tmp_dir: tmp_dir} = context
    write(path, "staged.txt", "staged\n")
    git!(path, ["add", "staged.txt"])
    write(path, "README.md", "changed\n")
    write(path, "untracked.txt", "untracked\n")
    hook = Path.join(tmp_dir, "repo/.git/hooks/post-index-change")
    File.mkdir_p!(Path.dirname(hook))
    File.write!(hook, "#!/bin/sh\ntouch #{tmp_dir}/hook-ran\n")
    File.chmod!(hook, 0o755)
    before = snapshot(path)

    assert {:ok, %{text: text}} = Worktree.diff(path, base)

    assert text =~ "+untracked"
    assert snapshot(path) == before
    refute File.exists?(Path.join(tmp_dir, "hook-ran"))
    assert File.ls!(Path.dirname(path)) == [Path.basename(path)]
  end

  test "shows binary files by name and bytes that are not text as replacements", context do
    %{path: path, base: base} = context
    write(path, "image.bin", <<0, 1, 2, 255, 0>>)
    write(path, "latin1.txt", "caf" <> <<0xE9>> <> "\n")
    write(path, "windows.txt", "one\r\ntwo\r\n")
    write(path, "hidden.txt", "a\u202Eb\e[2Kc\n")

    assert {:ok, %{text: text}} = Worktree.diff(path, base)

    assert String.valid?(text)
    assert text =~ "Binary files /dev/null and b/image.bin differ"
    assert text =~ "+caf\uFFFD\n"
    assert text =~ "+one\n+two\n"
    assert text =~ "+a\uFFFDb\uFFFD[2Kc\n"
  end

  test "names every file in full", context do
    %{path: path, base: base} = context
    file = Path.join(List.duplicate("a-directory-with-a-long-name", 12)) <> "/file.txt"
    write(path, file, String.duplicate("line\n", 500))

    assert {:ok, %{text: text}} = Worktree.diff(path, base)

    assert [summary | _] = String.split(text, "\n")
    assert summary =~ " #{file} "
    # The bar of plus signs stays short.
    assert String.length(summary) < String.length(file) + 60
  end

  test "stops at the size limit, after naming the files", context do
    %{path: path, base: base} = context
    write(path, "big.txt", String.duplicate("é\n", 200_000))
    write(path, "small.txt", "small\n")

    assert {:ok, %{text: text, cut?: true}} = Worktree.diff(path, base, max_bytes: 1_000)

    assert String.valid?(text)
    assert byte_size(text) <= 1_005
    assert text =~ "big.txt"
    assert text =~ "small.txt"
  end

  test "runs no program that the worktree or the repository names", context do
    %{path: path, base: base, tmp_dir: tmp_dir} = context
    write(path, ".gitattributes", "*.txt diff=evil\n")
    write(path, "a.txt", "a\n")
    git!(path, ["config", "diff.evil.command", "touch #{tmp_dir}/ran; echo"])
    git!(path, ["config", "diff.evil.textconv", "touch #{tmp_dir}/ran; cat"])
    git!(path, ["config", "diff.external", "touch #{tmp_dir}/ran; echo"])

    assert {:ok, %{text: text}} = Worktree.diff(path, base)

    assert text =~ "+a\n"
    refute File.exists?(Path.join(tmp_dir, "ran"))
  end

  test "copes with deleted files, symlinks out of the worktree and named pipes", context do
    %{path: path, base: base} = context
    File.rm!(Path.join(path, "README.md"))
    File.ln_s!("/etc/passwd", Path.join(path, "link"))
    {_, 0} = System.cmd("mkfifo", [Path.join(path, "pipe")])

    assert {:ok, %{text: text}} = Worktree.diff(path, base)

    assert text =~ "-hello"
    assert text =~ "+/etc/passwd"
    refute text =~ "root:"

    # git can no more commit a tracked file that has become a pipe.
    {_, 0} = System.cmd("mkfifo", [Path.join(path, "README.md")])
    assert {:error, {:git, output}} = Worktree.diff(path, base)
    assert output =~ "README.md"
  end

  test "is an error when git cannot tell", %{path: path, base: base} do
    assert {:error, {:git, output}} = Worktree.diff(path, String.duplicate("0", 40))
    assert output =~ "bad object"
    # Broken, not removed: git would go up to the repository these tests are in.
    File.write!(Path.join(path, ".git"), "nonsense")
    assert {:error, {:git, output}} = Worktree.diff(path, base)
    assert output =~ "invalid gitfile"
  end
end
