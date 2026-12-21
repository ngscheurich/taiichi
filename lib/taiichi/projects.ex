defmodule Taiichi.Projects do
  @moduledoc """
  Projects: named containers of Tasks, each with a default Factory
  and, optionally, the local git checkout (`repo_dir`) its Runs work in.
  """

  import Ecto.Query

  alias Taiichi.Repo
  alias Taiichi.Projects.Project

  @doc "Lists Projects by name with their default Factory preloaded."
  def list_projects do
    Repo.all(from p in Project, order_by: p.name, preload: :default_factory)
  end

  def get_project!(id), do: Project |> Repo.get!(id) |> Repo.preload(:default_factory)

  def change_project(%Project{} = project, attrs \\ %{}) do
    Project.changeset(project, attrs)
  end

  def create_project(attrs) do
    %Project{}
    |> Project.changeset(attrs)
    |> Repo.insert()
  end

  def update_project(%Project{} = project, attrs) do
    project
    |> Project.changeset(attrs)
    |> Repo.update()
  end
end
