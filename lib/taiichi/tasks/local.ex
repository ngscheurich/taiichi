defmodule Taiichi.Tasks.Local do
  @moduledoc """
  Local Task provider: hand-edited `.md` files under a Task directory,
  including subdirectories. A Task's title is its first `# ` heading,
  falling back to the file name without `.md`; its description is the rest
  of the file, trimmed.
  """

  @behaviour Taiichi.Tasks.Provider

  alias Taiichi.Tasks.Task

  @impl true
  def list_tasks(dir) do
    dir
    |> Path.join("**/*.md")
    |> Path.wildcard()
    |> Enum.map(&Path.relative_to(&1, dir))
    |> Enum.sort()
    |> Enum.flat_map(fn path ->
      case get_task(dir, path) do
        {:ok, task} -> [task]
        {:error, _} -> []
      end
    end)
  end

  @impl true
  def get_task(dir, path) do
    with :ok <- check_path(path),
         {:ok, contents} <- File.read(Path.join(dir, path)) do
      {title, description} = parse(contents, path)
      {:ok, %Task{path: path, title: title, description: description}}
    else
      _ -> {:error, :not_found}
    end
  end

  defp check_path(path) do
    if Path.type(path) == :relative and Path.extname(path) == ".md" and
         Path.safe_relative(path) != :error,
       do: :ok,
       else: :error
  end

  defp parse(contents, path) do
    lines = String.split(contents, ~r/\R/)

    case Enum.split_while(lines, &(not String.starts_with?(&1, "# "))) do
      {before, ["# " <> title | rest]} ->
        {String.trim(title), (before ++ rest) |> Enum.join("\n") |> String.trim()}

      {_, []} ->
        {Path.basename(path, ".md"), String.trim(contents)}
    end
  end
end
