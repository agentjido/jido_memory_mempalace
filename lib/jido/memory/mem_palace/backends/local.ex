defmodule Jido.Memory.MemPalace.Backends.Local do
  @moduledoc false

  @behaviour Jido.Memory.MemPalace.Backends.Backend

  alias Jido.Memory.MemPalace.Backends.{Common, SQLSupport}
  alias Jido.Memory.MemPalace.{Drawer, Fact, WakeUpContext}
  alias Jido.Memory.MemPalace.Repo.Local, as: LocalRepo

  @impl true
  def validate_config(opts) when is_list(opts) do
    case Keyword.get(opts, :database) || Keyword.get(opts, :path) do
      path when is_binary(path) and path != "" -> :ok
      _ -> {:error, :invalid_local_backend_opts}
    end
  end

  def validate_config(_opts), do: {:error, :invalid_local_backend_opts}

  @impl true
  def put_drawer(%Drawer{} = drawer, opts) when is_list(opts) do
    with_repo(opts, fn repo ->
      with :ok <- upsert_drawer(repo, drawer),
           :ok <- sync_fts(repo, drawer.id),
           :ok <- refresh_taxonomy(repo, drawer.namespace) do
        {:ok, drawer}
      end
    end)
  end

  @impl true
  def get_drawer(namespace, id, opts)
      when is_binary(namespace) and is_binary(id) and is_list(opts) do
    with_repo(opts, fn repo ->
      case SQLSupport.query(
             repo,
             select_drawers_sql() <> " WHERE namespace = ? AND id = ? LIMIT 1",
             [namespace, id]
           ) do
        {:ok, %{rows: []}} ->
          :not_found

        {:ok, result} ->
          result
          |> Common.rows_as_maps()
          |> List.first()
          |> Common.drawer_from_row()
          |> then(&{:ok, &1})

        {:error, _reason} = error ->
          error
      end
    end)
  end

  @impl true
  def delete_drawer(namespace, id, opts)
      when is_binary(namespace) and is_binary(id) and is_list(opts) do
    with_repo(opts, fn repo ->
      with {:ok, existing} <-
             SQLSupport.query_value(
               repo,
               "SELECT COUNT(*) FROM drawers WHERE namespace = ? AND id = ?",
               [namespace, id],
               0
             ),
           :ok <-
             SQLSupport.execute(repo, "DELETE FROM drawers WHERE namespace = ? AND id = ?", [
               namespace,
               id
             ]),
           :ok <- delete_fts(repo, id),
           :ok <- refresh_taxonomy(repo, namespace) do
        {:ok, existing > 0}
      end
    end)
  end

  @impl true
  def prune_expired(namespace, opts)
      when (is_binary(namespace) or is_nil(namespace)) and is_list(opts) do
    with_repo(opts, fn repo ->
      now = SQLSupport.now_millis()

      {sql, params} =
        if namespace do
          {"DELETE FROM drawers WHERE namespace = ? AND expires_at IS NOT NULL AND expires_at <= ?",
           [namespace, now]}
        else
          {"DELETE FROM drawers WHERE expires_at IS NOT NULL AND expires_at <= ?", [now]}
        end

      with {:ok, existing} <-
             SQLSupport.query(
               repo,
               select_expired_count_sql(namespace),
               expired_count_params(namespace, now)
             ),
           :ok <- SQLSupport.execute(repo, sql, params),
           :ok <- maybe_refresh_all_taxonomy(repo, namespace) do
        count =
          existing
          |> Common.rows_as_maps()
          |> List.first()
          |> case do
            %{"count" => count} -> count
            _ -> 0
          end

        {:ok, count}
      end
    end)
  end

  @impl true
  def search(search, opts) when is_map(search) and is_list(opts) do
    namespace = Map.fetch!(search, :namespace)

    with_repo(opts, fn repo ->
      with {:ok, result} <-
             SQLSupport.query(
               repo,
               build_search_sql(search),
               build_search_params(search, namespace)
             ) do
        results =
          result
          |> Common.rows_as_maps()
          |> Enum.map(&Common.drawer_from_row/1)
          |> Common.rank_drawers(search)

        {:ok, results}
      end
    end)
  end

  @impl true
  def taxonomy(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(opts, fn repo ->
      with :ok <- refresh_taxonomy(repo, namespace),
           {:ok, result} <-
             SQLSupport.query(
               repo,
               "SELECT namespace, wing, hall, room, drawer_count FROM taxonomy_nodes WHERE namespace = ? ORDER BY wing, hall, room",
               [namespace]
             ) do
        {:ok, Common.build_taxonomy_tree(namespace, Common.rows_as_maps(result))}
      end
    end)
  end

  @impl true
  def traverse(namespace, opts) when is_binary(namespace) and is_list(opts) do
    room = normalize_optional_string(Keyword.get(opts, :room) || Keyword.get(opts, :start_room))
    max_hops = Keyword.get(opts, :max_hops, 2)

    if is_nil(room) do
      {:error, :room_required}
    else
      with_repo(drop_backend_runtime_opts(opts), fn repo ->
        with :ok <- refresh_taxonomy(repo, namespace),
             {:ok, result} <-
               SQLSupport.query(
                 repo,
                 "SELECT namespace, wing, hall, room, drawer_count FROM taxonomy_nodes WHERE namespace = ? ORDER BY wing, hall, room",
                 [namespace]
               ) do
          {:ok, Common.build_traversal(room, max_hops, Common.rows_as_maps(result))}
        end
      end)
    end
  end

  @impl true
  def graph_query(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(drop_backend_runtime_opts(opts), fn repo ->
      with {:ok, result} <-
             SQLSupport.query(
               repo,
               build_graph_query_sql(opts),
               build_graph_query_params(namespace, opts)
             ) do
        {:ok, Enum.map(Common.rows_as_maps(result), &Common.fact_from_row/1)}
      end
    end)
  end

  @impl true
  def graph_add(%Fact{} = fact, opts) when is_list(opts) do
    fact = if fact.id, do: fact, else: %{fact | id: Common.stable_fact_id(fact)}

    with_repo(opts, fn repo ->
      with :ok <- SQLSupport.execute(repo, upsert_fact_sql(), fact_params(fact)) do
        {:ok, fact}
      end
    end)
  end

  @impl true
  def graph_invalidate(namespace, attrs, opts)
      when is_binary(namespace) and is_map(attrs) and is_list(opts) do
    valid_to =
      normalize_optional_string(Map.get(attrs, :valid_to)) ||
        Date.utc_today() |> Date.to_iso8601()

    with_repo(opts, fn repo ->
      sql = """
      UPDATE facts
      SET valid_to = ?
      WHERE namespace = ?
        AND (? IS NULL OR subject = ?)
        AND (? IS NULL OR predicate = ?)
        AND (? IS NULL OR object = ?)
        AND valid_to IS NULL
      """

      params = [
        valid_to,
        namespace,
        Map.get(attrs, :subject),
        Map.get(attrs, :subject),
        Map.get(attrs, :predicate),
        Map.get(attrs, :predicate),
        Map.get(attrs, :object),
        Map.get(attrs, :object)
      ]

      with {:ok, result} <- SQLSupport.query(repo, sql, params) do
        {:ok, result.num_rows}
      end
    end)
  end

  @impl true
  def upsert_identity(namespace, text, metadata, opts)
      when is_binary(namespace) and is_binary(text) and is_map(metadata) and is_list(opts) do
    with_repo(opts, fn repo ->
      SQLSupport.execute(repo, upsert_identity_sql(), [
        namespace,
        text,
        Common.json_encode(metadata),
        SQLSupport.now_millis()
      ])
    end)
  end

  @impl true
  def fetch_identity(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(opts, fn repo ->
      case SQLSupport.query(
             repo,
             "SELECT namespace, identity_text, metadata_json FROM identity_records WHERE namespace = ? LIMIT 1",
             [namespace]
           ) do
        {:ok, %{rows: []}} ->
          {:ok, nil}

        {:ok, result} ->
          row = result |> Common.rows_as_maps() |> List.first()

          {:ok,
           %{
             "namespace" => row["namespace"],
             "text" => row["identity_text"],
             "metadata" => Common.json_decode(row["metadata_json"], %{})
           }}

        {:error, _reason} = error ->
          error
      end
    end)
  end

  @impl true
  def upsert_registry(namespace, registry, opts)
      when is_binary(namespace) and is_map(registry) and is_list(opts) do
    with_repo(opts, fn repo ->
      SQLSupport.execute(repo, upsert_registry_sql(), [
        namespace,
        Common.json_encode(registry),
        SQLSupport.now_millis()
      ])
    end)
  end

  @impl true
  def fetch_registry(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(opts, fn repo ->
      case SQLSupport.query(
             repo,
             "SELECT registry_json FROM aaak_registries WHERE namespace = ? LIMIT 1",
             [namespace]
           ) do
        {:ok, %{rows: []}} ->
          {:ok, nil}

        {:ok, result} ->
          row = result |> Common.rows_as_maps() |> List.first()
          {:ok, Common.json_decode(row["registry_json"], %{})}

        {:error, _reason} = error ->
          error
      end
    end)
  end

  @impl true
  def upsert_wake_up_snapshot(%WakeUpContext{} = context, opts) when is_list(opts) do
    with_repo(opts, fn repo ->
      SQLSupport.execute(repo, upsert_wake_up_sql(), [
        context.namespace,
        context.identity,
        context.essential_story,
        Common.json_encode(%{"text" => context.on_demand}),
        context.deep_search,
        context.aaak,
        Common.json_encode(context.metadata),
        SQLSupport.now_millis()
      ])
    end)
  end

  @impl true
  def fetch_wake_up_snapshot(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(opts, fn repo ->
      case SQLSupport.query(
             repo,
             """
             SELECT namespace, identity_text, essential_story, on_demand_json, deep_search_text, aaak_text, metadata_json
             FROM wake_up_snapshots
             WHERE namespace = ?
             LIMIT 1
             """,
             [namespace]
           ) do
        {:ok, %{rows: []}} ->
          {:ok, nil}

        {:ok, result} ->
          row = result |> Common.rows_as_maps() |> List.first()
          {:ok, Common.wake_up_from_row(row)}

        {:error, _reason} = error ->
          error
      end
    end)
  end

  @impl true
  def consolidate(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(opts, fn repo ->
      now = SQLSupport.now_millis()

      with {:ok, expired} <-
             SQLSupport.query(
               repo,
               "SELECT COUNT(*) AS count FROM drawers WHERE namespace = ? AND expires_at IS NOT NULL AND expires_at <= ?",
               [namespace, now]
             ),
           :ok <-
             SQLSupport.execute(
               repo,
               "DELETE FROM drawers WHERE namespace = ? AND expires_at IS NOT NULL AND expires_at <= ?",
               [namespace, now]
             ),
           :ok <- refresh_taxonomy(repo, namespace) do
        pruned =
          expired
          |> Common.rows_as_maps()
          |> List.first()
          |> case do
            %{"count" => count} -> count
            _ -> 0
          end

        {:ok, pruned}
      end
    end)
  end

  defp with_repo(opts, fun) do
    SQLSupport.with_repo(LocalRepo, runtime_repo_opts(opts), fn repo ->
      with :ok <- ensure_schema(repo) do
        fun.(repo)
      end
    end)
  end

  defp runtime_repo_opts(opts) do
    opts
    |> drop_backend_runtime_opts()
    |> Keyword.put_new(:database, Path.join(System.tmp_dir!(), "jido_memory_mempalace.sqlite3"))
  end

  defp drop_backend_runtime_opts(opts) do
    Keyword.drop(opts, [
      :room,
      :start_room,
      :max_hops,
      :subject,
      :predicate,
      :object,
      :as_of,
      :limit
    ])
  end

  defp ensure_schema(repo) do
    statements = [
      """
      CREATE TABLE IF NOT EXISTS drawers (
        id TEXT PRIMARY KEY,
        namespace TEXT NOT NULL,
        wing TEXT NOT NULL,
        hall TEXT NOT NULL,
        room TEXT NOT NULL,
        layer TEXT,
        text TEXT,
        content_json TEXT NOT NULL,
        source_file TEXT,
        source_kind TEXT,
        record_class TEXT NOT NULL,
        record_kind TEXT NOT NULL,
        tags_json TEXT NOT NULL,
        record_source TEXT,
        observed_at INTEGER NOT NULL,
        expires_at INTEGER,
        importance REAL NOT NULL DEFAULT 1.0,
        metadata_json TEXT NOT NULL,
        embedding_json TEXT NOT NULL
      )
      """,
      "CREATE INDEX IF NOT EXISTS idx_drawers_namespace ON drawers(namespace)",
      "CREATE INDEX IF NOT EXISTS idx_drawers_hall ON drawers(namespace, hall)",
      "CREATE INDEX IF NOT EXISTS idx_drawers_room ON drawers(namespace, room)",
      "CREATE INDEX IF NOT EXISTS idx_drawers_wing ON drawers(namespace, wing)",
      "CREATE INDEX IF NOT EXISTS idx_drawers_observed ON drawers(namespace, observed_at)",
      "CREATE INDEX IF NOT EXISTS idx_drawers_expiry ON drawers(namespace, expires_at)",
      """
      CREATE TABLE IF NOT EXISTS facts (
        id TEXT PRIMARY KEY,
        namespace TEXT NOT NULL,
        wing TEXT,
        subject TEXT NOT NULL,
        predicate TEXT NOT NULL,
        object TEXT NOT NULL,
        valid_from TEXT,
        valid_to TEXT,
        confidence REAL NOT NULL DEFAULT 1.0,
        source_drawer_id TEXT,
        metadata_json TEXT NOT NULL
      )
      """,
      "CREATE INDEX IF NOT EXISTS idx_facts_namespace_subject ON facts(namespace, subject)",
      "CREATE INDEX IF NOT EXISTS idx_facts_namespace_predicate ON facts(namespace, predicate)",
      "CREATE INDEX IF NOT EXISTS idx_facts_namespace_object ON facts(namespace, object)",
      """
      CREATE TABLE IF NOT EXISTS identity_records (
        namespace TEXT PRIMARY KEY,
        identity_text TEXT NOT NULL,
        metadata_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS aaak_registries (
        namespace TEXT PRIMARY KEY,
        registry_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS wake_up_snapshots (
        namespace TEXT PRIMARY KEY,
        identity_text TEXT NOT NULL,
        essential_story TEXT NOT NULL,
        on_demand_json TEXT NOT NULL,
        deep_search_text TEXT NOT NULL,
        aaak_text TEXT,
        metadata_json TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS taxonomy_nodes (
        namespace TEXT NOT NULL,
        wing TEXT NOT NULL,
        hall TEXT NOT NULL,
        room TEXT NOT NULL,
        drawer_count INTEGER NOT NULL,
        PRIMARY KEY(namespace, wing, hall, room)
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS taxonomy_tunnels (
        namespace TEXT NOT NULL,
        room TEXT NOT NULL,
        wing_a TEXT NOT NULL,
        wing_b TEXT NOT NULL,
        connection_count INTEGER NOT NULL,
        PRIMARY KEY(namespace, room, wing_a, wing_b)
      )
      """
    ]

    with :ok <- SQLSupport.execute_many(repo, statements),
         :ok <- ensure_fts(repo) do
      :ok
    end
  end

  defp ensure_fts(repo) do
    case SQLSupport.execute(
           repo,
           """
           CREATE VIRTUAL TABLE IF NOT EXISTS drawers_fts
           USING fts5(id, namespace, wing, hall, room, text)
           """,
           []
         ) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp upsert_drawer(repo, %Drawer{} = drawer) do
    SQLSupport.execute(repo, upsert_drawer_sql(), drawer_params(drawer))
  end

  defp sync_fts(repo, id) do
    _ = SQLSupport.execute(repo, "DELETE FROM drawers_fts WHERE id = ?", [id])

    case SQLSupport.execute(
           repo,
           """
           INSERT INTO drawers_fts(rowid, id, namespace, wing, hall, room, text)
           SELECT rowid, id, namespace, wing, hall, room, COALESCE(text, '')
           FROM drawers
           WHERE id = ?
           """,
           [id]
         ) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp delete_fts(repo, id) do
    case SQLSupport.execute(repo, "DELETE FROM drawers_fts WHERE id = ?", [id]) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp refresh_taxonomy(repo, namespace) do
    with :ok <-
           SQLSupport.execute(repo, "DELETE FROM taxonomy_nodes WHERE namespace = ?", [namespace]),
         :ok <-
           SQLSupport.execute(
             repo,
             """
             INSERT INTO taxonomy_nodes(namespace, wing, hall, room, drawer_count)
             SELECT namespace, wing, hall, room, COUNT(*)
             FROM drawers
             WHERE namespace = ?
             GROUP BY namespace, wing, hall, room
             """,
             [namespace]
           ),
         :ok <-
           SQLSupport.execute(repo, "DELETE FROM taxonomy_tunnels WHERE namespace = ?", [
             namespace
           ]),
         {:ok, result} <-
           SQLSupport.query(
             repo,
             "SELECT namespace, wing, hall, room, drawer_count FROM taxonomy_nodes WHERE namespace = ?",
             [namespace]
           ) do
      tunnels = Common.build_tunnels(Common.rows_as_maps(result), namespace)

      Enum.reduce_while(tunnels, :ok, fn tunnel, :ok ->
        case SQLSupport.execute(
               repo,
               """
               INSERT INTO taxonomy_tunnels(namespace, room, wing_a, wing_b, connection_count)
               VALUES (?, ?, ?, ?, ?)
               ON CONFLICT(namespace, room, wing_a, wing_b)
               DO UPDATE SET connection_count = excluded.connection_count
               """,
               [namespace, tunnel.room, tunnel.wing_a, tunnel.wing_b, tunnel.connection_count]
             ) do
          :ok -> {:cont, :ok}
          {:error, _reason} = error -> {:halt, error}
        end
      end)
    end
  end

  defp maybe_refresh_all_taxonomy(repo, nil) do
    with {:ok, result} <- SQLSupport.query(repo, "SELECT DISTINCT namespace FROM drawers", []) do
      result
      |> Common.rows_as_maps()
      |> Enum.map(& &1["namespace"])
      |> Enum.reduce_while(:ok, fn namespace, :ok ->
        case refresh_taxonomy(repo, namespace) do
          :ok -> {:cont, :ok}
          {:error, _reason} = error -> {:halt, error}
        end
      end)
    end
  end

  defp maybe_refresh_all_taxonomy(repo, namespace), do: refresh_taxonomy(repo, namespace)

  defp build_search_sql(search) do
    filters = extension_filters(search)

    base =
      [
        select_drawers_sql(),
        " WHERE namespace = ?",
        if(Map.get(search, :classes, []) == [],
          do: "",
          else: " AND record_class IN (" <> placeholders(length(Map.get(search, :classes))) <> ")"
        ),
        if(Map.get(search, :kinds, []) == [],
          do: "",
          else: " AND record_kind IN (" <> placeholders(length(Map.get(search, :kinds))) <> ")"
        ),
        if(filters.wing, do: " AND wing = ?", else: ""),
        if(filters.hall, do: " AND hall = ?", else: ""),
        if(filters.room, do: " AND room = ?", else: ""),
        if(filters.layer, do: " AND layer = ?", else: ""),
        if(Map.get(search, :since), do: " AND observed_at >= ?", else: ""),
        if(Map.get(search, :until), do: " AND observed_at <= ?", else: ""),
        " ORDER BY observed_at DESC LIMIT ?"
      ]

    IO.iodata_to_binary(base)
  end

  defp build_search_params(search, namespace) do
    filters = extension_filters(search)
    classes = Enum.map(Map.get(search, :classes, []), &to_string/1)
    kinds = Enum.map(Map.get(search, :kinds, []), &kind_key/1)
    limit = max(Map.get(search, :limit, 20) * 20, 200)

    [namespace]
    |> Kernel.++(classes)
    |> Kernel.++(kinds)
    |> maybe_append(filters.wing)
    |> maybe_append(filters.hall)
    |> maybe_append(filters.room)
    |> maybe_append(filters.layer)
    |> maybe_append(Map.get(search, :since))
    |> maybe_append(Map.get(search, :until))
    |> Kernel.++([limit])
  end

  defp build_graph_query_sql(opts) do
    limit = Keyword.get(opts, :limit, 200)

    [
      """
      SELECT id, namespace, wing, subject, predicate, object, valid_from, valid_to, confidence, source_drawer_id, metadata_json
      FROM facts
      WHERE namespace = ?
        AND (? IS NULL OR subject = ?)
        AND (? IS NULL OR predicate = ?)
        AND (? IS NULL OR object = ?)
      """,
      if(Keyword.get(opts, :as_of),
        do:
          " AND (valid_from IS NULL OR valid_from <= ?) AND (valid_to IS NULL OR valid_to >= ?)",
        else: ""
      ),
      " ORDER BY COALESCE(valid_from, '9999-12-31') DESC, id LIMIT ",
      Integer.to_string(limit)
    ]
    |> IO.iodata_to_binary()
  end

  defp build_graph_query_params(namespace, opts) do
    params = [
      namespace,
      Keyword.get(opts, :subject),
      Keyword.get(opts, :subject),
      Keyword.get(opts, :predicate),
      Keyword.get(opts, :predicate),
      Keyword.get(opts, :object),
      Keyword.get(opts, :object)
    ]

    if Keyword.get(opts, :as_of) do
      params ++ [Keyword.get(opts, :as_of), Keyword.get(opts, :as_of)]
    else
      params
    end
  end

  defp select_drawers_sql do
    """
    SELECT id, namespace, wing, hall, room, layer, text, content_json, source_file, source_kind,
           record_class, record_kind, tags_json, record_source, observed_at, expires_at,
           importance, metadata_json, embedding_json
    FROM drawers
    """
  end

  defp select_expired_count_sql(nil),
    do: "SELECT COUNT(*) AS count FROM drawers WHERE expires_at IS NOT NULL AND expires_at <= ?"

  defp select_expired_count_sql(_namespace),
    do:
      "SELECT COUNT(*) AS count FROM drawers WHERE namespace = ? AND expires_at IS NOT NULL AND expires_at <= ?"

  defp expired_count_params(nil, now), do: [now]
  defp expired_count_params(namespace, now), do: [namespace, now]

  defp upsert_drawer_sql do
    """
    INSERT INTO drawers(
      id, namespace, wing, hall, room, layer, text, content_json, source_file, source_kind,
      record_class, record_kind, tags_json, record_source, observed_at, expires_at,
      importance, metadata_json, embedding_json
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(id)
    DO UPDATE SET
      namespace = excluded.namespace,
      wing = excluded.wing,
      hall = excluded.hall,
      room = excluded.room,
      layer = excluded.layer,
      text = excluded.text,
      content_json = excluded.content_json,
      source_file = excluded.source_file,
      source_kind = excluded.source_kind,
      record_class = excluded.record_class,
      record_kind = excluded.record_kind,
      tags_json = excluded.tags_json,
      record_source = excluded.record_source,
      observed_at = excluded.observed_at,
      expires_at = excluded.expires_at,
      importance = excluded.importance,
      metadata_json = excluded.metadata_json,
      embedding_json = excluded.embedding_json
    """
  end

  defp upsert_fact_sql do
    """
    INSERT INTO facts(
      id, namespace, wing, subject, predicate, object, valid_from, valid_to,
      confidence, source_drawer_id, metadata_json
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(id)
    DO UPDATE SET
      namespace = excluded.namespace,
      wing = excluded.wing,
      subject = excluded.subject,
      predicate = excluded.predicate,
      object = excluded.object,
      valid_from = excluded.valid_from,
      valid_to = excluded.valid_to,
      confidence = excluded.confidence,
      source_drawer_id = excluded.source_drawer_id,
      metadata_json = excluded.metadata_json
    """
  end

  defp upsert_identity_sql do
    """
    INSERT INTO identity_records(namespace, identity_text, metadata_json, updated_at)
    VALUES (?, ?, ?, ?)
    ON CONFLICT(namespace)
    DO UPDATE SET
      identity_text = excluded.identity_text,
      metadata_json = excluded.metadata_json,
      updated_at = excluded.updated_at
    """
  end

  defp upsert_registry_sql do
    """
    INSERT INTO aaak_registries(namespace, registry_json, updated_at)
    VALUES (?, ?, ?)
    ON CONFLICT(namespace)
    DO UPDATE SET
      registry_json = excluded.registry_json,
      updated_at = excluded.updated_at
    """
  end

  defp upsert_wake_up_sql do
    """
    INSERT INTO wake_up_snapshots(
      namespace, identity_text, essential_story, on_demand_json, deep_search_text,
      aaak_text, metadata_json, updated_at
    )
    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(namespace)
    DO UPDATE SET
      identity_text = excluded.identity_text,
      essential_story = excluded.essential_story,
      on_demand_json = excluded.on_demand_json,
      deep_search_text = excluded.deep_search_text,
      aaak_text = excluded.aaak_text,
      metadata_json = excluded.metadata_json,
      updated_at = excluded.updated_at
    """
  end

  defp drawer_params(drawer) do
    [
      drawer.id,
      drawer.namespace,
      drawer.wing,
      drawer.hall,
      drawer.room,
      drawer.layer,
      drawer.text,
      Common.json_encode(drawer.content),
      drawer.source_file,
      drawer.source_kind,
      to_string(drawer.class),
      kind_key(drawer.kind),
      Common.json_encode(drawer.tags),
      drawer.source,
      drawer.observed_at,
      drawer.expires_at,
      drawer.importance,
      Common.json_encode(drawer.metadata),
      Common.json_encode(drawer.embedding)
    ]
  end

  defp fact_params(fact) do
    [
      fact.id,
      fact.namespace,
      fact.wing,
      fact.subject,
      fact.predicate,
      fact.object,
      fact.valid_from,
      fact.valid_to,
      fact.confidence,
      fact.source_drawer_id,
      Common.json_encode(fact.metadata)
    ]
  end

  defp extension_filters(search) do
    mempalace =
      search
      |> Map.get(:extensions, %{})
      |> Map.get("mempalace", Map.get(Map.get(search, :extensions, %{}), :mempalace, %{}))

    %{
      wing: normalize_optional_string(Map.get(mempalace, "wing", Map.get(mempalace, :wing))),
      hall: normalize_optional_string(Map.get(mempalace, "hall", Map.get(mempalace, :hall))),
      room: normalize_optional_string(Map.get(mempalace, "room", Map.get(mempalace, :room))),
      layer: normalize_optional_string(Map.get(mempalace, "layer", Map.get(mempalace, :layer)))
    }
  end

  defp placeholders(count), do: Enum.map_join(1..count, ",", fn _ -> "?" end)

  defp maybe_append(params, nil), do: params
  defp maybe_append(params, value), do: params ++ [value]

  defp normalize_optional_string(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_optional_string(_value), do: nil

  defp kind_key(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp kind_key(kind) when is_binary(kind), do: kind
  defp kind_key(kind), do: inspect(kind)
end
