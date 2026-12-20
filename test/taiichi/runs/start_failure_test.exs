defmodule Taiichi.Runs.StartFailureTest do
  # Async, so this test's sandbox connection is not shared: the Run's process
  # cannot load its Run, so it fails to start.
  use Taiichi.DataCase, async: true

  import ExUnit.CaptureLog

  alias Taiichi.{Factories, Projects, Runs}

  @definition """
  routing:
    start: plan
    stations:
      plan:
        next: done
      done: {}
  """

  test "start_run/3 returns an error when the Run's process cannot start" do
    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/nowhere",
        default_factory_id: factory.id
      })

    {result, _log} = with_log(fn -> Runs.start_run(project, "fix.md", factory) end)

    assert {:error, _reason} = result
  end
end
