defmodule Taiichi.Sandboxes.MicrosandboxTest do
  # Not async: it sets the program that `msb` is.
  use ExUnit.Case

  alias Taiichi.Sandboxes.Microsandbox

  @moduletag :tmp_dir

  @sandbox %{
    image: "alpine",
    cpus: 2,
    memory: "1G",
    policy: :none,
    allow: [],
    host_ports: [],
    secrets: %{}
  }

  # Makes `msb` a script that records its arguments, one per line, and runs `script`.
  setup %{tmp_dir: dir} do
    on_exit(fn -> Application.delete_env(:taiichi, :msb_executable) end)
    arguments = Path.join(dir, "arguments")

    stub = fn script ->
      path = Path.join(dir, "msb")
      File.write!(path, ~s(#!/bin/sh\nprintf '%s\\n' "$@" > "#{arguments}"\n#{script}\n))
      File.chmod!(path, 0o755)
      Application.put_env(:taiichi, :msb_executable, path)
    end

    stub.("")

    %{
      stub: stub,
      arguments: fn -> arguments |> File.read!() |> String.split("\n", trim: true) end
    }
  end

  test "creates a sandbox as the Factory says", %{arguments: arguments} do
    assert Microsandbox.create("box", @sandbox) == :ok

    assert arguments.() ==
             ~w(create alpine --quiet --name box --cpus 2 --memory 1G --no-net)
  end

  test "turns the policy into network options", %{arguments: arguments} do
    Microsandbox.create("box", %{@sandbox | policy: :public})
    assert Enum.take(arguments.(), -2) == ~w(--net public)

    Microsandbox.create("box", %{@sandbox | policy: :allowlist, allow: ["hex.pm", "*.a.com"]})

    assert Enum.take(arguments.(), -6) ==
             ~w(--no-net --tls-intercept --net-rule allow@hex.pm --net-rule allow@*.a.com)
  end

  test "runs a program without a terminal or input", %{stub: stub, arguments: arguments} do
    stub.("echo out; echo err >&2; cat")

    assert Microsandbox.exec("box", ["git", "-v"], dir: "/w", user: "0", timeout: 5000) ==
             {:ok, "out\nerr\n"}

    assert arguments.() ==
             ~w(exec --quiet --stream --no-stdin --workdir /w --user 0 box -- git -v)
  end

  test "keeps what a program says on stderr out of a file", %{stub: stub, tmp_dir: dir} do
    stub.("echo out; echo err >&2")
    file = Path.join(dir, "output")

    assert Microsandbox.exec("box", ["cat"], dir: "/", into: file, timeout: 5000) == {:ok, ""}
    assert File.read!(file) == "out\n"
  end

  test "copies a file in and removes the sandbox", %{arguments: arguments} do
    assert Microsandbox.copy_in("box", "/a/seed", "/seed") == :ok
    assert arguments.() == ~w(copy --quiet /a/seed box:/seed)

    assert Microsandbox.remove("box") == :ok
    assert arguments.() == ~w(remove --force --quiet box)
  end

  test "says why something failed", %{stub: stub} do
    stub.("echo 'error: sandbox not found: box' >&2; exit 1")
    assert {:error, reason} = Microsandbox.remove("box")
    assert Microsandbox.describe_failure(reason) == "error: sandbox not found: box"

    stub.("yes")
    opts = [dir: "/", timeout: 5000, max_bytes: 10]
    assert Microsandbox.exec("box", ["yes"], opts) == {:error, :too_large}

    Application.put_env(:taiichi, :msb_executable, "no-such-msb")
    assert {:error, reason} = Microsandbox.create("box", @sandbox)
    assert Microsandbox.describe_failure(reason) =~ "`no-such-msb` was not found"
  end
end
