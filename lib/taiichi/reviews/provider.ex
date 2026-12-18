defmodule Taiichi.Reviews.Provider do
  @moduledoc """
  Behaviour for the Review dimension: how a review of a Visit on a Node with
  several successors arrives. `params` carry `"outcome"` and `"artifact"`
  (Markdown); a rejection needs an Artifact.
  """

  alias Taiichi.Accounts.User

  @callback submit_review(run_id :: integer(), actor :: User.t(), params :: map()) ::
              {:ok, next_node :: String.t()}
              | {:error, :not_active | :outcome_required | :unknown_outcome | :artifact_required}
end
