defmodule Taiichi.FactoriesTest do
  use Taiichi.DataCase

  alias Taiichi.Factories

  @definition """
  routing:
    start: a
    stations:
      a:
        next: b
      b:
  """

  describe "create_factory/1" do
    test "creates a Factory with its first Factory Version" do
      assert {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

      assert factory.name == "Simple"
      assert [version] = Factories.list_factory_versions(factory)
      assert version.definition == @definition
    end

    test "refuses an invalid definition with path-addressed errors" do
      assert {:error, changeset} =
               Factories.create_factory(%{
                 name: "Bad",
                 definition: "routing:\n  start: x\n  stations:\n    a:\n"
               })

      assert ~s(routing.start: unknown station "x") in errors_on(changeset).definition
      assert Factories.list_factories() == []
    end

    test "requires a name" do
      assert {:error, changeset} = Factories.create_factory(%{definition: @definition})
      assert "can't be blank" in errors_on(changeset).name
    end
  end

  describe "update_factory/2" do
    test "each save creates a new Factory Version and leaves earlier ones unchanged" do
      {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})
      [first] = Factories.list_factory_versions(factory)

      changed = String.replace(@definition, "b:", "b:\n        description: Last")
      assert {:ok, factory} = Factories.update_factory(factory, %{definition: changed})

      assert [^first, second] = Factories.list_factory_versions(factory)
      assert second.definition == changed
      assert Factories.latest_version(factory).definition == changed
    end

    test "refuses an invalid definition and creates no Factory Version" do
      {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

      assert {:error, _changeset} =
               Factories.update_factory(factory, %{definition: "start: [a"})

      assert [_only] = Factories.list_factory_versions(factory)
    end
  end

  test "list_factories/0 lists Factories by name" do
    {:ok, _} = Factories.create_factory(%{name: "Zed", definition: @definition})
    {:ok, _} = Factories.create_factory(%{name: "Alpha", definition: @definition})

    assert ["Alpha", "Zed"] == Enum.map(Factories.list_factories(), & &1.name)
  end
end
