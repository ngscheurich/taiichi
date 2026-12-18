defmodule Taiichi.Factories.FactoryVersion do
  @moduledoc """
  An unchangeable snapshot of a Factory's YAML definition. Rows are only
  ever inserted.
  """
  use Ecto.Schema

  schema "factory_versions" do
    field :definition, :string

    belongs_to :factory, Taiichi.Factories.Factory

    timestamps(type: :utc_datetime, updated_at: false)
  end
end
