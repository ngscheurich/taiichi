defmodule Taiichi.Sandboxes.Spec do
  @moduledoc """
  What a sandbox is made with: a Factory's `sandbox` section, as
  `t:Taiichi.Factories.Definition.sandbox/0` has it, with what Agents need besides.

  `allow` lists hosts that the guest reaches whatever the `policy` is, and `host_ports`
  ports of this machine. `secrets` maps the name of a variable in the guest to the hosts
  that receive its value (`allow`) and the variable of Taiichi's own that has it
  (`from_env`). `files` maps a path in the guest to a file here, which it can only read.
  """

  alias Taiichi.Factories.Definition

  @enforce_keys [:image, :cpus, :memory, :policy]
  defstruct [:image, :cpus, :memory, :policy, allow: [], host_ports: [], secrets: %{}, files: %{}]

  @type secrets :: %{String.t() => %{from_env: String.t(), allow: [String.t()]}}
  @type t :: %__MODULE__{
          image: String.t(),
          cpus: pos_integer(),
          memory: String.t(),
          policy: :public | :allowlist | :none,
          allow: [String.t()],
          host_ports: [:inet.port_number()],
          secrets: secrets(),
          files: %{(guest_path :: String.t()) => path :: String.t()}
        }

  @typedoc "What an Inference provider needs in a sandbox to run Agents there."
  @type needs :: %{
          allow: [String.t()],
          host_ports: [:inet.port_number()],
          secrets: secrets(),
          files: %{String.t() => String.t()}
        }

  @doc "Adds `needs`, which win over a secret of the same name, to the Factory's section."
  @spec new(Definition.sandbox(), needs()) :: t()
  def new(sandbox, needs) do
    sandbox = struct!(__MODULE__, sandbox)

    %{
      sandbox
      | allow: Enum.uniq(sandbox.allow ++ needs.allow),
        host_ports: Enum.uniq(sandbox.host_ports ++ needs.host_ports),
        secrets: Map.merge(sandbox.secrets, needs.secrets),
        files: needs.files
    }
  end
end
