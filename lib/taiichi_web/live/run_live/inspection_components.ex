defmodule TaiichiWeb.RunLive.InspectionComponents do
  @moduledoc """
  The Inspection in the Run view: the panel for one that waits, and the history of
  those decided.

  An Agent wrote the drafts and the diff, so they are only ever shown as plain text.
  """
  use TaiichiWeb, :html

  import TaiichiWeb.RunLive.ScrapComponents

  attr :current, :map,
    required: true,
    doc: "as `Runs.current_operation/1` returns it, with an Inspection"

  attr :diff, :any,
    required: true,
    doc: "nil while loading, `{:error, :diff_crashed}`, or as `Runs.diff/1` returns it"

  attr :edit_form, :any, required: true
  attr :feedback_form, :any, required: true
  attr :run, :any, required: true
  slot :take_over, required: true, doc: "the form that completes the Operation"

  # Every action names the Inspection it was rendered for, so that one from a page
  # that is out of date is refused.
  def inspection_panel(assigns) do
    ~H"""
    <section id="inspection" class="mt-8 min-w-0 rounded-box border border-info/50 p-4 sm:p-6">
      <div role="status">
        <h2 class="flex items-center gap-2 font-semibold text-info">
          <.icon name="hero-magnifying-glass" class="size-5" /> Inspection
        </h2>
        <p class="mt-1 text-sm">
          <span class="font-mono">{@current.agent}</span>
          finished its work. The Run waits for you to inspect it.
        </p>
      </div>

      <h3 class="mt-6 text-sm font-semibold">Draft Artifact</h3>
      <pre
        :if={@current.inspection.draft}
        id="inspection-draft"
        tabindex="0"
        class="mt-2 max-h-96 overflow-auto whitespace-pre-wrap break-words rounded bg-base-200 p-3 font-mono text-xs"
        phx-no-format
      >{@current.inspection.draft}</pre>
      <p :if={is_nil(@current.inspection.draft)} id="inspection-draft-empty" class="mt-2 text-sm">
        The Agent submitted no Artifact.
      </p>

      <h3 class="mt-6 text-sm font-semibold">Changes since the Operation began</h3>
      <.diff diff={@diff} />

      <div class="mt-6 border-t border-base-300 pt-6">
        <button
          id="approve"
          type="button"
          phx-click="approve"
          phx-value-inspection-id={@current.inspection.id}
          phx-disable-with="Approving..."
          disabled={is_nil(@diff)}
          class="btn btn-primary"
        >
          <.icon name="hero-check" class="size-5" /> Approve as is
        </button>
        <.disclosure id={"edit-and-approve-#{@current.inspection.id}"} title="Edit and approve">
          <.form
            for={@edit_form}
            id="edit-and-approve-form"
            phx-change="edit_artifact"
            phx-submit="edit_and_approve"
          >
            <.input field={@edit_form[:inspection_id]} type="hidden" value={@current.inspection.id} />
            <.input
              field={@edit_form[:artifact]}
              id={"edited-artifact-#{@current.inspection.id}"}
              type="textarea"
              label={
                if @current.artifact_required,
                  do: "Artifact (Markdown, required)",
                  else: "Artifact (Markdown)"
              }
              rows="12"
              class="w-full textarea font-mono text-sm"
            />
            <.button
              id="edit-and-approve"
              variant="primary"
              phx-disable-with="Approving..."
              disabled={is_nil(@diff)}
            >
              Approve with these edits
            </.button>
          </.form>
        </.disclosure>
      </div>

      <div class="mt-6 border-t border-base-300 pt-6">
        <.form
          for={@feedback_form}
          id="request-changes-form"
          phx-change="edit_feedback"
          phx-submit="request_changes"
        >
          <.input field={@feedback_form[:inspection_id]} type="hidden" value={@current.inspection.id} />
          <.input
            field={@feedback_form[:feedback]}
            id={"feedback-#{@current.inspection.id}"}
            type="textarea"
            label="What should the Agent change?"
            rows="4"
            class="w-full textarea text-sm"
          />
          <.button id="request-changes" phx-disable-with="Requesting...">
            <.icon name="hero-arrow-path" class="size-5" /> Request changes
          </.button>
          <span class="ml-2 text-xs opacity-70">Continues the Agent's session.</span>
        </.form>
      </div>

      <div class="mt-6 border-t border-base-300 pt-6">
        <.disclosure
          id={"take-over-#{@current.inspection.id}"}
          title="Take over and complete the Operation yourself"
        >
          <p :if={@run.worktree_path} class="mb-3 text-sm">
            Work in
            <code id="inspection-worktree" class="select-all break-all font-mono text-xs">{@run.worktree_path}</code>
          </p>
          {render_slot(@take_over)}
        </.disclosure>
        <.scrap_button id="scrap-inspected-run" run={@run} class="mt-4" />
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  # The browser opens it, which a live update must not undo.
  defp disclosure(assigns) do
    ~H"""
    <details id={@id} phx-mounted={JS.ignore_attributes("open")} class="mt-4">
      <summary class="cursor-pointer text-sm font-semibold transition-opacity hover:opacity-70">
        {@title}
      </summary>
      <div class="mt-3">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  attr :diff, :any, required: true

  defp diff(%{diff: nil} = assigns) do
    ~H"""
    <p id="inspection-diff-loading" class="mt-2 flex items-center gap-2 text-sm opacity-70">
      <span class="loading loading-spinner loading-xs" aria-hidden="true"></span> Loading the diff
    </p>
    """
  end

  defp diff(%{diff: {:error, reason}} = assigns) do
    assigns = assign(assigns, :detail, describe_diff_error(reason))

    ~H"""
    <div id="inspection-diff-error" role="alert" class="mt-2 text-sm">
      <p class="text-error">Could not compute the diff.</p>
      <pre
        class="mt-2 max-h-48 overflow-auto whitespace-pre-wrap break-words rounded bg-base-200 p-3 font-mono text-xs"
        phx-no-format
      >{@detail}</pre>
    </div>
    """
  end

  defp diff(%{diff: {:ok, %{text: ""}}} = assigns) do
    ~H"""
    <p id="inspection-diff-empty" class="mt-2 text-sm">The worktree has not changed.</p>
    """
  end

  defp diff(%{diff: {:ok, %{text: _}}} = assigns) do
    assigns = assign(assigns, elem(assigns.diff, 1))

    ~H"""
    <p :if={@cut?} id="inspection-diff-cut" class="mt-2 flex items-start gap-2 text-sm text-warning">
      <.icon name="hero-exclamation-triangle" class="size-5 shrink-0" />
      This diff is too long to show whole. The rest of it is only in the worktree.
    </p>
    <pre
      id="inspection-diff"
      tabindex="0"
      class="mt-2 max-h-[32rem] overflow-auto rounded bg-base-200 p-3 font-mono text-xs"
      phx-no-format
    >{@text}</pre>
    """
  end

  defp describe_diff_error({:git, output}), do: output

  defp describe_diff_error(:no_base_commit),
    do: "Taiichi has no record of the commit this Operation began at."

  defp describe_diff_error(:sandboxed) do
    "Taiichi cannot show the changes in a sandbox yet. They reach the Run's branch once " <>
      "you approve them."
  end

  defp describe_diff_error(:diff_crashed), do: "Reload the page to try again."

  attr :inspections, :list, required: true

  @doc "What was inspected and decided so far, oldest first. One that waits is left out."
  def inspection_history(assigns) do
    ~H"""
    <ol :if={Enum.any?(@inspections, & &1.decided_at)} class="mt-3 space-y-3">
      <li
        :for={inspection <- @inspections}
        :if={inspection.decided_at}
        id={"inspection-#{inspection.id}"}
        class="operation-inspection border-l-2 border-info/50 pl-3 text-sm"
      >
        <%!-- An Artifact approved as it is stands in the Operation itself. --%>
        <div :if={inspection.draft && (inspection.outcome != :approved || inspection.edited)}>
          <p class="text-xs opacity-60">Draft by the Agent</p>
          <pre
            tabindex="0"
            class="inspection-draft mt-1 max-h-48 overflow-auto whitespace-pre-wrap break-words rounded bg-base-200 p-2 font-mono text-xs"
            phx-no-format
          >{inspection.draft}</pre>
        </div>
        <p class="mt-1 text-xs">
          <span class="font-semibold">{outcome(inspection.outcome)}</span>
          <span :if={inspection.inspector}>
            by <span class="inspection-inspector">{inspection.inspector.email}</span>
          </span>
          <span :if={inspection.edited} class="inspection-edited badge badge-sm ml-1">edited</span>
          <span class="opacity-60">
            · {Calendar.strftime(inspection.decided_at, "%Y-%m-%d %H:%M UTC")}
          </span>
        </p>
        <p
          :if={inspection.feedback}
          class="inspection-feedback mt-1 whitespace-pre-wrap break-words"
          phx-no-format
        >{inspection.feedback}</p>
      </li>
    </ol>
    """
  end

  defp outcome(:approved), do: "Approved"
  defp outcome(:changes_requested), do: "Changes requested"
  defp outcome(:taken_over), do: "Taken over"
end
