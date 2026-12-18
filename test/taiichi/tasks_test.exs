defmodule Taiichi.TasksTest do
  use ExUnit.Case, async: true

  alias Taiichi.Tasks
  alias Taiichi.Tasks.Task

  @moduletag :tmp_dir

  test "lists the .md files in the Task directory by relative path", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "b.md"), "# Second task\n\nDo it.\n")
    File.mkdir_p!(Path.join(dir, "sub"))
    File.write!(Path.join(dir, "sub/a.md"), "No heading here\n")
    File.write!(Path.join(dir, "notes.txt"), "ignored")

    assert [
             %Task{path: "b.md", title: "Second task"},
             %Task{path: "sub/a.md", title: "a"}
           ] = Tasks.list_tasks(dir)
  end

  test "a missing or empty Task directory has no Tasks", %{tmp_dir: dir} do
    assert Tasks.list_tasks(dir) == []
    assert Tasks.list_tasks(Path.join(dir, "missing")) == []
  end

  test "reads a Task's title and description on demand", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "t.md"), "# Fix it\n\nThe widget is broken.\n")

    assert {:ok, %Task{path: "t.md", title: "Fix it", description: "The widget is broken."}} =
             Tasks.get_task(dir, "t.md")

    File.write!(Path.join(dir, "t.md"), "# Renamed\n")
    assert {:ok, %Task{title: "Renamed", description: ""}} = Tasks.get_task(dir, "t.md")
  end

  test "reports a missing Task file as not found", %{tmp_dir: dir} do
    assert Tasks.get_task(dir, "gone.md") == {:error, :not_found}
  end

  test "refuses paths outside the Task directory", %{tmp_dir: dir} do
    File.mkdir_p!(Path.join(dir, "tasks"))
    File.write!(Path.join(dir, "secret.md"), "# Secret\n")

    assert Tasks.get_task(Path.join(dir, "tasks"), "../secret.md") == {:error, :not_found}

    assert Tasks.get_task(Path.join(dir, "tasks"), Path.join(dir, "secret.md")) ==
             {:error, :not_found}
  end
end
