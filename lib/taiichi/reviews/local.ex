defmodule Taiichi.Reviews.Local do
  @moduledoc """
  The Local Review provider: a human reviews in the built-in Run view, reading
  earlier Artifacts, writing an Artifact and picking an Outcome.
  """
  @behaviour Taiichi.Reviews.Provider

  alias Taiichi.Runs

  @impl true
  def submit_review(scope, run_id, visit_id, params),
    do: Runs.complete_visit(scope, run_id, visit_id, params)
end
