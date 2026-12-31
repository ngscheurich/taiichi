defmodule TaiichiWeb.RunLiveSandboxTest do
  use TaiichiWeb.ConnCase

  import Phoenix.LiveViewTest
  import Taiichi.RunsFixtures

  alias Taiichi.{FakeSandbox, Runs}

  @moduletag :tmp_dir

  @definition """
  routing:
    start: plan
    stations:
      plan:
        next: done
      done: {}
  agents:
    planner:
      prompt: Plan it
  sandbox: {image: alpine, cpus: 1, memory: 512M, policy: none}
  """

  setup :register_and_log_in_user

  setup %{tmp_dir: dir, scope: scope} do
    FakeSandbox.keep_in(Path.join(dir, "sandboxes"))
    Map.put(agent_project_fixture(dir, @definition), :scope, scope)
  end

  defp submit_start(conn, project) do
    {:ok, view, _html} = live(conn, ~p"/projects/#{project}/tasks/fix.md")
    html = view |> element("#start-run-form") |> render_submit()
    {view, html}
  end

  test "the Task page says that a Run is starting, then opens it", %{conn: conn, project: project} do
    {view, html} = submit_start(conn, project)
    assert html =~ "Starting the Run."
    {path, _flash} = assert_redirect(view, 5000)

    {:ok, view, _html} = live(conn, path)
    [run] = Runs.list_runs(project, "fix.md")
    assert has_element?(view, "#run-sandbox", run.sandbox_name)
    assert has_element?(view, "#run-branch", "taiichi/run-#{run.id}")
    refute has_element?(view, "#run-worktree-path")
  end

  test "a sandbox that cannot be made is told, and can be tried again", context do
    %{conn: conn, project: project} = context
    FakeSandbox.break({:error, :no_kvm})

    {view, _html} = submit_start(conn, project)
    render_async(view, 5000)

    assert has_element?(view, "#flash-error", "Could not create the Run's sandbox: The fake")
    assert has_element?(view, "#start-run:not([disabled])")
  end

  test "work that cannot be brought out is told on the Run's page", context do
    %{conn: conn, tmp_dir: dir} = context
    run = start_run(context)
    File.write!(Path.join(dir, "forged"), "no bundle")
    FakeSandbox.forge_bundle(Path.join(dir, "forged"))

    {:ok, view, _html} = live(conn, ~p"/runs/#{run}")
    view |> element("#complete-operation-form") |> render_submit()
    assert has_element?(view, "#flash-error", "Git refused the commits from the sandbox")
  end
end
