defmodule Taiichi.RuntimeConfigTest do
  # Changes the OS environment, which every test shares.
  use ExUnit.Case, async: false

  @variable "TAIICHI_CLAUDE_EXECUTABLE"

  setup do
    previous = System.get_env(@variable)

    on_exit(fn ->
      if previous,
        do: System.put_env(@variable, previous),
        else: System.delete_env(@variable)
    end)
  end

  defp claude_executable do
    "config/runtime.exs"
    |> Config.Reader.read!(env: :dev)
    |> get_in([:taiichi, :claude_executable])
  end

  test "TAIICHI_CLAUDE_EXECUTABLE names the claude program" do
    System.put_env(@variable, "/opt/claude/bin/claude")
    assert claude_executable() == "/opt/claude/bin/claude"
  end

  test "an unset or blank TAIICHI_CLAUDE_EXECUTABLE leaves the default" do
    System.delete_env(@variable)
    assert claude_executable() == nil

    System.put_env(@variable, "  ")
    assert claude_executable() == nil
  end
end
