defmodule Taiichi.Repo.Migrations.CreateArtifacts do
  use Ecto.Migration

  def change do
    create table(:artifacts) do
      add :operation_id, references(:operations, on_delete: :delete_all), null: false
      add :body, :text, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:artifacts, [:operation_id])
  end
end
