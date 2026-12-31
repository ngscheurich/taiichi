defmodule Taiichi.Inference.Request do
  @moduledoc """
  What an Inference provider needs to run an Agent once.

  `tools` holds the names as the Factory declares them; each provider maps them
  to its own. `mcp_token` authorizes the Agent at Taiichi's MCP endpoint, for
  its Operation alone. `resume` is nil for a fresh session, or the id of the
  session to continue, with `input` as its next message.

  `sandbox` is the name of the sandbox to work in and what it was made with, or nil to
  work on this machine. `worktree_path` is then a path in the guest.
  """

  @derive {Inspect, except: [:mcp_token]}
  @enforce_keys [:worktree_path, :input, :mcp_token]
  defstruct [:worktree_path, :input, :mcp_token, :model, :resume, :sandbox, tools: []]

  @type t :: %__MODULE__{
          worktree_path: String.t(),
          input: String.t(),
          mcp_token: String.t(),
          model: String.t() | nil,
          resume: String.t() | nil,
          sandbox: {name :: String.t(), Taiichi.Sandboxes.Spec.t()} | nil,
          tools: [String.t()]
        }
end
