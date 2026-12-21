defmodule Taiichi.Inference do
  @moduledoc """
  Runs Agents through the Inference provider, a `Taiichi.Inference.Provider`
  named by the `:inference_provider` application setting.
  """

  @doc "The configured provider, or `{:error, :no_inference_provider}`."
  def fetch_provider do
    case Application.get_env(:taiichi, :inference_provider) do
      nil -> {:error, :no_inference_provider}
      provider -> {:ok, provider}
    end
  end

  @doc "Has the provider remove what a Taiichi that was killed left behind. For the boot."
  def clean_up do
    with {:ok, provider} <- fetch_provider(), do: provider.clean_up()
  end

  @doc """
  The ids of the processes that Agents started in the worktree and that still run,
  as `c:Taiichi.Inference.Provider.left_running/1` finds them.
  """
  def left_running(worktree_path) do
    case fetch_provider() do
      {:ok, provider} -> provider.left_running(worktree_path)
      {:error, :no_inference_provider} -> []
    end
  end
end
