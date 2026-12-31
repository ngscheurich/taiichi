defmodule TaiichiWeb.TaskLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Factories, Inference, Projects, Runs, Tasks}
  alias Taiichi.Runs.{Clone, Worktree}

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
              <.button id="back-to-project" navigate={~p"/projects/#{@project}"}>
                <.icon name="hero-arrow-left" /> {@project.name}
              </.button>
            </:actions>
          </.header>
          <pre id="task-description" class="whitespace-pre-wrap font-sans text-sm">{task.description}</pre>
        <% {:error, :not_found} -> %>
          <.header>
            {@path}
            <:actions>
              <.button id="back-to-project" navigate={~p"/projects/#{@project}"}>
                <.icon name="hero-arrow-left" /> {@project.name}
              </.button>
            </:actions>
          </.header>
          <div
            id="task-missing"
            role="alert"
            class="alert alert-warning"
          >
            <.icon name="hero-exclamation-triangle" />
            <span>This Task's file is missing from the Task directory.</span>
          </div>
      <% end %>

      <section class="mt-10 space-y-4">
        <h2 class="text-lg font-semibold">Runs</h2>

        <.form
          for={@form}
          id="start-run-form"
          phx-submit="start_run"
          class="flex items-end gap-3"
        >
          <div class="grow">
            <.input
              field={@form[:factory_id]}
              type="select"
              label="Factory"
              options={Enum.map(@factories, &{&1.name, &1.id})}
            />
          </div>
          <div class="mb-3">
            <.button id="start-run" variant="primary" disabled={@starting?}>
              <.icon name="hero-play" /> Start Run
            </.button>
          </div>
        </.form>

        <p id="run-starting" role="status" class="text-sm">
          <span :if={@starting?}>
            Starting the Run. In a sandbox, this can take minutes the first time an image is used.
          </span>
        </p>

        <ul id="runs" phx-update="stream" class="divide-y divide-base-300">
          <li id="runs-empty" class="hidden only:block py-6 text-sm opacity-70">
            No Runs yet.
          </li>
          <li :for={{id, run} <- @streams.runs} id={id}>
            <.link
              navigate={~p"/runs/#{run}"}
              class="flex items-center justify-between gap-4 py-3 px-2 rounded-lg transition-colors hover:bg-base-200"
            >
              <span class="min-w-0">
                <span class="font-medium">Run {run.id}</span>
                <span class="opacity-70">· {run.factory_version.factory.name}</span>
                <span class="run-started block text-xs opacity-60">
                  Started {Calendar.strftime(run.inserted_at, "%Y-%m-%d %H:%M UTC")}
                  <span :if={run.worktree_path || run.sandbox_name}>
                    · <code data-run-branch class="font-mono">{Worktree.branch(run.id)}</code>
                  </span>
                </span>
              </span>
              <span class="flex items-center gap-3 text-sm">
                <span class="font-mono opacity-80">{Runs.latest_station(run)}</span>
                <span class={[
                  "badge badge-sm",
                  status_class(run.status)
                ]}>
                  {run.status}
                </span>
              </span>
            </.link>
          </li>
        </ul>
      </section>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id, "path" => segments}, _session, socket) do
    project = Projects.get_project!(id)
    path = Path.join(segments)
    task = Tasks.get_task(project.task_dir, path)
    title = Tasks.title(task, path)

    {:ok,
     socket
     |> assign(page_title: title, starting?: false)
     |> assign(project: project, path: path, task: task)
     |> assign(:factories, Factories.list_factories())
     |> assign(:form, to_form(%{"factory_id" => project.default_factory_id}, as: :run))
     |> stream(:runs, Runs.list_runs(project, path))}
  end

  @impl true
  def handle_event("start_run", %{"run" => %{"factory_id" => factory_id}}, socket) do
    factory = Factories.get_factory!(factory_id)

    %{current_scope: scope, project: project, path: path} = socket.assigns

    {:noreply,
     socket
     |> clear_flash()
     |> assign(:starting?, true)
     |> start_async(:start_run, fn -> Runs.start_run(scope, project, path, factory) end)}
  end

  @impl true
  def handle_async(:start_run, {:ok, {:ok, run}}, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/runs/#{run}")}

  def handle_async(:start_run, {:ok, {:error, reason}}, socket),
    do: {:noreply, start_failed(socket, error_message(reason))}

  def handle_async(:start_run, {:exit, _reason}, socket),
    do: {:noreply, start_failed(socket, "Could not start the Run.")}

  defp start_failed(socket, message),
    do: socket |> assign(:starting?, false) |> put_flash(:error, message)

  defp error_message(:repo_dir_required),
    do: "This Factory has Agents, so the Project needs a repository directory."

  defp error_message({:not_equipped, reason}),
    do: "Could not start the Run. #{Inference.describe_failure(reason)}"

  defp error_message({:clone, reason}),
    do: "Could not create the Run's sandbox: #{Clone.describe_failure(reason)}"

  defp error_message({:git, output}), do: "Could not create the Run's worktree: #{output}"
  defp error_message(_reason), do: "Could not start the Run."

  defp status_class(:starting), do: "badge-ghost"
  defp status_class(:active), do: "badge-primary"
  defp status_class(:completed), do: "badge-success"
  defp status_class(:scrapped), do: "badge-ghost"
end
