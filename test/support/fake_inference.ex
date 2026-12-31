defmodule Taiichi.FakeInference do
  @moduledoc """
  An Inference provider whose Agents do only what a test tells them to.

  A test that calls `observe/0` receives `{:agent_started, pid, request}` for
  each Agent, then drives it with `emit/2` and `finish/2`.
  """
  @behaviour Taiichi.Inference.Provider

  use GenServer

  @observer Taiichi.FakeInference.Observer

  @doc "Reports Agents to the calling test, which must not be async."
  def observe do
    Process.register(self(), @observer)
    :ok
  end

  @doc "Makes starting any Agent call `fun` instead, for the rest of the test."
  def break(fun) do
    Application.put_env(:taiichi, __MODULE__, fun)
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:taiichi, __MODULE__) end)
  end

  @doc "Sends `event` to the Agent's Run, which has handled it on return."
  def emit(agent, event) do
    owner = GenServer.call(agent, {:emit, event})
    sync(owner)
  end

  @doc "Ends the Agent with `reason`. Its Run has handled that on return."
  def finish(agent, reason \\ :normal) do
    owner = GenServer.call(agent, :owner)
    GenServer.stop(agent, reason)
    await_unlinked(owner, agent)
    sync(owner)
  end

  @doc "Reports a result without an error, then ends the Agent cleanly."
  def succeed(agent) do
    emit(agent, {:result, %{error?: false, cost_usd: 0.01, message: "Done."}})
    finish(agent)
  end

  @impl Taiichi.Inference.Provider
  def start_link(request) do
    case Application.get_env(:taiichi, __MODULE__) do
      nil -> GenServer.start_link(__MODULE__, {request, self()})
      broken -> broken.()
    end
  end

  @impl Taiichi.Inference.Provider
  def stop(agent), do: GenServer.stop(agent, :normal)

  @doc "Makes it look as if the process `pid`, or none if nil, outlived an earlier Agent."
  def leave_running(pid) do
    Application.put_env(:taiichi, :fake_left_running, List.wrap(pid))
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:taiichi, :fake_left_running) end)
  end

  @impl Taiichi.Inference.Provider
  def left_running(_worktree_path), do: Application.get_env(:taiichi, :fake_left_running, [])

  @impl Taiichi.Inference.Provider
  def clean_up, do: :ok

  @impl Taiichi.Inference.Provider
  def sandbox_needs do
    needs = %{allow: ["fake.example.com"], host_ports: [], secrets: %{}, files: %{}}
    Application.get_env(:taiichi, :fake_sandbox_needs, {:ok, needs})
  end

  @impl Taiichi.Inference.Provider
  def describe_tools([]), do: "The fake Agent may use: nothing."
  def describe_tools(tools), do: "The fake Agent may use: #{Enum.join(tools, ", ")}."

  @impl Taiichi.Inference.Provider
  def describe_failure(reason), do: "The fake Agent failed: #{inspect(reason)}"

  @impl GenServer
  def init({request, owner}) do
    if observer = Process.whereis(@observer),
      do: send(observer, {:agent_started, self(), request})

    {:ok, owner}
  end

  @impl GenServer
  def handle_call({:emit, event}, _from, owner) do
    send(owner, {:inference, self(), event})
    {:reply, owner, owner}
  end

  def handle_call(:owner, _from, owner), do: {:reply, owner, owner}

  # The Agent's exit has reached the Run's process once the link is gone.
  defp await_unlinked(owner, agent) do
    case Process.info(owner, :links) do
      {:links, links} -> if agent in links, do: await_unlinked(owner, agent)
      nil -> :ok
    end
  end

  # Handling the end of an Agent may take a commit, which the Run does not wait for.
  defp sync(owner) do
    with {{:completing, _station}, _data} <- :sys.get_state(owner) do
      receive do: (:never -> :ok), after: (5 -> :ok)
      sync(owner)
    end

    :ok
  catch
    # The Run ended.
    :exit, _ -> :ok
  end
end
