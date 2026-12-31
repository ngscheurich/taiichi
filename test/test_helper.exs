# Tests run git below tmp/, inside this repository. A checkout one of them breaks
# must not lead git up to it.
System.put_env("GIT_CEILING_DIRECTORIES", Path.expand("../tmp", __DIR__))

# These need `msb` and KVM: `mix test --only sandbox`.
ExUnit.start(exclude: [:sandbox])
Ecto.Adapters.SQL.Sandbox.mode(Taiichi.Repo, :manual)
