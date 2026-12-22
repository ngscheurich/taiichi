defmodule Taiichi.Repo.Migrations.CreateAndons do
  use Ecto.Migration

  def change do
    create table(:andons) do
      add :operation_id, references(:operations, on_delete: :delete_all), null: false
      add :cause, :text, null: false
      add :stopped_by_id, references(:users, on_delete: :nilify_all)
      add :retried_at, :utc_datetime
      add :note, :text

      timestamps(type: :utc_datetime, updated_at: false)
    end

    # An Operation has at most one Andon that nobody has retried.
    create unique_index(:andons, [:operation_id], where: "retried_at IS NULL")
    create index(:andons, [:operation_id], name: :andons_operation_id_all_index)

    alter table(:operations) do
      add :agent_ended_at, :utc_datetime
    end
  end
end
