defmodule Taiichi.Repo.Migrations.AddOperationDrafts do
  use Ecto.Migration

  def change do
    alter table(:operations) do
      add :draft, :text
      add :token_hash, :binary
    end

    create unique_index(:operations, [:token_hash])
  end
end
