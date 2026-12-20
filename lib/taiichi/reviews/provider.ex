defmodule Taiichi.Reviews.Provider do
  @moduledoc """
  Behaviour for the Review dimension: how a review of a Operation on a Node with
  several successors arrives, for the open Operation `operation_id`, from the scope's user. `params` carry `"outcome"` and `"artifact"`
  (Markdown); a rejection needs an Artifact.
  """

  alias Taiichi.Accounts.Scope

  @callback submit_review(
              scope :: Scope.t(),
              run_id :: integer(),
              operation_id :: integer(),
              params :: map()
            ) ::
              {:ok, next_node :: String.t()}
              | {:error,
                 :not_active
                 | :stale_operation
                 | :outcome_required
                 | :unknown_outcome
                 | :artifact_required
                 | term()}
end
