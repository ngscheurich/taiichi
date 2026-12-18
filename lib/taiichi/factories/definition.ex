defmodule Taiichi.Factories.Definition do
  @moduledoc """
  A validated **Factory** definition, parsed from YAML.

  `parse/1` returns `{:ok, definition}` or `{:error, errors}`, where each error
  is a string addressed by its path in the YAML, such as
  `nodes.review.next.approved: unknown node "dne"`.
  """

  defstruct [:start, nodes: %{}]

  @type next :: nil | String.t() | %{String.t() => String.t()}
  @type t :: %__MODULE__{
          start: String.t(),
          nodes: %{String.t() => %{description: String.t() | nil, next: next}}
        }

  @spec parse(String.t()) :: {:ok, t()} | {:error, [String.t()]}
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, doc} when is_map(doc) -> build(doc)
      {:ok, _} -> {:error, ["definition must be a mapping"]}
      {:error, %{message: message}} -> {:error, ["malformed YAML: #{message}"]}
    end
  end

  defp build(doc) do
    nodes = parse_nodes(doc["nodes"])

    errors =
      case nodes do
        {:error, errors} -> start_errors(doc["start"], nil) ++ errors
        {:ok, nodes} -> start_errors(doc["start"], nodes) ++ next_errors(nodes)
      end

    case errors do
      [] ->
        {:ok, nodes} = nodes
        {:ok, %__MODULE__{start: doc["start"], nodes: nodes}}

      errors ->
        {:error, errors}
    end
  end

  defp parse_nodes(nodes) when is_map(nodes) and map_size(nodes) > 0 do
    {parsed, errors} =
      Enum.reduce(nodes, {%{}, []}, fn {name, node}, {parsed, errors} ->
        case parse_node(to_string(name), node) do
          {:ok, node} -> {Map.put(parsed, to_string(name), node), errors}
          {:error, error} -> {parsed, errors ++ [error]}
        end
      end)

    if errors == [], do: {:ok, parsed}, else: {:error, errors}
  end

  defp parse_nodes(nil), do: {:error, ["nodes: is required"]}
  defp parse_nodes(_), do: {:error, ["nodes: must be a non-empty mapping of node names"]}

  defp parse_node(_name, nil), do: {:ok, %{description: nil, next: nil}}

  defp parse_node(name, node) when is_map(node) do
    description = node["description"]

    cond do
      not (is_nil(description) or is_binary(description)) ->
        {:error, "nodes.#{name}.description: must be text"}

      not valid_next?(node["next"]) ->
        {:error, "nodes.#{name}.next: must be a node name or a map of outcome to node name"}

      true ->
        {:ok, %{description: description, next: node["next"]}}
    end
  end

  defp parse_node(name, _), do: {:error, "nodes.#{name}: must be a mapping"}

  defp valid_next?(next) when is_nil(next) or is_binary(next), do: true

  defp valid_next?(next) when is_map(next) and map_size(next) > 0,
    do: Enum.all?(next, fn {outcome, node} -> is_binary(outcome) and is_binary(node) end)

  defp valid_next?(_), do: false

  defp start_errors(nil, _nodes), do: ["start: is required"]

  defp start_errors(_start, nil), do: []

  defp start_errors(start, nodes) do
    if Map.has_key?(nodes, start), do: [], else: [~s(start: unknown node "#{start}")]
  end

  defp next_errors(nodes) do
    for {name, %{next: next}} <- Enum.sort(nodes),
        {path, target} <- targets(name, next),
        not Map.has_key?(nodes, target) do
      ~s(#{path}: unknown node "#{target}")
    end
  end

  defp targets(_name, nil), do: []
  defp targets(name, next) when is_binary(next), do: [{"nodes.#{name}.next", next}]

  defp targets(name, next) do
    for {outcome, target} <- Enum.sort(next), do: {"nodes.#{name}.next.#{outcome}", target}
  end
end
