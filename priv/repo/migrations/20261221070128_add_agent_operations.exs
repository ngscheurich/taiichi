defmodule Taiichi.Repo.Migrations.AddAgentOperations do
  use Ecto.Migration

  def change do
    alter table(:operations) do
      add :operator_agent, :string
      add :agent_started_at, :utc_datetime
      add :session_id, :string
      add :cost_usd, :float
    end
  end
end
