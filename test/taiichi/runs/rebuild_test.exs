defmodule Taiichi.Runs.RebuildTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Runs}

  @definition """
  routing:
    start: plan
    stations:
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

    %{factory: factory, project: project, scope: Taiichi.AccountsFixtures.user_scope_fixture()}
  end

  # A restart loses every process but keeps the database.
  defp restart do
    stop_run_processes()
    Runs.rebuild_runs()
  end

  test "rebuilds a process for each active Run only", %{factory: f, project: p, scope: scope} do
    {:ok, active} = Runs.start_run(scope, p, "a.md", f)
    {:ok, scrapped} = Runs.start_run(scope, p, "b.md", f)
    {:ok, completed} = Runs.start_run(scope, p, "c.md", f)
    {:ok, _} = Runs.scrap_run(scope, scrapped.id)
    {:ok, _} = complete_open_operation(scope, completed.id, %{})
    {:ok, "done"} = complete_open_operation(scope, completed.id, %{})

    restart()

    assert is_pid(Runs.whereis(active.id))
    assert Runs.whereis(scrapped.id) == nil
    assert Runs.whereis(completed.id) == nil
  end

  test "a rebuilt Run continues on the same Station and Operation", %{
    factory: f,
    project: p,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, p, "a.md", f)
    {:ok, "implement"} = complete_open_operation(scope, run.id, %{})
    open_operation = run.id |> Runs.get_run!() |> Map.fetch!(:operations) |> List.last()

    restart()

    assert Runs.current_station(run.id) == {:ok, "implement"}
    assert {:ok, "done"} = complete_open_operation(scope, run.id, %{"artifact" => "shipped"})

    operations = Runs.get_run!(run.id).operations
    assert Enum.map(operations, & &1.station) == ["plan", "implement", "done"]
    assert Enum.at(operations, 1).id == open_operation.id
    assert Enum.at(operations, 1).artifact.body == "shipped"
    assert Runs.get_run!(run.id).status == :completed
  end

  test "a rebuilt Run can be scrapped", %{factory: f, project: p, scope: scope} do
    {:ok, run} = Runs.start_run(scope, p, "a.md", f)

    restart()

    assert {:ok, %{status: :scrapped}} = Runs.scrap_run(scope, run.id)
    assert Runs.whereis(run.id) == nil
  end

  test "rebuilding starts the other active Runs when one cannot start", %{
    factory: f,
    project: p,
    scope: scope
  } do
    {:ok, good} = Runs.start_run(scope, p, "a.md", f)
    version = Taiichi.Factories.latest_version(f)
    # An active Run with no Operation has nothing to resume on.
    broken =
      Repo.insert!(%Taiichi.Runs.Run{
        project_id: p.id,
        factory_version_id: version.id,
        task_path: "b.md"
      })

    stop_run_processes()

    {result, _log} = ExUnit.CaptureLog.with_log(&Runs.rebuild_runs/0)

    assert result == :ok
    assert is_pid(Runs.whereis(good.id))
    assert Runs.whereis(broken.id) == nil
  end

  test "rebuilding leaves already running Runs alone", %{factory: f, project: p, scope: scope} do
    {:ok, run} = Runs.start_run(scope, p, "a.md", f)
    pid = Runs.whereis(run.id)

    Runs.rebuild_runs()

    assert Runs.whereis(run.id) == pid
  end

  test "a restart of the Runs supervisor rebuilds every active Run", %{
    factory: f,
    project: p,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, p, "a.md", f)
    rebuild = Application.get_env(:taiichi, :rebuild_runs)
    Application.put_env(:taiichi, :rebuild_runs, true)
    on_exit(fn -> Application.put_env(:taiichi, :rebuild_runs, rebuild) end)

    supervisor = Process.whereis(Taiichi.Runs.Supervisor)
    ref = Process.monitor(supervisor)

    # The Run's process logs that its supervisor was killed.
    ExUnit.CaptureLog.capture_log(fn ->
      Process.exit(supervisor, :kill)
      assert_receive {:DOWN, ^ref, :process, ^supervisor, :killed}

      await_rebuild()
    end)

    assert Runs.current_station(run.id) == {:ok, "plan"}
  end

  # Waits for the rebuild that follows a restart of the Runs supervisor.
  defp await_rebuild do
    _ = :sys.get_state(Taiichi.Runs.Supervision)

    case List.keyfind(Supervisor.which_children(Taiichi.Runs.Supervision), :rebuild_runs, 0) do
      {_, pid, _, _} when is_pid(pid) ->
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

      _ ->
        :ok
    end
  end
end
