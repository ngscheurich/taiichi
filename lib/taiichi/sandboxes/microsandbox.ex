defmodule Taiichi.Sandboxes.Microsandbox do
  @moduledoc """
  The microsandbox provider: each sandbox is a virtual machine, made by the `msb`
  command. The `:msb_executable` application setting names another program.

  It does not apply a Factory's `host_ports` and `secrets` yet.
  """
  @behaviour Taiichi.Sandboxes.Provider

  alias Taiichi.Command

  # The first sandbox from an image downloads it.
  @create_timeout to_timeout(minute: 15)
  @timeout to_timeout(minute: 5)
  @max_bytes 10_000_000

  @impl true
  def create(name, sandbox) do
    args =
      ["create", sandbox.image, "--quiet", "--name", name] ++
        ["--cpus", to_string(sandbox.cpus), "--memory", sandbox.memory] ++ network(sandbox)

    done(msb(args, timeout: @create_timeout))
  end

  defp network(%{policy: :public}), do: ["--net", "public"]
  defp network(%{policy: :none}), do: ["--no-net"]

  # `msb` can tell the host of an HTTPS request only by intercepting it.
  defp network(%{policy: :allowlist, allow: hosts}),
    do: ["--no-net", "--tls-intercept"] ++ Enum.flat_map(hosts, &["--net-rule", "allow@#{&1}"])

  @impl true
  def exec(name, command, opts) do
    user = if user = opts[:user], do: ["--user", user], else: []

    msb(
      ["exec", "--quiet", "--stream", "--no-stdin", "--workdir", Keyword.fetch!(opts, :dir)] ++
        user ++ [name, "--" | command],
      Keyword.take(opts, [:timeout, :into, :max_bytes])
    )
  end

  @impl true
  def copy_in(name, path, guest_path),
    do: done(msb(["copy", "--quiet", path, "#{name}:#{guest_path}"], timeout: @timeout))

  @impl true
  def remove(name), do: done(msb(["remove", "--force", "--quiet", name], timeout: @timeout))

  defp done({:ok, _output}), do: :ok
  defp done({:error, reason}), do: {:error, reason}

  # A guest could fill the disk through a file for stderr.
  defp msb(args, opts) do
    stderr = if opts[:into], do: "/dev/null", else: :merge
    opts = Keyword.merge([max_bytes: @max_bytes, stderr: stderr], opts)
    name = Application.get_env(:taiichi, :msb_executable) || "msb"

    with program when is_binary(program) <- System.find_executable(name),
         {:ok, output, true} <- Command.run(program, args, opts) do
      {:ok, output}
    else
      nil -> {:error, {:not_found, name}}
      {:ok, _output, false} -> {:error, :too_large}
      {:error, failure} -> {:error, failure}
    end
  end

  @impl true
  def describe_failure({:not_found, name}),
    do:
      "The program `#{name}` was not found. Install microsandbox, or remove `sandbox` from the Factory."

  def describe_failure(:too_large), do: "A program in the sandbox produced too much output."
  def describe_failure(:canceled), do: "It was stopped."

  def describe_failure({:timeout, output}),
    do: String.trim("It took too long and was stopped.\n\n" <> text(output))

  def describe_failure({:exit, status, output}) do
    case String.trim(text(output)) do
      "" -> "`msb`, or the program it ran in the sandbox, ended with status #{status}."
      output -> output
    end
  end

  defp text(output), do: String.replace_invalid(output)
end
