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
               rework: []
             },
             "implement" => %{
               description: "Write the code and tests",
               next: "review",
               artifact: :optional,
               rework: []
             },
             "review" => %{
               description: "Review the changes locally",
               next: %{"approved" => "done", "rejected" => "implement"},
               artifact: :optional,
               rework: ["rejected"]
             },
             "done" => %{
               description: "The change is finished",
               next: nil,
               artifact: :optional,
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
    agents: {}
    """

    assert {:error, ["agents: unknown section"]} = Definition.parse(yaml)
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
            agent: planner
            owner: me
            description: 3
            next: done
          done:
      """

      assert {:error, errors} = Definition.parse(yaml)

      assert errors == [
               "routing.stations.plan.agent: unknown key",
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
end
