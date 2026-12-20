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
        rework: [rejected]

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
               rework: []
             },
             "implement" => %{
               description: "Write the code and tests",
               next: "review",
               rework: []
             },
             "review" => %{
               description: "Review the changes locally",
               next: %{"approved" => "done", "rejected" => "implement"},
               rework: ["rejected"]
             },
             "done" => %{description: "The change is finished", next: nil, rework: []}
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
          rework: [rejected]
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
          rework: [rejected]
        done:
    """

    assert {:ok, _definition} = Definition.parse(yaml)
  end

  describe "rework" do
    test "rework?/3 is true only for a Station's listed Rework Dispositions" do
      yaml = """
      routing:
        start: review
        stations:
          review:
            next:
              approved: done
              rejected: review
              sent_back: review
            rework: [sent_back]
          done:
      """

      assert {:ok, definition} = Definition.parse(yaml)
      assert Definition.rework?(definition, "review", "sent_back")
      refute Definition.rework?(definition, "review", "rejected")
      refute Definition.rework?(definition, "review", "approved")
      refute Definition.rework?(definition, "done", nil)
    end

    test "rejects a rework entry that is not one of the Station's Dispositions" do
      yaml = """
      routing:
        start: review
        stations:
          review:
            next:
              approved: done
              rejected: review
            rework: [rejected, nope]
          done:
      """

      assert {:error, [~s(routing.stations.review.rework: unknown disposition "nope")]} =
               Definition.parse(yaml)
    end

    test "rejects rework that is not a list of Disposition names" do
      yaml = """
      routing:
        start: review
        stations:
          review:
            next:
              approved: done
              rejected: review
            rework: rejected
          done:
      """

      assert {:error, ["routing.stations.review.rework: must be a list of disposition names"]} =
               Definition.parse(yaml)
    end

    test "rejects rework on a Station without a Disposition map" do
      yaml = """
      routing:
        start: a
        stations:
          a:
            next: done
            rework: [rejected]
          done:
            rework: []
      """

      assert {:error, errors} = Definition.parse(yaml)

      assert errors == [
               "routing.stations.a.rework: needs a map of dispositions in next",
               "routing.stations.done.rework: needs a map of dispositions in next"
             ]
    end
  end
end
