defmodule Taiichi.Runs.RebuildTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Runs}

  @definition """
  start: plan
  nodes:
    plan:
      next: implement
    implement:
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

    %{factory: factory, project: project, actor: Taiichi.AccountsFixtures.user_fixture()}
  end

  # A restart loses every process but keeps the database.
  defp restart do
    stop_run_processes()
    Runs.rebuild_runs()
  end

  test "rebuilds a process for each active Run only", %{factory: f, project: p, actor: actor} do
    {:ok, active} = Runs.start_run(p, "a.md", f)
    {:ok, abandoned} = Runs.start_run(p, "b.md", f)
    {:ok, completed} = Runs.start_run(p, "c.md", f)
    {:ok, _} = Runs.abandon_run(abandoned.id)
    {:ok, _} = Runs.complete_visit(completed.id, actor, %{})
    {:ok, "done"} = Runs.complete_visit(completed.id, actor, %{})

    restart()

    assert is_pid(Runs.whereis(active.id))
    assert Runs.whereis(abandoned.id) == nil
    assert Runs.whereis(completed.id) == nil
  end

  test "a rebuilt Run continues on the same Node and Visit", %{
    factory: f,
    project: p,
    actor: actor
  } do
    {:ok, run} = Runs.start_run(p, "a.md", f)
    {:ok, "implement"} = Runs.complete_visit(run.id, actor, %{})
    open_visit = run.id |> Runs.get_run!() |> Map.fetch!(:visits) |> List.last()

    restart()

    assert Runs.current_node(run.id) == "implement"
    assert {:ok, "done"} = Runs.complete_visit(run.id, actor, %{"artifact" => "shipped"})

    visits = Runs.get_run!(run.id).visits
    assert Enum.map(visits, & &1.node) == ["plan", "implement", "done"]
    assert Enum.at(visits, 1).id == open_visit.id
    assert Enum.at(visits, 1).artifact.body == "shipped"
    assert Runs.get_run!(run.id).status == "completed"
  end

  test "a rebuilt Run can be abandoned", %{factory: f, project: p} do
    {:ok, run} = Runs.start_run(p, "a.md", f)

    restart()

    assert {:ok, %{status: "abandoned"}} = Runs.abandon_run(run.id)
    assert Runs.whereis(run.id) == nil
  end

  test "rebuilding leaves already running Runs alone", %{factory: f, project: p} do
    {:ok, run} = Runs.start_run(p, "a.md", f)
    pid = Runs.whereis(run.id)

    Runs.rebuild_runs()

    assert Runs.whereis(run.id) == pid
  end
end
