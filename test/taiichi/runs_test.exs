defmodule Taiichi.RunsTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Runs}
  alias Taiichi.Runs.{Run, Operation}

  @definition """
  start: plan
  nodes:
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

    %{factory: factory, project: project}
  end

  test "start_run/3 persists a Run on the latest Factory Version with a Operation on start", %{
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
    assert run.status == :active
    assert [%Operation{node: "plan", completed_at: nil}] = run.operations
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

    assert Runs.current_node(run.id) == {:ok, "plan"}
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

  test "current_step/1 returns the open Operation and its Node's name and description", %{
    factory: factory,
    project: project
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", factory)
    run = Runs.get_run!(run.id)
    [operation] = run.operations

    assert Runs.current_step(run) == %{
             operation_id: operation.id,
             node: "plan",
             description: "Put together an approach",
             outcomes: []
           }
  end

  describe "complete_operation/4" do
    setup %{factory: factory, project: project} do
      {:ok, run} = Runs.start_run(project, "fix.md", factory)
      %{run: run, scope: Taiichi.AccountsFixtures.user_scope_fixture()}
    end

    test "records the Actor and Artifact and opens a Operation on the next Node", %{
      run: run,
      scope: scope
    } do
      assert {:ok, "implement"} =
               complete_open_operation(scope, run.id, %{"artifact" => "# Plan\n\nDo it."})

      assert Runs.current_node(run.id) == {:ok, "implement"}

      assert [plan, implement] = Runs.get_run!(run.id).operations
      assert plan.actor_id == scope.user.id
      assert plan.completed_at
      assert plan.artifact.body == "# Plan\n\nDo it."
      assert %Operation{node: "implement", completed_at: nil} = implement
    end

    test "rejects a Operation that is no longer open and leaves the Run alone", %{
      run: run,
      scope: scope
    } do
      [plan] = Runs.get_run!(run.id).operations

      {:ok, "implement"} =
        Runs.complete_operation(scope, run.id, plan.id, %{"artifact" => "first"})

      assert Runs.complete_operation(scope, run.id, plan.id, %{"artifact" => "stale"}) ==
               {:error, :stale_operation}

      assert Runs.current_node(run.id) == {:ok, "implement"}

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
      assert Runs.current_node(run.id) == {:ok, "plan"}
      assert [%Operation{completed_at: nil, artifact: nil}] = Runs.get_run!(run.id).operations
    end

    test "a blank Artifact is not stored", %{run: run, scope: scope} do
      {:ok, _} = complete_open_operation(scope, run.id, %{"artifact" => "  "})

      assert [%Operation{artifact: nil}, _] = Runs.get_run!(run.id).operations
    end

    test "reaching a Terminal Node completes the Run and stops its process", %{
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
      assert Enum.map(run.operations, & &1.node) == ["plan", "implement", "done"]
      assert Enum.all?(run.operations, & &1.completed_at)
      assert {:error, :not_active} = complete_open_operation(scope, run.id, %{})
    end
  end

  describe "complete_operation/4 on a Node with several successors" do
    @review """
    start: review
    nodes:
      review:
        next:
          approved: done
          rejected: review
      done: {}
    """

    setup %{project: project} do
      {:ok, factory} = Factories.create_factory(%{name: "Review", definition: @review})
      {:ok, run} = Runs.start_run(project, "fix.md", factory)
      %{run: run, scope: Taiichi.AccountsFixtures.user_scope_fixture()}
    end

    test "requires an Outcome", %{run: run, scope: scope} do
      assert complete_open_operation(scope, run.id, %{}) == {:error, :outcome_required}

      assert complete_open_operation(scope, run.id, %{"outcome" => ""}) ==
               {:error, :outcome_required}

      assert complete_open_operation(scope, run.id, %{"outcome" => "maybe"}) ==
               {:error, :unknown_outcome}

      assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
    end

    test "requires an Artifact to reject", %{run: run, scope: scope} do
      assert complete_open_operation(scope, run.id, %{"outcome" => "rejected", "artifact" => " "}) ==
               {:error, :artifact_required}

      assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
    end

    test "a rejection records the Outcome and opens a new Operation on the target Node", %{
      run: run,
      scope: scope
    } do
      assert {:ok, "review"} =
               complete_open_operation(scope, run.id, %{
                 "outcome" => "rejected",
                 "artifact" => "No."
               })

      assert [first, second] = Runs.get_run!(run.id).operations
      assert %Operation{node: "review", outcome: "rejected"} = first
      assert first.artifact.body == "No."
      assert %Operation{node: "review", outcome: nil, completed_at: nil} = second

      assert {:ok, "done"} = complete_open_operation(scope, run.id, %{"outcome" => "approved"})

      assert [_, %Operation{outcome: "approved", artifact: nil}, _] =
               Runs.get_run!(run.id).operations
    end
  end

  test "abandon_run/1 persists the abandonment and stops the Run's process", %{
    factory: factory,
    project: project
  } do
    {:ok, run} = Runs.start_run(project, "fix.md", factory)
    pid = Runs.whereis(run.id)
    ref = Process.monitor(pid)

    assert {:ok, %Run{status: :abandoned}} = Runs.abandon_run(run.id)

    assert Runs.get_run!(run.id).status == :abandoned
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
    assert Runs.current_node(run.id) == {:error, :not_active}

    assert complete_open_operation(Taiichi.AccountsFixtures.user_scope_fixture(), run.id, %{}) ==
             {:error, :not_active}

    assert [%Operation{completed_at: nil}] = Runs.get_run!(run.id).operations
  end
end
