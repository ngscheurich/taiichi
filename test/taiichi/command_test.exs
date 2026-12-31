defmodule Taiichi.CommandTest do
  use ExUnit.Case, async: true

  alias Taiichi.Command

  @moduletag :tmp_dir

  @opts [max_bytes: :infinity, timeout: 5000]

  defp sh(script, opts \\ []), do: Command.run("sh", ["-c", script], Keyword.merge(@opts, opts))

  test "returns the output, or the exit status with it" do
    assert sh("echo out") == {:ok, "out\n", true}

    assert sh("echo out; echo err >&2; exit 3", stderr: :merge) ==
             {:error, {:exit, 3, "out\nerr\n"}}
  end

  test "passes arguments as they are, and gives the program no input" do
    assert Command.run("printf", ["%s|", "a b", "$HOME;id"], @opts) ==
             {:ok, "a b|$HOME;id|", true}

    assert sh("cat") == {:ok, "", true}
  end

  test "stops a program whose output goes over the limit" do
    assert sh("yes", max_bytes: 5) == {:ok, "y\ny\ny", false}
    assert sh("printf 12345", max_bytes: 5) == {:ok, "12345", true}
  end

  test "writes the output to a file, up to the limit", %{tmp_dir: dir} do
    file = Path.join(dir, "output")

    assert sh(~S(printf 'a\377b'), into: file) == {:ok, "", true}
    assert File.read!(file) == <<"a", 0xFF, "b">>

    assert sh("yes", into: file, max_bytes: 100_000) == {:ok, "", false}
    assert File.stat!(file).size == 100_000
  end

  test "stops a program that takes too long, or that is canceled" do
    assert sh("echo a; sleep 60", timeout: 200) == {:error, {:timeout, "a\n"}}

    Command.cancel(self())
    assert sh("sleep 60") == {:error, :canceled}
  end
end
