defmodule TaiichiWeb.ProjectLive.Form do
  use TaiichiWeb, :live_view

  alias Taiichi.{Factories, Projects}
  alias Taiichi.Projects.Project

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        {@page_title}
        <:subtitle>Tasks are read from Markdown files in the Task directory.</:subtitle>
      </.header>

      <.form for={@form} id="project-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:name]} type="text" label="Name" />
        <.input
          field={@form[:task_dir]}
          type="text"
          label="Task directory"
          placeholder="/path/to/tasks"
          class="w-full input font-mono"
        />
        <.input
          field={@form[:repo_dir]}
          type="text"
          label="Repository directory (optional)"
          placeholder="/path/to/git/checkout"
          class="w-full input font-mono"
        />
        <.input
          field={@form[:default_factory_id]}
          type="select"
          label="Default Factory"
          prompt="Choose a Factory"
          options={@factory_options}
        />
        <p :if={@factory_options == []} id="no-factories" class="text-sm opacity-70 mb-4">
          No Factories yet. <.link navigate={~p"/factories/new"} class="link">Create one</.link>
          first.
        </p>
        <footer class="flex gap-2">
          <.button id="save-project" variant="primary" phx-disable-with="Saving...">Save</.button>
          <.button id="cancel-project" navigate={return_path(@live_action, @project)}>Cancel</.button>
        </footer>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def mount(params, _session, socket) do
    {title, project} =
      case socket.assigns.live_action do
        :new -> {"New Project", %Project{}}
        :edit -> {"Edit Project", Projects.get_project!(params["id"])}
      end

    {:ok,
     socket
     |> assign(page_title: title, project: project)
     |> assign(:factory_options, Enum.map(Factories.list_factories(), &{&1.name, &1.id}))
     |> assign(:form, to_form(Projects.change_project(project)))}
  end

  @impl true
  def handle_event("validate", %{"project" => params}, socket) do
    changeset = Projects.change_project(socket.assigns.project, params)
    {:noreply, assign(socket, :form, to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"project" => params}, socket) do
    %{live_action: action, project: project} = socket.assigns

    case save_project(action, project, params) do
      {:ok, project} ->
        {:noreply,
         socket
         |> put_flash(:info, if(action == :new, do: "Project created", else: "Project saved"))
         |> push_navigate(to: return_path(action, project))}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end

  defp save_project(:new, _project, params), do: Projects.create_project(params)
  defp save_project(:edit, project, params), do: Projects.update_project(project, params)

  defp return_path(:new, _project), do: ~p"/projects"
  defp return_path(:edit, project), do: ~p"/projects/#{project}"
end
