defmodule Taiichi.Repo.Migrations.AddWorktrees do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add :repo_dir, :string
    end

    alter table(:runs) do
      add :worktree_path, :string
      add :started_by_id, references(:users, on_delete: :nilify_all)
    end
  end
end
