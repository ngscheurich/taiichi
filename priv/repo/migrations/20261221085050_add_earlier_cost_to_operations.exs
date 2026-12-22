defmodule Taiichi.Repo.Migrations.AddEarlierCostToOperations do
  use Ecto.Migration

  def change do
    alter table(:operations) do
      add :earlier_cost_usd, :float, null: false, default: 0.0
    end
  end
end
