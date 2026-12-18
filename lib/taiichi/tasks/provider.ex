defmodule Taiichi.Tasks.Provider do
  @moduledoc """
  Behaviour for the Task dimension. Providers only read Tasks; Taiichi never
  writes them. `source` is provider-specific (for Local, the Task directory).
  """

  alias Taiichi.Tasks.Task

  @doc "Lists Tasks sorted by path. A missing or empty source yields `[]`."
  @callback list_tasks(source :: String.t()) :: [Task.t()]

  @doc "Reads one Task by its relative path."
  @callback get_task(source :: String.t(), path :: String.t()) ::
              {:ok, Task.t()} | {:error, :not_found}
end
