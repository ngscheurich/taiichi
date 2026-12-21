defmodule TaiichiWeb.ProjectLiveTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Taiichi.{Factories, Projects}

  @definition """
  routing:
    start: work
    stations:
      work:
        next: done
      done: {}
  """

  setup :register_and_log_in_user

  setup do
    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})
    %{factory: factory}
  end

  test "the Projects screen lists Projects with their default Factory", %{
    conn: conn,
    factory: factory
  } do
    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/tmp/t",
        default_factory_id: factory.id
      })

    {:ok, view, _html} = live(conn, ~p"/projects")

    assert has_element?(view, "#projects-#{project.id}", "Taiichi")
    assert has_element?(view, "#projects-#{project.id}", "Simple")
  end

  test "the Factory badge links to the Project's default Factory", %{
    conn: conn,
    factory: factory
  } do
    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/tmp/t",
        default_factory_id: factory.id
      })

    {:ok, view, _html} = live(conn, ~p"/projects")

    assert {:ok, _view, _html} =
             view
             |> element("#project-factory-#{project.id}")
             |> render_click()
             |> follow_redirect(conn, ~p"/factories/#{factory}/edit")
  end

  test "creates a Project", %{conn: conn, factory: factory} do
    {:ok, view, _html} = live(conn, ~p"/projects/new")

    {:ok, view, _html} =
      view
      |> form("#project-form",
        project: %{
          name: "Taiichi",
          task_dir: "/tmp/t",
          repo_dir: "/code/taiichi",
          default_factory_id: factory.id
        }
      )
      |> render_submit()
      |> follow_redirect(conn, ~p"/projects")

    assert [project] = Projects.list_projects()
    assert project.repo_dir == "/code/taiichi"
    assert has_element?(view, "#projects-#{project.id}", "Taiichi")
  end

  test "refuses a Project without a default Factory", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/projects/new")

    view
    |> form("#project-form",
      project: %{name: "Taiichi", task_dir: "/tmp/t", default_factory_id: ""}
    )
    |> render_submit()

    assert has_element?(view, "#project-form", "can't be blank")
    assert Projects.list_projects() == []
  end

  test "edits a Project, setting its repo_dir", %{conn: conn, factory: factory} do
    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/tmp/t",
        default_factory_id: factory.id
      })

    {:ok, view, _html} = live(conn, ~p"/projects/#{project}")

    {:ok, view, _html} =
      view |> element("#edit-project") |> render_click() |> follow_redirect(conn)

    view
    |> form("#project-form", project: %{repo_dir: "/code/taiichi"})
    |> render_submit()
    |> follow_redirect(conn, ~p"/projects/#{project}")

    assert %{name: "Taiichi", repo_dir: "/code/taiichi"} = Projects.get_project!(project.id)
  end
end
