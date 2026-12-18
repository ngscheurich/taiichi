defmodule TaiichiWeb.FactoryLive.Index do
  use TaiichiWeb, :live_view

  alias Taiichi.Factories

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        Factories
        <:actions>
          <.button id="new-factory" variant="primary" navigate={~p"/factories/new"}>
            <.icon name="hero-plus" /> New Factory
          </.button>
        </:actions>
      </.header>

      <ul id="factories" phx-update="stream" class="divide-y divide-base-300">
        <li id="factories-empty" class="hidden only:block py-6 text-sm opacity-70">
          No Factories yet.
        </li>
        <li :for={{id, factory} <- @streams.factories} id={id}>
          <.link
            navigate={~p"/factories/#{factory}/edit"}
            class="flex items-center justify-between py-3 px-2 rounded-lg transition-colors hover:bg-base-200"
          >
            <span class="font-medium">{factory.name}</span>
            <.icon name="hero-chevron-right" class="size-4 opacity-50" />
          </.link>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Factories")
     |> stream(:factories, Factories.list_factories())}
  end
end
