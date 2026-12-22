defmodule Taiichi.Notifications.Slack do
  @moduledoc """
  The Slack Notification provider: posts to one incoming webhook, whose URL is the
  `:slack_webhook_url` application setting. Without one, notifications are off.
  """
  @behaviour Taiichi.Notifications.Provider

  # Characters of a name or an Andon's cause to send.
  @max_length 300

  # Milliseconds to wait for a connection, and for each part of the answer.
  @timeout 10_000

  @impl true
  def enabled?, do: webhook_url() != nil

  @impl true
  def deliver(notification) do
    # Slack makes no links of URLs with `parse: "none"`, and formats nothing with
    # `mrkdwn: false`.
    message = %{text: text(notification), parse: "none", mrkdwn: false}

    # No retry, as Slack may have posted a message that it did not answer in time.
    # No redirect, as Req logs where it leads.
    options = [
      url: webhook_url(),
      json: message,
      retry: false,
      redirect: false,
      decode_body: false,
      connect_options: [timeout: @timeout],
      receive_timeout: @timeout
    ]

    options
    |> Keyword.merge(Application.get_env(:taiichi, :slack_req_options, []))
    |> Req.post()
    |> check()
  end

  defp check({:ok, %{status: 200}}), do: :ok

  # Slack explains itself with one word, such as `no_service`. Anything else is not
  # from Slack, and may repeat the URL.
  defp check({:ok, %{status: status, body: body}}) do
    if is_binary(body) and body =~ ~r/\A[a-z_]{1,50}\z/,
      do: {:error, "Slack answered #{status} #{body}"},
      else: {:error, "Slack answered #{status}"}
  end

  defp check({:error, %Req.TransportError{} = error}), do: {:error, Exception.message(error)}
  defp check({:error, error}), do: {:error, inspect(error.__struct__)}

  defp webhook_url do
    case String.trim(Application.get_env(:taiichi, :slack_webhook_url) || "") do
      "" -> nil
      url -> url
    end
  end

  defp text(notification) do
    """
    #{headline(notification.event, notification)}
    Task: #{plain(notification.task)}
    Project: #{plain(notification.project)}\
    """
  end

  # One line of at most @max_length characters, in which Slack sees no mention or
  # link. Shortened before it is escaped, so that no escape is cut in two.
  defp plain(text) do
    text = text |> String.split() |> Enum.join(" ")

    text =
      if String.length(text) > @max_length,
        do: String.slice(text, 0, @max_length - 1) <> "…",
        else: text

    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp headline(:arrived, %{run_id: run_id, station: station}) do
    "Run #{run_id} arrived at Station “#{plain(station)}”, which is performed by a person. " <>
      "Complete its Operation."
  end

  defp headline({:inspection_waiting, agent}, %{run_id: run_id, station: station}) do
    "An Inspection is waiting at Station “#{plain(station)}” of Run #{run_id}. " <>
      "Inspect the work of Agent “#{plain(agent)}”."
  end

  defp headline({:andon, cause}, %{run_id: run_id, station: station}) do
    "An Andon stopped Run #{run_id} at Station “#{plain(station)}”. " <>
      "Retry its Agent, complete the Operation or scrap the Run.\nCause: #{plain(cause)}"
  end

  defp headline(:completed, %{run_id: run_id, station: station}),
    do: "Run #{run_id} completed at Station “#{plain(station)}”."
end
