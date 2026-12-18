defmodule TaiichiWeb.TaskLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Projects, Tasks}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <%= case @task do %>
        <% {:ok, task} -> %>
          <.header>
            <span id="task-title">{task.title}</span>
            <:subtitle><span class="font-mono text-xs">{task.path}</span></:subtitle>
            <:actions>
              <.button navigate={~p"/projects/#{@project}"}>
                <.icon name="hero-arrow-left" /> {@project.name}
              </.button>
            </:actions>
          </.header>
          <pre id="task-description" class="whitespace-pre-wrap font-sans text-sm">{task.description}</pre>
        <% {:error, :not_found} -> %>
          <.header>
            {@path}
            <:actions>
              <.button navigate={~p"/projects/#{@project}"}>
                <.icon name="hero-arrow-left" /> {@project.name}
              </.button>
            </:actions>
          </.header>
          <div id="task-missing" role="alert" class="alert alert-warning">
            <.icon name="hero-exclamation-triangle" />
            <span>This Task's file is missing from the Task directory.</span>
          </div>
      <% end %>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id, "path" => segments}, _session, socket) do
    project = Projects.get_project!(id)
    path = Path.join(segments)
    task = Tasks.get_task(project.task_dir, path)

    title =
      case task do
        {:ok, t} -> t.title
        _ -> path
      end

    {:ok,
     socket
     |> assign(:page_title, title)
     |> assign(project: project, path: path, task: task)}
  end
end
