defmodule Taiichi.Sandboxes.Provider do
  @moduledoc """
  Behaviour for the Sandbox dimension: a machine of its own for a Run, the guest, in
  which nothing can reach this one, the host, except as the Factory allows.

  A sandbox keeps running, with its files, until it is removed, even when Taiichi
  ends. Whatever comes out of one may be made up by an Agent: a provider hands it on
  as it is, within the limits it was given.
  """

  alias Taiichi.Sandboxes.Spec

  @doc """
  Creates and starts the sandbox `name`. Its guest never sees the value of a secret. Returns once programs can run in it. Refuses a name that exists.
  """
  @callback create(name :: String.t(), Spec.t()) :: :ok | {:error, term()}

  @doc """
  Starts the sandbox again, or for the first time since it stopped, with its files as
  they were. Nothing that ran in it is left. The spec is the one it was created with.
  """
  @callback restart(name :: String.t(), Spec.t()) :: :ok | {:error, term()}

  @doc """
  The program on the host, with its arguments, that runs `command` in the guest's
  directory `:dir` with the variables `:env`, a list of `{name, value}`. It hands on
  stdin, stdout, and stderr as they are, and the exit status. Others on this machine can
  read all of this, so none of it may be secret.
  """
  @callback command(name :: String.t(), command :: [String.t(), ...], keyword()) ::
              {:ok, [String.t(), ...]} | {:error, term()}

  @doc "The name by which a guest reaches this machine."
  @callback host_name() :: String.t()

  @doc """
  Runs `command`, a program and its arguments, in the guest with empty input, and
  returns its output. An exit status other than 0 is an error. Requires `:dir`, where
  it runs, and `:timeout`, in milliseconds. Other options:

  - `:user`: the guest's user to run it as, by default the image's;
  - `:into`: a file on the host to write its output to, which is then returned as
    `""`. Without it, the output includes what the program says on stderr;
  - `:max_bytes`: of output, over which it is stopped and returns `{:error, :too_large}`.

  `Taiichi.Command.cancel/1` stops it early.
  """
  @callback exec(name :: String.t(), command :: [String.t(), ...], keyword()) ::
              {:ok, output :: binary()} | {:error, term()}

  @doc "Copies the file `path` on the host to `guest_path`, where the guest's root owns it."
  @callback copy_in(name :: String.t(), path :: String.t(), guest_path :: String.t()) ::
              :ok | {:error, term()}

  @doc "Stops the sandbox and removes it with everything in it."
  @callback remove(name :: String.t()) :: :ok | {:error, term()}

  @doc "Says for a person what a reason in `{:error, reason}` means."
  @callback describe_failure(reason :: term()) :: String.t()
end
