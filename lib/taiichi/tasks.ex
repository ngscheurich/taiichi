defmodule Taiichi.Tasks do
  @moduledoc """
  Tasks, read through the Task provider. Phase 1 has only the Local provider
  and no registry, so it is fixed here.
  """

  alias Taiichi.Tasks.Local

  @provider Local

  defdelegate list_tasks(task_dir), to: @provider
  defdelegate get_task(task_dir, path), to: @provider

  @doc "The title of a `get_task/2` result, falling back to the Task's path when it is missing."
  def title({:ok, task}, _path), do: task.title
  def title({:error, _}, path), do: path
end
