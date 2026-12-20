defmodule Taiichi.Runs.Artifact do
  @moduledoc """
  What a Operation produces: Markdown text, stored only in the database. Later
  Operations in the same Run can see it. One per Operation for now.
  """
  use Ecto.Schema

  schema "artifacts" do
    field :body, :string

    belongs_to :operation, Taiichi.Runs.Operation

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
