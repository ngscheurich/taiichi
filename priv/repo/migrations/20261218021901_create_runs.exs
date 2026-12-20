defmodule Taiichi.Repo.Migrations.CreateRuns do
  use Ecto.Migration

  def change do
    create table(:runs) do
      add :project_id, references(:projects, on_delete: :restrict), null: false
      add :routing_revision_id, references(:routing_revisions, on_delete: :restrict), null: false
      add :task_path, :string, null: false
      add :status, :string, null: false, default: "active"

      timestamps(type: :utc_datetime)
    end

    create index(:runs, [:project_id, :task_path])
    create index(:runs, [:status])

    create table(:operations) do
      add :run_id, references(:runs, on_delete: :delete_all), null: false
      add :station, :string, null: false
      add :disposition, :string
      add :operator_id, references(:users, on_delete: :nilify_all)
      add :completed_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:operations, [:run_id])
  end
end
