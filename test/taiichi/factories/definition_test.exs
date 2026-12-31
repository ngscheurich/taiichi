defmodule Taiichi.Factories.DefinitionTest do
  use ExUnit.Case, async: true

  alias Taiichi.Factories.Definition

  @goal_factory """
  routing:
    start: plan

    stations:
      plan:
        description: Put together an implementation approach
        next: implement

      implement:
        description: Write the code and tests
        next: review

      review:
        description: Review the changes locally
        next:
          approved: done
          rejected: implement

      done:
        description: The change is finished
  """

  test "parses the Phase 1 goal Factory" do
    assert {:ok, definition} = Definition.parse(@goal_factory)

    assert definition.start == "plan"

    assert definition.stations == %{
             "plan" => %{
               description: "Put together an implementation approach",
               next: "implement",
               artifact: :optional,
               agent: nil,
               inspection: false,
               rework: []
             },
             "implement" => %{
               description: "Write the code and tests",
               next: "review",
               artifact: :optional,
               agent: nil,
               inspection: false,
               rework: []
             },
             "review" => %{
               description: "Review the changes locally",
               next: %{"approved" => "done", "rejected" => "implement"},
               artifact: :optional,
               agent: nil,
               inspection: false,
               rework: ["rejected"]
             },
             "done" => %{
               description: "The change is finished",
               next: nil,
               artifact: :optional,
               agent: nil,
               inspection: false,
               rework: []
             }
           }
  end

  test "a Station without next is a Final Station" do
    assert {:ok, definition} =
             Definition.parse("routing:\n  start: done\n  stations:\n    done: {}\n")

    assert definition.stations["done"].next == nil
  end

  test "accepts a one-entry Disposition map" do
    yaml = """
    routing:
      start: a
      stations:
        a:
          next:
            ok: b
        b:
    """

    assert {:ok, definition} = Definition.parse(yaml)
    assert definition.stations["a"].next == %{"ok" => "b"}
  end

  test "rejects malformed YAML" do
    assert {:error, [error]} = Definition.parse("start: [plan")
    assert error =~ "malformed YAML"
  end

  test "rejects a missing start" do
    assert {:error, ["routing.start: is required"]} =
             Definition.parse("routing:\n  stations:\n    a: {}\n")
  end

  test "rejects a start naming an unknown Station" do
    assert {:error, [~s(routing.start: unknown station "nope")]} =
             Definition.parse("routing:\n  start: nope\n  stations:\n    a: {}\n")
  end

  test "rejects unknown next targets with path-addressed errors" do
    yaml = """
    routing:
      start: plan
      stations:
        plan:
          next: ghost
        review:
          next:
            approved: dne
            rejected: plan
    """

    assert {:error, errors} = Definition.parse(yaml)

    assert Enum.sort(errors) == [
             ~s(routing.stations.plan.next: unknown station "ghost"),
             ~s(routing.stations.review.next.approved: unknown station "dne")
           ]
  end

  test "rejects missing or empty stations" do
    assert {:error, ["routing.stations: is required"]} =
             Definition.parse("routing:\n  start: a\n")

    assert {:error, ["routing.stations: must be a non-empty mapping of station names"]} =
             Definition.parse("routing:\n  start: a\n  stations: []\n")
  end

  test "rejects a next that is neither a Station name nor a Disposition map" do
    yaml = """
    routing:
      start: a
      stations:
        a:
          next: [b]
        b:
    """

    assert {:error,
            [
              "routing.stations.a.next: must be a station name or a map of disposition to station name"
            ]} =
             Definition.parse(yaml)
  end

  test "rejects an empty or non-mapping document" do
    assert {:error, ["definition must be a mapping"]} = Definition.parse("- a\n")
    assert {:error, ["routing: is required"]} = Definition.parse("")
  end

  test "rejects a missing or non-mapping routing" do
    assert {:error, ["routing: is required"]} = Definition.parse("routing:\n")
    assert {:error, ["routing: must be a mapping"]} = Definition.parse("routing: [a]\n")
  end

  test "rejects an empty routing" do
    assert {:error, ["routing.start: is required", "routing.stations: is required"]} =
             Definition.parse("routing: {}\n")
  end

  test "rejects unknown top-level sections" do
    yaml = """
    routing:
      start: done
      stations:
        done:
    kanban: {}
    """

    assert {:error, ["kanban: unknown section"]} = Definition.parse(yaml)
  end

  test "points a top-level start or stations at routing" do
    yaml = """
    start: done
    stations:
      done:
    """

    assert {:error, errors} = Definition.parse(yaml)

    assert Enum.sort(errors) == [
             "routing: is required",
             "start: belongs under routing",
             "stations: belongs under routing"
           ]
  end

  test "rejects a Station unreachable from start" do
    yaml = """
    routing:
      start: a
      stations:
        a:
          next: done
        orphan:
          next: done
        done:
    """

    assert {:error, ["routing.stations.orphan: unreachable from start"]} = Definition.parse(yaml)
  end

  test "rejects a Factory with no reachable Final Station" do
    yaml = """
    routing:
      start: a
      stations:
        a:
          next: b
        b:
          next: a
    """

    assert {:error, ["routing.start: no Final Station is reachable"]} = Definition.parse(yaml)
  end

  test "accepts a Rework loop when a Final Station is reachable" do
    yaml = """
    routing:
      start: implement
      stations:
        implement:
          next: review
        review:
          next:
            approved: done
            rejected: implement
        done:
    """

    assert {:ok, _definition} = Definition.parse(yaml)
  end

  describe "artifact" do
    test "a Station's artifact is required or optional, optional by default" do
      yaml = """
      routing:
        start: plan
        stations:
          plan:
            artifact: required
            next: implement
          implement:
            artifact: optional
            next: done
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      assert Definition.artifact_required?(definition, "plan")
      refute Definition.artifact_required?(definition, "implement")
      refute Definition.artifact_required?(definition, "done")
    end

    test "rejects any other artifact value" do
      yaml = """
      routing:
        start: plan
        stations:
          plan:
            artifact: yes please
            next: done
          done:
      """

      assert {:error, ["routing.stations.plan.artifact: must be required or optional"]} =
               Definition.parse(yaml)
    end
  end

  describe "unknown keys" do
    test "rejects unknown Station keys, reporting each" do
      yaml = """
      routing:
        start: plan
        stations:
          plan:
            owner: me
            description: 3
            next: done
          done:
      """

      assert {:error, errors} = Definition.parse(yaml)

      assert errors == [
               "routing.stations.plan.owner: unknown key",
               "routing.stations.plan.description: must be text"
             ]
    end

    test "rejects unknown keys in routing" do
      yaml = """
      routing:
        start: done
        finish: done
        stations:
          done:
      """

      assert {:error, ["routing.finish: unknown key"]} = Definition.parse(yaml)
    end
  end

  describe "rework" do
    test "a Disposition back to a Station on every path here is Rework" do
      yaml = """
      routing:
        start: plan
        stations:
          plan:
            next: implement
          implement:
            next: local_review
          local_review:
            next:
              approved: peer_review
              rejected: implement
          peer_review:
            next:
              approved: done
              rejected: implement
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      assert Definition.rework?(definition, "local_review", "rejected")
      assert Definition.rework?(definition, "peer_review", "rejected")
      refute Definition.rework?(definition, "local_review", "approved")
      refute Definition.rework?(definition, "peer_review", "approved")
      refute Definition.rework?(definition, "done", nil)
    end

    test "a Disposition back to the same Station is Rework, whatever its name" do
      yaml = """
      routing:
        start: review
        stations:
          review:
            next:
              approved: done
              sent_back: review
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      assert Definition.rework?(definition, "review", "sent_back")
      refute Definition.rework?(definition, "review", "approved")
    end

    test "a Disposition across to another branch is not Rework" do
      yaml = """
      routing:
        start: triage
        stations:
          triage:
            next:
              bug: fix
              feature: build
          fix:
            next:
              fixed: done
              escalate: build
          build:
            next: done
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      refute Definition.rework?(definition, "fix", "escalate")
    end

    test "a Disposition back to a Station that some path skips is not Rework" do
      yaml = """
      routing:
        start: plan
        stations:
          plan:
            next:
              quick: implement
              careful: design
          design:
            next: implement
          implement:
            next:
              rejected: design
              approved: done
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      refute Definition.rework?(definition, "implement", "rejected")
    end

    test "ignores a rework key, so older Factory Versions still parse" do
      yaml = """
      routing:
        start: review
        stations:
          review:
            next:
              approved: done
              rejected: review
            rework: [approved]
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      assert Definition.rework?(definition, "review", "rejected")
      refute Definition.rework?(definition, "review", "approved")
    end
  end

  describe "agents" do
    @phase_2_goal """
    routing:
      start: plan

      stations:
        plan:
          description: Put together an implementation approach
          agent: planner
          artifact: required
          inspection: required
          next: implement

        implement:
          description: Write the code and tests
          agent: builder
          artifact: required
          next: review

        review:
          description: Review the changes locally
          next:
            approved: done
            rejected: implement

        done:
          description: The change is finished

    agents:
      planner:
        description: Reads the Task and writes an implementation plan
        prompt: Write a step-by-step plan. Do not change any files.
        model: claude-opus-5-5
        tools: [read_repo]

      builder:
        description: Implements the plan, including code and tests
        prompt: Implement the plan. Keep the tests passing.
        model: claude-sonnet-5-5
        tools: [read_repo, write_repo, "Bash(mix test *)"]
    """

    test "parses the Phase 2 goal Factory" do
      assert {:ok, definition} = Definition.parse(@phase_2_goal)

      assert definition.agents == %{
               "planner" => %{
                 description: "Reads the Task and writes an implementation plan",
                 prompt: "Write a step-by-step plan. Do not change any files.",
                 model: "claude-opus-5-5",
                 tools: ["read_repo"]
               },
               "builder" => %{
                 description: "Implements the plan, including code and tests",
                 prompt: "Implement the plan. Keep the tests passing.",
                 model: "claude-sonnet-5-5",
                 tools: ["read_repo", "write_repo", "Bash(mix test *)"]
               }
             }

      assert Definition.agent(definition, "plan") == "planner"
      assert Definition.agent(definition, "implement") == "builder"
      assert Definition.agent(definition, "review") == nil
      assert Definition.inspection_required?(definition, "plan")
      refute Definition.inspection_required?(definition, "implement")
    end

    test "rejects unknown Agent keys and non-text fields" do
      yaml = """
      routing:
        start: done
        stations:
          done:
      agents:
        planner:
          prompt: 3
          temperature: 0.2
        builder: nope
      """

      assert {:error, errors} = Definition.parse(yaml)

      assert errors == [
               "agents.builder: must be a mapping",
               "agents.planner.temperature: unknown key",
               "agents.planner.prompt: must be text"
             ]
    end

    test "rejects an agents section that is not a mapping" do
      yaml = "routing:\n  start: done\n  stations:\n    done:\nagents: [planner]\n"
      assert {:error, ["agents: must be a mapping of agent names"]} = Definition.parse(yaml)
    end

    test "accepts every abstract tool name" do
      tools = Definition.abstract_tools()
      assert Enum.sort(tools) == ["read_repo", "shell", "write_repo"]
      list = "tools: [#{Enum.join(tools, ", ")}]\n"
      yaml = String.replace(@phase_2_goal, "tools: [read_repo]\n", list)
      assert {:ok, definition} = Definition.parse(yaml)
      assert definition.agents["planner"].tools == tools
    end

    test "rejects unknown abstract tool names and non-list tools" do
      yaml = """
      routing:
        start: done
        stations:
          done:
      agents:
        planner:
          tools: [read_repo, run_tests, 3]
        builder:
          tools: shell
      """

      assert {:error, errors} = Definition.parse(yaml)

      assert errors == [
               "agents.builder.tools: must be a list of tool names",
               ~s(agents.planner.tools: unknown tool "run_tests"),
               "agents.planner.tools: must be a list of tool names"
             ]
    end

    test "rejects a Station naming an undefined Agent" do
      yaml = String.replace(@phase_2_goal, "agent: builder", "agent: coder")

      assert {:error, [~s(routing.stations.implement.agent: unknown agent "coder")]} =
               Definition.parse(yaml)
    end

    test "rejects an Agent on a Station with several successors" do
      yaml =
        String.replace(
          @phase_2_goal,
          "description: Review the changes locally\n",
          "description: Review the changes locally\n      agent: builder\n"
        )

      assert {:error, [error]} = Definition.parse(yaml)
      assert error =~ "routing.stations.review.agent: "
      assert error =~ "several successors"
    end

    test "rejects an Agent on a Final Station, where it would never work" do
      yaml =
        String.replace(
          @phase_2_goal,
          "description: The change is finished\n",
          "description: The change is finished\n      agent: builder\n"
        )

      assert {:error, [error]} = Definition.parse(yaml)
      assert error =~ "routing.stations.done.agent: "
      assert error =~ "next"
    end

    test "inspection is required or absent, and only alongside an agent" do
      yaml = """
      routing:
        start: a
        stations:
          a:
            inspection: required
            next: b
          b:
            agent: worker
            inspection: optional
            next: c
          c:
            agent: worker
            inspection: required
            next: d
          d:
      agents:
        worker:
      """

      assert {:error, errors} = Definition.parse(yaml)

      assert errors == [
               "routing.stations.a.inspection: requires an agent",
               "routing.stations.b.inspection: must be required"
             ]
    end

    test "inspection is independent of artifact" do
      yaml = String.replace(@phase_2_goal, "artifact: required\n      inspection", "inspection")
      assert {:ok, definition} = Definition.parse(yaml)
      assert Definition.inspection_required?(definition, "plan")
      refute Definition.artifact_required?(definition, "plan")
    end
  end

  describe "sandbox" do
    @with_agent """
    routing:
      start: plan
      stations:
        plan:
          agent: planner
          next: done
        done:
    agents:
      planner:
    """

    @required "image: alpine, cpus: 1, memory: 512M"

    defp parse_sandbox(section), do: Definition.parse(@with_agent <> "sandbox: #{section}\n")

    test "parses every key" do
      yaml =
        @with_agent <>
          """
          sandbox:
            image: ghcr.io/example/project:latest
            cpus: 2
            memory: 2G
            policy: allowlist
            allow: [hex.pm, "*.example.com"]
            host_ports: [5432, 6379]
            secrets:
              API_TOKEN:
                from_env: PROJECT_API_TOKEN
                allow: [api.example.com]
          """

      assert {:ok, definition} = Definition.parse(yaml)

      assert definition.sandbox == %{
               image: "ghcr.io/example/project:latest",
               cpus: 2,
               memory: "2G",
               policy: :allowlist,
               allow: ["hex.pm", "*.example.com"],
               host_ports: [5432, 6379],
               secrets: %{
                 "API_TOKEN" => %{from_env: "PROJECT_API_TOKEN", allow: ["api.example.com"]}
               }
             }
    end

    test "allow, host_ports, and secrets are optional" do
      for policy <- [:public, :none] do
        assert {:ok, %{sandbox: sandbox}} = parse_sandbox("{#{@required}, policy: #{policy}}")
        assert %{policy: ^policy, allow: [], host_ports: [], secrets: secrets} = sandbox
        assert secrets == %{}
      end
    end

    test "a definition without the section has no sandbox" do
      assert {:ok, %{sandbox: nil}} = Definition.parse(@with_agent)
    end

    test "rejects an empty section, rather than running without a sandbox" do
      assert parse_sandbox("") == {:error, ["sandbox: must be a mapping"]}
      assert parse_sandbox("[alpine]") == {:error, ["sandbox: must be a mapping"]}
    end

    test "image, cpus, memory, and policy are required" do
      assert parse_sandbox("{}") ==
               {:error,
                [
                  "sandbox.image: is required",
                  "sandbox.cpus: is required",
                  "sandbox.memory: is required",
                  "sandbox.policy: is required"
                ]}
    end

    test "rejects unknown keys and wrong values" do
      assert parse_sandbox("{image: --privileged, cpus: 0, memory: 2048, policy: open, disk: 1G}") ==
               {:error,
                [
                  "sandbox.disk: unknown key",
                  "sandbox.image: must be an image name, such as alpine:3.22",
                  "sandbox.cpus: must be a whole number above 0",
                  "sandbox.memory: must be a size, such as 512M or 2G",
                  "sandbox.policy: must be public, allowlist, or none"
                ]}
    end

    test "allow is required with allowlist, and an error otherwise" do
      assert parse_sandbox("{#{@required}, policy: allowlist}") ==
               {:error, ["sandbox.allow: is required when policy is allowlist"]}

      assert parse_sandbox("{#{@required}, policy: allowlist, allow: []}") ==
               {:error, ["sandbox.allow: must be a non-empty list of hosts"]}

      for policy <- ["public", "none"] do
        assert parse_sandbox("{#{@required}, policy: #{policy}, allow: [hex.pm]}") ==
                 {:error, ["sandbox.allow: is valid only when policy is allowlist"]}
      end
    end

    test "allow lists host names, without scheme, port, or path" do
      hosts = ["https://hex.pm", "hex.pm:443", "hex.pm/packages", "*.com", "*", "a.com,b.com"]

      assert parse_sandbox("{#{@required}, policy: allowlist, allow: #{inspect(hosts)}}") ==
               {:error, Enum.map(hosts, &~s(sandbox.allow: invalid host "#{&1}"))}

      assert parse_sandbox("{#{@required}, policy: allowlist, allow: [3]}") ==
               {:error, ["sandbox.allow: must be a non-empty list of hosts"]}
    end

    test "host_ports lists unique ports, and is an error with none" do
      assert {:ok, %{sandbox: %{host_ports: [1, 65_535]}}} =
               parse_sandbox("{#{@required}, policy: public, host_ports: [1, 65535]}")

      for ports <- ["[0]", "[65536]", ~s(["80"]), "80"] do
        assert parse_sandbox("{#{@required}, policy: public, host_ports: #{ports}}") ==
                 {:error, ["sandbox.host_ports: must be a list of ports from 1 to 65535"]}
      end

      assert parse_sandbox("{#{@required}, policy: public, host_ports: [80, 80]}") ==
               {:error, ["sandbox.host_ports: must not repeat a port"]}

      assert parse_sandbox("{#{@required}, policy: none, host_ports: [80]}") ==
               {:error, ["sandbox.host_ports: is not valid when policy is none"]}
    end

    test "a secret requires from_env and allow" do
      secrets = """
      {A: {}, B: {from_env: "$B", allow: [], value: x}, C: hunter2, D-E: {from_env: D, allow: [d.com]}}
      """

      assert parse_sandbox("{#{@required}, policy: public, secrets: #{String.trim(secrets)}}") ==
               {:error,
                [
                  "sandbox.secrets.A.from_env: is required",
                  "sandbox.secrets.A.allow: is required",
                  "sandbox.secrets.B.value: unknown key",
                  "sandbox.secrets.B.from_env: must be the name of an environment variable",
                  "sandbox.secrets.B.allow: must be a non-empty list of hosts",
                  "sandbox.secrets.C: must be a mapping",
                  "sandbox.secrets.D-E: must be a valid environment variable name"
                ]}

      assert parse_sandbox("{#{@required}, policy: public, secrets: [A]}") ==
               {:error, ["sandbox.secrets: must be a mapping of secret names"]}
    end

    test "rejects a sandbox in a Factory without Agents, where it would do nothing" do
      yaml = """
      routing:
        start: done
        stations:
          done:
      sandbox: {#{@required}, policy: public}
      """

      error = "sandbox: only Agents work in a sandbox, and this Factory has none"
      assert Definition.parse(yaml) == {:error, [error]}
      assert Definition.parse(yaml <> "agents: {}\n") == {:error, [error]}
    end
  end
end
