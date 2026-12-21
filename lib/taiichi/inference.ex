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
end
