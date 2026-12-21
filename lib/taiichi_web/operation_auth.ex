defmodule TaiichiWeb.OperationAuth do
  @moduledoc """
  Authenticates an Agent by the bearer token issued for its Operation
  (`Taiichi.Runs.issue_operation_token/1`).
  """
  import Plug.Conn

  alias Taiichi.Runs
  alias Taiichi.Runs.Operation

  @doc "Assigns `:operation`, the token's Operation, or answers 401."
  def require_operation_token(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         %Operation{} = operation <- Runs.get_operation_by_token(token) do
      assign(conn, :operation, operation)
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", "Bearer")
        |> put_status(:unauthorized)
        |> Phoenix.Controller.json(%{error: "A valid Operation token is required."})
        |> halt()
    end
  end
end
