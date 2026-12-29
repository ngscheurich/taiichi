defmodule TaiichiWeb.FactoryLive.Form do
  use TaiichiWeb, :live_view

  alias Taiichi.Factories
  alias Taiichi.Factories.{Definition, Factory}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {@page_title}
        <:subtitle>Each save creates a new Factory Version.</:subtitle>
      </.header>

      <div class="grid gap-8 lg:grid-cols-[minmax(0,1fr)_18rem]">
        <.form for={@form} id="factory-form" phx-change="validate" phx-submit="save">
          <.input field={@form[:name]} type="text" label="Name" />
          <.input
            field={@form[:definition]}
            type="textarea"
            label="Definition (YAML)"
            rows="24"
            spellcheck="false"
            class="w-full textarea font-mono text-sm leading-relaxed"
          />
          <footer class="flex gap-2">
            <.button id="save-factory" variant="primary" phx-disable-with="Saving...">Save</.button>
            <.button id="cancel-factory" navigate={~p"/factories"}>Cancel</.button>
          </footer>
        </.form>

        <section :if={@stations != []} id="stations" class="space-y-2">
          <h2 class="text-sm font-semibold uppercase tracking-wide opacity-60">Stations</h2>
          <ol class="space-y-2">
            <li
              :for={{name, station} <- @stations}
              id={"station-#{name}"}
              class="rounded-box border border-base-300 p-3 transition-colors hover:bg-base-200"
            >
              <div class="flex items-center justify-between gap-2">
                <span class="font-medium">{name}</span>
                <span :if={station.agent} data-role="agent" class="badge badge-primary badge-sm gap-1">
                  <.icon name="hero-cpu-chip" class="size-3" /> {station.agent}
                </span>
                <span :if={!station.agent} class="badge badge-ghost badge-sm gap-1">
                  <.icon name="hero-user" class="size-3" /> Person
                </span>
              </div>
              <p :if={station.description} class="mt-1 text-sm opacity-70">{station.description}</p>
              <div
                :if={station.inspection or station.artifact == :required}
                class="mt-2 flex flex-wrap gap-1"
              >
                <span :if={station.inspection} class="badge badge-outline badge-xs">Inspection</span>
                <span :if={station.artifact == :required} class="badge badge-outline badge-xs">
                  Artifact required
                </span>
              </div>
            </li>
          </ol>
        </section>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(params, _session, socket) do
    {:ok, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :new, _params) do
    socket
    |> assign(:page_title, "New Factory")
    |> assign(:factory, %Factory{})
    |> assign(:form, to_form(Factories.change_factory(%Factory{})))
    |> assign(:stations, [])
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    factory = Factories.get_factory!(id)
    factory = %{factory | definition: Factories.latest_version(factory).definition}

    socket
    |> assign(:page_title, "Edit #{factory.name}")
    |> assign(:factory, factory)
    |> assign(:form, to_form(Factories.change_factory(factory)))
    |> assign(:stations, stations(factory.definition))
  end

  @impl true
  def handle_event("validate", %{"factory" => params}, socket) do
    changeset = Factories.change_factory(socket.assigns.factory, params)

    {:noreply,
     socket
     |> assign(:form, to_form(changeset, action: :validate))
     |> assign(:stations, stations(params["definition"]))}
  end

  def handle_event("save", %{"factory" => params}, socket) do
    case save(socket.assigns.live_action, socket.assigns.factory, params) do
      {:ok, _factory} ->
        {:noreply,
         socket
         |> put_flash(:info, "Factory saved")
         |> push_navigate(to: ~p"/factories")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  # The parsed Stations in Routing order, breadth-first from start; `[]` while
  # the definition does not parse, which hides the panel.
  defp stations(yaml) when is_binary(yaml) do
    case Definition.parse(yaml) do
      {:ok, definition} -> walk(definition.stations, [definition.start], [])
      {:error, _errors} -> []
    end
  end

  defp stations(_yaml), do: []

  defp walk(_stations, [], seen), do: Enum.reverse(seen)

  defp walk(stations, [name | queue], seen) do
    if List.keymember?(seen, name, 0) do
      walk(stations, queue, seen)
    else
      station = Map.fetch!(stations, name)

      successors =
        case station.next do
          nil -> []
          next when is_binary(next) -> [next]
          next -> next |> Enum.sort() |> Enum.map(&elem(&1, 1))
        end

      walk(stations, queue ++ successors, [{name, station} | seen])
    end
  end

  defp save(:new, _factory, params), do: Factories.create_factory(params)
  defp save(:edit, factory, params), do: Factories.update_factory(factory, params)
end
