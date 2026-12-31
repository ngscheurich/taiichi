defmodule Taiichi.FakeSandbox do
  @moduledoc """
  A Sandbox provider whose guest is a directory of this machine, so it protects nothing.
  The guest's `/workspace` and the seed beside it are paths below that directory.
  """
  @behaviour Taiichi.Sandboxes.Provider

  alias Taiichi.Command

  @doc "Keeps the sandboxes of the calling test, which must not be async, below `dir`."
  def keep_in(dir) do
    Application.put_env(:taiichi, __MODULE__, dir)
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:taiichi, __MODULE__) end)
  end

  @doc "Makes creating any sandbox return `result`, for the rest of the test."
  def break(result) do
    Application.put_env(:taiichi, :fake_sandbox_result, result)
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:taiichi, :fake_sandbox_result) end)
  end

  @doc "Has guests hand over `file` instead of the bundle they made, for the rest of the test."
  def forge_bundle(file) do
    Application.put_env(:taiichi, :fake_sandbox_bundle, file)
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:taiichi, :fake_sandbox_bundle) end)
  end

  @doc "Where the guest's root directory is on this machine."
  def path(name), do: Path.join(Application.fetch_env!(:taiichi, __MODULE__), name)

  @impl true
  def create(name, _sandbox) do
    File.mkdir_p!(path(name))
    Application.get_env(:taiichi, :fake_sandbox_result, :ok)
  end

  @impl true
  def exec(name, ["cat", bundle] = command, opts),
    do: run(name, List.replace_at(command, 1, forged() || bundle), opts)

  def exec(name, command, opts), do: run(name, command, opts)

  defp forged, do: Application.get_env(:taiichi, :fake_sandbox_bundle)

  defp run(name, [program | args], opts) do
    config = [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_SYSTEM", "/dev/null"}]
    dir = {"PWD_IN_GUEST", inside(name, Keyword.fetch!(opts, :dir))}
    stderr = if opts[:into], do: "/dev/null", else: :merge

    command_opts =
      [env: [dir | config], stderr: stderr, max_bytes: opts[:max_bytes] || :infinity] ++
        Keyword.take(opts, [:timeout, :into])

    script = ~S(cd "$PWD_IN_GUEST" && exec "$@")
    args = ["-c", script, "sh", program | Enum.map(args, &inside(name, &1))]

    case Command.run("sh", args, command_opts) do
      {:ok, output, true} -> {:ok, output}
      {:ok, _output, false} -> {:error, :too_large}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def copy_in(name, path, guest_path), do: File.cp(path, inside(name, guest_path))

  @impl true
  def remove(name) do
    File.rm_rf!(path(name))
    :ok
  end

  @impl true
  def describe_failure(reason), do: "The fake sandbox failed: #{inspect(reason)}"

  defp inside(name, "/workspace" <> _ = path), do: path(name) <> path
  defp inside(name, "/taiichi-seed" <> _ = path), do: path(name) <> path
  defp inside(name, "/"), do: path(name)
  defp inside(_name, argument), do: argument
end
