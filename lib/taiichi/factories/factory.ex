defmodule Taiichi.Factories.Factory do
  @moduledoc """
  A Factory: a named state machine of Stations that defines how a Task moves
  from start to finish. Each saved definition is a `FactoryVersion`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Taiichi.Factories.{Definition, FactoryVersion}

  schema "factories" do
    field :name, :string
    field :definition, :string, virtual: true

    has_many :versions, FactoryVersion

    timestamps(type: :utc_datetime)
  end

  @doc """
  Casts a name and a YAML definition, adding the parser's path-addressed
  errors to `:definition`.
  """
  def changeset(factory, attrs) do
    factory
    |> cast(attrs, [:name, :definition])
    |> validate_required([:name, :definition])
    |> unique_constraint(:name)
    |> validate_definition()
  end

  defp validate_definition(changeset) do
    with definition when is_binary(definition) <- get_field(changeset, :definition),
         {:error, errors} <- Definition.parse(definition) do
      Enum.reduce(errors, changeset, &add_error(&2, :definition, &1))
    else
      _ -> changeset
    end
  end
end
