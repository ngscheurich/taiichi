defmodule TaiichiWeb.MCPControllerTest do
  use TaiichiWeb.ConnCase

  import Taiichi.DataCase, only: [stop_run_processes: 0, complete_open_operation: 3]

  alias Taiichi.{Factories, Projects, Runs}

  @definition """
  routing:
    start: plan
    stations:
      plan:
        next: implement
      implement:
        next: done
      done: {}
  """

  setup do
    on_exit(&stop_run_processes/0)

    {:ok, factory} = Factories.create_factory(%{name: "Simple", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Taiichi",
        task_dir: "/nowhere",
        default_factory_id: factory.id
      })

    scope = Taiichi.AccountsFixtures.user_scope_fixture()
    start_run = fn -> elem(Runs.start_run(scope, project, "fix.md", factory), 1) end
    run = start_run.()
    {:ok, token} = Runs.issue_operation_token(open_operation(run).id)

    %{scope: scope, run: run, start_run: start_run, token: token}
  end

  test "submit_artifact stores a draft on the token's Operation only", %{
    conn: conn,
    run: run,
    start_run: start_run,
    token: token
  } do
    other = start_run.()

    assert %{"jsonrpc" => "2.0", "id" => 1, "result" => result} =
             conn |> submit(token, "# Plan") |> json_response(200)

    assert [%{"type" => "text"}] = result["content"]
    refute result["isError"]
    assert open_operation(run).draft == "# Plan"
    assert open_operation(run).artifact == nil
    assert open_operation(other).draft == nil
  end

  test "refuses a request without a valid token", %{conn: conn, run: run} do
    for token <- [nil, "", "wrong"] do
      refused = submit(conn, token, "# Plan")
      assert json_response(refused, 401)
      assert get_resp_header(refused, "www-authenticate") == ["Bearer"]
    end

    basic = put_req_header(conn, "authorization", "Basic d3Jvbmc6d3Jvbmc=")
    assert basic |> submit(nil, "# Plan") |> json_response(401)
    assert open_operation(run).draft == nil
  end

  test "submitting again replaces the draft", %{conn: conn, run: run, token: token} do
    submit(conn, token, "# First")
    submit(conn, token, "# Second")

    assert open_operation(run).draft == "# Second"
  end

  test "refuses the token once its Operation has completed", %{
    conn: conn,
    scope: scope,
    run: run,
    token: token
  } do
    submit(conn, token, "# Plan")
    {:ok, "implement"} = complete_open_operation(scope, run.id, %{})

    assert conn |> submit(token, "# Late") |> json_response(401)
    assert [%{draft: "# Plan"}, %{draft: nil}] = Runs.get_run!(run.id).operations
  end

  test "refuses the token once its Run is scrapped", %{
    conn: conn,
    scope: scope,
    run: run,
    token: token
  } do
    {:ok, _run} = Runs.scrap_run(scope, run.id)

    assert conn |> submit(token, "# Late") |> json_response(401)
    assert open_operation(run).draft == nil
  end

  test "issuing another token revokes the previous one", %{conn: conn, run: run, token: token} do
    {:ok, newer} = Runs.issue_operation_token(open_operation(run).id)

    assert conn |> submit(token, "# Old") |> json_response(401)
    assert conn |> submit(newer, "# New") |> json_response(200)
    assert open_operation(run).draft == "# New"
  end

  # The requests Claude Code 2.1 makes when it connects, in order.
  test "completes Claude Code's handshake and lists the tools", %{conn: conn, token: token} do
    probe =
      conn
      |> put_req_header("mcp-protocol-version", "2026-07-28")
      |> rpc(token, %{"id" => "probe-1", "method" => "server/discover"})

    assert %{"id" => "probe-1", "error" => %{"code" => -32_601}} = json_response(probe, 400)

    initialized =
      rpc(conn, token, %{
        "id" => 0,
        "method" => "initialize",
        "params" => %{"protocolVersion" => "2025-11-25", "capabilities" => %{}}
      })

    assert %{"id" => 0, "result" => result} = json_response(initialized, 200)
    assert result["protocolVersion"] == "2025-11-25"
    assert result["capabilities"] == %{"tools" => %{}}
    assert result["serverInfo"]["name"] == "taiichi"

    conn = put_req_header(conn, "mcp-protocol-version", "2025-11-25")

    assert conn
           |> rpc(token, %{"method" => "notifications/initialized"})
           |> response(202) == ""

    # Taiichi offers no event stream.
    assert conn
           |> put_req_header("accept", "text/event-stream")
           |> put_token(token)
           |> get("/mcp")
           |> response(405)

    listed = rpc(conn, token, %{"id" => 1, "method" => "tools/list"})

    assert %{"tools" => [%{"name" => "submit_artifact", "inputSchema" => schema}]} =
             json_response(listed, 200)["result"]

    assert schema["required"] == ["markdown"]
  end

  test "submit_artifact without Markdown is a tool error that keeps the draft", %{
    conn: conn,
    run: run,
    token: token
  } do
    submit(conn, token, "# Plan")

    for arguments <- [%{"markdown" => " \n"}, %{"markdown" => 1}, %{}, nil, "# Plan"] do
      response = conn |> call_tool(token, "submit_artifact", arguments) |> json_response(200)
      assert %{"isError" => true, "content" => [%{"text" => text}]} = response["result"]
      assert text =~ "markdown"
    end

    assert open_operation(run).draft == "# Plan"
  end

  test "answers what it does not support with a JSON-RPC error", %{conn: conn, token: token} do
    assert %{"id" => 1, "error" => %{"code" => -32_602}} =
             conn |> call_tool(token, "nope", %{}) |> json_response(200)

    for params <- [%{}, nil, []] do
      message = %{"id" => 2, "method" => "tools/call", "params" => params}

      assert conn |> rpc(token, message) |> json_response(200) |> get_in(["error", "code"]) ==
               -32_602
    end

    assert %{"error" => %{"code" => -32_602}} =
             conn
             |> rpc(token, %{"id" => 3, "method" => "initialize", "params" => []})
             |> json_response(200)

    assert %{"error" => %{"code" => -32_601}} =
             conn |> rpc(token, %{"id" => 4, "method" => "resources/list"}) |> json_response(200)

    assert %{"error" => %{"code" => -32_600}} =
             conn |> rpc(token, %{"id" => 5}) |> json_response(400)

    assert %{"id" => 6, "result" => %{}} =
             conn |> rpc(token, %{"id" => 6, "method" => "ping"}) |> json_response(200)
  end

  test "refuses a batch and an unsupported protocol version", %{conn: conn, token: token} do
    batch =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_token(token)
      |> post("/mcp", "[]")

    assert %{"id" => nil, "error" => %{"code" => -32_600}} = json_response(batch, 400)

    assert conn
           |> put_req_header("mcp-protocol-version", "1999-01-01")
           |> submit(token, "# Plan")
           |> json_response(400)
  end

  # The MCP transport requires this check, against DNS rebinding.
  test "refuses a request from a browser page", %{conn: conn, run: run, token: token} do
    assert conn
           |> put_req_header("origin", "https://example.com")
           |> submit(token, "# Plan")
           |> json_response(403)

    assert open_operation(run).draft == nil
  end

  defp open_operation(run), do: List.last(Runs.get_run!(run.id).operations)

  defp submit(conn, token, markdown) do
    call_tool(conn, token, "submit_artifact", %{"markdown" => markdown})
  end

  defp call_tool(conn, token, name, arguments) do
    rpc(conn, token, %{
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => name, "arguments" => arguments}
    })
  end

  # Sends the headers Claude Code sends.
  defp rpc(conn, token, message) do
    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("accept", "application/json, text/event-stream")
    |> put_token(token)
    |> post("/mcp", Jason.encode!(Map.put(message, "jsonrpc", "2.0")))
  end

  defp put_token(conn, nil), do: conn
  defp put_token(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)
end
