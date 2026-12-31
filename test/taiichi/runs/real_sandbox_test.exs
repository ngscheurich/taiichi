defmodule Taiichi.Runs.RealSandboxTest do
  @moduledoc """
  Runs with real sandboxes, for what a fake one cannot show. They need `msb`, KVM, and
  the network: `mix test --only sandbox`.
  """
  use Taiichi.DataCase

  import Taiichi.RunsFixtures

  alias Taiichi.Sandboxes
  alias Taiichi.Sandboxes.Microsandbox

  @moduletag :sandbox
  @moduletag :tmp_dir
  @moduletag timeout: to_timeout(minute: 5)

  # A small image with Git.
  @definition """
  routing:
    start: plan
    stations:
      plan:
        next: implement
      implement:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  sandbox: {image: "alpine/git:latest", cpus: 1, memory: 256M, POLICY}
  """

  setup %{tmp_dir: dir} = context do
    Application.put_env(:taiichi, :sandbox_provider, Microsandbox)
    on_exit(fn -> Application.put_env(:taiichi, :sandbox_provider, Taiichi.FakeSandbox) end)

    scope = Taiichi.AccountsFixtures.user_scope_fixture()
    definition = String.replace(@definition, "POLICY", Map.get(context, :policy, "policy: none"))
    context = Map.put(agent_project_fixture(dir, definition), :scope, scope)
    run = start_run(context)
    on_exit(fn -> Microsandbox.remove(run.sandbox_name) end)
    Map.merge(context, %{repo: context.project.repo_dir, run: run})
  end

  defp guest(run, script) do
    opts = [dir: "/workspace", timeout: to_timeout(minute: 1)]
    Sandboxes.exec(run.sandbox_name, ["sh", "-c", script], opts)
  end

  defp get(run, url), do: guest(run, "wget -q -T 8 -O - #{url} | head -c 200")

  test "a Run goes from start to finish", %{repo: repo, run: run, scope: scope} do
    branch = "taiichi/run-#{run.id}"

    assert guest(run, "git for-each-ref --format='%(refname)'") == {:ok, "refs/heads/#{branch}\n"}
    # Nothing of this machine's disk is there.
    assert {:error, {:exit, _, _}} = guest(run, "ls '#{repo}'")

    {:ok, _} = guest(run, "printf '#!/bin/sh\\n' > run.sh; chmod 755 run.sh; ln -s run.sh link")
    assert complete_open_operation(scope, run.id, %{}) == {:ok, "implement"}
    tree = git!(repo, ["ls-tree", "--format=%(objectmode) %(path)", branch])
    assert tree == "100644 README.md\n120000 link\n100755 run.sh"

    {:ok, _} =
      guest(run, """
      git init -q nested && cd nested && git config user.name g && git config user.email g@g
      echo 'f filter=x' > .gitattributes && echo 1 > f && git add -A && git commit -qm n
      git config core.fsmonitor /workspace/run.sh && git config filter.x.clean /workspace/run.sh
      """)

    assert complete_open_operation(scope, run.id, %{}) == {:ok, "done"}
    assert git!(repo, ["ls-tree", branch, "nested"]) =~ "160000 commit"
    assert {:error, reason} = guest(run, "true")
    assert Microsandbox.describe_failure(reason) =~ "not found"
  end

  test "policy none reaches nothing", %{run: run} do
    {:ok, name} = get(run, "https://example.com")
    assert name =~ "bad address"
    # By address, `msb` itself answers.
    {:ok, address} = get(run, "http://1.1.1.1")
    assert address =~ "403"
  end

  @tag policy: "policy: allowlist, allow: [example.com]"
  test "an allowlist reaches only its hosts", %{run: run} do
    {:ok, allowed} = get(run, "https://example.com")
    assert allowed =~ "Example Domain"
    {:ok, refused} = get(run, "https://hex.pm")
    assert refused =~ "bad address"
  end

  @tag policy: "policy: public"
  test "policy public reaches the internet, but not this machine", %{run: run} do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listener)

    {:ok, public} = get(run, "https://example.com")
    assert public =~ "Example Domain"
    {:ok, _refused} = get(run, "http://host.microsandbox.internal:#{port}")
    assert :gen_tcp.accept(listener, 0) == {:error, :timeout}
  end
end
