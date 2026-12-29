defmodule TaiichiWeb.MCPController do
  @moduledoc """
  The MCP endpoint serving the tools Taiichi provides to Agents. It is stateless
  JSON-RPC over HTTP: no session id and no event stream.

  Tools act on `conn.assigns.operation`, resolved from the request's token by
  `TaiichiWeb.OperationAuth`, and never take an Operation as an argument.
  """
  use TaiichiWeb, :controller

  alias Taiichi.Runs

  # Newest first. All three share the handshake and messages used here.
  @protocol_versions ~w(2025-11-25 2025-06-18 2025-03-26)

  @tools [
    %{
      name: "submit_artifact",
      description:
        "Submit the Artifact your Operation produces, such as a plan or review feedback. " <>
          "Calling it again replaces what you submitted before.",
      inputSchema: %{
        type: "object",
        properties: %{
          markdown: %{type: "string", description: "The whole Artifact, as Markdown."}
        },
        required: ["markdown"]
      }
    }
  ]

  plug :refuse_browsers

  def create(conn, _params) do
    case conn.body_params do
      # An id may be 0, so its presence is what tells a request from a notification.
      %{"method" => method, "id" => id} = message when is_binary(method) ->
        result =
          with :ok <- check_protocol_version(conn, method) do
            handle_request(method, message["params"], conn.assigns.operation)
          end

        respond(result, conn, id)

      %{"method" => method} when is_binary(method) ->
        send_resp(conn, :accepted, "")

      message ->
        respond({:error, :bad_request, -32_600, "Invalid request"}, conn, message["id"])
    end
  end

  def method_not_allowed(conn, _params) do
    conn |> put_resp_header("allow", "POST") |> send_resp(:method_not_allowed, "")
  end

  # Agents are not browsers, so any Origin is foreign. The MCP transport requires
  # checking it, against DNS rebinding.
  defp refuse_browsers(conn, _opts) do
    case get_req_header(conn, "origin") do
      [] -> conn
      _ -> conn |> put_status(:forbidden) |> json(%{error: "Origin not allowed."}) |> halt()
    end
  end

  # The probe names a version Taiichi lacks, but needs "Method not found" below.
  defp check_protocol_version(_conn, "server/discover"), do: :ok

  defp check_protocol_version(conn, _method) do
    case get_req_header(conn, "mcp-protocol-version") do
      [version] when version not in @protocol_versions ->
        {:error, :bad_request, -32_600, "Unsupported protocol version"}

      _ ->
        :ok
    end
  end

  # Claude Code probes for a newer, handshake-free protocol and falls back to
  # `initialize` when the probe gets a 4xx.
  defp handle_request("server/discover", _params, _operation) do
    {:error, :bad_request, -32_601, "Method not found"}
  end

  defp handle_request("initialize", %{"protocolVersion" => requested}, _operation) do
    version = if requested in @protocol_versions, do: requested, else: hd(@protocol_versions)

    {:ok,
     %{
       protocolVersion: version,
       capabilities: %{tools: %{}},
       serverInfo: %{name: "taiichi", version: to_string(Application.spec(:taiichi, :vsn))}
     }}
  end

  defp handle_request("tools/list", _params, _operation), do: {:ok, %{tools: @tools}}

  defp handle_request("tools/call", %{"name" => "submit_artifact"} = params, operation) do
    {:ok, submit_artifact(operation, params["arguments"])}
  end

  defp handle_request("ping", _params, _operation), do: {:ok, %{}}

  defp handle_request(method, _params, _operation) when method in ~w(initialize tools/call) do
    {:error, :ok, -32_602, "Invalid params"}
  end

  defp handle_request(_method, _params, _operation) do
    {:error, :ok, -32_601, "Method not found"}
  end

  defp submit_artifact(operation, %{"markdown" => markdown}) when is_binary(markdown) do
    if String.trim(markdown) == "" do
      tool_error("Nothing stored: markdown is blank.")
    else
      case Runs.store_draft(operation, markdown) do
        :ok -> tool_text("Artifact stored. Submit again to replace it.")
        {:error, :not_open} -> tool_error("Nothing stored: the Operation has completed.")
      end
    end
  end

  defp submit_artifact(_operation, _arguments) do
    tool_error("Nothing stored: markdown is required and must be a string.")
  end

  defp tool_text(text), do: %{content: [%{type: "text", text: text}]}

  # A failed tool call is a result, not a JSON-RPC error, so that the Agent sees why.
  defp tool_error(text), do: Map.put(tool_text(text), :isError, true)

  defp respond({:ok, result}, conn, id) do
    json(conn, %{jsonrpc: "2.0", id: id, result: result})
  end

  defp respond({:error, status, code, message}, conn, id) do
    conn
    |> put_status(status)
    |> json(%{jsonrpc: "2.0", id: id, error: %{code: code, message: message}})
  end
end
