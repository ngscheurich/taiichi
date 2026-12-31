defmodule Taiichi.Command do
  @moduledoc """
  Runs a program of the operating system, with a limit on its time and output.

  Nothing can answer the program: its input is empty, and it has no terminal, as
  Erlang starts each port in a session of its own.
  """

  # For the program to clean up, such as git its lock files, once it is told to end.
  @grace to_timeout(second: 2)

  @type failure ::
          {:exit, status :: pos_integer(), output :: binary()}
          | {:timeout, output :: binary()}
          | :canceled

  @doc """
  Runs `program` with `args`. Returns `{:ok, output, complete?}` with at most
  `:max_bytes` of its output: the program is stopped at that point.

  Requires `:max_bytes`, or `:infinity`, and `:timeout` in milliseconds. Other options:

  - `:env`: a list of `{name, value}`, where nil removes the variable;
  - `:stderr`: `:merge` to have it in the output, or a file to write it to. By
    default it goes where Taiichi's own does;
  - `:into`: a file to write the output to, which is then returned as `""`.
  """
  @spec run(String.t(), [String.t()], keyword()) ::
          {:ok, binary(), complete? :: boolean()} | {:error, failure()}
  def run(program, args, opts) do
    {stderr, redirect, merge} =
      case opts[:stderr] do
        nil -> {"", "", []}
        :merge -> {"", "", [:stderr_to_stdout]}
        file -> {file, ~s( 2>"$stderr"), []}
      end

    script = ~s(stderr=$1; shift; exec "$@" </dev/null) <> redirect
    env = Enum.map(Keyword.get(opts, :env, []), &port_env/1)
    sink = if file = opts[:into], do: File.open!(file, [:write, :raw])

    try do
      port =
        Port.open(
          {:spawn_executable, "/bin/sh"},
          [
            :binary,
            :exit_status,
            :hide,
            args: ["-c", script, "sh", stderr, program | args],
            env: env
          ] ++ merge
        )

      deadline = System.monotonic_time(:millisecond) + Keyword.fetch!(opts, :timeout)
      collect(port, sink, "", Keyword.fetch!(opts, :max_bytes), deadline)
    after
      if sink, do: File.close(sink)
    end
  end

  @doc """
  Stops the program that the process `pid` runs, or the next one it starts, which
  returns an error there.
  """
  def cancel(pid) do
    send(pid, :cancel_command)
    :ok
  end

  defp port_env({name, nil}), do: {to_charlist(name), false}
  defp port_env({name, value}), do: {to_charlist(name), to_charlist(value)}

  # `max` is what may still come. Any number is less than an atom, so `:infinity` is
  # no limit.
  defp collect(port, sink, output, max, deadline) do
    receive do
      {^port, {:data, data}} when byte_size(data) > max ->
        stop(port)
        {:ok, keep(sink, output, binary_part(data, 0, max)), false}

      {^port, {:data, data}} ->
        max = if max == :infinity, do: max, else: max - byte_size(data)
        collect(port, sink, keep(sink, output, data), max, deadline)

      {^port, {:exit_status, 0}} ->
        {:ok, output, true}

      {^port, {:exit_status, status}} ->
        {:error, {:exit, status, output}}

      :cancel_command ->
        stop(port)
        {:error, :canceled}
    after
      max(deadline - System.monotonic_time(:millisecond), 0) ->
        stop(port)
        {:error, {:timeout, output}}
    end
  end

  defp keep(nil, output, data), do: output <> data

  defp keep(sink, output, data) do
    :ok = :file.write(sink, data)
    output
  end

  # Closing the port alone leaves a program that does not write anything, and whatever
  # it runs. All of them are in the port's process group.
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
