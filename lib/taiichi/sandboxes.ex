defmodule Taiichi.Sandboxes do
  @moduledoc """
  Runs programs apart from this machine through the Sandbox provider, a
  `Taiichi.Sandboxes.Provider` named by the `:sandbox_provider` application setting.
  """

  @doc "As `c:Taiichi.Sandboxes.Provider.create/2`."
  def create(name, spec), do: provider().create(name, spec)

  @doc "As `c:Taiichi.Sandboxes.Provider.restart/2`."
  def restart(name, spec), do: provider().restart(name, spec)

  @doc "As `c:Taiichi.Sandboxes.Provider.command/3`."
  def command(name, command, opts), do: provider().command(name, command, opts)

  @doc "As `c:Taiichi.Sandboxes.Provider.host_name/0`."
  def host_name, do: provider().host_name()

  @doc "As `c:Taiichi.Sandboxes.Provider.exec/3`."
  def exec(name, command, opts), do: provider().exec(name, command, opts)

  @doc "As `c:Taiichi.Sandboxes.Provider.copy_in/3`."
  def copy_in(name, path, guest_path), do: provider().copy_in(name, path, guest_path)

  @doc "As `c:Taiichi.Sandboxes.Provider.remove/1`."
  def remove(name), do: provider().remove(name)

  @doc "As `c:Taiichi.Sandboxes.Provider.describe_failure/1`."
  def describe_failure(reason), do: provider().describe_failure(reason)

  defp provider, do: Application.fetch_env!(:taiichi, :sandbox_provider)
end
