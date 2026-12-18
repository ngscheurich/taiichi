defmodule TaiichiWeb.FactoryLive.Form do
  use TaiichiWeb, :live_view

  alias Taiichi.Factories
  alias Taiichi.Factories.Factory

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {@page_title}
        <:subtitle>Each save creates a new Factory Version.</:subtitle>
      </.header>

      <.form for={@form} id="factory-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:name]} type="text" label="Name" />
        <.input
          field={@form[:definition]}
          type="textarea"
          label="Definition (YAML)"
          rows="24"
          spellcheck="false"
          class="w-full rounded-lg border border-base-300 bg-base-100 px-3 py-2 font-mono text-sm leading-relaxed transition-colors focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/20"
          error_class="border-error"
        />
        <footer class="flex gap-2">
          <.button id="save-factory" variant="primary" phx-disable-with="Saving...">Save</.button>
          <.button id="cancel-factory" navigate={~p"/factories"}>Cancel</.button>
        </footer>
      </.form>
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
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    factory = Factories.get_factory!(id)
    factory = %{factory | definition: Factories.latest_version(factory).definition}

    socket
    |> assign(:page_title, "Edit #{factory.name}")
    |> assign(:factory, factory)
    |> assign(:form, to_form(Factories.change_factory(factory)))
  end

  @impl true
  def handle_event("validate", %{"factory" => params}, socket) do
    changeset = Factories.change_factory(socket.assigns.factory, params)
    {:noreply, assign(socket, :form, to_form(changeset, action: :validate))}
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

  defp save(:new, _factory, params), do: Factories.create_factory(params)
  defp save(:edit, factory, params), do: Factories.update_factory(factory, params)
end
