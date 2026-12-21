defmodule TaiichiWeb.FactoryLiveTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Taiichi.Factories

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

  setup :register_and_log_in_user

  test "the Factories screen lists Factories", %{conn: conn} do
    {:ok, factory} = Factories.create_factory(%{name: "Goal", definition: @goal_factory})

    {:ok, view, _html} = live(conn, ~p"/factories")

    assert has_element?(view, "#factories-#{factory.id}", "Goal")
  end

  test "creates a Factory from the Phase 1 goal definition", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/factories/new")

    {:ok, view, _html} =
      view
      |> form("#factory-form", factory: %{name: "Goal", definition: @goal_factory})
      |> render_submit()
      |> follow_redirect(conn, ~p"/factories")

    assert [factory] = Factories.list_factories()
    assert has_element?(view, "#factories-#{factory.id}", "Goal")
  end

  test "shows parse errors inline and refuses to save", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/factories/new")

    bad = String.replace(@goal_factory, "approved: done", "approved: dne")

    view
    |> form("#factory-form", factory: %{name: "Bad", definition: bad})
    |> render_submit()

    assert has_element?(
             view,
             "#factory-form",
             ~s(routing.stations.review.next.approved: unknown station "dne")
           )

    assert Factories.list_factories() == []
  end

  test "editing saves a new Factory Version", %{conn: conn} do
    {:ok, factory} = Factories.create_factory(%{name: "Goal", definition: @goal_factory})
    changed = String.replace(@goal_factory, "Write the code", "Write code")

    {:ok, view, _html} = live(conn, ~p"/factories/#{factory}/edit")

    assert has_element?(view, "#factory_definition", "start: plan")

    {:ok, _view, _html} =
      view
      |> form("#factory-form", factory: %{definition: changed})
      |> render_submit()
      |> follow_redirect(conn, ~p"/factories")

    assert [_first, second] = Factories.list_factory_versions(factory)
    assert second.definition == changed
  end

  test "shows the Agent that works at each agent Station", %{conn: conn} do
    definition =
      @goal_factory
      |> String.replace(
        "description: Put together an implementation approach\n",
        "description: Put together an implementation approach\n      agent: planner\n"
      )
      |> Kernel.<>("""
      agents:
        planner:
          description: Writes the plan
          tools: [read_repo]
      """)

    {:ok, factory} = Factories.create_factory(%{name: "Goal", definition: definition})

    {:ok, view, _html} = live(conn, ~p"/factories/#{factory}/edit")

    assert has_element?(view, "#station-plan [data-role=agent]", "planner")
    assert has_element?(view, "#station-review")
    refute has_element?(view, "#station-review [data-role=agent]")
  end
end
