defmodule Taiichi.Factories.Factory do
  use Ecto.Schema
  import Ecto.Changeset

  alias Taiichi.Factories.{Definition, RoutingRevision}

  schema "factories" do
    field :name, :string
    field :definition, :string, virtual: true

    has_many :revisions, RoutingRevision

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
