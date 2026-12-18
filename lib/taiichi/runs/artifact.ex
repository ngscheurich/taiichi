defmodule Taiichi.Runs.Artifact do
  @moduledoc """
  What a Visit produces: Markdown text, stored only in the database. Later
  Visits in the same Run can see it. One per Visit for now.
  """
  use Ecto.Schema

  schema "artifacts" do
    field :body, :string

    belongs_to :visit, Taiichi.Runs.Visit

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
