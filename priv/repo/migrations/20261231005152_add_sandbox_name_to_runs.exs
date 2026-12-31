defmodule Taiichi.Repo.Migrations.AddSandboxNameToRuns do
  use Ecto.Migration

  def change do
    alter table(:runs) do
      add :sandbox_name, :string
    end
  end
end
