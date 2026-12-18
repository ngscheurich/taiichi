defmodule TaiichiWeb.RunLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Projects, Reviews, Runs, Tasks}
  alias Taiichi.Factories.Definition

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
            :if={@run.status == :active}
            id="abandon-run"
            phx-click="abandon"
            data-confirm="Abandon this Run? It cannot be resumed."
          >
            <.icon name="hero-x-circle" /> Abandon
          </.button>
          <.button id="back-to-task" navigate={task_path(@project, @run.task_path)}>
            <.icon name="hero-arrow-left" /> Task
          </.button>
        </:actions>
      </.header>

      <div
        :if={@task == {:error, :not_found}}
        id="task-missing"
        role="alert"
        class="mb-6 flex items-center gap-3 rounded-xl border border-warning/40 bg-warning/10 px-4 py-3 text-sm"
      >
        <.icon name="hero-exclamation-triangle" />
        <span>This Task's file is missing from the Task directory. The Run continues.</span>
      </div>

      <section class="rounded-xl border border-base-300 p-6">
        <p class="text-xs uppercase tracking-wide opacity-60">Current Node</p>
        <h2 id="run-node" class="mt-1 font-mono text-xl font-semibold">{@current.node}</h2>
        <p :if={@current.description} id="run-node-description" class="mt-2 text-sm">
          {@current.description}
        </p>

        <.form
          :if={@run.status == :active}
          for={@form}
          id="complete-visit-form"
          phx-submit="complete"
          class="mt-6"
        >
          <input type="hidden" name={@form[:visit_id].name} value={@current.visit_id} />
          <fieldset :if={@current.outcomes != []} id="outcomes" class="mb-4">
            <legend class="mb-2 text-sm font-medium">Outcome</legend>
            <div class="flex flex-wrap gap-4">
              <label
                :for={outcome <- @current.outcomes}
                class="flex cursor-pointer items-center gap-2 rounded-lg border border-base-300 px-3 py-1.5 transition-colors hover:bg-base-200 has-checked:border-primary has-checked:bg-primary/10"
              >
                <input
                  type="radio"
                  name={@form[:outcome].name}
                  value={outcome}
                  checked={@form[:outcome].value == outcome}
                  class="size-4 accent-primary"
                />
                <span class="font-mono text-sm">{outcome}</span>
              </label>
            </div>
          </fieldset>
          <.input
            field={@form[:artifact]}
            type="textarea"
            label={
              if Enum.any?(@current.outcomes, &Definition.rejection?/1),
                do: "Artifact (Markdown, required to reject)",
                else: "Artifact (Markdown, optional)"
            }
            rows="8"
            class="w-full rounded-lg border border-base-300 bg-base-100 px-3 py-2 font-mono text-sm transition-colors focus:border-primary focus:outline-none focus:ring-2 focus:ring-primary/20"
            error_class="border-error"
          />
          <.button id="complete-visit" variant="primary" phx-disable-with="Completing...">
            Complete Visit
          </.button>
        </.form>
      </section>

      <section class="mt-8">
        <h2 class="text-xs uppercase tracking-wide opacity-60">Visits</h2>
        <ol id="visits" phx-update="stream" class="mt-3 space-y-3">
          <li
            :for={{id, visit} <- @streams.visits}
            id={id}
            class="rounded-xl border border-base-300 p-4"
          >
            <div class="flex items-baseline justify-between gap-4">
              <span>
                <span class="visit-node font-mono font-semibold">{visit.node}</span>
                <span
                  :if={visit.outcome}
                  class={[
                    "visit-outcome ml-2 rounded-full px-2 py-0.5 font-mono text-xs",
                    if(Definition.rejection?(visit.outcome),
                      do: "bg-error/15 text-error",
                      else: "bg-success/15 text-success"
                    )
                  ]}
                >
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
    title = Tasks.title(task, run.task_path)

    {:ok,
     socket
     |> assign(:page_title, title)
     |> assign(title: title, project: project, task: task)
     |> assign_run(run)}
  end

  @impl true
  def handle_event("complete", %{"visit" => params}, socket) do
    %{run: run, current: current, current_scope: scope} = socket.assigns

    visit_id =
      case Integer.parse(params["visit_id"] || "") do
        {id, ""} -> id
        _ -> nil
      end

    # Nodes with several successors are reviewed through the Review provider.
    result =
      if current.outcomes == [],
        do: Runs.complete_visit(scope, run.id, visit_id, params),
        else: Reviews.submit_review(scope, run.id, visit_id, params)

    case result do
      {:ok, _node} ->
        {:noreply, assign_run(socket, Runs.get_run!(run.id))}

      {:error, :not_active} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Run is no longer active.")
         |> assign_run(Runs.get_run!(run.id))}

      {:error, :stale_visit} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Visit was completed elsewhere. Showing the latest.")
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
        {:error, _reason} -> {:error, "Could not abandon the Run. Try again."}
      end

    {:noreply,
     socket
     |> put_flash(kind, message)
     |> assign_run(Runs.get_run!(socket.assigns.run.id))}
  end

  defp error_message(:outcome_required), do: "Pick an Outcome."
  defp error_message(:unknown_outcome), do: "Pick one of this Node's Outcomes."
  defp error_message(:artifact_required), do: "A rejection needs an Artifact."
  defp error_message(_reason), do: "Could not complete the Visit. Try again."

  defp assign_run(socket, run) do
    socket
    |> assign(run: run, current: Runs.current_step(run))
    |> assign(:form, to_form(%{"artifact" => "", "outcome" => nil}, as: :visit))
    |> stream(:visits, run.visits, reset: true)
  end
end
