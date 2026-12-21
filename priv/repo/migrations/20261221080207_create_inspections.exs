defmodule Taiichi.Repo.Migrations.CreateInspections do
  use Ecto.Migration

  def change do
    create table(:inspections) do
      add :operation_id, references(:operations, on_delete: :delete_all), null: false
      add :draft, :text
      add :outcome, :string
      add :feedback, :text
      add :edited, :boolean, null: false, default: false
      add :inspector_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    # An Operation waits for at most one Inspection at a time.
    create unique_index(:inspections, [:operation_id], where: "decided_at IS NULL")
    create index(:inspections, [:operation_id], name: :inspections_operation_id_all_index)

    alter table(:operations) do
      add :base_commit, :string
    end
  end
end
