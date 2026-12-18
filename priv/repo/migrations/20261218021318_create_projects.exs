defmodule Taiichi.Repo.Migrations.CreateProjects do
  use Ecto.Migration

  def change do
    create table(:projects) do
      add :name, :string, null: false
      add :task_dir, :string, null: false
      add :default_factory_id, references(:factories, on_delete: :restrict), null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:projects, [:name])
    create index(:projects, [:default_factory_id])
  end
end
