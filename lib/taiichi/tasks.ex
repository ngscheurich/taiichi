defmodule Taiichi.Tasks do
  @moduledoc """
  Tasks, read through the Task provider. Phase 1 has only the Local provider
  and no registry, so it is fixed here.
  """

  alias Taiichi.Tasks.Local

  @provider Local

  defdelegate list_tasks(task_dir), to: @provider
  defdelegate get_task(task_dir, path), to: @provider
end
