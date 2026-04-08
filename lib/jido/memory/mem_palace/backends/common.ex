defmodule Jido.Memory.MemPalace.Backends.Common do
  @moduledoc false

  alias Jido.Memory.MemPalace.{Drawer, Fact, TaxonomyTree, WakeUpContext}

  @spec rows_as_maps(map()) :: [map()]
  def rows_as_maps(%{columns: columns, rows: rows}) when is_list(columns) and is_list(rows) do
    Enum.map(rows, fn row ->
      columns
      |> Enum.zip(row)
      |> Map.new()
    end)
  end

  @spec json_encode(term()) :: binary()
  def json_encode(value), do: Jason.encode!(value || %{})

  @spec json_decode(term(), term()) :: term()
  def json_decode(nil, default), do: default

  def json_decode(value, default) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} -> decoded
      _ -> default
    end
  end

  def json_decode(value, _default), do: value

  @spec vector_literal([float()]) :: String.t()
  def vector_literal(values) when is_list(values) do
    "[" <>
      Enum.map_join(values, ",", fn value ->
        :io_lib.format("~.8f", [value]) |> IO.iodata_to_binary()
      end) <>
      "]"
  end

  @spec drawer_from_row(map()) :: Drawer.t()
  def drawer_from_row(row) do
    %Drawer{
      id: row["id"],
      namespace: row["namespace"],
      wing: row["wing"],
      hall: row["hall"],
      room: row["room"],
      layer: row["layer"],
      text: row["text"],
      content: json_decode(row["content_json"], %{}),
      source_file: row["source_file"],
      source_kind: row["source_kind"],
      class: normalize_atom(row["record_class"], :semantic),
      kind: normalize_kind(row["record_kind"]),
      tags: json_decode(row["tags_json"], []),
      source: row["record_source"],
      observed_at: row["observed_at"] || 0,
      expires_at: row["expires_at"],
      importance: normalize_number(row["importance"], 1.0),
      metadata: json_decode(row["metadata_json"], %{}),
      embedding: json_decode(row["embedding_json"], [])
    }
  end

  @spec fact_from_row(map()) :: Fact.t()
  def fact_from_row(row) do
    Fact.new!(%{
      id: row["id"],
      namespace: row["namespace"],
      wing: row["wing"],
      subject: row["subject"],
      predicate: row["predicate"],
      object: row["object"],
      valid_from: row["valid_from"],
      valid_to: row["valid_to"],
      confidence: normalize_number(row["confidence"], 1.0),
      source_drawer_id: row["source_drawer_id"],
      metadata: json_decode(row["metadata_json"], %{})
    })
  end

  @spec wake_up_from_row(map()) :: WakeUpContext.t()
  def wake_up_from_row(row) do
    on_demand =
      row["on_demand_json"]
      |> json_decode(%{})
      |> Map.get("text", "")

    %WakeUpContext{
      namespace: row["namespace"],
      identity: row["identity_text"] || "",
      essential_story: row["essential_story"] || "",
      on_demand: on_demand,
      deep_search: row["deep_search_text"] || "",
      aaak: row["aaak_text"],
      metadata: json_decode(row["metadata_json"], %{})
    }
  end

  @spec build_taxonomy_tree(String.t(), [map()]) :: TaxonomyTree.t()
  def build_taxonomy_tree(namespace, rows) do
    grouped =
      Enum.group_by(rows, &Map.fetch!(&1, "wing"))

    wings =
      grouped
      |> Enum.sort_by(fn {wing, _rows} -> wing end)
      |> Enum.map(fn {wing, wing_rows} ->
        halls =
          wing_rows
          |> Enum.group_by(&Map.fetch!(&1, "hall"))
          |> Enum.sort_by(fn {hall, _rows} -> hall end)
          |> Enum.map(fn {hall, hall_rows} ->
            rooms =
              hall_rows
              |> Enum.sort_by(&Map.fetch!(&1, "room"))
              |> Enum.map(fn row ->
                %{name: row["room"], count: row["drawer_count"]}
              end)

            %{
              name: hall,
              count: Enum.reduce(rooms, 0, fn room, acc -> acc + room.count end),
              rooms: rooms
            }
          end)

        %{
          name: wing,
          count: Enum.reduce(halls, 0, fn hall, acc -> acc + hall.count end),
          halls: halls
        }
      end)

    %TaxonomyTree{
      namespace: namespace,
      wings: wings,
      tunnels: build_tunnels(rows, namespace),
      total_drawers: Enum.reduce(rows, 0, fn row, acc -> acc + row["drawer_count"] end),
      metadata: %{}
    }
  end

  @spec build_tunnels([map()], String.t()) :: [map()]
  def build_tunnels(rows, namespace) do
    rows
    |> Enum.group_by(&Map.fetch!(&1, "room"))
    |> Enum.flat_map(fn {room, room_rows} ->
      wings =
        room_rows
        |> Enum.map(&Map.fetch!(&1, "wing"))
        |> Enum.uniq()
        |> Enum.sort()

      for wing_a <- wings,
          wing_b <- wings,
          wing_a < wing_b do
        %{
          namespace: namespace,
          room: room,
          wing_a: wing_a,
          wing_b: wing_b,
          connection_count: 1
        }
      end
    end)
  end

  @spec build_traversal(String.t(), non_neg_integer(), [map()]) :: map()
  def build_traversal(start_room, max_hops, rows) do
    nodes =
      rows
      |> Enum.group_by(&Map.fetch!(&1, "room"))
      |> Map.new(fn {room, room_rows} ->
        wings =
          room_rows
          |> Enum.map(&Map.fetch!(&1, "wing"))
          |> Enum.uniq()
          |> Enum.sort()

        halls =
          room_rows
          |> Enum.map(&Map.fetch!(&1, "hall"))
          |> Enum.uniq()
          |> Enum.sort()

        count =
          Enum.reduce(room_rows, 0, fn row, acc -> acc + Map.get(row, "drawer_count", 0) end)

        {room, %{wings: wings, halls: halls, count: count}}
      end)

    case Map.fetch(nodes, start_room) do
      :error ->
        %{
          error: "room_not_found",
          start_room: start_room,
          max_hops: max_hops,
          suggestions: fuzzy_match_room(start_room, Map.keys(nodes))
        }

      {:ok, start_node} ->
        results = [
          %{
            room: start_room,
            wings: start_node.wings,
            halls: start_node.halls,
            count: start_node.count,
            hop: 0
          }
        ]

        visited = MapSet.new([start_room])

        {visited, results} =
          bfs_traverse([{start_room, 0}], visited, results, nodes, max_hops)

        %{
          start_room: start_room,
          max_hops: max_hops,
          total_rooms: map_size(nodes),
          visited_rooms: Enum.sort(MapSet.to_list(visited)),
          results:
            Enum.sort_by(results, fn result -> {result.hop, -result.count, result.room} end)
        }
    end
  end

  @spec rank_drawers([Drawer.t()], map()) :: [
          %{drawer: Drawer.t(), score: float(), matched_on: [String.t()], metadata: map()}
        ]
  def rank_drawers(drawers, search) when is_list(drawers) and is_map(search) do
    filters = placement_filters(search)
    query_text = normalize_optional_string(Map.get(search, :text_contains))
    query_terms = tokenize(query_text)
    query_embedding = normalize_embedding(Map.get(search, :query_embedding))
    now = System.system_time(:millisecond)
    classes = Map.get(search, :classes, [])
    kinds = Map.get(search, :kinds, [])
    tags_any = Map.get(search, :tags_any, [])
    tags_all = Map.get(search, :tags_all, [])

    drawers
    |> Enum.filter(&structured_match?(&1, search, filters))
    |> Enum.map(fn drawer ->
      lexical_score = lexical_score(drawer, query_text, query_terms)
      vector_score = cosine_similarity(query_embedding, normalize_embedding(drawer.embedding))
      recency_score = recency_score(drawer.observed_at, now)
      placement_score = placement_score(drawer, filters)
      importance_score = min(drawer.importance / 10.0, 0.5)

      matched_on =
        []
        |> maybe_reason(query_text && lexical_score > 0, "text")
        |> maybe_reason(vector_score > 0, "semantic")
        |> maybe_reason(filters.wing && drawer.wing == filters.wing, "wing")
        |> maybe_reason(filters.hall && drawer.hall == filters.hall, "hall")
        |> maybe_reason(filters.room && drawer.room == filters.room, "room")
        |> maybe_reason(filters.layer && drawer.layer == filters.layer, "layer")
        |> maybe_reason(classes != [] && drawer.class in classes, "class")
        |> maybe_reason(
          kinds != [] && kind_key(drawer.kind) in Enum.map(kinds, &kind_key/1),
          "kind"
        )
        |> maybe_reason(tags_any != [] || tags_all != [], "tags")

      score = lexical_score + vector_score + recency_score + placement_score + importance_score

      %{
        drawer: drawer,
        score: Float.round(score, 6),
        matched_on: matched_on,
        metadata: %{
          wing: drawer.wing,
          hall: drawer.hall,
          room: drawer.room,
          layer: drawer.layer,
          lexical_score: Float.round(lexical_score, 6),
          vector_score: Float.round(vector_score, 6),
          recency_score: Float.round(recency_score, 6),
          placement_score: Float.round(placement_score, 6),
          importance: drawer.importance
        }
      }
    end)
    |> Enum.sort_by(fn result ->
      observed_at = result.drawer.observed_at || 0
      order = Map.get(search, :order, :desc)
      recency_sort = if order == :asc, do: observed_at, else: -observed_at
      {-result.score, recency_sort, result.drawer.id}
    end)
    |> Enum.take(Map.get(search, :limit, 20))
  end

  @spec tag_match?([String.t()], [String.t()], [String.t()]) :: boolean()
  def tag_match?(tags, tags_any, tags_all) do
    any_ok = tags_any == [] or Enum.any?(tags_any, &(&1 in tags))
    all_ok = tags_all == [] or Enum.all?(tags_all, &(&1 in tags))
    any_ok and all_ok
  end

  @spec stable_fact_id(Fact.t()) :: String.t()
  def stable_fact_id(%Fact{} = fact) do
    payload =
      [
        fact.namespace,
        fact.subject,
        fact.predicate,
        fact.object,
        fact.valid_from,
        fact.source_drawer_id
      ]
      |> :erlang.term_to_binary()

    digest =
      :crypto.hash(:sha256, payload)
      |> Base.encode16(case: :lower)

    "fact_" <> String.slice(digest, 0, 24)
  end

  defp bfs_traverse([], visited, results, _nodes, _max_hops), do: {visited, results}

  defp bfs_traverse([{current_room, depth} | rest], visited, results, nodes, max_hops) do
    if depth >= max_hops do
      bfs_traverse(rest, visited, results, nodes, max_hops)
    else
      current_node = Map.fetch!(nodes, current_room)
      current_wings = MapSet.new(current_node.wings)

      {visited, results, rest} =
        Enum.reduce(nodes, {visited, results, rest}, fn {room, node},
                                                        {visited_acc, results_acc, frontier_acc} ->
          cond do
            MapSet.member?(visited_acc, room) ->
              {visited_acc, results_acc, frontier_acc}

            MapSet.disjoint?(current_wings, MapSet.new(node.wings)) ->
              {visited_acc, results_acc, frontier_acc}

            true ->
              connected_via =
                current_node.wings
                |> Enum.filter(&(&1 in node.wings))
                |> Enum.sort()

              {
                MapSet.put(visited_acc, room),
                [
                  %{
                    room: room,
                    wings: node.wings,
                    halls: node.halls,
                    count: node.count,
                    hop: depth + 1,
                    connected_via: connected_via
                  }
                  | results_acc
                ],
                frontier_acc ++ [{room, depth + 1}]
              }
          end
        end)

      bfs_traverse(rest, visited, results, nodes, max_hops)
    end
  end

  defp placement_filters(search) do
    extensions =
      Map.get(search, :extensions, %{})
      |> normalize_map()

    mempalace =
      Map.get(extensions, :mempalace, Map.get(extensions, "mempalace", %{}))
      |> normalize_map()

    %{
      wing: normalize_optional_string(Map.get(mempalace, :wing, Map.get(mempalace, "wing"))),
      hall: normalize_optional_string(Map.get(mempalace, :hall, Map.get(mempalace, "hall"))),
      room: normalize_optional_string(Map.get(mempalace, :room, Map.get(mempalace, "room"))),
      layer: normalize_optional_string(Map.get(mempalace, :layer, Map.get(mempalace, "layer")))
    }
  end

  defp structured_match?(drawer, search, filters) do
    classes = Map.get(search, :classes, [])
    kinds = Map.get(search, :kinds, [])
    tags_any = Map.get(search, :tags_any, [])
    tags_all = Map.get(search, :tags_all, [])
    since = Map.get(search, :since)
    until = Map.get(search, :until)

    class_ok = classes == [] or drawer.class in classes
    kind_ok = kinds == [] or kind_key(drawer.kind) in Enum.map(kinds, &kind_key/1)
    tags_ok = tag_match?(drawer.tags, tags_any, tags_all)
    since_ok = is_nil(since) or drawer.observed_at >= since
    until_ok = is_nil(until) or drawer.observed_at <= until
    wing_ok = is_nil(filters.wing) or drawer.wing == filters.wing
    hall_ok = is_nil(filters.hall) or drawer.hall == filters.hall
    room_ok = is_nil(filters.room) or drawer.room == filters.room
    layer_ok = is_nil(filters.layer) or drawer.layer == filters.layer
    unexpired = is_nil(drawer.expires_at) or drawer.expires_at > System.system_time(:millisecond)

    class_ok and kind_ok and tags_ok and since_ok and until_ok and wing_ok and hall_ok and room_ok and
      layer_ok and
      unexpired
  end

  defp placement_score(drawer, filters) do
    0.0
    |> add_if(filters.wing && drawer.wing == filters.wing, 1.2)
    |> add_if(filters.hall && drawer.hall == filters.hall, 1.0)
    |> add_if(filters.room && drawer.room == filters.room, 1.0)
    |> add_if(filters.layer && drawer.layer == filters.layer, 0.6)
  end

  defp lexical_score(_drawer, nil, _terms), do: 0.0

  defp lexical_score(drawer, query_text, query_terms) do
    corpus =
      [
        drawer.text,
        extract_content_text(drawer.content),
        Enum.join(drawer.tags, " "),
        drawer.room,
        drawer.hall,
        drawer.wing
      ]
      |> Enum.filter(&is_binary/1)
      |> Enum.join(" ")
      |> String.downcase()

    phrase_bonus = if String.contains?(corpus, String.downcase(query_text)), do: 1.0, else: 0.0

    term_bonus =
      case query_terms do
        [] ->
          0.0

        values ->
          matches = Enum.count(values, &String.contains?(corpus, &1))
          matches / length(values)
      end

    phrase_bonus + term_bonus
  end

  defp extract_content_text(%{} = content) do
    content
    |> Enum.map(fn
      {_key, value} when is_binary(value) -> value
      {_key, value} when is_list(value) -> Enum.join(Enum.map(value, &to_string/1), " ")
      {_key, value} when is_map(value) -> extract_content_text(value)
      {_key, _value} -> nil
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" ")
  end

  defp extract_content_text(_value), do: ""

  defp recency_score(nil, _now), do: 0.0

  defp recency_score(observed_at, now) when is_integer(observed_at) do
    age_days = max(now - observed_at, 0) / 86_400_000
    1.0 / (1.0 + age_days)
  end

  defp cosine_similarity([], _embedding), do: 0.0
  defp cosine_similarity(_embedding, []), do: 0.0

  defp cosine_similarity(a, b) when is_list(a) and is_list(b) do
    pairs = Enum.zip(a, b)
    dot = Enum.reduce(pairs, 0.0, fn {left, right}, acc -> acc + left * right end)
    mag_a = :math.sqrt(Enum.reduce(a, 0.0, fn value, acc -> acc + value * value end))
    mag_b = :math.sqrt(Enum.reduce(b, 0.0, fn value, acc -> acc + value * value end))

    if mag_a == 0.0 or mag_b == 0.0 do
      0.0
    else
      dot / (mag_a * mag_b)
    end
  end

  defp tokenize(nil), do: []

  defp tokenize(text) do
    text
    |> String.downcase()
    |> String.split(~r/[^a-z0-9_]+/u, trim: true)
    |> Enum.uniq()
  end

  defp fuzzy_match_room(query, rooms) do
    downcased = String.downcase(query || "")

    rooms
    |> Enum.map(fn room ->
      score =
        cond do
          downcased == "" -> 0.0
          String.contains?(room, downcased) -> 1.0
          Enum.any?(String.split(downcased, "-"), &String.contains?(room, &1)) -> 0.5
          true -> 0.0
        end

      {room, score}
    end)
    |> Enum.filter(fn {_room, score} -> score > 0 end)
    |> Enum.sort_by(fn {room, score} -> {-score, room} end)
    |> Enum.take(5)
    |> Enum.map(&elem(&1, 0))
  end

  defp normalize_atom(value, _default) when is_atom(value), do: value
  defp normalize_atom(value, _default) when is_binary(value), do: String.to_atom(value)
  defp normalize_atom(_value, default), do: default

  defp normalize_kind(value) when is_atom(value), do: value
  defp normalize_kind(value) when is_binary(value), do: value
  defp normalize_kind(value), do: to_string(value)

  defp normalize_number(value, _default) when is_float(value), do: value
  defp normalize_number(value, _default) when is_integer(value), do: value / 1
  defp normalize_number(_value, default), do: default

  defp normalize_map(%{} = map), do: map
  defp normalize_map(_value), do: %{}

  defp normalize_optional_string(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_optional_string(_value), do: nil

  defp normalize_embedding(values) when is_list(values) do
    Enum.map(values, fn
      value when is_integer(value) ->
        value / 1

      value when is_float(value) ->
        value

      value ->
        try do
          String.to_float(to_string(value))
        rescue
          _ -> 0.0
        end
    end)
  end

  defp normalize_embedding(_value), do: []

  defp maybe_reason(reasons, false, _reason), do: reasons
  defp maybe_reason(reasons, nil, _reason), do: reasons
  defp maybe_reason(reasons, true, reason), do: reasons ++ [reason]

  defp add_if(score, false, _delta), do: score
  defp add_if(score, nil, _delta), do: score
  defp add_if(score, true, delta), do: score + delta

  defp kind_key(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp kind_key(kind) when is_binary(kind), do: kind
  defp kind_key(kind), do: inspect(kind)
end
