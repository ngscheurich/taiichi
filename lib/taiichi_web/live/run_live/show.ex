defmodule TaiichiWeb.RunLive.Show do
  use TaiichiWeb, :live_view

  @stale_inspection "This Inspection was dealt with elsewhere. Showing the latest."

  # How much of an Agent's activity to load at a time.
  @page 100

  alias Taiichi.{Projects, Reviews, Runs, Tasks}
  alias Taiichi.Runs.{Activity, Clone, Operation, Worktree}

  import TaiichiWeb.RunLive.{InspectionComponents, ScrapComponents}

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
            data-confirm={scrap_warning(@run)}
          >
            <.icon name="hero-x-circle" /> Scrap
          </.button>
          <.button id="back-to-task" navigate={task_path(@project, @run.task_path)}>
            <.icon name="hero-arrow-left" /> Task
          </.button>
        </:actions>
      </.header>

      <dl
        :if={@run.worktree_path || @run.sandbox_name}
        id="run-location"
        class="-mt-2 mb-6 grid grid-cols-[auto_1fr] gap-x-3 gap-y-1 text-sm"
      >
        <dt class="opacity-60">Branch</dt>
        <dd class="min-w-0">
          <code id="run-branch" class="select-all break-all font-mono text-xs">{Worktree.branch(
            @run.id
          )}</code>
          <span :if={@project.repo_dir} class="opacity-60">in</span>
          <code
            :if={@project.repo_dir}
            id="run-repo"
            class="select-all break-all font-mono text-xs"
          >{@project.repo_dir}</code>
        </dd>
        <dt :if={@run.sandbox_name} class="opacity-60">Sandbox</dt>
        <dd :if={@run.sandbox_name} class="min-w-0">
          <code id="run-sandbox" class="select-all break-all font-mono text-xs">{@run.sandbox_name}</code>
        </dd>
        <dt :if={@run.worktree_path} class="opacity-60">Worktree</dt>
        <dd :if={@run.worktree_path} class="min-w-0">
          <%= cond do %>
            <% @run.status in [:starting, :active] or @worktree_on_disk? -> %>
              <code id="run-worktree-path" class="select-all break-all font-mono text-xs">{@run.worktree_path}</code>
              <span
                :if={@run.status in [:completed, :scrapped]}
                id="run-worktree-left"
                class="opacity-60"
              >
                · left on disk after the Run ended
              </span>
            <% true -> %>
              <span id="run-worktree-removed" class="opacity-60">
                Removed when the Run ended. The branch keeps its commits.
              </span>
          <% end %>
        </dd>
      </dl>

      <div
        :if={@task == {:error, :not_found}}
        id="task-missing"
        role="alert"
        class="alert alert-warning mb-6"
      >
        <.icon name="hero-exclamation-triangle" />
        <span>This Task's file is missing from the Task directory. The Run continues.</span>
      </div>

      <section
        id="current-station"
        tabindex="-1"
        class="scroll-mt-4 rounded-box border border-base-300 p-6 outline-none"
      >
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

        <div :if={@agent_running?} class="mt-4 flex items-center justify-between gap-4">
          <p id="agent-running" role="status" class="flex items-center gap-2 text-sm">
            <span class="loading loading-dots loading-sm text-primary" aria-hidden="true"></span>
            <span><span class="font-mono">{@current.agent}</span> is working</span>
          </p>
          <button
            id="stop-agent"
            type="button"
            phx-click="stop"
            phx-value-operation-id={@current.operation_id}
            phx-disable-with="Stopping..."
            class="btn btn-sm btn-outline btn-error"
          >
            <.icon name="hero-stop" class="size-4" /> Stop
          </button>
        </div>

        <p
          :if={
            @run.status == :active && @current.agent && !@agent_running? && is_nil(@current.andon) &&
              is_nil(@current.inspection)
          }
          id="andon-pending"
          role="status"
          class="mt-4 text-sm"
        >
          <span class="font-mono">{@current.agent}</span>
          is not working, and Taiichi could not store why yet. It keeps trying.
        </p>

        <%!-- After an Agent, the Andon and the Inspection have a form of their own. --%>
        <.completion_form
          :if={@run.status == :active && is_nil(@current.agent)}
          form={@form}
          current={@current}
          class="mt-6"
        />
      </section>

      <.andon_panel
        :if={@current.andon}
        run={@run}
        current={@current}
        form={@form}
        note_form={@note_form}
      />

      <.inspection_panel
        :if={@current.inspection}
        current={@current}
        diff={@diff}
        edit_form={@edit_form}
        feedback_form={@feedback_form}
        run={@run}
      >
        <:take_over><.completion_form form={@form} current={@current} /></:take_over>
      </.inspection_panel>

      <.activity_panel
        :if={@shown}
        operation={@shown}
        activities={@streams.activities}
        working?={@agent_running? && @shown.id == @current.operation_id}
        earlier?={@earlier_activity_id != nil}
      />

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
            <.inspection_history inspections={operation.inspections} />
            <button
              :if={operation.agent_started_at}
              id={"show-activity-#{operation.id}"}
              type="button"
              phx-click={JS.push("show_activity") |> JS.focus(to: "#activity")}
              phx-value-id={operation.id}
              class="btn btn-ghost btn-xs mt-2"
            >
              Show activity
            </button>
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
    # Before loading anything, so that nothing falls in between.
    if connected?(socket), do: Runs.subscribe(run.id)
    task = Tasks.get_task(project.task_dir, run.task_path)
    title = Tasks.title(task, run.task_path)

    {:ok,
     socket
     |> assign(:page_title, title)
     |> assign(title: title, project: project, task: task, run: run)
     |> assign(shown: nil, following?: true, diff: nil)
     |> load_run()}
  end

  @impl true
  def handle_event("complete", %{"operation" => params}, socket) do
    %{run: run, current: current, current_scope: scope} = socket.assigns

    operation_id = parse_id(params["operation_id"])

    # Inspections, and Stations with several successors, go through the Review provider.
    result =
      cond do
        id = params["inspection_id"] ->
          Reviews.submit_inspection(scope, run.id, parse_id(id), {:take_over, params})

        current.dispositions == [] ->
          Runs.complete_operation(scope, run.id, operation_id, params)

        true ->
          Reviews.submit_review(scope, run.id, operation_id, params)
      end

    case result do
      {:ok, _station} ->
        {:noreply, socket |> clear_flash() |> load_run()}

      {:error, :not_active} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Run is no longer active.")
         |> load_run()}

      {:error, :stale_operation} ->
        {:noreply,
         socket
         |> put_flash(:error, "This Operation was completed elsewhere. Showing the latest.")
         |> load_run()}

      {:error, :stale_inspection} ->
        {:noreply, socket |> put_flash(:info, @stale_inspection) |> load_run()}

      {:error, reason} ->
        {:noreply,
         socket
         |> put_flash(:error, error_message(reason))
         |> assign(:form, to_form(params, as: :operation))}
    end
  end

  # Keeps what is typed, so that a live update does not render over it.
  def handle_event("edit", %{"operation" => params}, socket) do
    if params["operation_id"] == to_string(socket.assigns.current.operation_id),
      do: {:noreply, assign(socket, :form, to_form(params, as: :operation))},
      else: {:noreply, socket}
  end

  def handle_event("edit_note", %{"retry" => params}, socket) do
    if parse_id(params["andon_id"]) == andon_id(socket.assigns.current),
      do: {:noreply, assign(socket, :note_form, to_form(params, as: :retry))},
      else: {:noreply, socket}
  end

  def handle_event("edit_artifact", %{"edit" => params}, socket),
    do: {:noreply, keep_inspection_form(socket, :edit_form, params, :edit)}

  def handle_event("edit_feedback", %{"feedback" => params}, socket),
    do: {:noreply, keep_inspection_form(socket, :feedback_form, params, :feedback)}

  def handle_event("approve", params, socket),
    do: approve(socket, params["inspection-id"], &{:approve, &1})

  def handle_event("edit_and_approve", %{"edit" => %{"artifact" => artifact} = params}, socket)
      when is_binary(artifact) do
    socket
    |> keep_inspection_form(:edit_form, params, :edit)
    |> approve(params["inspection_id"], &{:edit_and_approve, artifact, &1})
  end

  def handle_event("request_changes", %{"feedback" => params}, socket) do
    socket
    |> keep_inspection_form(:feedback_form, params, :feedback)
    |> decide(params["inspection_id"], {:request_changes, params["feedback"] || ""})
  end

  def handle_event("stop", params, socket) do
    %{run: run, current_scope: scope} = socket.assigns

    case Runs.stop_agent(scope, run.id, parse_id(params["operation-id"])) do
      :ok ->
        {:noreply, socket |> clear_flash() |> load_run()}

      # The Andon or the Inspection it now waits for shows why.
      {:error, :agent_not_running} ->
        {:noreply, load_run(socket)}

      {:error, reason} when reason in [:stale_operation, :not_active] ->
        {:noreply,
         socket
         |> put_flash(:info, "The Agent had already finished. Showing the latest.")
         |> load_run()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Could not stop the Agent. Try again.")}
    end
  end

  def handle_event("retry", %{"retry" => params}, socket),
    do: retry(socket, params["andon_id"], :resume, params["note"])

  def handle_event("retry_fresh", params, socket),
    do: retry(socket, params["andon-id"], :fresh, nil)

  def handle_event("show_activity", %{"id" => id}, socket) do
    operations = Enum.filter(socket.assigns.run.operations, & &1.agent_started_at)

    case Enum.find(operations, &(to_string(&1.id) == id)) do
      nil ->
        {:noreply, socket}

      # Choosing the latest one goes back to following the Run.
      operation ->
        {:noreply,
         socket
         |> assign(:following?, operation == List.last(operations))
         |> show_activity(operation)}
    end
  end

  def handle_event("show_earlier_activity", _params, socket) do
    %{shown: shown, earlier_activity_id: before} = socket.assigns
    activities = Runs.list_activities(shown.id, limit: @page, before: before)

    {:noreply,
     socket
     |> assign(:earlier_activity_id, earlier_id(activities))
     # Each is inserted at the top in turn, so the latest goes first.
     |> stream(:activities, Enum.reverse(activities), at: 0)}
  end

  def handle_event("scrap", _params, socket) do
    {kind, message} =
      case Runs.scrap_run(socket.assigns.current_scope, socket.assigns.run.id) do
        {:ok, _} -> {:info, "Run scrapped"}
        {:error, :not_active} -> {:error, "This Run is not active"}
        {:error, {:agent_left_running, _} = reason} -> {:error, error_message(reason)}
        {:error, {:off_branch, _, _} = reason} -> {:error, error_message(reason)}
        {:error, _reason} -> {:error, "Could not scrap the Run. Try again."}
      end

    {:noreply,
     socket
     |> put_flash(kind, message)
     |> load_run()}
  end

  @impl true
  def handle_info({:activity, activity}, socket) do
    %{shown: shown, last_activity_id: last_id} = socket.assigns

    # Activity stored before the list was loaded is already in it.
    if shown && activity.operation_id == shown.id && activity.id > last_id do
      {:noreply,
       socket
       |> assign(:last_activity_id, activity.id)
       |> stream_insert(:activities, activity)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(:run_changed, socket), do: {:noreply, load_run(socket)}

  @impl true
  def handle_async(:diff, {:ok, diff}, socket), do: {:noreply, assign(socket, :diff, diff)}

  def handle_async(:diff, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, :diff, {:error, :diff_crashed})}

  # What a person approves is the worktree as this page shows it to them.
  defp approve(socket, inspection_id, decision) do
    case socket.assigns.diff do
      {:ok, %{tree: tree}} ->
        decide(socket, inspection_id, decision.(tree))

      # The page says so, and they approve all the same.
      {:error, _reason} ->
        decide(socket, inspection_id, decision.(nil))

      nil ->
        if parse_id(inspection_id) == inspection_id(socket.assigns.current),
          do: {:noreply, put_flash(socket, :error, "Wait for the diff before you approve.")},
          else: decide(socket, inspection_id, decision.(nil))
    end
  end

  defp decide(socket, inspection_id, decision) do
    %{run: run, current_scope: scope} = socket.assigns

    case Reviews.submit_inspection(scope, run.id, parse_id(inspection_id), decision) do
      {:error, reason} when reason in [:stale_inspection, :not_active] ->
        {:noreply, socket |> put_flash(:info, @stale_inspection) |> load_run()}

      {:error, :worktree_changed} ->
        message = "The worktree has changed since this diff. Look at the new one, then approve."
        {:noreply, socket |> put_flash(:error, message) |> load_diff()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}

      _decided ->
        {:noreply, socket |> clear_flash() |> load_run() |> show_agent_at_work(decision)}
    end
  end

  # The Inspection was below it, and is gone.
  defp show_agent_at_work(socket, {:request_changes, _feedback}),
    do: push_event(socket, "go-to", %{id: "current-station"})

  defp show_agent_at_work(socket, _decision), do: socket

  # Keeps what is typed, so that a live update does not render over it.
  defp keep_inspection_form(socket, key, params, name) do
    if parse_id(params["inspection_id"]) == inspection_id(socket.assigns.current),
      do: assign(socket, key, to_form(params, as: name)),
      else: socket
  end

  defp retry(socket, andon_id, how, note) do
    %{run: run, current_scope: scope} = socket.assigns

    case Runs.retry_agent(scope, run.id, parse_id(andon_id), how, note) do
      :ok ->
        {:noreply, socket |> clear_flash() |> load_run()}

      {:error, reason} when reason in [:stale_andon, :not_active] ->
        {:noreply,
         socket
         |> put_flash(:info, "This Andon was dealt with elsewhere. Showing the latest.")
         |> load_run()}

      {:error, _reason} ->
        {:noreply,
         socket |> put_flash(:error, "Could not retry the Agent. Try again.") |> load_run()}
    end
  end

  # From the browser, so it may be anything. Nothing has the id nil.
  defp parse_id(value) do
    case Integer.parse(value || "") do
      {id, ""} -> id
      _ -> nil
    end
  end

  defp andon_id(%{andon: %{id: id}}), do: id
  defp andon_id(_current), do: nil

  defp inspection_id(%{inspection: %{id: id}}), do: id
  defp inspection_id(_current), do: nil

  attr :form, :any, required: true
  attr :current, :map, required: true
  attr :class, :any, default: nil

  defp completion_form(assigns) do
    ~H"""
    <.form
      for={@form}
      id="complete-operation-form"
      phx-change="edit"
      phx-submit="complete"
      class={@class}
    >
      <.input field={@form[:operation_id]} type="hidden" value={@current.operation_id} />
      <.input
        :if={@current.inspection}
        field={@form[:inspection_id]}
        type="hidden"
        value={@current.inspection.id}
      />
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
        id={"operation-artifact-#{@current.operation_id}"}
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
    """
  end

  attr :run, :any, required: true

  attr :current, :map,
    required: true,
    doc: "as `Runs.current_operation/1` returns it, with an Andon"

  attr :form, :any, required: true
  attr :note_form, :any, required: true

  # The cause may quote the Agent, so it is only ever shown as plain text.
  defp andon_panel(assigns) do
    ~H"""
    <section id="andon" class="mt-8 rounded-box border border-error/50 p-6">
      <div role="alert">
        <h2 class="flex items-center gap-2 font-semibold text-error">
          <.icon name="hero-exclamation-triangle" class="size-5" /> Andon
        </h2>
        <p class="mt-1 text-sm">
          <span class="font-mono">{@current.agent}</span>
          did not complete this Operation. The Run waits for you.
        </p>
        <pre
          id="andon-cause"
          tabindex="0"
          class="mt-3 max-h-64 overflow-auto whitespace-pre-wrap break-words rounded bg-base-200 p-3 font-mono text-xs"
          phx-no-format
        >{@current.andon.cause}</pre>
      </div>

      <div :if={@current.draft} class="mt-6">
        <h3 class="text-sm font-semibold">Draft Artifact</h3>
        <pre
          id="andon-draft"
          tabindex="0"
          class="mt-2 max-h-96 overflow-auto whitespace-pre-wrap break-words rounded bg-base-200 p-3 font-mono text-xs"
          phx-no-format
        >{@current.draft}</pre>
      </div>

      <div class="mt-6">
        <h3 class="text-sm font-semibold">Retry the Agent</h3>
        <.form
          :if={@current.session_id}
          for={@note_form}
          id="retry-form"
          phx-change="edit_note"
          phx-submit="retry"
          class="mt-2"
        >
          <.input field={@note_form[:andon_id]} type="hidden" value={@current.andon.id} />
          <.input
            field={@note_form[:note]}
            id={"retry-note-#{@current.andon.id}"}
            type="textarea"
            label="Note to the Agent (optional)"
            rows="3"
            class="w-full textarea text-sm"
          />
          <.button id="retry" variant="primary" phx-disable-with="Retrying...">
            <.icon name="hero-arrow-path" /> Retry
          </.button>
          <span class="ml-2 text-xs opacity-70">Continues its session.</span>
        </.form>
        <div class="mt-4">
          <button
            id="retry-fresh"
            type="button"
            phx-click="retry_fresh"
            phx-value-andon-id={@current.andon.id}
            phx-disable-with="Retrying..."
            class="btn btn-outline"
          >
            Retry fresh
          </button>
          <span class="ml-2 text-xs opacity-70">
            Starts a new session in the same worktree.
            <span :if={@current.draft}>The draft is discarded.</span>
          </span>
        </div>
      </div>

      <div class="mt-6 border-t border-base-300 pt-6">
        <h3 class="text-sm font-semibold">Complete the Operation yourself</h3>
        <p :if={@run.worktree_path} class="mt-2 text-sm">
          Work in
          <code id="andon-worktree" class="select-all break-all font-mono text-xs">{@run.worktree_path}</code>
        </p>
        <.completion_form form={@form} current={@current} class="mt-3" />
      </div>

      <div class="mt-6 border-t border-base-300 pt-6">
        <.scrap_button id="scrap-stopped-run" run={@run} />
      </div>
    </section>
    """
  end

  attr :operation, Operation, required: true
  attr :activities, :any, required: true, doc: "the stream"
  attr :working?, :boolean, required: true, doc: "whether its Agent is at work"
  attr :earlier?, :boolean, required: true, doc: "whether some is not shown yet"

  # The reversed column keeps the list scrolled to its end as it grows, unless
  # the person has scrolled up.
  defp activity_panel(assigns) do
    ~H"""
    <section id="activity" tabindex="-1" class="mt-8 scroll-mt-4 outline-none">
      <h2 class="text-xs uppercase tracking-wide opacity-60">
        Agent activity · <span id="activity-station" class="font-mono">{@operation.station}</span>
      </h2>
      <div class="mt-3 flex max-h-[32rem] flex-col-reverse overflow-y-auto rounded-box border border-base-300 p-4">
        <ol id="activity-list" phx-update="stream" class="space-y-3">
          <li id="activity-empty" class="hidden text-sm opacity-60 only:block">
            {if @working?, do: "The Agent is starting.", else: "No activity."}
          </li>
          <li :for={{id, activity} <- @activities} id={id} class={"activity-#{activity.kind}"}>
            <.activity activity={activity} />
          </li>
        </ol>
        <button
          :if={@earlier?}
          id="show-earlier-activity"
          type="button"
          phx-click="show_earlier_activity"
          class="btn btn-ghost btn-xs mb-3 shrink-0 self-center"
        >
          Show earlier
        </button>
      </div>
    </section>
    """
  end

  attr :activity, Activity, required: true

  # Agents write these, so they are only ever shown as plain text.
  defp activity(%{activity: %{kind: :message}} = assigns) do
    ~H"""
    <p class="whitespace-pre-wrap break-words text-sm" phx-no-format>{@activity.body}</p>
    """
  end

  defp activity(%{activity: %{kind: :tool_call}} = assigns) do
    ~H"""
    <details class="text-xs">
      <summary class="cursor-pointer truncate font-mono opacity-70 transition-opacity hover:opacity-100">
        <span class="font-semibold">{@activity.tool}</span>
        {String.slice(@activity.body, 0, 200)}
      </summary>
      <pre
        class="mt-2 max-h-64 overflow-auto whitespace-pre-wrap break-words rounded bg-base-200 p-2"
        phx-no-format
      >{@activity.body}</pre>
    </details>
    """
  end

  defp activity(%{activity: %{kind: :denied}} = assigns) do
    ~H"""
    <div class="rounded border-l-2 border-warning bg-warning/10 p-2 text-xs">
      <span class="badge badge-warning badge-sm">Denied</span>
      <span class="font-mono font-semibold">{@activity.tool}</span>
      <p class="mt-1 whitespace-pre-wrap break-words" phx-no-format>{@activity.body}</p>
    </div>
    """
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

  defp error_message(:andon_not_stored),
    do: "Taiichi has not stored yet why the Agent stopped. Try again in a moment."

  defp error_message(:inspection_waiting), do: "This Operation now waits for an Inspection."
  defp error_message(:feedback_required), do: "Say what to change."

  defp error_message(:no_session),
    do: "The Agent has no session to continue. Approve its work or take over."

  defp error_message({:agent_left_running, pids}) do
    "An earlier Agent, or something it started, still works in the worktree " <>
      "(process #{Enum.join(pids, ", ")}). Try again once it has ended, or end it yourself."
  end

  defp error_message({:off_branch, branch, commit}),
    do: Worktree.describe_off_branch(branch, commit)

  defp error_message({:git, output}), do: "Could not commit the worktree: #{output}"

  defp error_message({:clone, reason}),
    do: "Could not bring the work out of the sandbox: #{Clone.describe_failure(reason)}"

  defp error_message(:commit_stopped),
    do: "Could not commit the worktree: The commit was stopped, to scrap the Run."

  defp error_message({:commit_crashed, reason}),
    do: "Could not commit the worktree: Committing crashed: #{inspect(reason)}"

  defp error_message(_reason), do: "Could not complete the Operation. Try again."

  # Loads the Run and shows it, whatever changed. `agent_running?/1` comes first:
  # it waits for a change under way, which the Run then includes.
  defp load_run(socket) do
    agent_running? = Runs.agent_running?(socket.assigns.run.id)
    run = Runs.get_run!(socket.assigns.run.id)
    current = Runs.current_operation(run)

    # Whoever takes over from a stopped Agent goes on from its draft.
    prefill = (current.andon && current.draft) || ""

    # What was typed for one Operation is not meant for the next.
    form =
      if socket.assigns[:current][:operation_id] == current.operation_id and
           (prefill == socket.assigns.prefill or typed?(socket)),
         do: socket.assigns.form,
         else: to_form(%{"artifact" => prefill, "disposition" => nil}, as: :operation)

    # Likewise for a note and the next Andon.
    note_form =
      if current.andon && andon_id(socket.assigns[:current]) == current.andon.id,
        do: socket.assigns.note_form,
        else: to_form(%{"note" => ""}, as: :retry)

    previous = socket.assigns

    socket
    |> assign(
      run: run,
      # The Server removes a worktree before it says that the Run ended.
      worktree_on_disk?: is_binary(run.worktree_path) and File.dir?(run.worktree_path),
      agent_running?: agent_running?,
      current: current,
      form: form,
      prefill: prefill,
      note_form: note_form,
      rework_ids: Runs.rework_operation_ids(run)
    )
    |> stream(:operations, run.operations, reset: true)
    |> load_inspection(previous, current)
    |> follow_activity()
  end

  # Whether the person changed the Artifact in the form. Browsers may send line breaks
  # as CRLF.
  defp typed?(%{assigns: %{form: form, prefill: prefill}}) do
    lines = &String.replace(&1 || "", "\r\n", "\n")
    lines.(form[:artifact].value) != lines.(prefill)
  end

  # Prepares the page for an Inspection it does not show yet. The diff is computed
  # once for each: no Agent works while one waits. Should a person change the worktree,
  # approving is refused and computes it again.
  defp load_inspection(socket, %{current: %{inspection: %{id: id}}}, %{inspection: %{id: id}}),
    do: socket

  defp load_inspection(socket, _previous, %{inspection: nil}), do: assign(socket, :diff, nil)

  defp load_inspection(socket, _previous, %{inspection: inspection}) do
    socket
    |> assign(
      edit_form: to_form(%{"artifact" => inspection.draft}, as: :edit),
      feedback_form: to_form(%{"feedback" => ""}, as: :feedback)
    )
    |> load_diff()
  end

  defp load_diff(%{assigns: %{run: run}} = socket) do
    socket
    |> assign(:diff, nil)
    |> start_async(:diff, fn ->
      # Closing the page must not end this before its temporary files are removed.
      Process.flag(:trap_exit, true)
      Runs.diff(run)
    end)
  end

  # Moves on to the latest Operation that had an Agent, unless the person chose
  # an earlier one.
  defp follow_activity(%{assigns: %{following?: false}} = socket), do: socket

  defp follow_activity(%{assigns: %{run: run}} = socket) do
    show_activity(socket, Enum.find(Enum.reverse(run.operations), & &1.agent_started_at))
  end

  # Shows the activity of `operation`, or of none. What is already shown stays:
  # new activity reaches it one by one.
  defp show_activity(%{assigns: %{shown: %{id: id}}} = socket, %{id: id}), do: socket

  defp show_activity(socket, operation) do
    activities = if operation, do: Runs.list_activities(operation.id, limit: @page), else: []

    socket
    |> assign(
      shown: operation,
      last_activity_id: if(activities == [], do: 0, else: List.last(activities).id),
      earlier_activity_id: earlier_id(activities)
    )
    |> stream(:activities, activities, reset: true)
  end

  # Where to go on loading earlier activity, or nil when a page was not full.
  defp earlier_id(activities) when length(activities) == @page, do: hd(activities).id
  defp earlier_id(_activities), do: nil
end
