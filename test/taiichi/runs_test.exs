defmodule Taiichi.RunsTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Runs}
  alias Taiichi.Runs.{Run, Visit}

  @definition """
  start: plan
  nodes:
    plan:
      description: Put together an approach
      next: done
    done: {}
  """

  setup do
    on_exit(&stop_run_processes/0)

    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/nowhere",
        default_factory_id: factory.id
      })

    %{factory: factory, project: project}
  end

  test "start_run/3 persists a Run on the latest Factory Version with a Visit on start", %{
    factory: factory,
    project: project
  } do
    {:ok, _} = Factories.update_factory(factory, %{definition: @definition <> "\n"})
    latest = factory |> Factories.list_factory_versions() |> List.last()

    assert {:ok, %Run{} = run} = Runs.start_run(project, "fix.md", factory)

    run = Runs.get_run!(run.id)
    assert run.task_path == "fix.md"
    assert run.project_id == project.id
    assert run.factory_version_id == latest.id
    assert run.status == "active"
    assert [%Visit{node: "plan", completed_at: nil}] = run.visits
  end

  test "an active Run has a supervised process found by Run id", %{
    factory: factory,
    project: project
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", factory)

    pid = Runs.whereis(run.id)
    assert is_pid(pid)

    assert {:undefined, ^pid, :worker, _} =
             List.keyfind(DynamicSupervisor.which_children(Taiichi.Runs.Supervisor), pid, 1)

    assert Runs.current_node(run.id) == "plan"
  end

  test "a Task may have several concurrent Runs through different Factories", %{
    factory: factory,
    project: project
  } do
    {:ok, other} = Factories.create_factory(%{name: "Other", definition: @definition})

    {:ok, a} = Runs.start_run(project, "fix.md", factory)
    {:ok, b} = Runs.start_run(project, "fix.md", other)
    {:ok, _} = Runs.start_run(project, "elsewhere.md", factory)

    assert project |> Runs.list_runs("fix.md") |> Enum.map(& &1.id) |> Enum.sort() ==
             Enum.sort([a.id, b.id])

    assert Runs.whereis(a.id) != Runs.whereis(b.id)
  end

  test "current/1 returns the current Node's name and description", %{
    factory: factory,
    project: project
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", factory)

    assert Runs.current(Runs.get_run!(run.id)) == %{
             node: "plan",
             description: "Put together an approach"
           }
  end

  test "abandon_run/1 persists the abandonment and stops the Run's process", %{
    factory: factory,
    project: project
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", factory)
    pid = Runs.whereis(run.id)
    ref = Process.monitor(pid)

    assert {:ok, %Run{status: "abandoned"}} = Runs.abandon_run(run.id)

    assert Runs.get_run!(run.id).status == "abandoned"
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    assert Runs.whereis(run.id) == nil
  end

  test "an abandoned Run cannot be abandoned again or advanced", %{
    factory: factory,
    project: project
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", factory)
    {:ok, _} = Runs.abandon_run(run.id)

    assert Runs.abandon_run(run.id) == {:error, :not_active}
    catch_exit(Runs.current_node(run.id))
  end
end
