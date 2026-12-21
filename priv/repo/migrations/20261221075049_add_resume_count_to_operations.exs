defmodule Taiichi.Repo.Migrations.AddResumeCountToOperations do
  use Ecto.Migration

  def change do
    alter table(:operations) do
      add :resume_count, :integer, null: false, default: 0
    end
  end
end
