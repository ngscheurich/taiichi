defmodule Taiichi.NotificationsTest do
  use Taiichi.DataCase

  alias Taiichi.{Factories, FakeInference, Notifications, Projects, Runs}

  @moduletag :tmp_dir
  @moduletag :capture_log

  @webhook_url "https://hooks.slack.test/services/T000/B000/secret"

  @definition """
  routing:
    start: ready
    stations:
      ready: {next: plan}
      plan:
        agent: planner
        artifact: required
        inspection: required
        next: review
      review: {next: done}
      done: {}
  agents:
    planner:
      prompt: Write a step-by-step plan.
  """

  setup {Req.Test, :set_req_test_to_shared}

  setup %{tmp_dir: tmp_dir} do
    FakeInference.observe()
    use_webhook(@webhook_url)
    slack(&Req.Test.text(&1, "ok"))

    on_exit(fn ->
      stop_run_processes()
      await_deliveries()
    end)

    File.write!(Path.join(tmp_dir, "fix.md"), "# Fix the login\n")
    {:ok, factory} = Factories.create_factory(%{name: "Agents", definition: @definition})

    {:ok, project} =
      Projects.create_project(%{
        name: "Website",
        task_dir: tmp_dir,
        repo_dir: git_repo_fixture(tmp_dir),
        default_factory_id: factory.id
      })

    %{
      factory: factory,
      project: project,
      scope: Taiichi.AccountsFixtures.user_scope_fixture()
    }
  end

  defp use_webhook(url) do
    Application.put_env(:taiichi, :slack_webhook_url, url)
    on_exit(fn -> Application.delete_env(:taiichi, :slack_webhook_url) end)
  end

  # Reports each message to the test, then lets `answer` respond to it.
  defp slack(answer) do
    test = self()

    Req.Test.stub(Notifications.Slack, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:slack, Plug.Conn.request_url(conn), JSON.decode!(body), self()})
      answer.(conn)
    end)
  end

  defp await_deliveries do
    for pid <- Task.Supervisor.children(Notifications.TaskSupervisor) do
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 1000
    end
  end

  # The text of the one message sent since the last call.
  defp message(run) do
    assert [text] = messages(run)
    text
  end

  # Asked after the Run's process, which answers once it has handled what came before.
  defp messages(run) do
    Runs.agent_running?(run.id)
    await_deliveries()
    received()
  end

  defp received do
    receive do
      {:slack, _url, %{"text" => text}, _pid} -> [text | received()]
    after
      0 -> []
    end
  end

  defp start(context) do
    {:ok, run} = Runs.start_run(context.scope, context.project, "fix.md", context.factory)
    run
  end

  test "a Run that starts at a person-run Station notifies through the webhook", context do
    run = start(context)

    assert_receive {:slack, @webhook_url, body, _pid}

    assert body["text"] ==
             "Run #{run.id} arrived at Station “ready”, which is performed by a person. " <>
               "Complete its Operation.\nTask: Fix the login\nProject: Website"

    # Slack makes no link of a bare URL, and applies no formatting.
    assert %{"parse" => "none", "mrkdwn" => false} = body
  end

  # Completes the person-run start Station, so that the Agent of the next one starts.
  defp start_agent(context) do
    run = start(context)
    {:ok, "plan"} = complete_open_operation(context.scope, run.id, %{})
    assert_receive {:agent_started, agent, request}
    # Arriving at an agent Station needs nobody.
    assert message(run) =~ "“ready”"
    {run, agent, request}
  end

  defp finish(agent, request) do
    FakeInference.emit(agent, {:session, "session-1"})
    :ok = request.mcp_token |> Runs.get_operation_by_token() |> Runs.store_draft("The plan")
    FakeInference.succeed(agent)
  end

  defp current(run), do: Runs.current_operation(Runs.get_run!(run.id))

  test "each waiting Inspection notifies, without the Agent's work", context do
    {run, agent, request} = start_agent(context)
    finish(agent, request)

    assert message(run) ==
             "An Inspection is waiting at Station “plan” of Run #{run.id}. " <>
               "Inspect the work of Agent “planner”.\nTask: Fix the login\nProject: Website"

    changes = {:request_changes, "Shorter"}
    :ok = Runs.decide_inspection(context.scope, run.id, current(run).inspection.id, changes)
    assert_receive {:agent_started, agent, request}
    finish(agent, request)

    assert message(run) =~ "An Inspection is waiting"
  end

  test "arriving at a person-run Station and completing the Run notify once each", context do
    {run, agent, request} = start_agent(context)
    finish(agent, request)
    message(run)

    {:ok, "review"} =
      Runs.decide_inspection(context.scope, run.id, current(run).inspection.id, {:approve, nil})

    assert message(run) =~ "Run #{run.id} arrived at Station “review”"

    {:ok, "done"} = complete_open_operation(context.scope, run.id, %{})

    assert message(run) ==
             "Run #{run.id} completed at Station “done”.\nTask: Fix the login\nProject: Website"
  end

  test "an Andon notifies with its cause, without the MCP token", context do
    {run, agent, request} = start_agent(context)
    message = "<!channel> see https://evil.test & #{request.mcp_token}\nNow."
    FakeInference.emit(agent, {:result, %{error?: true, cost_usd: nil, message: message}})
    FakeInference.finish(agent)

    assert message(run) ==
             "An Andon stopped Run #{run.id} at Station “plan”. " <>
               "Retry its Agent, complete the Operation or scrap the Run.\n" <>
               "Cause: The Agent reported an error. " <>
               "&lt;!channel&gt; see https://evil.test &amp; [MCP token] Now.\n" <>
               "Task: Fix the login\nProject: Website"

    # A retry stops nothing; what goes wrong next is another Andon.
    :ok = Runs.retry_agent(context.scope, run.id, current(run).andon.id, :fresh)
    assert messages(run) == []
    assert_receive {:agent_started, agent, _request}
    long = String.duplicate("&", 10_000)
    FakeInference.emit(agent, {:result, %{error?: true, cost_usd: nil, message: long}})
    FakeInference.finish(agent)
    text = message(run)
    assert text =~ "&amp;…\nTask: "
    assert String.length(text) < 2000
  end

  test "a Task title cannot make a mention or a link", context do
    File.write!(
      Path.join(context.project.task_dir, "fix.md"),
      "# <!channel> <https://evil.test|Q&A>\n"
    )

    assert message(start(context)) =~
             "\nTask: &lt;!channel&gt; &lt;https://evil.test|Q&amp;A&gt;\n"
  end

  test "a restart does not notify again, and scrapping does not notify", context do
    restart = fn ->
      stop_run_processes()
      Runs.rebuild_runs()
    end

    # At a person-run Station.
    {run, agent, request} = start_agent(context)
    other = start(context)
    assert message(other) =~ "arrived"
    # At a waiting Inspection.
    finish(agent, request)
    assert message(run) =~ "Inspection"

    restart.()
    assert messages(run) == []
    assert messages(other) == []

    {:ok, _} = Runs.scrap_run(context.scope, other.id)
    assert messages(other) == []

    # At an open Andon.
    changes = {:request_changes, "Shorter"}
    :ok = Runs.decide_inspection(context.scope, run.id, current(run).inspection.id, changes)
    :ok = Runs.stop_agent(context.scope, run.id, current(run).operation_id)
    text = message(run)
    assert text =~ "Cause: Stopped by a person."
    refute text =~ context.scope.user.email

    restart.()
    assert messages(run) == []
  end

  test "without a webhook URL, or with a blank one, notifications are off", context do
    for url <- [nil, "", "  "] do
      use_webhook(url)
      assert messages(start(context)) == []
    end
  end

  describe "when Slack fails" do
    # Slack answers `answer`; returns what is logged once the notification has failed.
    defp log_of_failure(context, answer) do
      slack(answer)

      ExUnit.CaptureLog.capture_log(fn ->
        run = start(context)
        await_deliveries()
        assert {:ok, "plan"} = complete_open_operation(context.scope, run.id, %{})
      end)
    end

    test "the Run goes on, and the log says why without the webhook URL", context do
      for {answer, expected} <- [
            {&Req.Test.text(Plug.Conn.put_status(&1, 404), "no_service"), "404 no_service"},
            {&Req.Test.text(Plug.Conn.put_status(&1, 502), "At #{@webhook_url}"), "502"},
            {&Plug.Conn.send_resp(
               Plug.Conn.put_resp_header(&1, "location", @webhook_url),
               302,
               ""
             ), "302"},
            {&Req.Test.transport_error(&1, :econnrefused), "connection refused"},
            {fn _conn -> raise "At #{@webhook_url}" end, "RuntimeError"},
            {fn _conn -> exit({:at, @webhook_url}) end, "exit"}
          ] do
        log = log_of_failure(context, answer)
        assert log =~ "Could not notify"
        assert log =~ expected
        refute log =~ "hooks.slack.test"
        refute log =~ "secret"
      end
    end

    test "a webhook URL that is none does not reach the log either", context do
      use_webhook("hooks.slack.test/secret")
      # As without a test's answer: Req itself has to refuse the URL.
      options = Application.get_env(:taiichi, :slack_req_options)
      Application.put_env(:taiichi, :slack_req_options, [])
      on_exit(fn -> Application.put_env(:taiichi, :slack_req_options, options) end)

      log = log_of_failure(context, & &1)
      assert log =~ "Could not notify"
      refute log =~ "secret"
    end

    test "a Run does not wait for a Slack that does not answer", context do
      slack(fn conn ->
        receive do: (:answer -> Req.Test.text(conn, "ok"))
      end)

      run = start(context)
      assert_receive {:slack, _url, _body, waiting}
      {:ok, "plan"} = complete_open_operation(context.scope, run.id, %{})
      assert_receive {:agent_started, agent, request}
      finish(agent, request)
      assert current(run).inspection
      send(waiting, :answer)
      assert_receive {:slack, _url, _body, waiting}
      send(waiting, :answer)
    end

    test "a Run goes on when nothing can be sent at all", context do
      :ok = Supervisor.terminate_child(Taiichi.Supervisor, Notifications.TaskSupervisor)

      try do
        run = start(context)
        assert {:ok, "plan"} = complete_open_operation(context.scope, run.id, %{})
      after
        {:ok, _} = Supervisor.restart_child(Taiichi.Supervisor, Notifications.TaskSupervisor)
      end
    end
  end
end
