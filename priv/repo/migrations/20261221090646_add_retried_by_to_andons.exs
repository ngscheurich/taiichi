defmodule Taiichi.Repo.Migrations.AddRetriedByToAndons do
  use Ecto.Migration

  def change do
    alter table(:andons) do
      add :retried_by_id, references(:users, on_delete: :nilify_all)
    end
  end
end
