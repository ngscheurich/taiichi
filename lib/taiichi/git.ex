defmodule Taiichi.Git do
  @moduledoc "Runs the `git` command line."

  # Set when Taiichi itself is started from a git hook; they would redirect
  # every command to that hook's repository.
  @unset [{"GIT_DIR", nil}, {"GIT_INDEX_FILE", nil}, {"GIT_WORK_TREE", nil}]

  @doc """
  Runs git with `args` in `dir`. Returns `{:ok, output}`, trimmed, or
  `{:error, {:git, output}}` when git exits with an error.
  """
  def run(dir, args) do
    case System.cmd("git", ["-C", dir | args], stderr_to_stdout: true, env: @unset) do
      {output, 0} -> {:ok, String.trim(output)}
      {output, _status} -> {:error, {:git, String.trim(output)}}
    end
  end

  @doc """
  Runs git with `args` in `dir`, for output that may be endless or a command that
  may hang. Returns `{:ok, output, complete?}` with at most `:max_bytes` of its output
  as it is: git is stopped at that point. Returns `{:error, {:git, output}}` when it
  exits with an error or takes longer than `:timeout` milliseconds.

  `:env` is a list of `{name, value}`. `:stderr_to_stdout` includes warnings.
  """
  def run_limited(dir, args, opts) do
    env = Enum.map(@unset ++ Keyword.get(opts, :env, []), &port_env/1)
    stderr = if opts[:stderr_to_stdout], do: [:stderr_to_stdout], else: []

    port =
      Port.open(
        {:spawn_executable, System.find_executable("git")},
        [:binary, :exit_status, :hide, args: ["-C", dir | args], env: env] ++ stderr
      )

    deadline = System.monotonic_time(:millisecond) + Keyword.fetch!(opts, :timeout)
    collect(port, "", Keyword.fetch!(opts, :max_bytes), deadline)
  end

  defp port_env({name, nil}), do: {to_charlist(name), false}
  defp port_env({name, value}), do: {to_charlist(name), to_charlist(value)}

  defp collect(port, output, max, _deadline) when byte_size(output) > max do
    stop(port)
    {:ok, binary_part(output, 0, max), false}
  end

  defp collect(port, output, max, deadline) do
    receive do
      {^port, {:data, data}} -> collect(port, output <> data, max, deadline)
      {^port, {:exit_status, 0}} -> {:ok, output, true}
      {^port, {:exit_status, status}} -> {:error, {:git, failure(output, status)}}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        stop(port)
        {:error, {:git, "git took too long and was stopped."}}
    end
  end

  defp failure(output, status) do
    case String.trim(output) do
      "" -> "git ended with status #{status}."
      output -> output
    end
  end

  # Closing the port alone leaves a git that does not write anything.
  defp stop(port) do
    with {:os_pid, os_pid} <- Port.info(port, :os_pid) do
      Port.close(port)
      System.cmd("kill", ["-KILL", to_string(os_pid)], stderr_to_stdout: true)
    end

    flush(port)
  end

  defp flush(port) do
    receive do
      {^port, _message} -> flush(port)
    after
      0 -> :ok
    end
  end
end
