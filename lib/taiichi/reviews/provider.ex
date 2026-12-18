defmodule Taiichi.Reviews.Provider do
  @moduledoc """
  Behaviour for the Review dimension: how a review of a Visit on a Node with
  several successors arrives, for the open Visit `visit_id`, from the scope's user. `params` carry `"outcome"` and `"artifact"`
  (Markdown); a rejection needs an Artifact.
  """

  alias Taiichi.Accounts.Scope

  @callback submit_review(
              scope :: Scope.t(),
              run_id :: integer(),
              visit_id :: integer(),
              params :: map()
            ) ::
              {:ok, next_node :: String.t()}
              | {:error,
                 :not_active
                 | :stale_visit
                 | :outcome_required
                 | :unknown_outcome
                 | :artifact_required
                 | term()}
end
