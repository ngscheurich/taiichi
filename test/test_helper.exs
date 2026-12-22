# Tests run git below tmp/, inside this repository. A checkout one of them breaks
# must not lead git up to it.
System.put_env("GIT_CEILING_DIRECTORIES", Path.expand("../tmp", __DIR__))

ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(Taiichi.Repo, :manual)
