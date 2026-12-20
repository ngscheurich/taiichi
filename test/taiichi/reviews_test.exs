defmodule Taiichi.ReviewsTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, Projects, Reviews, Runs}

  @definition """
  start: review
  nodes:
    review:
      next:
        approved: done
        rejected: review
    done: {}
  """

  setup do
    on_exit(&stop_run_processes/0)

    {:ok, factory} = Factories.create_factory(%{name: "Review", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/nowhere",
        default_factory_id: factory.id
      })

    {:ok, run} = Runs.start_run(project, "fix.md", factory)
    %{run: run, scope: Taiichi.AccountsFixtures.user_scope_fixture()}
  end

  test "the Local Review provider completes the open Operation with the Outcome", %{
    run: run,
    scope: scope
  } do
    [operation] = Runs.get_run!(run.id).operations

    assert Reviews.submit_review(scope, run.id, operation.id, %{"outcome" => "rejected"}) ==
             {:error, :artifact_required}

    assert {:ok, "done"} =
             Reviews.submit_review(scope, run.id, operation.id, %{
               "outcome" => "approved",
               "artifact" => "LGTM"
             })

    assert [%{outcome: "approved", artifact: %{body: "LGTM"}}, _] =
             Runs.get_run!(run.id).operations
  end
end
