defmodule Taiichi.Factories.Definition do
  @moduledoc """
  A validated **Factory** definition, parsed from YAML.

  `parse/1` returns `{:ok, definition}` or `{:error, errors}`, where each error
  is a string addressed by its path in the YAML, such as
  `routing.stations.review.next.approved: unknown station "dne"`. Graph checks
  (unreachable Stations, no reachable Final Station) run only once the structure
  is valid.

  The top level holds sections: `routing` (`start` and `stations`) and an
  optional `agents`.

  A Station holds `description`, `next`, `artifact` (`required` or `optional`,
  the default), `agent` and `inspection`; any other key is an error, except a
  legacy `rework` list, which is ignored so Factory Versions saved with one
  still parse. `agent` must name a defined Agent and is refused on a Station
  with several successors and on a Final Station. `inspection: required` is valid only alongside
  `agent`.

  An Agent holds `description`, `prompt`, `model` and `tools`. `tools` lists
  abstract names (`read_repo`, `write_repo`, `shell`) or provider-native rules
  such as `Bash(mix test *)`; `claude_code_tools/1` maps them for Claude Code.

  A Station's Rework Dispositions are derived, not declared: a Disposition is
  Rework when it leads back along a back edge, to a Station that every path
  from `start` to this one passes through (its target dominates it).
  """

  defstruct [:start, stations: %{}, agents: %{}]

  @type next :: nil | String.t() | %{String.t() => String.t()}
  @type t :: %__MODULE__{
          start: String.t(),
          stations: %{
            String.t() => %{
              description: String.t() | nil,
              next: next,
              artifact: :required | :optional,
              agent: String.t() | nil,
              inspection: boolean(),
              rework: [String.t()]
            }
          },
          agents: %{
            String.t() => %{
              description: String.t() | nil,
              prompt: String.t() | nil,
              model: String.t() | nil,
              tools: [String.t()]
            }
          }
        }

  @doc "The Dispositions of `station`, sorted; `[]` unless it has several successors."
  @spec dispositions(t(), String.t()) :: [String.t()]
  def dispositions(%__MODULE__{stations: stations}, station) do
    case stations[station].next do
      next when is_map(next) -> next |> Map.keys() |> Enum.sort()
      _ -> []
    end
  end

  @doc "Whether `station` is a Final Station: one without successors."
  @spec final?(t(), String.t()) :: boolean()
  def final?(%__MODULE__{stations: stations}, station), do: stations[station].next == nil

  @doc """
  Whether `disposition` is one of `station`'s Rework Dispositions, which require
  an Artifact: it leads back to a Station that every path from `start` to
  `station` passes through.
  """
  @spec rework?(t(), String.t(), String.t() | nil) :: boolean()
  def rework?(%__MODULE__{stations: stations}, station, disposition),
    do: disposition in stations[station].rework

  @doc "Whether completing an Operation on `station` always requires an Artifact."
  @spec artifact_required?(t(), String.t()) :: boolean()
  def artifact_required?(%__MODULE__{stations: stations}, station),
    do: stations[station].artifact == :required

  @doc "The name of the Agent that works at `station`, or `nil` when a person does."
  @spec agent(t(), String.t()) :: String.t() | nil
  def agent(%__MODULE__{stations: stations}, station), do: stations[station].agent

  @doc "Whether a person performs `station`, which is no Final Station."
  @spec performed_by_person?(t(), String.t()) :: boolean()
  def performed_by_person?(definition, station),
    do: agent(definition, station) == nil and not final?(definition, station)

  @doc "Whether an Agent's work at `station` waits for an Inspection."
  @spec inspection_required?(t(), String.t()) :: boolean()
  def inspection_required?(%__MODULE__{stations: stations}, station),
    do: stations[station].inspection

  @claude_code_tools %{
    "read_repo" => ["Read", "Glob", "Grep"],
    "write_repo" => ["Edit", "Write"],
    "shell" => ["Bash"]
  }

  @doc """
  The Claude Code tool rules for an Agent's `tools`: each abstract name expands
  to its Claude Code tools, and a provider-native rule passes through as is.
  """
  @spec claude_code_tools([String.t()]) :: [String.t()]
  def claude_code_tools(tools) do
    tools
    |> Enum.flat_map(&Map.get(@claude_code_tools, &1, [&1]))
    |> Enum.uniq()
  end

  @spec parse(String.t()) :: {:ok, t()} | {:error, [String.t()]}
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, doc} when is_map(doc) -> build(doc)
      {:ok, _} -> {:error, ["definition must be a mapping"]}
      {:error, %{message: message}} -> {:error, ["malformed YAML: #{message}"]}
    end
  end

  @sections ["routing", "agents"]

  defp build(doc) do
    errors =
      section_errors(doc) ++
        case doc["routing"] do
          nil -> ["routing: is required"]
          routing when is_map(routing) -> Enum.map(routing_errors(routing), &"routing.#{&1}")
          _ -> ["routing: must be a mapping"]
        end ++ agents_errors(doc["agents"]) ++ agent_reference_errors(doc)

    if errors == [] do
      start = doc["routing"]["start"]
      {:ok, stations} = parse_stations(doc["routing"]["stations"])
      {:ok, agents} = parse_agents(doc["agents"])

      {:ok, %__MODULE__{start: start, stations: with_rework(start, stations), agents: agents}}
    else
      {:error, errors}
    end
  end

  defp section_errors(doc) do
    for key <- doc |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort(),
        key not in @sections do
      if key in ["start", "stations"],
        do: "#{key}: belongs under routing",
        else: "#{key}: unknown section"
    end
  end

  @routing_keys ["start", "stations"]
  @station_keys ["description", "next", "artifact", "agent", "inspection", "rework"]

  # Errors are built relative to `routing`, then prefixed.
  defp routing_errors(doc) do
    unknown_key_errors(doc, @routing_keys, "") ++ stations_and_graph_errors(doc)
  end

  defp stations_and_graph_errors(doc) do
    case parse_stations(doc["stations"]) do
      {:error, errors} ->
        start_errors(doc["start"], nil) ++ errors

      {:ok, stations} ->
        with_graph_errors(
          start_errors(doc["start"], stations) ++ next_errors(stations),
          doc["start"],
          stations
        )
    end
  end

  defp unknown_key_errors(map, known, prefix) do
    for key <- map |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort(),
        key not in known,
        do: "#{prefix}#{key}: unknown key"
  end

  defp parse_stations(stations) when is_map(stations) and map_size(stations) > 0 do
    {parsed, errors} =
      Enum.reduce(stations, {%{}, []}, fn {name, station}, {parsed, errors} ->
        case parse_station(to_string(name), station) do
          {:ok, station} -> {Map.put(parsed, to_string(name), station), errors}
          {:error, station_errors} -> {parsed, errors ++ station_errors}
        end
      end)

    if errors == [], do: {:ok, parsed}, else: {:error, errors}
  end

  defp parse_stations(nil), do: {:error, ["stations: is required"]}
  defp parse_stations(_), do: {:error, ["stations: must be a non-empty mapping of station names"]}

  defp parse_station(_name, nil),
    do:
      {:ok,
       %{
         description: nil,
         next: nil,
         artifact: :optional,
         agent: nil,
         inspection: false,
         rework: []
       }}

  defp parse_station(name, station) when is_map(station) do
    description = station["description"]
    prefix = "stations.#{name}."

    errors =
      unknown_key_errors(station, @station_keys, prefix) ++
        for {false, error} <- [
              {is_nil(description) or is_binary(description), "description: must be text"},
              {valid_next?(station["next"]),
               "next: must be a station name or a map of disposition to station name"},
              {station["artifact"] in [nil, "required", "optional"],
               "artifact: must be required or optional"},
              {is_nil(station["agent"]) or is_binary(station["agent"]), "agent: must be text"},
              {is_nil(station["agent"]) or not is_map(station["next"]),
               "agent: a Station with several successors cannot name an Agent"},
              {is_nil(station["agent"]) or not is_nil(station["next"]),
               "agent: a Station without next completes the Run, so no Agent would work there"},
              {station["inspection"] in [nil, "required"], "inspection: must be required"},
              {is_nil(station["inspection"]) or not is_nil(station["agent"]),
               "inspection: requires an agent"}
            ],
            do: prefix <> error

    if errors == [] do
      {:ok,
       %{
         description: description,
         next: station["next"],
         artifact: if(station["artifact"] == "required", do: :required, else: :optional),
         agent: station["agent"],
         inspection: station["inspection"] == "required",
         rework: []
       }}
    else
      {:error, errors}
    end
  end

  defp parse_station(name, _), do: {:error, ["stations.#{name}: must be a mapping"]}

  @agent_keys ["description", "prompt", "model", "tools"]

  defp agents_errors(agents) do
    case parse_agents(agents) do
      {:ok, _agents} -> []
      {:error, errors} -> errors
    end
  end

  defp parse_agents(nil), do: {:ok, %{}}

  defp parse_agents(agents) when is_map(agents) do
    {parsed, errors} =
      agents
      |> Enum.sort()
      |> Enum.reduce({%{}, []}, fn {name, agent}, {parsed, errors} ->
        case parse_agent(to_string(name), agent) do
          {:ok, agent} -> {Map.put(parsed, to_string(name), agent), errors}
          {:error, agent_errors} -> {parsed, errors ++ agent_errors}
        end
      end)

    if errors == [], do: {:ok, parsed}, else: {:error, errors}
  end

  defp parse_agents(_), do: {:error, ["agents: must be a mapping of agent names"]}

  defp parse_agent(name, nil), do: parse_agent(name, %{})

  defp parse_agent(name, agent) when is_map(agent) do
    prefix = "agents.#{name}."

    errors =
      unknown_key_errors(agent, @agent_keys, prefix) ++
        for key <- ["description", "prompt", "model"],
            not (is_nil(agent[key]) or is_binary(agent[key])),
            do: "#{prefix}#{key}: must be text"

    errors = errors ++ Enum.map(tools_errors(agent["tools"]), &(prefix <> &1))

    if errors == [] do
      {:ok,
       %{
         description: agent["description"],
         prompt: agent["prompt"],
         model: agent["model"],
         tools: agent["tools"] || []
       }}
    else
      {:error, errors}
    end
  end

  defp parse_agent(name, _), do: {:error, ["agents.#{name}: must be a mapping"]}

  defp tools_errors(nil), do: []

  defp tools_errors(tools) when is_list(tools) do
    for tool <- tools, error = tool_error(tool), uniq: true, do: error
  end

  defp tools_errors(_), do: ["tools: must be a list of tool names"]

  # A lowercase name is abstract and must be known; anything else, such as
  # `Bash(mix test *)` or an `mcp__` tool, is a provider-native rule.
  defp tool_error(tool) when is_binary(tool) do
    if tool =~ ~r/^[a-z][a-z0-9_]*$/ and not String.starts_with?(tool, "mcp__") and
         not Map.has_key?(@claude_code_tools, tool),
       do: ~s(tools: unknown tool "#{tool}")
  end

  defp tool_error(_tool), do: "tools: must be a list of tool names"

  # Checked only once both Stations and Agents parse.
  defp agent_reference_errors(%{"routing" => %{"stations" => stations}} = doc) do
    with {:ok, stations} <- parse_stations(stations),
         {:ok, agents} <- parse_agents(doc["agents"]) do
      for {name, %{agent: agent}} <- Enum.sort(stations),
          agent != nil,
          not Map.has_key?(agents, agent),
          do: ~s(routing.stations.#{name}.agent: unknown agent "#{agent}")
    else
      _ -> []
    end
  end

  defp agent_reference_errors(_doc), do: []

  defp valid_next?(next) when is_nil(next) or is_binary(next), do: true

  defp valid_next?(next) when is_map(next) and map_size(next) > 0,
    do:
      Enum.all?(next, fn {disposition, station} ->
        is_binary(disposition) and is_binary(station)
      end)

  defp valid_next?(_), do: false

  defp start_errors(nil, _stations), do: ["start: is required"]

  defp start_errors(_start, nil), do: []

  defp start_errors(start, stations) do
    if Map.has_key?(stations, start), do: [], else: [~s(start: unknown station "#{start}")]
  end

  defp next_errors(stations) do
    for {name, %{next: next}} <- Enum.sort(stations),
        {path, target} <- targets(name, next),
        not Map.has_key?(stations, target) do
      ~s(#{path}: unknown station "#{target}")
    end
  end

  defp with_graph_errors([], start, stations), do: graph_errors(start, stations)
  defp with_graph_errors(errors, _start, _stations), do: errors

  defp graph_errors(start, stations) do
    reachable = reachable(stations, [start], MapSet.new())

    unreachable =
      for name <- stations |> Map.keys() |> Enum.sort(), name not in reachable do
        "stations.#{name}: unreachable from start"
      end

    if Enum.any?(reachable, &is_nil(stations[&1].next)),
      do: unreachable,
      else: unreachable ++ ["start: no Final Station is reachable"]
  end

  defp reachable(_stations, [], seen), do: seen

  defp reachable(stations, [name | rest], seen) do
    if name in seen do
      reachable(stations, rest, seen)
    else
      successors = for {_path, target} <- targets(name, stations[name].next), do: target
      reachable(stations, successors ++ rest, MapSet.put(seen, name))
    end
  end

  # Marks each Station's Rework Dispositions: those whose target dominates
  # the Station. Runs only on a valid graph, where every Station is reachable.
  defp with_rework(start, stations) do
    dominators = dominators(start, stations)

    Map.new(stations, fn
      {name, %{next: next} = station} when is_map(next) ->
        rework =
          for {disposition, target} <- Enum.sort(next),
              target in dominators[name],
              do: disposition

        {name, %{station | rework: rework}}

      other ->
        other
    end)
  end

  # Each Station's dominators, by the iterative fixpoint: start is dominated
  # only by itself; any other Station by itself plus whatever dominates all of
  # its predecessors.
  defp dominators(start, stations) do
    names = MapSet.new(Map.keys(stations))

    predecessors =
      for {name, %{next: next}} <- stations,
          {_path, target} <- targets(name, next),
          reduce: %{} do
        acc -> Map.update(acc, target, [name], &[name | &1])
      end

    initial = Map.new(names, &{&1, if(&1 == start, do: MapSet.new([start]), else: names)})
    dominators_fixpoint(initial, start, predecessors)
  end

  defp dominators_fixpoint(dominators, start, predecessors) do
    updated =
      Map.new(dominators, fn
        {^start, dom} ->
          {start, dom}

        {name, _dom} ->
          common =
            predecessors
            |> Map.get(name, [])
            |> Enum.map(&dominators[&1])
            |> Enum.reduce(&MapSet.intersection/2)

          {name, MapSet.put(common, name)}
      end)

    if updated == dominators,
      do: dominators,
      else: dominators_fixpoint(updated, start, predecessors)
  end

  defp targets(_name, nil), do: []
  defp targets(name, next) when is_binary(next), do: [{"stations.#{name}.next", next}]

  defp targets(name, next) do
    for {disposition, target} <- Enum.sort(next),
        do: {"stations.#{name}.next.#{disposition}", target}
  end
end
