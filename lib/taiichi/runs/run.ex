defmodule Taiichi.Runs.Run do
  @moduledoc """
  One pass of a Task through one Factory Version. `status` is `:active`,
  `:completed` or `:scrapped`, and before that `:starting` while its worktree is
  made: one that a crash leaves so is deleted on boot. The Task is stored only as its path; its
  title and description are read on demand. `worktree_path` is nil when the
  Project had no `repo_dir` as the Run started, and stays when the worktree is gone.
  """
  use Ecto.Schema

  schema "runs" do
    field :task_path, :string

    field :status, Ecto.Enum,
      values: [:starting, :active, :completed, :scrapped],
      default: :active

    field :worktree_path, :string

    belongs_to :project, Taiichi.Projects.Project
    belongs_to :factory_version, Taiichi.Factories.FactoryVersion
    belongs_to :started_by, Taiichi.Accounts.User
    has_many :operations, Taiichi.Runs.Operation, preload_order: [asc: :id]

    timestamps(type: :utc_datetime)
  end
end
