defmodule Taiichi.Projects.Project do
  @moduledoc """
  A Project: a named container that owns Tasks, with a default Factory for its
  Runs. Its Tasks are files in `task_dir`; its Runs work in `repo_dir`, a git
  checkout, when it has one.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query

  alias Taiichi.Repo

  alias Taiichi.Factories.Factory

  schema "projects" do
    field :name, :string
    field :task_dir, :string
    field :repo_dir, :string

    belongs_to :default_factory, Factory

    timestamps(type: :utc_datetime)
  end

  def changeset(project, attrs) do
    project
    |> cast(attrs, [:name, :task_dir, :repo_dir, :default_factory_id])
    |> validate_required([:name, :task_dir, :default_factory_id])
    |> unique_constraint(:name)
    |> validate_factory_exists()
  end

  # SQLite reports foreign key violations without a constraint name, so
  # Ecto cannot map them onto the changeset; check up front instead.
  defp validate_factory_exists(changeset) do
    validate_change(changeset, :default_factory_id, fn :default_factory_id, id ->
      if Repo.exists?(from f in Factory, where: f.id == ^id),
        do: [],
        else: [default_factory_id: "does not exist"]
    end)
  end
end
