defmodule Taiichi.Factories.Definition do
  @moduledoc """
  A validated **Factory** definition, parsed from YAML.

  `parse/1` returns `{:ok, definition}` or `{:error, errors}`, where each error
  is a string addressed by its path in the YAML, such as
  `routing.stations.review.next.approved: unknown station "dne"`. Graph checks
  (unreachable Stations, no reachable Final Station) run only once the structure
  is valid.

  The top level holds sections: `routing` (`start` and `stations`), and the
  optional `agents` and `sandbox`.

  A Station holds `description`, `next`, `artifact` (`required` or `optional`,
  the default), `agent` and `inspection`; any other key is an error, except a
  legacy `rework` list, which is ignored so Factory Versions saved with one
  still parse. `agent` must name a defined Agent and is refused on a Station
  with several successors and on a Final Station. `inspection: required` is valid only alongside
  `agent`.

  An Agent holds `description`, `prompt`, `model` and `tools`. `tools` lists
  abstract names (`read_repo`, `write_repo`, `shell`) or provider-native rules
  such as `Bash(mix test *)`. Each Inference provider maps the abstract names to its own.

  `sandbox` holds `image`, `cpus`, `memory`, `policy`, `allow`, `host_ports` and
  `secrets`; the first four are required. `policy` is `public`, `allowlist` or
  `none`. `allow` lists the hosts of an `allowlist`, and `host_ports` the ports
  of this machine that the sandbox may reach. A secret names a host environment
  variable (`from_env`) and the hosts that may receive its value (`allow`). The
  section is refused in a Factory without Agents, and an empty one is an error
  rather than no sandbox.

  A Station's Rework Dispositions are derived, not declared: a Disposition is
  Rework when it leads back along a back edge, to a Station that every path
  from `start` to this one passes through (its target dominates it).
  """

  defstruct [:start, :sandbox, stations: %{}, agents: %{}]

  @type next :: nil | String.t() | %{String.t() => String.t()}
  @type sandbox :: %{
          image: String.t(),
          cpus: pos_integer(),
          memory: String.t(),
          policy: :public | :allowlist | :none,
          allow: [String.t()],
          host_ports: [:inet.port_number()],
          secrets: %{String.t() => %{from_env: String.t(), allow: [String.t()]}}
        }
  @type t :: %__MODULE__{
          start: String.t(),
          sandbox: sandbox() | nil,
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
    case Map.fetch!(stations, station).next do
      next when is_map(next) -> next |> Map.keys() |> Enum.sort()
      _ -> []
    end
  end

  @doc "Whether `station` is a Final Station: one without successors."
  @spec final?(t(), String.t()) :: boolean()
  def final?(%__MODULE__{stations: stations}, station),
    do: Map.fetch!(stations, station).next == nil

  @doc """
  Whether `disposition` is one of `station`'s Rework Dispositions, which require
  an Artifact: it leads back to a Station that every path from `start` to
  `station` passes through.
  """
  @spec rework?(t(), String.t(), String.t() | nil) :: boolean()
  def rework?(%__MODULE__{stations: stations}, station, disposition),
    do: disposition in Map.fetch!(stations, station).rework

  @doc "Whether completing an Operation on `station` always requires an Artifact."
  @spec artifact_required?(t(), String.t()) :: boolean()
  def artifact_required?(%__MODULE__{stations: stations}, station),
    do: Map.fetch!(stations, station).artifact == :required

  @doc "The name of the Agent that works at `station`, or `nil` when a person does."
  @spec agent(t(), String.t()) :: String.t() | nil
  def agent(%__MODULE__{stations: stations}, station), do: Map.fetch!(stations, station).agent

  @doc "Whether a person performs `station`, which is no Final Station."
  @spec performed_by_person?(t(), String.t()) :: boolean()
  def performed_by_person?(definition, station),
    do: agent(definition, station) == nil and not final?(definition, station)

  @doc "Whether an Agent's work at `station` waits for an Inspection."
  @spec inspection_required?(t(), String.t()) :: boolean()
  def inspection_required?(%__MODULE__{stations: stations}, station),
    do: Map.fetch!(stations, station).inspection

  @abstract_tools ["read_repo", "write_repo", "shell"]

  @doc "The names in an Agent's `tools` that every Inference provider maps to tools of its own."
  @spec abstract_tools() :: [String.t()]
  def abstract_tools, do: @abstract_tools

  @spec parse(String.t()) :: {:ok, t()} | {:error, [String.t()]}
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, doc} when is_map(doc) -> build(doc)
      {:ok, _} -> {:error, ["definition must be a mapping"]}
      {:error, %{message: message}} -> {:error, ["malformed YAML: #{message}"]}
    end
  end

  @sections ["routing", "agents", "sandbox"]

  defp build(doc) do
    errors =
      section_errors(doc) ++
        case doc["routing"] do
          nil -> ["routing: is required"]
          routing when is_map(routing) -> Enum.map(routing_errors(routing), &"routing.#{&1}")
          _ -> ["routing: must be a mapping"]
        end ++ agents_errors(doc["agents"]) ++ agent_reference_errors(doc) ++ sandbox_errors(doc)

    if errors == [] do
      start = doc["routing"]["start"]
      {:ok, stations} = parse_stations(doc["routing"]["stations"])
      {:ok, agents} = parse_agents(doc["agents"])

      {:ok,
       %__MODULE__{
         start: start,
         stations: with_rework(start, stations),
         agents: agents,
         sandbox: build_sandbox(doc["sandbox"])
       }}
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
         tool not in @abstract_tools,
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

  @sandbox_keys ["image", "cpus", "memory", "policy", "allow", "host_ports", "secrets"]
  @policies %{"public" => :public, "allowlist" => :allowlist, "none" => :none}

  # An empty section is an error, so nobody mistakes it for a sandbox.
  defp sandbox_errors(%{"sandbox" => sandbox} = doc) when is_map(sandbox) do
    errors =
      unknown_key_errors(sandbox, @sandbox_keys, "") ++
        required_errors(sandbox, ["image", "cpus", "memory", "policy"]) ++
        for {false, error} <- [
              {is_nil(sandbox["image"]) or matches?(sandbox["image"], ~r/\A[a-z0-9]\S*\z/i),
               "image: must be an image name, such as alpine:3.22"},
              {is_nil(sandbox["cpus"]) or positive_integer?(sandbox["cpus"]),
               "cpus: must be a whole number above 0"},
              {is_nil(sandbox["memory"]) or
                 matches?(sandbox["memory"], ~r/\A[1-9][0-9]*[KMG]\z/),
               "memory: must be a size, such as 512M or 2G"},
              {is_nil(sandbox["policy"]) or is_map_key(@policies, sandbox["policy"]),
               "policy: must be public, allowlist, or none"}
            ],
            do: error

    errors =
      errors ++
        sandbox_allow_errors(sandbox["policy"], sandbox["allow"]) ++
        host_ports_errors(sandbox["policy"], sandbox["host_ports"]) ++
        secrets_errors(sandbox["secrets"])

    Enum.map(errors, &"sandbox.#{&1}") ++ sandbox_without_agents_errors(doc["agents"])
  end

  defp sandbox_errors(%{"sandbox" => _sandbox}), do: ["sandbox: must be a mapping"]
  defp sandbox_errors(_doc), do: []

  defp sandbox_without_agents_errors(agents) when agents in [nil, %{}],
    do: ["sandbox: only Agents work in a sandbox, and this Factory has none"]

  defp sandbox_without_agents_errors(_agents), do: []

  defp required_errors(map, keys) do
    for key <- keys, is_nil(map[key]), do: "#{key}: is required"
  end

  defp sandbox_allow_errors("allowlist", nil),
    do: ["allow: is required when policy is allowlist"]

  defp sandbox_allow_errors(policy, allow) when policy in ["public", "none"] and allow != nil,
    do: ["allow: is valid only when policy is allowlist"]

  defp sandbox_allow_errors(_policy, nil), do: []
  defp sandbox_allow_errors(_policy, allow), do: hosts_errors(allow)

  defp hosts_errors([_ | _] = hosts) do
    for host <- hosts, not valid_host?(host), uniq: true do
      if is_binary(host),
        do: ~s(allow: invalid host "#{host}"),
        else: "allow: must be a non-empty list of hosts"
    end
  end

  defp hosts_errors(_hosts), do: ["allow: must be a non-empty list of hosts"]

  @label "[a-z0-9]([a-z0-9-]*[a-z0-9])?"

  # A name without scheme, port, or path. A wildcard needs two labels after it,
  # which is the least `msb` accepts.
  defp valid_host?(host) do
    matches?(host, ~r/\A#{@label}(\.#{@label})*\z/i) or
      matches?(host, ~r/\A\*(\.#{@label}){2,}\z/i)
  end

  defp host_ports_errors(_policy, nil), do: []

  defp host_ports_errors("none", _ports),
    do: ["host_ports: is not valid when policy is none"]

  defp host_ports_errors(_policy, ports) do
    cond do
      not (is_list(ports) and Enum.all?(ports, &(is_integer(&1) and &1 in 1..65_535))) ->
        ["host_ports: must be a list of ports from 1 to 65535"]

      Enum.uniq(ports) != ports ->
        ["host_ports: must not repeat a port"]

      true ->
        []
    end
  end

  defp secrets_errors(nil), do: []

  defp secrets_errors(secrets) when is_map(secrets) do
    secrets
    |> Enum.sort()
    |> Enum.flat_map(fn {name, secret} -> secret_errors(to_string(name), secret) end)
    |> Enum.map(&"secrets.#{&1}")
  end

  defp secrets_errors(_secrets), do: ["secrets: must be a mapping of secret names"]

  @env_name ~S/\A[A-Za-z_][A-Za-z0-9_]*\z/

  defp secret_errors(name, secret) when is_map(secret) do
    errors =
      unknown_key_errors(secret, ["from_env", "allow"], "") ++
        required_errors(secret, ["from_env", "allow"]) ++
        if(is_nil(secret["from_env"]) or matches?(secret["from_env"], ~r/#{@env_name}/),
          do: [],
          else: ["from_env: must be the name of an environment variable"]
        ) ++
        if(is_nil(secret["allow"]), do: [], else: hosts_errors(secret["allow"]))

    secret_name_errors(name) ++ Enum.map(errors, &"#{name}.#{&1}")
  end

  defp secret_errors(name, _secret),
    do: secret_name_errors(name) ++ ["#{name}: must be a mapping"]

  defp secret_name_errors(name) do
    if matches?(name, ~r/#{@env_name}/),
      do: [],
      else: ["#{name}: must be a valid environment variable name"]
  end

  defp matches?(value, regex), do: is_binary(value) and value =~ regex

  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp build_sandbox(nil), do: nil

  defp build_sandbox(sandbox) do
    %{
      image: sandbox["image"],
      cpus: sandbox["cpus"],
      memory: sandbox["memory"],
      policy: Map.fetch!(@policies, sandbox["policy"]),
      allow: sandbox["allow"] || [],
      host_ports: sandbox["host_ports"] || [],
      secrets:
        Map.new(sandbox["secrets"] || %{}, fn {name, secret} ->
          {name, %{from_env: secret["from_env"], allow: secret["allow"]}}
        end)
    }
  end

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

    if Enum.any?(reachable, &is_nil(Map.fetch!(stations, &1).next)),
      do: unreachable,
      else: unreachable ++ ["start: no Final Station is reachable"]
  end

  defp reachable(_stations, [], seen), do: seen

  defp reachable(stations, [name | rest], seen) do
    if name in seen do
      reachable(stations, rest, seen)
    else
      successors =
        for {_path, target} <- targets(name, Map.fetch!(stations, name).next), do: target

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
