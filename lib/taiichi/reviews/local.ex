defmodule Taiichi.Reviews.Local do
  @moduledoc """
  The Local Review provider: a human reviews in the built-in Run view, reading
  earlier Artifacts, writing an Artifact and picking a Disposition, and inspects an
  Agent's work there.
  """
  @behaviour Taiichi.Reviews.Provider

  alias Taiichi.Runs

  @impl true
  def submit_review(scope, run_id, operation_id, params),
    do: Runs.complete_operation(scope, run_id, operation_id, params)

  @impl true
  def submit_inspection(scope, run_id, inspection_id, decision),
    do: Runs.decide_inspection(scope, run_id, inspection_id, decision)
end
