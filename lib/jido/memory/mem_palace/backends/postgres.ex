defmodule Jido.Memory.MemPalace.Backends.Postgres do
  @moduledoc false

  @behaviour Jido.Memory.MemPalace.Backends.Backend

  alias Jido.Memory.MemPalace.Backends.{Common, SQLSupport}
  alias Jido.Memory.MemPalace.{Drawer, Fact, WakeUpContext}
  alias Jido.Memory.MemPalace.Repo.Postgres, as: PostgresRepo

  @impl true
  def validate_config(opts) when is_list(opts) do
    cond do
      is_binary(Keyword.get(opts, :url)) -> :ok
      is_binary(Keyword.get(opts, :database)) -> :ok
      true -> {:error, :invalid_postgres_backend_opts}
    end
  end

  def validate_config(_opts), do: {:error, :invalid_postgres_backend_opts}

  @impl true
  def put_drawer(%Drawer{} = drawer, opts) when is_list(opts) do
    with_repo(opts, fn repo ->
      with :ok <- upsert_drawer(repo, drawer),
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
             select_drawers_sql() <> " WHERE namespace = $1 AND id = $2 LIMIT 1",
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
               "SELECT COUNT(*) FROM drawers WHERE namespace = $1 AND id = $2",
               [namespace, id],
               0
             ),
           :ok <-
             SQLSupport.execute(repo, "DELETE FROM drawers WHERE namespace = $1 AND id = $2", [
               namespace,
               id
             ]),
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

      {count_sql, count_params, delete_sql, delete_params} =
        if namespace do
          {
            "SELECT COUNT(*) AS count FROM drawers WHERE namespace = $1 AND expires_at IS NOT NULL AND expires_at <= $2",
            [namespace, now],
            "DELETE FROM drawers WHERE namespace = $1 AND expires_at IS NOT NULL AND expires_at <= $2",
            [namespace, now]
          }
        else
          {
            "SELECT COUNT(*) AS count FROM drawers WHERE expires_at IS NOT NULL AND expires_at <= $1",
            [now],
            "DELETE FROM drawers WHERE expires_at IS NOT NULL AND expires_at <= $1",
            [now]
          }
        end

      with {:ok, result} <- SQLSupport.query(repo, count_sql, count_params),
           :ok <- SQLSupport.execute(repo, delete_sql, delete_params),
           :ok <- maybe_refresh_all_taxonomy(repo, namespace) do
        count =
          result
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
      {sql, params} = build_search_query(search, namespace)

      with {:ok, result} <- SQLSupport.query(repo, sql, params) do
        {:ok,
         result
         |> Common.rows_as_maps()
         |> Enum.map(&Common.drawer_from_row/1)
         |> Common.rank_drawers(search)}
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
               "SELECT namespace, wing, hall, room, drawer_count FROM taxonomy_nodes WHERE namespace = $1 ORDER BY wing, hall, room",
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
      with_repo(drop_runtime_opts(opts), fn repo ->
        with :ok <- refresh_taxonomy(repo, namespace),
             {:ok, result} <-
               SQLSupport.query(
                 repo,
                 "SELECT namespace, wing, hall, room, drawer_count FROM taxonomy_nodes WHERE namespace = $1 ORDER BY wing, hall, room",
                 [namespace]
               ) do
          {:ok, Common.build_traversal(room, max_hops, Common.rows_as_maps(result))}
        end
      end)
    end
  end

  @impl true
  def graph_query(namespace, opts) when is_binary(namespace) and is_list(opts) do
    with_repo(drop_runtime_opts(opts), fn repo ->
      {sql, params} = build_graph_query(namespace, opts)

      with {:ok, result} <- SQLSupport.query(repo, sql, params) do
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
      SET valid_to = $1
      WHERE namespace = $2
        AND ($3::text IS NULL OR subject = $4)
        AND ($5::text IS NULL OR predicate = $6)
        AND ($7::text IS NULL OR object = $8)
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
             "SELECT namespace, identity_text, metadata_json FROM identity_records WHERE namespace = $1 LIMIT 1",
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
             "SELECT registry_json FROM aaak_registries WHERE namespace = $1 LIMIT 1",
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
             WHERE namespace = $1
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

      with {:ok, result} <-
             SQLSupport.query(
               repo,
               "SELECT COUNT(*) AS count FROM drawers WHERE namespace = $1 AND expires_at IS NOT NULL AND expires_at <= $2",
               [namespace, now]
             ),
           :ok <-
             SQLSupport.execute(
               repo,
               "DELETE FROM drawers WHERE namespace = $1 AND expires_at IS NOT NULL AND expires_at <= $2",
               [namespace, now]
             ),
           :ok <- refresh_taxonomy(repo, namespace) do
        pruned =
          result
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
    SQLSupport.with_repo(PostgresRepo, runtime_repo_opts(opts), fn repo ->
      with :ok <- ensure_schema(repo) do
        fun.(repo)
      end
    end)
  end

  defp runtime_repo_opts(opts), do: drop_runtime_opts(opts)

  defp drop_runtime_opts(opts) do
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
    base = [
      """
      CREATE TABLE IF NOT EXISTS drawers (
        id text PRIMARY KEY,
        namespace text NOT NULL,
        wing text NOT NULL,
        hall text NOT NULL,
        room text NOT NULL,
        layer text,
        text text,
        content_json jsonb NOT NULL DEFAULT '{}'::jsonb,
        source_file text,
        source_kind text,
        record_class text NOT NULL,
        record_kind text NOT NULL,
        tags_json jsonb NOT NULL DEFAULT '[]'::jsonb,
        record_source text,
        observed_at bigint NOT NULL,
        expires_at bigint,
        importance double precision NOT NULL DEFAULT 1.0,
        metadata_json jsonb NOT NULL DEFAULT '{}'::jsonb,
        embedding_json jsonb NOT NULL DEFAULT '[]'::jsonb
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
        id text PRIMARY KEY,
        namespace text NOT NULL,
        wing text,
        subject text NOT NULL,
        predicate text NOT NULL,
        object text NOT NULL,
        valid_from text,
        valid_to text,
        confidence double precision NOT NULL DEFAULT 1.0,
        source_drawer_id text,
        metadata_json jsonb NOT NULL DEFAULT '{}'::jsonb
      )
      """,
      "CREATE INDEX IF NOT EXISTS idx_facts_namespace_subject ON facts(namespace, subject)",
      "CREATE INDEX IF NOT EXISTS idx_facts_namespace_predicate ON facts(namespace, predicate)",
      "CREATE INDEX IF NOT EXISTS idx_facts_namespace_object ON facts(namespace, object)",
      """
      CREATE TABLE IF NOT EXISTS identity_records (
        namespace text PRIMARY KEY,
        identity_text text NOT NULL,
        metadata_json jsonb NOT NULL DEFAULT '{}'::jsonb,
        updated_at bigint NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS aaak_registries (
        namespace text PRIMARY KEY,
        registry_json jsonb NOT NULL DEFAULT '{}'::jsonb,
        updated_at bigint NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS wake_up_snapshots (
        namespace text PRIMARY KEY,
        identity_text text NOT NULL,
        essential_story text NOT NULL,
        on_demand_json jsonb NOT NULL DEFAULT '{}'::jsonb,
        deep_search_text text NOT NULL,
        aaak_text text,
        metadata_json jsonb NOT NULL DEFAULT '{}'::jsonb,
        updated_at bigint NOT NULL
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS taxonomy_nodes (
        namespace text NOT NULL,
        wing text NOT NULL,
        hall text NOT NULL,
        room text NOT NULL,
        drawer_count integer NOT NULL,
        PRIMARY KEY(namespace, wing, hall, room)
      )
      """,
      """
      CREATE TABLE IF NOT EXISTS taxonomy_tunnels (
        namespace text NOT NULL,
        room text NOT NULL,
        wing_a text NOT NULL,
        wing_b text NOT NULL,
        connection_count integer NOT NULL,
        PRIMARY KEY(namespace, room, wing_a, wing_b)
      )
      """
    ]

    with :ok <- maybe_enable_vector(repo),
         :ok <- SQLSupport.execute_many(repo, base) do
      maybe_add_vector_column(repo)
    end
  end

  defp maybe_enable_vector(repo) do
    case SQLSupport.execute(repo, "CREATE EXTENSION IF NOT EXISTS vector", []) do
      :ok -> :ok
      {:error, _reason} -> :ok
    end
  end

  defp maybe_add_vector_column(repo) do
    case vector_enabled?(repo) do
      true ->
        case SQLSupport.execute(
               repo,
               "ALTER TABLE drawers ADD COLUMN IF NOT EXISTS embedding_vector vector",
               []
             ) do
          :ok -> :ok
          {:error, _reason} -> :ok
        end

      false ->
        :ok
    end
  end

  defp vector_enabled?(repo) do
    case SQLSupport.query_value(
           repo,
           "SELECT EXISTS(SELECT 1 FROM pg_extension WHERE extname = 'vector')",
           [],
           false
         ) do
      {:ok, true} -> true
      {:ok, _value} -> false
      {:error, _reason} -> false
    end
  end

  defp upsert_drawer(repo, %Drawer{} = drawer) do
    if vector_enabled?(repo) do
      SQLSupport.execute(repo, upsert_drawer_sql_with_vector(), drawer_params(drawer, true))
    else
      SQLSupport.execute(repo, upsert_drawer_sql(), drawer_params(drawer, false))
    end
  end

  defp refresh_taxonomy(repo, namespace) do
    with :ok <-
           SQLSupport.execute(repo, "DELETE FROM taxonomy_nodes WHERE namespace = $1", [namespace]),
         :ok <-
           SQLSupport.execute(
             repo,
             """
             INSERT INTO taxonomy_nodes(namespace, wing, hall, room, drawer_count)
             SELECT namespace, wing, hall, room, COUNT(*)
             FROM drawers
             WHERE namespace = $1
             GROUP BY namespace, wing, hall, room
             """,
             [namespace]
           ),
         :ok <-
           SQLSupport.execute(repo, "DELETE FROM taxonomy_tunnels WHERE namespace = $1", [
             namespace
           ]),
         {:ok, result} <-
           SQLSupport.query(
             repo,
             "SELECT namespace, wing, hall, room, drawer_count FROM taxonomy_nodes WHERE namespace = $1",
             [namespace]
           ) do
      Common.build_tunnels(Common.rows_as_maps(result), namespace)
      |> Enum.reduce_while(:ok, fn tunnel, :ok ->
        case SQLSupport.execute(
               repo,
               """
               INSERT INTO taxonomy_tunnels(namespace, room, wing_a, wing_b, connection_count)
               VALUES ($1, $2, $3, $4, $5)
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

  defp build_search_query(search, namespace) do
    filters = extension_filters(search)
    limit = max(Map.get(search, :limit, 20) * 20, 200)

    {clauses, params, index} =
      {["namespace = $1"], [namespace], 2}
      |> add_clause_if(filters.wing, &"wing = $#{&1}")
      |> add_clause_if(filters.hall, &"hall = $#{&1}")
      |> add_clause_if(filters.room, &"room = $#{&1}")
      |> add_clause_if(filters.layer, &"layer = $#{&1}")
      |> add_clause_if(Map.get(search, :since), &"observed_at >= $#{&1}")
      |> add_clause_if(Map.get(search, :until), &"observed_at <= $#{&1}")

    sql =
      [
        select_drawers_sql(),
        " WHERE ",
        Enum.join(clauses, " AND "),
        " ORDER BY observed_at DESC LIMIT $",
        Integer.to_string(index)
      ]
      |> IO.iodata_to_binary()

    {sql, params ++ [limit]}
  end

  defp build_graph_query(namespace, opts) do
    as_of = Keyword.get(opts, :as_of)
    limit = Keyword.get(opts, :limit, 200)

    sql =
      [
        """
        SELECT id, namespace, wing, subject, predicate, object, valid_from, valid_to, confidence, source_drawer_id, metadata_json
        FROM facts
        WHERE namespace = $1
          AND ($2::text IS NULL OR subject = $3)
          AND ($4::text IS NULL OR predicate = $5)
          AND ($6::text IS NULL OR object = $7)
        """,
        if(as_of,
          do:
            " AND (valid_from IS NULL OR valid_from <= $8) AND (valid_to IS NULL OR valid_to >= $9)",
          else: ""
        ),
        " ORDER BY COALESCE(valid_from, '9999-12-31') DESC, id LIMIT ",
        Integer.to_string(limit)
      ]
      |> IO.iodata_to_binary()

    params = [
      namespace,
      Keyword.get(opts, :subject),
      Keyword.get(opts, :subject),
      Keyword.get(opts, :predicate),
      Keyword.get(opts, :predicate),
      Keyword.get(opts, :object),
      Keyword.get(opts, :object)
    ]

    params =
      if as_of do
        params ++ [as_of, as_of]
      else
        params
      end

    {sql, params}
  end

  defp select_drawers_sql do
    """
    SELECT id, namespace, wing, hall, room, layer, text, content_json, source_file, source_kind,
           record_class, record_kind, tags_json, record_source, observed_at, expires_at,
           importance, metadata_json, embedding_json
    FROM drawers
    """
  end

  defp upsert_drawer_sql do
    """
    INSERT INTO drawers(
      id, namespace, wing, hall, room, layer, text, content_json, source_file, source_kind,
      record_class, record_kind, tags_json, record_source, observed_at, expires_at,
      importance, metadata_json, embedding_json
    )
    VALUES ($1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9, $10, $11, $12, $13::jsonb, $14, $15, $16, $17, $18::jsonb, $19::jsonb)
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

  defp upsert_drawer_sql_with_vector do
    """
    INSERT INTO drawers(
      id, namespace, wing, hall, room, layer, text, content_json, source_file, source_kind,
      record_class, record_kind, tags_json, record_source, observed_at, expires_at,
      importance, metadata_json, embedding_json, embedding_vector
    )
    VALUES ($1, $2, $3, $4, $5, $6, $7, $8::jsonb, $9, $10, $11, $12, $13::jsonb, $14, $15, $16, $17, $18::jsonb, $19::jsonb, $20::vector)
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
      embedding_json = excluded.embedding_json,
      embedding_vector = excluded.embedding_vector
    """
  end

  defp upsert_fact_sql do
    """
    INSERT INTO facts(
      id, namespace, wing, subject, predicate, object, valid_from, valid_to,
      confidence, source_drawer_id, metadata_json
    )
    VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11::jsonb)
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
    VALUES ($1, $2, $3::jsonb, $4)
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
    VALUES ($1, $2::jsonb, $3)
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
    VALUES ($1, $2, $3, $4::jsonb, $5, $6, $7::jsonb, $8)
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

  defp drawer_params(drawer, include_vector?) do
    base = [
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

    if include_vector? do
      base ++ [Common.vector_literal(drawer.embedding)]
    else
      base
    end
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
    extensions = Map.get(search, :extensions, %{})
    mempalace = Map.get(extensions, "mempalace", Map.get(extensions, :mempalace, %{}))

    %{
      wing: normalize_optional_string(Map.get(mempalace, "wing", Map.get(mempalace, :wing))),
      hall: normalize_optional_string(Map.get(mempalace, "hall", Map.get(mempalace, :hall))),
      room: normalize_optional_string(Map.get(mempalace, "room", Map.get(mempalace, :room))),
      layer: normalize_optional_string(Map.get(mempalace, "layer", Map.get(mempalace, :layer)))
    }
  end

  defp add_clause_if({clauses, params, index}, nil, _builder), do: {clauses, params, index}

  defp add_clause_if({clauses, params, index}, value, builder) do
    {clauses ++ [builder.(index)], params ++ [value], index + 1}
  end

  defp normalize_optional_string(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp normalize_optional_string(_value), do: nil

  defp kind_key(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp kind_key(kind) when is_binary(kind), do: kind
  defp kind_key(kind), do: inspect(kind)
end
