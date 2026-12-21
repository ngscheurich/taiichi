defmodule TaiichiWeb.RunLive.ScrapComponents do
  @moduledoc "How the Run view offers to scrap the Run, which it does in several places."
  use TaiichiWeb, :html

  attr :id, :string, required: true
  attr :worktree_path, :string, required: true, doc: "the Run's, or nil when it has none"
  attr :class, :any, default: nil

  @doc "The button that a panel ends with, for a Run that waits for a person."
  def scrap_button(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-click="scrap"
      data-confirm={scrap_warning(@worktree_path)}
      class={["btn btn-ghost btn-sm text-error", @class]}
    >
      <.icon name="hero-x-circle" class="size-4" /> Scrap the Run
    </button>
    """
  end

  @doc "What a person confirms before the Run is scrapped."
  def scrap_warning(nil), do: "Scrap this Run? It cannot be resumed."

  def scrap_warning(_worktree_path) do
    "Scrap this Run? It cannot be resumed, and uncommitted changes in its worktree are lost."
  end
end
