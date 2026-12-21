defmodule TaiichiWeb.TaskLiveTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Taiichi.{Factories, Projects}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: work
    stations:
      work:
        next: done
      done: {}
  """

  setup :register_and_log_in_user

  setup %{tmp_dir: dir} do
    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{name: "Taiichi", task_dir: dir, default_factory_id: factory.id})

    %{project: project}
  end

  test "Project rows link to the Project's Task list", %{conn: conn, project: project} do
    {:ok, view, _html} = live(conn, ~p"/projects")

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#project-link-#{project.id}") |> render_click()

    assert to == ~p"/projects/#{project}"
  end

  test "the Project page lists its Tasks with titles and links", %{
    conn: conn,
    project: project,
    tmp_dir: dir
  } do
    File.mkdir_p!(Path.join(dir, "sub"))
    File.write!(Path.join(dir, "sub/fix.md"), "# Fix the widget\n\nIt is broken.\n")

    {:ok, view, _html} = live(conn, ~p"/projects/#{project}")

    assert has_element?(
             view,
             "#tasks a[href='/projects/#{project.id}/tasks/sub/fix.md']",
             "Fix the widget"
           )
  end

  test "a missing Task directory shows an empty state", %{
    conn: conn,
    project: project,
    tmp_dir: dir
  } do
    File.rm_rf!(dir)

    {:ok, view, _html} = live(conn, ~p"/projects/#{project}")

    assert has_element?(view, "#tasks-empty")
  end

  test "the Task page shows the Task's title and description", %{
    conn: conn,
    project: project,
    tmp_dir: dir
  } do
    File.mkdir_p!(Path.join(dir, "sub"))
    File.write!(Path.join(dir, "sub/fix.md"), "# Fix the widget\n\nIt is broken.\n")

    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/sub/fix.md")

    assert has_element?(view, "#task-title", "Fix the widget")
    assert has_element?(view, "#task-description", "It is broken.")
  end

  test "the Task page reports a missing Task file", %{conn: conn, project: project} do
    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/gone.md")

    assert has_element?(view, "#task-missing")
  end
end
