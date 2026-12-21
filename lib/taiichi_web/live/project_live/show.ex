defmodule TaiichiWeb.ProjectLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Projects, Tasks}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {@project.name}
        <:subtitle><span class="font-mono text-xs">{@project.task_dir}</span></:subtitle>
        <:actions>
          <.button id="edit-project" navigate={~p"/projects/#{@project}/edit"}>
            <.icon name="hero-pencil-square" /> Edit
          </.button>
          <.button id="back-to-projects" navigate={~p"/projects"}>
            <.icon name="hero-arrow-left" /> Projects
          </.button>
        </:actions>
      </.header>

      <ul id="tasks" phx-update="stream" class="divide-y divide-base-300">
        <li id="tasks-empty" class="hidden only:block py-6 text-sm opacity-70">
          No Tasks. Add <code>.md</code> files to the Task directory.
        </li>
        <li :for={{id, task} <- @streams.tasks} id={id}>
          <.link
            navigate={task_path(@project, task.path)}
            class="flex items-center justify-between gap-4 py-3 px-2 rounded-lg transition-colors hover:bg-base-200"
          >
            <span class="font-medium">{task.title}</span>
            <span class="truncate font-mono text-xs opacity-60">{task.path}</span>
          </.link>
        </li>
      </ul>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    project = Projects.get_project!(id)

    {:ok,
     socket
     |> assign(:page_title, project.name)
     |> assign(:project, project)
     |> stream_configure(:tasks, dom_id: &"tasks-#{Base.url_encode64(&1.path, padding: false)}")
     |> stream(:tasks, Tasks.list_tasks(project.task_dir))}
  end
end
