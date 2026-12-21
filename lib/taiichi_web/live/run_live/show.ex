defmodule TaiichiWeb.RunLive.Show do
  use TaiichiWeb, :live_view

  alias Taiichi.{Projects, Reviews, Runs, Tasks}
  alias Taiichi.Runs.Operation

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
            id="scrap-run"
            phx-click="scrap"
            data-confirm={
              if @run.worktree_path,
                do:
                  "Scrap this Run? It cannot be resumed, and uncommitted changes in its worktree are lost.",
                else: "Scrap this Run? It cannot be resumed."
            }
          >
            <.icon name="hero-x-circle" /> Scrap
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
        class="alert alert-warning mb-6"
      >
        <.icon name="hero-exclamation-triangle" />
        <span>This Task's file is missing from the Task directory. The Run continues.</span>
      </div>

      <section class="rounded-box border border-base-300 p-6">
        <p class="text-xs uppercase tracking-wide opacity-60">Current Station</p>
        <h2 id="run-station" class="mt-1 font-mono text-xl font-semibold">{@current.station}</h2>
        <p :if={@current.description} id="run-station-description" class="mt-2 text-sm">
          {@current.description}
        </p>
        <p
          :if={@run.status == :active && @run.worktree_path && is_nil(@current.agent)}
          class="mt-3 text-sm"
        >
          Work in
          <code id="run-worktree" class="select-all break-all font-mono text-xs">{@run.worktree_path}</code>
        </p>

        <.form
          :if={@run.status == :active}
          for={@form}
          id="complete-operation-form"
          phx-submit="complete"
          class="mt-6"
        >
          <input type="hidden" name={@form[:operation_id].name} value={@current.operation_id} />
          <fieldset :if={@current.dispositions != []} id="dispositions" class="mb-4">
            <legend class="mb-2 text-sm font-medium">Disposition</legend>
            <div class="flex flex-wrap gap-4">
              <label
                :for={disposition <- @current.dispositions}
                class="flex cursor-pointer items-center gap-2"
              >
                <input
                  type="radio"
                  name={@form[:disposition].name}
                  value={disposition}
                  checked={@form[:disposition].value == disposition}
                  class="radio radio-sm radio-primary"
                />
                <span class="font-mono text-sm">{disposition}</span>
              </label>
            </div>
          </fieldset>
          <.input
            field={@form[:artifact]}
            type="textarea"
            label={
              cond do
                @current.artifact_required -> "Artifact (Markdown, required)"
                @current.rework != [] -> "Artifact (Markdown, required for rework)"
                true -> "Artifact (Markdown, optional)"
              end
            }
            rows="8"
            class="w-full textarea font-mono text-sm"
          />
          <.button id="complete-operation" variant="primary" phx-disable-with="Completing...">
            Complete Operation
          </.button>
        </.form>
      </section>

      <section class="mt-8">
        <h2 class="text-xs uppercase tracking-wide opacity-60">Operations</h2>
        <ol id="operations" phx-update="stream" class="mt-3 space-y-3">
          <li
            :for={{id, operation} <- @streams.operations}
            id={id}
            class="rounded-box border border-base-300 p-4"
          >
            <div class="flex items-baseline justify-between gap-4">
              <span>
                <span class="operation-station font-mono font-semibold">{operation.station}</span>
                <span
                  :if={operation.disposition}
                  class={[
                    "operation-disposition badge badge-sm ml-2 font-mono",
                    if(operation.id in @rework_ids,
                      do: "badge-error",
                      else: "badge-success"
                    )
                  ]}
                >
                  {operation.disposition}
                </span>
              </span>
              <span class="text-xs opacity-60">
                <%= if operation.completed_at do %>
                  <span class="operation-operator">{Operation.operator_name(operation)}</span>
                  · {Calendar.strftime(operation.completed_at, "%Y-%m-%d %H:%M UTC")}
                <% else %>
                  open
                <% end %>
              </span>
            </div>
            <.markdown
              :if={operation.artifact}
              class="operation-artifact mt-3 rounded bg-base-200 p-3"
              body={operation.artifact.body}
            />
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
  def handle_event("complete", %{"operation" => params}, socket) do
    %{run: run, current: current, current_scope: scope} = socket.assigns

    operation_id =
      case Integer.parse(params["operation_id"] || "") do
        {id, ""} -> id
        _ -> nil
      end

    # Stations with several successors are reviewed through the Review provider.
    result =
      if current.dispositions == [],
        do: Runs.complete_operation(scope, run.id, operation_id, params),
        else: Reviews.submit_review(scope, run.id, operation_id, params)

    case result do
      {:ok, _station} ->
        {:noreply, socket |> clear_flash() |> assign_run(Runs.get_run!(run.id))}

      {:error, :not_active} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Run is no longer active.")
         |> assign_run(Runs.get_run!(run.id))}

      {:error, :stale_operation} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Operation was completed elsewhere. Showing the latest.")
         |> assign_run(Runs.get_run!(run.id))}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message(reason))
         |> assign(:form, to_form(params, as: :operation))}
    end
  end

  def handle_event("scrap", _params, socket) do
    {kind, message} =
      case Runs.scrap_run(socket.assigns.run.id) do
        {:ok, _} -> {:info, "Run scrapped"}
        {:error, :not_active} -> {:error, "This Run is not active"}
        {:error, _reason} -> {:error, "Could not scrap the Run. Try again."}
      end

    {:noreply,
     socket
     |> put_flash(kind, message)
     |> assign_run(Runs.get_run!(socket.assigns.run.id))}
  end

  attr :body, :string, required: true
  attr :class, :any, default: nil

  # Artifacts are Markdown. Raw HTML in them is not rendered (MDEx's default).
  defp markdown(assigns) do
    assigns =
      assign(
        assigns,
        :html,
        MDEx.to_html!(assigns.body, extension: [strikethrough: true, table: true, autolink: true])
      )

    ~H"""
    <div class={[
      "text-sm leading-relaxed space-y-2",
      "[&_h1]:text-lg [&_h1]:font-semibold [&_h2]:text-base [&_h2]:font-semibold [&_h3]:font-semibold",
      "[&_ul]:list-disc [&_ul]:pl-5 [&_ol]:list-decimal [&_ol]:pl-5",
      "[&_code]:font-mono [&_code]:text-[0.85em] [&_pre]:overflow-x-auto [&_pre]:rounded [&_pre]:bg-base-300 [&_pre]:p-2",
      "[&_a]:link [&_blockquote]:border-l-2 [&_blockquote]:border-base-300 [&_blockquote]:pl-3 [&_blockquote]:opacity-80",
      @class
    ]}>
      {Phoenix.HTML.raw(@html)}
    </div>
    """
  end

  defp error_message(:disposition_required), do: "Pick a Disposition."
  defp error_message(:unknown_disposition), do: "Pick one of this Station's Dispositions."
  defp error_message(:artifact_required), do: "Rework needs an Artifact saying why."
  defp error_message(:station_artifact_required), do: "This Station needs an Artifact."
  defp error_message(:agent_running), do: "The Agent is still working on this Operation."
  defp error_message({:git, output}), do: "Could not commit the worktree: #{output}"
  defp error_message(_reason), do: "Could not complete the Operation. Try again."

  defp assign_run(socket, run) do
    socket
    |> assign(
      run: run,
      current: Runs.current_step(run),
      rework_ids: Runs.rework_operation_ids(run)
    )
    |> assign(:form, to_form(%{"artifact" => "", "disposition" => nil}, as: :operation))
    |> stream(:operations, run.operations, reset: true)
  end
end
