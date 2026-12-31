defmodule Taiichi.Inference.Provider do
  @moduledoc """
  Behaviour for the Inference dimension: running an Agent.

  `start_link/1` starts a process that stands for the running Agent, linked to
  its caller (the Run's process, which traps exits). That process sends the
  caller `{:inference, pid, event}` messages, where `pid` is itself.

  It ends when the Agent does, and its exit reason says how: `:normal` when the
  Agent finished by itself, anything else when it did not. Use
  `{:shutdown, reason}` for a failure that needs no crash report. A Run accepts
  `:normal` only after a `:result` event without an error. Use
  `{:shutdown, :session_not_found}` when the session in `Request.resume` does not
  exist, so that nobody is offered to resume it again.

  Nothing the Agent started may outlive it, however it ends. When the caller dies,
  so must the Agent and everything it started. That may take a moment, and the Run
  may already be starting the next one: a provider must not start an Agent until
  nothing an earlier one started works in that worktree, nor anything else in the
  session to resume, not even something from an earlier Taiichi.

  With a `sandbox` in the `Request`, the Agent works in that sandbox and in no way on
  this machine. All of the above holds for the guest.
  """

  alias Taiichi.Inference.Request
  alias Taiichi.Sandboxes.Spec

  @typedoc """
  - `:session`: the session's id, as soon as it is known, so that a later
    `Request` can resume it.
  - `:activity`: something the Agent did, for people to follow.
  - `:result`: the end of the Agent's work. `cost_usd` covers the whole
    session, or is nil when unknown.
  """
  @type event ::
          {:session, session_id :: String.t()}
          | {:activity, activity()}
          | {:result, %{error?: boolean(), cost_usd: float() | nil, message: String.t() | nil}}

  @type activity ::
          {:message, text :: String.t()}
          | {:tool_call, %{id: String.t(), name: String.t(), input: map()}}
          | {:tool_result, %{id: String.t(), content: String.t(), error?: boolean()}}
          | {:denied, %{id: String.t(), name: String.t(), message: String.t()}}

  @callback start_link(Request.t()) :: {:ok, pid()} | {:error, term()}

  @doc """
  Stops the Agent, returning once nothing it started is left running. The
  process then ends, whatever its reason; the caller knows it asked.
  """
  @callback stop(pid()) :: :ok

  @doc """
  The ids of the operating system's processes that Agents started in the worktree
  and that still run, for a person to read. Called while no Agent should be left.
  """
  @callback left_running(worktree_path :: String.t()) :: [String.t()]

  @doc """
  Removes the files that a Taiichi which was killed left behind, but not those of
  another that still runs. Called once at boot, before any Agent starts.
  """
  @callback clean_up() :: :ok

  @doc """
  What a sandbox must have for Agents to run in it, or why they could not, such as a
  login that is missing. Asked as a Run starts and before each Agent does.
  """
  @callback sandbox_needs() :: {:ok, Spec.needs()} | {:error, reason :: term()}

  @doc """
  Tells an Agent, in Markdown, what its `tools` allow it to do, how to keep to that,
  and what happens when it does not.
  """
  @callback describe_tools(tools :: [String.t()]) :: String.t()

  @doc """
  Says for a person what the provider's own failure means: the `reason` in an
  exit with `{:shutdown, reason}` or in `{:error, reason}` from another callback.
  """
  @callback describe_failure(reason :: term()) :: String.t()
end
