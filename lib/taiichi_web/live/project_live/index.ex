defmodule TaiichiWeb.ProjectLive.Index do
  use TaiichiWeb, :live_view

  alias Taiichi.Projects

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        Projects
        <:actions>
          <.button id="new-project" variant="primary" navigate={~p"/projects/new"}>
            <.icon name="hero-plus" /> New Project
          </.button>
        </:actions>
      </.header>

      <ul id="projects" phx-update="stream" class="divide-y divide-base-300">
        <li id="projects-empty" class="hidden only:block py-6 text-sm opacity-70">
          No Projects yet.
        </li>
        <li
          :for={{id, project} <- @streams.projects}
          id={id}
          class="flex items-center justify-between gap-4 py-3 px-2 rounded-lg transition-colors hover:bg-base-200"
        >
          <div class="min-w-0">
            <.link
              id={"project-link-#{project.id}"}
              navigate={~p"/projects/#{project}"}
              class="font-medium hover:underline"
            >
              {project.name}
            </.link>
            <p class="truncate font-mono text-xs opacity-60">{project.task_dir}</p>
          </div>
          <.link
            id={"project-factory-#{project.id}"}
            navigate={~p"/factories/#{project.default_factory}/edit"}
            class="badge badge-ghost shrink-0 transition-colors hover:badge-neutral"
          >
            <.icon name="hero-cog-6-tooth" class="size-3.5" /> {project.default_factory.name}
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
     |> assign(:page_title, "Projects")
     |> stream(:projects, Projects.list_projects())}
  end
end
