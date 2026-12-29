defmodule Taiichi.Git do
  @moduledoc """
  Runs the `git` command line.

  Nothing can answer git, nor a hook or a signing program it runs: its input is
  empty, and it has no terminal, as Erlang starts each port in a session of its own.
  """

  # The first three are set when Taiichi itself is started from a git hook; they
  # would redirect every command to that hook's repository. The others would have
  # something ask on a terminal.
  @env [
    {"GIT_DIR", nil},
    {"GIT_INDEX_FILE", nil},
    {"GIT_WORK_TREE", nil},
    {"GPG_TTY", nil},
    {"GIT_TERMINAL_PROMPT", "0"}
  ]

  @timeout to_timeout(minute: 5)

  # For git to remove its lock files once it is told to end.
  @grace to_timeout(second: 2)

  @doc """
  Runs git with `args` in `dir`. Returns `{:ok, output}`, trimmed, or
  `{:error, {:git, output}}` when git exits with an error or takes longer than
  `:timeout` milliseconds, by default five minutes.
  """
  def run(dir, args, opts \\ []) do
    opts = [max_bytes: :infinity, stderr_to_stdout: true, timeout: opts[:timeout] || @timeout]
    with {:ok, output, true} <- run_limited(dir, args, opts), do: {:ok, String.trim(output)}
  end

  @doc """
  Runs git with `args` in `dir`, for output that may be endless or a command that
  may hang. Returns `{:ok, output, complete?}` with at most `:max_bytes` of its output
  as it is: git is stopped at that point. Returns `{:error, {:git, output}}` when it
  exits with an error or takes longer than `:timeout` milliseconds.

  `:env` is a list of `{name, value}`. What git says on stderr goes to the output with
  `:stderr_to_stdout`, or to the file `:stderr`, from which an error then tells it.
  """
  def run_limited(dir, args, opts) do
    env = Enum.map(@env ++ Keyword.get(opts, :env, []), &port_env/1)
    stderr = if opts[:stderr_to_stdout], do: [:stderr_to_stdout], else: []
    script = ~s(stderr=$1; shift; exec git "$@" </dev/null)
    script = if opts[:stderr], do: script <> ~s( 2>"$stderr"), else: script
    command = ["-c", script, "git", opts[:stderr] || "", "-C", dir | args]

    port =
      Port.open(
        {:spawn_executable, "/bin/sh"},
        [:binary, :exit_status, :hide, args: command, env: env] ++ stderr
      )

    deadline = System.monotonic_time(:millisecond) + Keyword.fetch!(opts, :timeout)

    with {:error, {:git, output}} <-
           collect(port, "", Keyword.fetch!(opts, :max_bytes), deadline),
         do: {:error, {:git, with_stderr(output, opts[:stderr])}}
  end

  @doc """
  Stops the git that the process `pid` runs, or the next one it starts, which
  returns an error there.
  """
  def cancel(pid) do
    send(pid, :cancel_git)
    :ok
  end

  defp port_env({name, nil}), do: {to_charlist(name), false}
  defp port_env({name, value}), do: {to_charlist(name), to_charlist(value)}

  # Any number is less than an atom, so `:infinity` is no limit.
  defp collect(port, output, max, _deadline) when byte_size(output) > max do
    stop(port)
    {:ok, binary_part(output, 0, max), false}
  end

  defp collect(port, output, max, deadline) do
    receive do
      {^port, {:data, data}} ->
        collect(port, output <> data, max, deadline)

      {^port, {:exit_status, 0}} ->
        {:ok, output, true}

      {^port, {:exit_status, status}} ->
        {:error, {:git, failure(output, status)}}

      :cancel_git ->
        stop(port)
        {:error, {:git, "git was stopped."}}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        stop(port)
        {:error, {:git, String.trim("git took too long and was stopped.\n\n" <> output)}}
    end
  end

  defp with_stderr(output, nil), do: output

  defp with_stderr(output, file) do
    case File.read(file) do
      {:ok, stderr} when stderr != "" -> stderr |> String.replace_invalid() |> String.trim()
      _nothing -> output
    end
  end

  defp failure(output, status) do
    case String.trim(output) do
      "" -> "git ended with status #{status}."
      output -> output
    end
  end

  # Closing the port alone leaves a git that does not write anything, and whatever
  # git runs. All of them are in the port's process group.
  defp stop(port) do
    with {:os_pid, os_pid} <- Port.info(port, :os_pid) do
      kill("-TERM", os_pid)

      receive do
        {^port, {:exit_status, _status}} -> :ok
      after
        @grace -> :ok
      end

      kill("-KILL", os_pid)
      if Port.info(port), do: Port.close(port)
    end

    flush(port)
  end

  defp kill(signal, group),
    do: System.cmd("kill", [signal, "--", "-#{group}"], stderr_to_stdout: true)

  defp flush(port) do
    receive do
      {^port, _message} -> flush(port)
    after
      0 -> :ok
    end
  end
end
