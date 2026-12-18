defmodule Taiichi.Repo.Migrations.CreateFactories do
  use Ecto.Migration

  def change do
    create table(:factories) do
      add :name, :string, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:factories, [:name])

    create table(:factory_versions) do
      add :factory_id, references(:factories, on_delete: :delete_all), null: false
      add :definition, :text, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:factory_versions, [:factory_id])
  end
end
