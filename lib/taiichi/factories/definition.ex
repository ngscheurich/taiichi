defmodule Taiichi.Factories.Definition do
  @moduledoc """
  A validated **Factory** definition, parsed from YAML.

  `parse/1` returns `{:ok, definition}` or `{:error, errors}`, where each error
  is a string addressed by its path in the YAML, such as
  `nodes.review.next.approved: unknown node "dne"`. Graph checks (unreachable
  Nodes, no reachable Terminal Node) run only once the structure is valid.
  """

  defstruct [:start, nodes: %{}]

  @type next :: nil | String.t() | %{String.t() => String.t()}
  @type t :: %__MODULE__{
          start: String.t(),
          nodes: %{String.t() => %{description: String.t() | nil, next: next}}
        }

  @rejection "rejected"

  @doc "The Outcomes of `node`, sorted; `[]` unless it has several successors."
  @spec outcomes(t(), String.t()) :: [String.t()]
  def outcomes(%__MODULE__{nodes: nodes}, node) do
    case nodes[node].next do
      next when is_map(next) -> next |> Map.keys() |> Enum.sort()
      _ -> []
    end
  end

  @doc "Whether `node` is a Terminal Node: one without successors."
  @spec terminal?(t(), String.t()) :: boolean()
  def terminal?(%__MODULE__{nodes: nodes}, node), do: nodes[node].next == nil

  @doc "Whether `outcome` is the rejection Outcome, which requires an Artifact."
  @spec rejection?(String.t() | nil) :: boolean()
  def rejection?(outcome), do: outcome == @rejection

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
        {:error, errors} ->
          start_errors(doc["start"], nil) ++ errors

        {:ok, nodes} ->
          with_graph_errors(
            start_errors(doc["start"], nodes) ++ next_errors(nodes),
            doc["start"],
            nodes
          )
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

  defp with_graph_errors([], start, nodes), do: graph_errors(start, nodes)
  defp with_graph_errors(errors, _start, _nodes), do: errors

  defp graph_errors(start, nodes) do
    reachable = reachable(nodes, [start], MapSet.new())

    unreachable =
      for name <- nodes |> Map.keys() |> Enum.sort(), name not in reachable do
        "nodes.#{name}: unreachable from start"
      end

    if Enum.any?(reachable, &is_nil(nodes[&1].next)),
      do: unreachable,
      else: unreachable ++ ["start: no Terminal Node is reachable"]
  end

  defp reachable(_nodes, [], seen), do: seen

  defp reachable(nodes, [name | rest], seen) do
    if name in seen do
      reachable(nodes, rest, seen)
    else
      successors = for {_path, target} <- targets(name, nodes[name].next), do: target
      reachable(nodes, successors ++ rest, MapSet.put(seen, name))
    end
  end

  defp targets(_name, nil), do: []
  defp targets(name, next) when is_binary(next), do: [{"nodes.#{name}.next", next}]

  defp targets(name, next) do
    for {outcome, target} <- Enum.sort(next), do: {"nodes.#{name}.next.#{outcome}", target}
  end
end
