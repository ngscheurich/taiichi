defmodule Taiichi.Reviews.Provider do
  @moduledoc """
  Behaviour for the Review dimension: how a review of an Operation on a Station with
  several successors arrives, for the open Operation `operation_id`, from the scope's user. `params` carry `"disposition"` and `"artifact"`
  (Markdown); a Rework Disposition needs an Artifact.

  It also covers how a person's decision on a waiting Inspection arrives. See
  `t:decision/0`; scrapping the Run is not one, as it needs no Inspection.
  """

  alias Taiichi.Accounts.Scope

  @typedoc """
  - `{:approve, tree}`: the Operation completes with the Agent's Artifact, as the
    Inspection holds it. `tree` is that of the diff the person was shown
    (`Taiichi.Runs.diff/1`), or nil when they were told that there is none to show;
  - `{:edit_and_approve, markdown, tree}`: it completes with this Artifact instead,
    and the Agent stays the Operator;
  - `{:request_changes, feedback}`: the Agent's session resumes with the feedback;
  - `{:take_over, params}`: the person completes the Operation, with `params` as in
    `c:submit_review/4`.
  """
  @type decision ::
          {:approve, tree :: String.t() | nil}
          | {:edit_and_approve, String.t(), tree :: String.t() | nil}
          | {:request_changes, String.t()}
          | {:take_over, map()}

  @doc "Decides the Inspection `inspection_id`, unless it no longer waits."
  @callback submit_inspection(
              scope :: Scope.t(),
              run_id :: integer(),
              inspection_id :: integer(),
              decision()
            ) ::
              {:ok, next_station :: String.t()}
              | :ok
              | {:error,
                 :not_active
                 | :stale_inspection
                 | :station_artifact_required
                 | :feedback_required
                 | :no_session
                 | :worktree_changed
                 | term()}

  @callback submit_review(
              scope :: Scope.t(),
              run_id :: integer(),
              operation_id :: integer(),
              params :: map()
            ) ::
              {:ok, next_station :: String.t()}
              | {:error,
                 :not_active
                 | :stale_operation
                 | :disposition_required
                 | :unknown_disposition
                 | :artifact_required
                 | term()}
end
