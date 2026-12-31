defmodule Taiichi.Sandboxes do
  @moduledoc """
  Runs programs apart from this machine through the Sandbox provider, a
  `Taiichi.Sandboxes.Provider` named by the `:sandbox_provider` application setting.
  """

  @doc "As `c:Taiichi.Sandboxes.Provider.create/2`."
  def create(name, sandbox), do: provider().create(name, sandbox)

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
