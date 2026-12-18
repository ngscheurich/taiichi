defmodule TaiichiWeb.RunLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Projects, Reviews, Runs, Tasks}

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

        <div
          :if={@run.status == "active" and @prior_artifacts != []}
          id="prior-artifacts"
          class="mt-6"
        >
          <p class="text-xs uppercase tracking-wide opacity-60">Earlier Artifacts</p>
          <div :for={visit <- @prior_artifacts} class="mt-3">
            <p class="font-mono text-xs opacity-60">{visit.node}</p>
            <pre class="mt-1 whitespace-pre-wrap rounded bg-base-200 p-3 font-mono text-sm">{visit.artifact.body}</pre>
          </div>
        </div>

        <.form
          :if={@run.status == "active"}
          for={@form}
          id="complete-visit-form"
          phx-submit="complete"
          class="mt-6"
        >
          <fieldset :if={@current.outcomes != []} id="outcomes" class="fieldset mb-2">
            <legend class="label mb-1">Outcome</legend>
            <div class="flex flex-wrap gap-4">
              <label :for={outcome <- @current.outcomes} class="flex items-center gap-2">
                <input
                  type="radio"
                  name={@form[:outcome].name}
                  value={outcome}
                  checked={@form[:outcome].value == outcome}
                  class="radio radio-sm"
                />
                <span class="font-mono text-sm">{outcome}</span>
              </label>
            </div>
          </fieldset>
          <.input
            field={@form[:artifact]}
            type="textarea"
            label={
              if "rejected" in @current.outcomes,
                do: "Artifact (Markdown, required to reject)",
                else: "Artifact (Markdown, optional)"
            }
            rows="8"
            class="w-full textarea font-mono text-sm"
          />
          <.button variant="primary" phx-disable-with="Completing...">Complete Visit</.button>
        </.form>
      </section>

      <section class="mt-8">
        <h2 class="text-xs uppercase tracking-wide opacity-60">Visits</h2>
        <ol id="visits" phx-update="stream" class="mt-3 space-y-3">
          <li
            :for={{id, visit} <- @streams.visits}
            id={id}
            class="rounded-box border border-base-300 p-4"
          >
            <div class="flex items-baseline justify-between gap-4">
              <span>
                <span class="visit-node font-mono font-semibold">{visit.node}</span>
                <span :if={visit.outcome} class="visit-outcome badge badge-sm ml-2 font-mono">
                  {visit.outcome}
                </span>
              </span>
              <span class="text-xs opacity-60">
                <%= if visit.completed_at do %>
                  <span class="visit-actor">{visit.actor && visit.actor.email}</span>
                  · {Calendar.strftime(visit.completed_at, "%Y-%m-%d %H:%M UTC")}
                <% else %>
                  open
                <% end %>
              </span>
            </div>
            <pre
              :if={visit.artifact}
              class="visit-artifact mt-3 whitespace-pre-wrap rounded bg-base-200 p-3 font-mono text-sm"
            >{visit.artifact.body}</pre>
          </li>
        </ol>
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
     |> assign(title: title, project: project, task: task)
     |> assign_run(run)}
  end

  @impl true
  def handle_event("complete", %{"visit" => params}, socket) do
    %{run: run, current: current, current_scope: scope} = socket.assigns

    # Nodes with several successors are reviewed through the Review provider.
    result =
      if current.outcomes == [],
        do: Runs.complete_visit(run.id, scope.user, params),
        else: Reviews.submit_review(run.id, scope.user, params)

    case result do
      {:ok, _node} ->
        {:noreply, assign_run(socket, Runs.get_run!(run.id))}

      {:error, :not_active} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Run is no longer active.")
         |> assign_run(Runs.get_run!(run.id))}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message(reason))
         |> assign(:form, to_form(params, as: :visit))}
    end
  end

  def handle_event("abandon", _params, socket) do
    {kind, message} =
      case Runs.abandon_run(socket.assigns.run.id) do
        {:ok, _} -> {:info, "Run abandoned"}
        {:error, :not_active} -> {:error, "This Run is not active"}
      end

    {:noreply,
     socket
     |> put_flash(kind, message)
     |> assign_run(Runs.get_run!(socket.assigns.run.id))}
  end

  defp error_message(:outcome_required), do: "Pick an Outcome."
  defp error_message(:unknown_outcome), do: "Pick one of this Node's Outcomes."
  defp error_message(:artifact_required), do: "A rejection needs an Artifact."

  defp assign_run(socket, run) do
    socket
    |> assign(run: run, current: Runs.current(run))
    |> assign(:prior_artifacts, Enum.filter(run.visits, & &1.artifact))
    |> assign(:form, to_form(%{"artifact" => "", "outcome" => nil}, as: :visit))
    |> stream(:visits, run.visits, reset: true)
  end
end
