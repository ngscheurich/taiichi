defmodule Taiichi.Factories do
  @moduledoc """
  The global library of Factories and their Routing Revisions.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Taiichi.Repo
  alias Taiichi.Factories.{Factory, RoutingRevision}

  def list_factories do
    Repo.all(from f in Factory, order_by: f.name)
  end

  def get_factory!(id), do: Repo.get!(Factory, id)

  def list_routing_revisions(%Factory{id: id}) do
    Repo.all(from v in RoutingRevision, where: v.factory_id == ^id, order_by: v.id)
  end

  @doc "Returns the Factory's latest Routing Revision."
  def latest_revision(%Factory{id: id}) do
    Repo.one(
      from v in RoutingRevision, where: v.factory_id == ^id, order_by: [desc: v.id], limit: 1
    )
  end

  def change_factory(%Factory{} = factory, attrs \\ %{}) do
    Factory.changeset(factory, attrs)
  end

  def create_factory(attrs), do: save(%Factory{}, attrs)

  @doc "Saves the Factory and creates a new Routing Revision from its definition."
  def update_factory(%Factory{} = factory, attrs), do: save(factory, attrs)

  defp save(factory, attrs) do
    Multi.new()
    |> Multi.insert_or_update(:factory, Factory.changeset(factory, attrs))
    |> Multi.insert(:revision, fn %{factory: factory} ->
      %RoutingRevision{factory_id: factory.id, definition: factory.definition}
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{factory: factory}} -> {:ok, factory}
      {:error, :factory, changeset, _} -> {:error, changeset}
    end
  end
end
