defmodule Taiichi.Factories.Definition do
  @moduledoc """
  A validated **Factory** definition, parsed from YAML.

  `parse/1` returns `{:ok, definition}` or `{:error, errors}`, where each error
  is a string addressed by its path in the YAML, such as
  `routing.stations.review.next.approved: unknown station "dne"`. Graph checks
  (unreachable Stations, no reachable Final Station) run only once the structure
  is valid.

  The top level holds sections. `routing` (`start` and `stations`) is
  currently the only one.

  A Station holds `description`, `next` and `artifact` (`required` or
  `optional`, the default); any other key is an error, except a legacy `rework`
  list, which is ignored so Factory Versions saved with one still parse.

  A Station's Rework Dispositions are derived, not declared: a Disposition is
  Rework when it leads back along a back edge, to a Station that every path
  from `start` to this one passes through (its target dominates it).
  """

  defstruct [:start, stations: %{}]

  @type next :: nil | String.t() | %{String.t() => String.t()}
  @type t :: %__MODULE__{
          start: String.t(),
          stations: %{
            String.t() => %{
              description: String.t() | nil,
              next: next,
              artifact: :required | :optional,
              rework: [String.t()]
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

  @spec parse(String.t()) :: {:ok, t()} | {:error, [String.t()]}
  def parse(yaml) when is_binary(yaml) do
    case YamlElixir.read_from_string(yaml) do
      {:ok, doc} when is_map(doc) -> build(doc)
      {:ok, _} -> {:error, ["definition must be a mapping"]}
      {:error, %{message: message}} -> {:error, ["malformed YAML: #{message}"]}
    end
  end

  @sections ["routing"]

  defp build(doc) do
    errors =
      section_errors(doc) ++
        case doc["routing"] do
          nil -> ["routing: is required"]
          routing when is_map(routing) -> Enum.map(routing_errors(routing), &"routing.#{&1}")
          _ -> ["routing: must be a mapping"]
        end

    if errors == [] do
      start = doc["routing"]["start"]
      {:ok, stations} = parse_stations(doc["routing"]["stations"])
      {:ok, %__MODULE__{start: start, stations: with_rework(start, stations)}}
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
  @station_keys ["description", "next", "artifact", "rework"]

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
    do: {:ok, %{description: nil, next: nil, artifact: :optional, rework: []}}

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
               "artifact: must be required or optional"}
            ],
            do: prefix <> error

    if errors == [] do
      {:ok,
       %{
         description: description,
         next: station["next"],
         artifact: if(station["artifact"] == "required", do: :required, else: :optional),
         rework: []
       }}
    else
      {:error, errors}
    end
  end

  defp parse_station(name, _), do: {:error, ["stations.#{name}: must be a mapping"]}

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
