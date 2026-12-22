defmodule Taiichi.RunsTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Runs}
  alias Taiichi.Runs.{Run, Operation}

  @definition """
  routing:
    start: plan
    stations:
      plan:
        description: Put together an approach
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

  test "start_run/4 persists a Run on the latest Factory Version with an Operation on start", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, _} = Factories.update_factory(factory, %{definition: @definition <> "\n"})
    latest = factory |> Factories.list_factory_versions() |> List.last()

    assert {:ok, %Run{} = run} = Runs.start_run(scope, project, "fix.md", factory)

    run = Runs.get_run!(run.id)
    assert run.task_path == "fix.md"
    assert run.project_id == project.id
    assert run.factory_version_id == latest.id
    assert run.status == :active
    assert run.started_by_id == scope.user.id
    assert [%Operation{station: "plan", completed_at: nil}] = run.operations
  end

  test "a Run of a Factory with one Station completes with its Operation", context do
    %{project: project, scope: scope} = context
    definition = "routing:\n  start: only\n  stations:\n    only: {artifact: required}\n"
    {:ok, factory} = Factories.create_factory(%{name: "One", definition: definition})
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)

    assert complete_open_operation(scope, run.id, %{}) == {:error, :station_artifact_required}
    assert complete_open_operation(scope, run.id, %{"artifact" => "Did it"}) == {:ok, "only"}

    assert %{status: :completed, operations: [operation]} = Runs.get_run!(run.id)
    assert %{completed_at: %DateTime{}, artifact: %{body: "Did it"}} = operation
    assert Runs.whereis(run.id) == nil
  end

  test "a completed Operation accepts neither a draft nor a token", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    [operation] = Runs.get_run!(run.id).operations
    {:ok, token} = Runs.issue_operation_token(operation.id)
    loaded_while_open = Runs.get_operation_by_token(token)
    {:ok, _} = complete_open_operation(scope, run.id, %{})

    assert Runs.store_draft(loaded_while_open, "# Late") == {:error, :not_open}
    assert Runs.issue_operation_token(operation.id) == {:error, :not_open}
    assert [%{draft: nil}, _] = Runs.get_run!(run.id).operations
  end

  test "an active Run has a supervised process found by Run id", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)

    pid = Runs.whereis(run.id)
    assert is_pid(pid)

    assert {:undefined, ^pid, :worker, _} =
             List.keyfind(DynamicSupervisor.which_children(Taiichi.Runs.Supervisor), pid, 1)

    assert Runs.current_station(run.id) == {:ok, "plan"}
  end

  test "a Task may have several concurrent Runs through different Factories", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, other} = Factories.create_factory(%{name: "Other", definition: @definition})

    {:ok, a} = Runs.start_run(scope, project, "fix.md", factory)
    {:ok, b} = Runs.start_run(scope, project, "fix.md", other)
    {:ok, _} = Runs.start_run(scope, project, "elsewhere.md", factory)

    assert project |> Runs.list_runs("fix.md") |> Enum.map(& &1.id) |> Enum.sort() ==
             Enum.sort([a.id, b.id])

    assert Runs.whereis(a.id) != Runs.whereis(b.id)
  end

  test "current_operation/1 returns the open Operation and its Station's name and description", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    run = Runs.get_run!(run.id)
    [operation] = run.operations

    assert Runs.current_operation(run) == %{
             operation_id: operation.id,
             station: "plan",
             agent: nil,
             description: "Put together an approach",
             dispositions: [],
             artifact_required: false,
             rework: [],
             session_id: nil,
             draft: nil,
             andon: nil,
             inspection: nil
           }
  end

  describe "complete_operation/4" do
    setup %{factory: factory, project: project, scope: scope} do
      {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
      %{run: run}
    end

    test "records the Operator and Artifact and opens an Operation on the next Station", %{
      run: run,
      scope: scope
    } do
      assert {:ok, "implement"} =
               complete_open_operation(scope, run.id, %{"artifact" => "# Plan\n\nDo it."})

      assert Runs.current_station(run.id) == {:ok, "implement"}

      assert [plan, implement] = Runs.get_run!(run.id).operations
      assert plan.operator_id == scope.user.id
      assert plan.completed_at
      assert plan.artifact.body == "# Plan\n\nDo it."
      assert %Operation{station: "implement", completed_at: nil} = implement
    end

    test "rejects an Operation that is no longer open and leaves the Run alone", %{
      run: run,
      scope: scope
    } do
      [plan] = Runs.get_run!(run.id).operations

      {:ok, "implement"} =
        Runs.complete_operation(scope, run.id, plan.id, %{"artifact" => "first"})

      assert Runs.complete_operation(scope, run.id, plan.id, %{"artifact" => "stale"}) ==
               {:error, :stale_operation}

      assert Runs.current_station(run.id) == {:ok, "implement"}

      assert [%Operation{artifact: %{body: "first"}}, %Operation{completed_at: nil}] =
               Runs.get_run!(run.id).operations
    end

    @tag :capture_log
    test "a persistence failure returns an error and keeps the Run on its open Operation", %{
      run: run
    } do
      gone = Taiichi.AccountsFixtures.user_scope_fixture()
      Repo.delete!(gone.user)
      pid = Runs.whereis(run.id)

      assert {:error, _reason} = complete_open_operation(gone, run.id, %{"artifact" => "lost"})

      assert Runs.whereis(run.id) == pid
      assert Runs.current_station(run.id) == {:ok, "plan"}
      assert [%Operation{completed_at: nil, artifact: nil}] = Runs.get_run!(run.id).operations
    end

    test "a blank Artifact is not stored", %{run: run, scope: scope} do
      {:ok, _} = complete_open_operation(scope, run.id, %{"artifact" => "  "})

      assert [%Operation{artifact: nil}, _] = Runs.get_run!(run.id).operations
    end

    test "reaching a Final Station completes the Run and stops its process", %{
      run: run,
      scope: scope
    } do
      pid = Runs.whereis(run.id)
      ref = Process.monitor(pid)

      {:ok, "implement"} = complete_open_operation(scope, run.id, %{})
      assert {:ok, "done"} = complete_open_operation(scope, run.id, %{})

      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

      run = Runs.get_run!(run.id)
      assert run.status == :completed
      assert Enum.map(run.operations, & &1.station) == ["plan", "implement", "done"]
      assert Enum.all?(run.operations, & &1.completed_at)
      assert {:error, :not_active} = complete_open_operation(scope, run.id, %{})
    end
  end

  describe "complete_operation/4 on a Station with several successors" do
    @review """
    routing:
      start: review
      stations:
        review:
          next:
            approved: done
            rejected: review
        done: {}
    """

    setup %{project: project, scope: scope} do
      {:ok, factory} = Factories.create_factory(%{name: "Review", definition: @review})
      {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
      %{run: run}
    end

    test "requires a Disposition", %{run: run, scope: scope} do
      assert complete_open_operation(scope, run.id, %{}) == {:error, :disposition_required}

      assert complete_open_operation(scope, run.id, %{"disposition" => ""}) ==
               {:error, :disposition_required}

      assert complete_open_operation(scope, run.id, %{"disposition" => "maybe"}) ==
               {:error, :unknown_disposition}

      assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
    end

    test "requires an Artifact for Rework", %{run: run, scope: scope} do
      assert complete_open_operation(scope, run.id, %{
               "disposition" => "rejected",
               "artifact" => " "
             }) ==
               {:error, :artifact_required}

      assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
    end

    test "Rework records the Disposition and opens a new Operation on the target Station", %{
      run: run,
      scope: scope
    } do
      assert {:ok, "review"} =
               complete_open_operation(scope, run.id, %{
                 "disposition" => "rejected",
                 "artifact" => "No."
               })

      assert [first, second] = Runs.get_run!(run.id).operations
      assert %Operation{station: "review", disposition: "rejected"} = first
      assert first.artifact.body == "No."
      assert %Operation{station: "review", disposition: nil, completed_at: nil} = second

      assert {:ok, "done"} =
               complete_open_operation(scope, run.id, %{"disposition" => "approved"})

      assert [_, %Operation{disposition: "approved", artifact: nil}, _] =
               Runs.get_run!(run.id).operations
    end
  end

  test "only Dispositions that lead back require an Artifact", %{project: project, scope: scope} do
    definition = """
    routing:
      start: review
      stations:
        review:
          next:
            rejected: done
            sent_back: review
        done: {}
    """

    {:ok, factory} = Factories.create_factory(%{name: "Derived", definition: definition})
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)

    assert complete_open_operation(scope, run.id, %{"disposition" => "sent_back"}) ==
             {:error, :artifact_required}

    assert {:ok, "done"} =
             complete_open_operation(scope, run.id, %{"disposition" => "rejected"})
  end

  describe "a Station whose artifact is required" do
    @required """
    routing:
      start: plan
      stations:
        plan:
          artifact: required
          next: review
        review:
          artifact: required
          next:
            approved: done
            rejected: plan
        done: {}
    """

    setup %{project: project, scope: scope} do
      {:ok, factory} = Factories.create_factory(%{name: "Required", definition: @required})
      {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
      %{run: run}
    end

    test "needs an Artifact on a single next", %{run: run, scope: scope} do
      assert Runs.current_operation(Runs.get_run!(run.id)).artifact_required

      assert complete_open_operation(scope, run.id, %{"artifact" => " "}) ==
               {:error, :station_artifact_required}

      assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
      assert {:ok, "review"} = complete_open_operation(scope, run.id, %{"artifact" => "Plan"})
    end

    test "needs an Artifact for every Disposition, after checking the Disposition", %{
      run: run,
      scope: scope
    } do
      {:ok, "review"} = complete_open_operation(scope, run.id, %{"artifact" => "Plan"})

      assert complete_open_operation(scope, run.id, %{}) == {:error, :disposition_required}

      assert complete_open_operation(scope, run.id, %{"disposition" => "approved"}) ==
               {:error, :station_artifact_required}

      assert complete_open_operation(scope, run.id, %{"disposition" => "rejected"}) ==
               {:error, :artifact_required}

      assert {:ok, "done"} =
               complete_open_operation(scope, run.id, %{
                 "disposition" => "approved",
                 "artifact" => "Ship it."
               })
    end
  end

  describe "Rework back to a Station that some path skips" do
    @branching """
    routing:
      start: plan
      stations:
        plan:
          next:
            quick: implement
            careful: design
        design:
          next: implement
        implement:
          next:
            rejected: design
            approved: done
        done: {}
    """

    setup %{project: project, scope: scope} do
      {:ok, factory} = Factories.create_factory(%{name: "Branching", definition: @branching})
      {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
      %{run: run}
    end

    test "is Rework once the Run has visited the target", %{run: run, scope: scope} do
      assert {:ok, "design"} =
               complete_open_operation(scope, run.id, %{"disposition" => "careful"})

      assert {:ok, "implement"} = complete_open_operation(scope, run.id, %{})

      assert Runs.current_operation(Runs.get_run!(run.id)).rework == ["rejected"]

      assert complete_open_operation(scope, run.id, %{"disposition" => "rejected"}) ==
               {:error, :artifact_required}

      assert {:ok, "design"} =
               complete_open_operation(scope, run.id, %{
                 "disposition" => "rejected",
                 "artifact" => "Rethink it."
               })

      run = Runs.get_run!(run.id)
      rejection = Enum.find(run.operations, &(&1.disposition == "rejected"))
      assert Runs.rework_operation_ids(run) == MapSet.new([rejection.id])
    end

    test "is not Rework when the Run never visited the target", %{run: run, scope: scope} do
      assert {:ok, "implement"} =
               complete_open_operation(scope, run.id, %{"disposition" => "quick"})

      assert Runs.current_operation(Runs.get_run!(run.id)).rework == []

      assert {:ok, "design"} =
               complete_open_operation(scope, run.id, %{"disposition" => "rejected"})

      assert Runs.rework_operation_ids(Runs.get_run!(run.id)) == MapSet.new()
    end

    test "counts visits from before the Run's process restarted", %{run: run, scope: scope} do
      assert {:ok, "design"} =
               complete_open_operation(scope, run.id, %{"disposition" => "careful"})

      assert {:ok, "implement"} = complete_open_operation(scope, run.id, %{})

      stop_run_processes()
      :ok = Runs.rebuild_runs()

      assert complete_open_operation(scope, run.id, %{"disposition" => "rejected"}) ==
               {:error, :artifact_required}
    end
  end

  test "scrap_run/2 persists the scrapped status and stops the Run's process", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    pid = Runs.whereis(run.id)
    ref = Process.monitor(pid)

    assert {:ok, %Run{status: :scrapped}} = Runs.scrap_run(scope, run.id)

    assert Runs.get_run!(run.id).status == :scrapped
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
    assert Runs.whereis(run.id) == nil
  end

  test "a scrapped Run cannot be scrapped again or advanced", %{
    factory: factory,
    project: project,
    scope: scope
  } do
    {:ok, run} = Runs.start_run(scope, project, "fix.md", factory)
    {:ok, _} = Runs.scrap_run(scope, run.id)

    assert Runs.scrap_run(scope, run.id) == {:error, :not_active}
    assert Runs.current_station(run.id) == {:error, :not_active}

    assert complete_open_operation(Taiichi.AccountsFixtures.user_scope_fixture(), run.id, %{}) ==
             {:error, :not_active}

    assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
  end
end
