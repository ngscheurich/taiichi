defmodule Taiichi.Sandboxes.Microsandbox do
  @moduledoc """
  The microsandbox provider: each sandbox is a virtual machine, made by the `msb`
  command. The `:msb_executable` application setting names another program.
  """
  @behaviour Taiichi.Sandboxes.Provider

  alias Taiichi.Command

  # The first sandbox from an image downloads it.
  @create_timeout to_timeout(minute: 15)
  @timeout to_timeout(minute: 5)
  @max_bytes 10_000_000

  @impl true
  def create(name, spec) do
    args =
      ["create", spec.image, "--quiet", "--name", name] ++
        ["--cpus", to_string(spec.cpus), "--memory", spec.memory] ++
        network(spec) ++ secrets(spec) ++ files(spec)

    with_secrets(spec, &done(msb(args, timeout: @create_timeout, env: &1)))
  end

  # A public sandbox reaches every host already. `msb` can tell the host of an HTTPS
  # request, and put a secret in it, only by intercepting it.
  defp network(%{policy: policy} = spec) do
    hosts = if policy == :public, do: [], else: spec.allow
    rules = hosts ++ Enum.map(spec.host_ports, &"host:tcp:#{&1}")

    if(policy == :public, do: ["--net", "public"], else: ["--no-net"]) ++
      if(hosts == [] and spec.secrets == %{}, do: [], else: ["--tls-intercept"]) ++
      Enum.flat_map(rules, &["--net-rule", "allow@#{&1}"])
  end

  defp secrets(spec) do
    for {name, %{allow: hosts}} <- Enum.sort(spec.secrets),
        arg <- ["--secret", "#{name}@#{Enum.join(hosts, ",")}"],
        do: arg
  end

  defp files(spec) do
    for {guest_path, path} <- Enum.sort(spec.files),
        arg <- ["--mount-file", "#{path}:#{guest_path}:ro"],
        do: arg
  end

  # `msb` reads a secret from its own environment whenever a sandbox starts, and keeps
  # only its name.
  defp with_secrets(spec, fun) do
    env =
      Enum.map(spec.secrets, fn {name, %{from_env: from}} ->
        {name, from, System.get_env(from)}
      end)

    case Enum.find(env, fn {_name, _from, value} -> value in [nil, ""] end) do
      nil -> fun.(Enum.map(env, fn {name, _from, value} -> {name, value} end))
      {_name, from, _value} -> {:error, {:secret_not_set, from}}
    end
  end

  @impl true
  def restart(name, spec) do
    args = ["restart", "--quiet", name]
    with_secrets(spec, &done(msb(args, timeout: @timeout, env: &1)))
  end

  @impl true
  def command(name, command, opts) do
    env = Enum.flat_map(opts[:env] || [], fn {name, value} -> ["--env", "#{name}=#{value}"] end)
    dir = ["--workdir", Keyword.fetch!(opts, :dir)]

    with {:ok, program} <- find_program(),
         do:
           {:ok, [program, "exec", "--quiet", "--stream"] ++ dir ++ env ++ [name, "--" | command]}
  end

  @impl true
  def host_name, do: "host.microsandbox.internal"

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

    with {:ok, program} <- find_program(),
         {:ok, output, true} <- Command.run(program, args, opts) do
      {:ok, output}
    else
      {:ok, _output, false} -> {:error, :too_large}
      {:error, failure} -> {:error, failure}
    end
  end

  defp find_program do
    name = Application.get_env(:taiichi, :msb_executable) || "msb"

    case System.find_executable(name) do
      nil -> {:error, {:not_found, name}}
      program -> {:ok, program}
    end
  end

  @impl true
  def describe_failure({:not_found, name}),
    do:
      "The program `#{name}` was not found. Install microsandbox, or remove `sandbox` from the Factory."

  def describe_failure({:secret_not_set, variable}) do
    "The environment variable `#{variable}`, which a secret of the sandbox is read from, " <>
      "is not set. Set it and restart Taiichi."
  end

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
