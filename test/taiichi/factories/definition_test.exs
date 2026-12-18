defmodule Taiichi.Factories.DefinitionTest do
  use ExUnit.Case, async: true

  alias Taiichi.Factories.Definition

  @goal_factory """
  start: plan

  nodes:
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

    assert definition.nodes == %{
             "plan" => %{
               description: "Put together an implementation approach",
               next: "implement"
             },
             "implement" => %{description: "Write the code and tests", next: "review"},
             "review" => %{
               description: "Review the changes locally",
               next: %{"approved" => "done", "rejected" => "implement"}
             },
             "done" => %{description: "The change is finished", next: nil}
           }
  end

  test "a Node without next is a Terminal Node" do
    assert {:ok, definition} = Definition.parse("start: done\nnodes:\n  done: {}\n")
    assert definition.nodes["done"].next == nil
  end

  test "accepts a one-entry Outcome map" do
    yaml = """
    start: a
    nodes:
      a:
        next:
          ok: b
      b:
    """

    assert {:ok, definition} = Definition.parse(yaml)
    assert definition.nodes["a"].next == %{"ok" => "b"}
  end

  test "rejects malformed YAML" do
    assert {:error, [error]} = Definition.parse("start: [plan")
    assert error =~ "malformed YAML"
  end

  test "rejects a missing start" do
    assert {:error, ["start: is required"]} = Definition.parse("nodes:\n  a: {}\n")
  end

  test "rejects a start naming an unknown Node" do
    assert {:error, [~s(start: unknown node "nope")]} =
             Definition.parse("start: nope\nnodes:\n  a: {}\n")
  end

  test "rejects unknown next targets with path-addressed errors" do
    yaml = """
    start: plan
    nodes:
      plan:
        next: ghost
      review:
        next:
          approved: dne
          rejected: plan
    """

    assert {:error, errors} = Definition.parse(yaml)

    assert Enum.sort(errors) == [
             ~s(nodes.plan.next: unknown node "ghost"),
             ~s(nodes.review.next.approved: unknown node "dne")
           ]
  end

  test "rejects missing or empty nodes" do
    assert {:error, ["nodes: is required"]} = Definition.parse("start: a\n")

    assert {:error, ["nodes: must be a non-empty mapping of node names"]} =
             Definition.parse("start: a\nnodes: []\n")
  end

  test "rejects a next that is neither a Node name nor an Outcome map" do
    yaml = """
    start: a
    nodes:
      a:
        next: [b]
      b:
    """

    assert {:error, ["nodes.a.next: must be a node name or a map of outcome to node name"]} =
             Definition.parse(yaml)
  end

  test "rejects an empty or non-mapping document" do
    assert {:error, ["definition must be a mapping"]} = Definition.parse("- a\n")
    assert {:error, ["start: is required", "nodes: is required"]} = Definition.parse("")
  end

  test "rejects a Node unreachable from start" do
    yaml = """
    start: a
    nodes:
      a:
        next: done
      orphan:
        next: done
      done:
    """

    assert {:error, ["nodes.orphan: unreachable from start"]} = Definition.parse(yaml)
  end

  test "rejects a Factory with no reachable Terminal Node" do
    yaml = """
    start: a
    nodes:
      a:
        next: b
      b:
        next: a
    """

    assert {:error, ["start: no Terminal Node is reachable"]} = Definition.parse(yaml)
  end

  test "accepts a rejection loop when a Terminal Node is reachable" do
    yaml = """
    start: implement
    nodes:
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
end
