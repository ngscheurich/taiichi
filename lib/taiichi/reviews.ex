defmodule Taiichi.Reviews do
  @moduledoc """
  Reviews, submitted through the Review provider. Phase 1 has only the Local
  provider and no registry, so it is fixed here.
  """

  alias Taiichi.Reviews.Local

  @provider Local

  defdelegate submit_review(run_id, actor, params), to: @provider
end
