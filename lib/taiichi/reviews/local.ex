defmodule Taiichi.Reviews.Local do
  @moduledoc """
  The Local Review provider: a human reviews in the built-in Run view, reading
  earlier Artifacts, writing an Artifact and picking an Outcome.
  """
  @behaviour Taiichi.Reviews.Provider

  alias Taiichi.Runs

  @impl true
  def submit_review(run_id, actor, params), do: Runs.complete_visit(run_id, actor, params)
end
