defmodule TaiichiWeb.Paths do
  @moduledoc "Verified paths that need more than one `~p` interpolation."

  use TaiichiWeb, :verified_routes

  @doc "The path of the Project's Task page for the Task at `task_path`."
  def task_path(project, task_path), do: ~p"/projects/#{project}/tasks/#{Path.split(task_path)}"
end
