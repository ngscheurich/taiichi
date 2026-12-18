defmodule TaiichiWeb.ProjectLive.Form do
  use TaiichiWeb, :live_view

  alias Taiichi.{Factories, Projects}
  alias Taiichi.Projects.Project

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.header>
        New Project
        <:subtitle>Tasks are read from Markdown files in the Task directory.</:subtitle>
      </.header>

      <.form for={@form} id="project-form" phx-change="validate" phx-submit="save">
        <.input field={@form[:name]} type="text" label="Name" />
        <.input
          field={@form[:task_dir]}
          type="text"
          label="Task directory"
          placeholder="/path/to/tasks"
          class="w-full rounded-lg border border-base-300 bg-base-100 px-3 py-2 font-mono transition-colors focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/20"
          error_class="border-error"
        />
        <.input
          field={@form[:default_factory_id]}
          type="select"
          label="Default Factory"
          prompt="Choose a Factory"
          options={@factory_options}
        />
        <p :if={@factory_options == []} id="no-factories" class="text-sm opacity-70 mb-4">
          No Factories yet.
          <.link navigate={~p"/factories/new"} class="underline underline-offset-2 hover:text-primary">Create one</.link>
          first.
        </p>
        <footer class="flex gap-2">
          <.button id="save-project" variant="primary" phx-disable-with="Saving...">Save</.button>
          <.button id="cancel-project" navigate={~p"/projects"}>Cancel</.button>
        </footer>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "New Project")
     |> assign(:factory_options, Enum.map(Factories.list_factories(), &{&1.name, &1.id}))
     |> assign(:form, to_form(Projects.change_project(%Project{})))}
  end

  @impl true
  def handle_event("validate", %{"project" => params}, socket) do
    changeset = Projects.change_project(%Project{}, params)
    {:noreply, assign(socket, :form, to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"project" => params}, socket) do
    case Projects.create_project(params) do
      {:ok, _project} ->
        {:noreply,
         socket
         |> put_flash(:info, "Project created")
         |> push_navigate(to: ~p"/projects")}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}
    end
  end
end
