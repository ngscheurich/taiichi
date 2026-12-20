defmodule Taiichi.Reviews.Provider do
  @moduledoc """
  Behaviour for the Review dimension: how a review of an Operation on a Station with
  several successors arrives, for the open Operation `operation_id`, from the scope's user. `params` carry `"disposition"` and `"artifact"`
  (Markdown); a Rework Disposition needs an Artifact.
  """

  alias Taiichi.Accounts.Scope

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
