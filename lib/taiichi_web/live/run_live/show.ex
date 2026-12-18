defmodule TaiichiWeb.RunLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Projects, Runs, Tasks}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {@title}
        <:subtitle>
          <span class="font-mono text-xs">{@run.task_path}</span>
          · {@run.factory_version.factory.name} · <span id="run-status">{@run.status}</span>
        </:subtitle>
        <:actions>
          <.button
            :if={@run.status == "active"}
            id="abandon-run"
            phx-click="abandon"
            data-confirm="Abandon this Run? It cannot be resumed."
          >
            <.icon name="hero-x-circle" /> Abandon
          </.button>
          <.button navigate={~p"/projects/#{@project}/tasks/#{String.split(@run.task_path, "/")}"}>
            <.icon name="hero-arrow-left" /> Task
          </.button>
        </:actions>
      </.header>

      <div
        :if={@task == {:error, :not_found}}
        id="task-missing"
        role="alert"
        class="alert alert-warning mb-6"
      >
        <.icon name="hero-exclamation-triangle" />
        <span>This Task's file is missing from the Task directory. The Run continues.</span>
      </div>

      <section class="rounded-box border border-base-300 p-6">
        <p class="text-xs uppercase tracking-wide opacity-60">Current Node</p>
        <h2 id="run-node" class="mt-1 font-mono text-xl font-semibold">{@current.node}</h2>
        <p :if={@current.description} id="run-node-description" class="mt-2 text-sm">
          {@current.description}
        </p>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    run = Runs.get_run!(id)
    project = Projects.get_project!(run.project_id)
    task = Tasks.get_task(project.task_dir, run.task_path)

    title =
      case task do
        {:ok, t} -> t.title
        _ -> run.task_path
      end

    {:ok,
     socket
     |> assign(:page_title, title)
     |> assign(title: title, run: run, project: project, task: task)
     |> assign(:current, Runs.current(run))}
  end

  @impl true
  def handle_event("abandon", _params, socket) do
    {kind, message} =
      case Runs.abandon_run(socket.assigns.run.id) do
        {:ok, _} -> {:info, "Run abandoned"}
        {:error, :not_active} -> {:error, "This Run is not active"}
      end

    {:noreply,
     socket
     |> put_flash(kind, message)
     |> assign(:run, Runs.get_run!(socket.assigns.run.id))}
  end
end
