defmodule Taiichi.Repo.Migrations.CreateActivities do
  use Ecto.Migration

  def change do
    create table(:activities) do
      add :operation_id, references(:operations, on_delete: :delete_all), null: false
      add :kind, :string, null: false
      add :tool, :string
      add :body, :text, null: false

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:activities, [:operation_id])
  end
end
