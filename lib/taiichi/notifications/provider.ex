defmodule Taiichi.Notifications.Provider do
  @moduledoc """
  Behaviour for the Notification dimension: telling a person about a Run while
  they are not looking at it.
  """

  alias Taiichi.Notifications.Notification

  @doc "Whether notifications are on. A Run's process asks, so it must not wait for anything."
  @callback enabled?() :: boolean()

  @doc """
  Sends the notification once, in a process that nothing waits for. The text of an
  error is logged, so it must not contain a secret.
  """
  @callback deliver(Notification.t()) :: :ok | {:error, String.t()}
end
