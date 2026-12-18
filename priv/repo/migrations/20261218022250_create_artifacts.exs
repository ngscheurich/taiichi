defmodule Taiichi.Repo.Migrations.CreateArtifacts do
  use Ecto.Migration

  def change do
    create table(:artifacts) do
      add :visit_id, references(:visits, on_delete: :delete_all), null: false
      add :body, :text, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:artifacts, [:visit_id])
  end
end
