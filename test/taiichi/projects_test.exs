defmodule Taiichi.ProjectsTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects}

  @definition """
  routing:
    start: work
    stations:
      work:
        next: done
      done: {}
  """

  setup do
    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})
    %{factory: factory}
  end

  test "creates a Project with a name, Task directory and default Factory", %{factory: factory} do
    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/tmp/tasks",
        default_factory_id: factory.id
      })

    assert [listed] = Projects.list_projects()
    assert listed.id == project.id
    assert listed.name == "Taiichi"
    assert listed.task_dir == "/tmp/tasks"
    assert listed.default_factory.name == "Simple"
  end

  test "creating a Project requires a default Factory" do
    assert {:error, changeset} =
             Projects.create_project(%{name: "Taiichi", task_dir: "/tmp/tasks"})

    assert "can't be blank" in errors_on(changeset).default_factory_id
    assert Projects.list_projects() == []
  end

  test "refuses a default Factory that does not exist" do
    assert {:error, changeset} =
             Projects.create_project(%{name: "Taiichi", task_dir: "/tmp", default_factory_id: -1})

    assert "does not exist" in errors_on(changeset).default_factory_id
  end

  test "two Projects can share the same default Factory", %{factory: factory} do
    for name <- ["One", "Two"] do
      assert {:ok, _} =
               Projects.create_project(%{
                 name: name,
                 task_dir: "/tmp/#{name}",
                 default_factory_id: factory.id
               })
    end

    assert ["Simple", "Simple"] =
             Enum.map(Projects.list_projects(), & &1.default_factory.name)
  end
end
