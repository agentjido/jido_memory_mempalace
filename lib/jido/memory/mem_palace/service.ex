defmodule Jido.Memory.MemPalace.Service do
  @moduledoc false

  alias Jido.Memory.{
    CapabilitySet,
    ConsolidationResult,
    Explanation,
    Helpers,
    Hit,
    IngestRequest,
    IngestResult,
    ProviderInfo,
    Query,
    Record,
    RetrieveResult,
    Scope
  }

  alias Jido.Memory.MemPalace.{
    AAAK,
    Config,
    Drawer,
    Fact,
    TaxonomyTree,
    WakeUpContext
  }

  alias Jido.Memory.MemPalace.Import.{Conversations, Project}

  @capabilities [
    :remember,
    :get,
    :retrieve,
    :forget,
    :prune,
    :ingest,
    :explain_retrieval,
    :consolidate,
    :taxonomy,
    :graph,
    :wake_up
  ]

  @default_namespace "agent:mempalace"

  @spec validate_config(keyword()) :: :ok | {:error, term()}
  def validate_config(opts) when is_list(opts) do
    with {:ok, config} <- normalize_config(opts),
         :ok <- config.backend.validate_config(config.backend_opts) do
      :ok
    end
  end

  def validate_config(_opts), do: {:error, :invalid_provider_opts}

  @spec capabilities(module(), keyword()) :: {:ok, CapabilitySet.t()} | {:error, term()}
  def capabilities(provider, opts) when is_atom(provider) and is_list(opts) do
    with {:ok, config} <- normalize_config(opts) do
      {:ok,
       CapabilitySet.new!(%{
         provider: provider,
         capabilities: @capabilities,
         metadata: %{
           backend: backend_name(config.backend),
           embedder: inspect(config.embedder)
         }
       })}
    end
  end

  @spec info(module(), keyword()) :: {:ok, ProviderInfo.t()} | {:error, term()}
  def info(provider, opts) when is_atom(provider) and is_list(opts) do
    with {:ok, config} <- normalize_config(opts) do
      {:ok,
       ProviderInfo.new!(%{
         name: "mempalace",
         provider: provider,
         version: version(),
         description:
           "Native MemPalace provider with taxonomy, temporal graph, and wake-up support for Jido.Memory",
         capabilities: @capabilities,
         scope: Scope.from_provider(provider, scope_opts(config)),
         metadata: %{
           backend: backend_name(config.backend),
           embedder: inspect(config.embedder),
           namespace: config.namespace
         }
       })}
    end
  end

  @spec remember(module(), map() | struct(), map() | keyword(), keyword()) ::
          {:ok, Record.t()} | {:error, term()}
  def remember(provider, target, attrs, opts)
      when is_atom(provider) and (is_map(attrs) or is_list(attrs)) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, attrs, opts),
         {:ok, record} <- build_record(attrs, config.namespace),
         :ok <- maybe_upsert_identity(config),
         {:ok, drawer} <- build_drawer(record, config),
         {:ok, stored} <- config.backend.put_drawer(drawer, config.backend_opts) do
      {:ok, Drawer.to_record(stored)}
    end
  end

  @spec get(map() | struct(), String.t(), keyword()) :: {:ok, Record.t()} | {:error, term()}
  def get(target, id, opts) when is_binary(id) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config),
         {:ok, drawer} <- config.backend.get_drawer(config.namespace, id, config.backend_opts) do
      {:ok, Drawer.to_record(drawer)}
    else
      :not_found -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  @spec retrieve(module(), map() | struct(), Query.t() | map() | keyword(), keyword()) ::
          {:ok, RetrieveResult.t()} | {:error, term()}
  def retrieve(provider, target, query_attrs, opts)
      when is_atom(provider) and (is_map(query_attrs) or is_list(query_attrs)) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, query_attrs, opts),
         {:ok, query} <- build_query(query_attrs, config.namespace),
         :ok <- maybe_upsert_identity(config),
         {:ok, search_input} <- build_search_input(query, config),
         {:ok, results} <- config.backend.search(search_input, config.backend_opts) do
      {:ok, build_retrieve_result(provider, results, query, config)}
    end
  end

  @spec forget(map() | struct(), String.t(), keyword()) :: {:ok, boolean()} | {:error, term()}
  def forget(target, id, opts) when is_binary(id) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config) do
      config.backend.delete_drawer(config.namespace, id, config.backend_opts)
    end
  end

  @spec prune(map() | struct(), keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
  def prune(target, opts) when is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config) do
      config.backend.prune_expired(config.namespace, config.backend_opts)
    end
  end

  @spec ingest(module(), map() | struct(), IngestRequest.t() | map() | keyword(), keyword()) ::
          {:ok, IngestResult.t()} | {:error, term()}
  def ingest(provider, target, request_attrs, opts)
      when is_atom(provider) and (is_map(request_attrs) or is_list(request_attrs)) and
             is_list(opts) do
    with {:ok, config} <- resolve_context(target, request_attrs, opts),
         {:ok, request} <- build_ingest_request(request_attrs, config.namespace),
         :ok <- maybe_upsert_identity(config),
         {:ok, stored_records} <- store_records(request.records, config),
         :ok <- maybe_ingest_facts(request, config) do
      {:ok,
       IngestResult.new!(%{
         accepted_count: length(stored_records),
         records: stored_records,
         scope: scope(config),
         provider: provider_info!(provider, config),
         metadata: Map.merge(request.metadata, %{backend: backend_name(config.backend)})
       })}
    end
  end

  @spec explain_retrieval(module(), map() | struct(), Query.t() | map() | keyword(), keyword()) ::
          {:ok, Explanation.t()} | {:error, term()}
  def explain_retrieval(provider, target, query_attrs, opts)
      when is_atom(provider) and (is_map(query_attrs) or is_list(query_attrs)) and is_list(opts) do
    with {:ok, %RetrieveResult{} = result} <- retrieve(provider, target, query_attrs, opts) do
      {:ok,
       Explanation.new!(%{
         query: result.query,
         scope: result.scope,
         provider: result.provider,
         summary: "#{result.total_count} MemPalace drawer(s) matched",
         reasons:
           Enum.map(result.hits, fn hit ->
             %{
               id: hit.record.id,
               score: hit.score,
               rank: hit.rank,
               matched_on: hit.matched_on,
               room: get_in(hit.extensions, ["mempalace", "room"]),
               hall: get_in(hit.extensions, ["mempalace", "hall"]),
               wing: get_in(hit.extensions, ["mempalace", "wing"])
             }
           end),
         metadata: %{backend: backend_name(config_backend(result.provider))}
       })}
    end
  end

  @spec consolidate(module(), map() | struct(), keyword()) ::
          {:ok, ConsolidationResult.t()} | {:error, term()}
  def consolidate(provider, target, opts) when is_atom(provider) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config),
         {:ok, pruned_count} <- config.backend.consolidate(config.namespace, config.backend_opts),
         {:ok, snapshot} <- build_wake_up_context(config) do
      :ok = config.backend.upsert_wake_up_snapshot(snapshot, config.backend_opts)

      {:ok,
       ConsolidationResult.new!(%{
         scope: scope(config),
         provider: provider_info!(provider, config),
         status: :ok,
         consolidated_count:
           snapshot.metadata[:drawer_count] || snapshot.metadata["drawer_count"] || 0,
         pruned_count: pruned_count,
         metadata: %{
           backend: backend_name(config.backend),
           taxonomy_refreshed: true,
           wake_up_refreshed: true
         }
       })}
    end
  end

  @spec import_project(Path.t() | String.t(), keyword()) ::
          {:ok, IngestResult.t()} | {:error, term()}
  def import_project(path, opts) when is_list(opts) do
    namespace = resolve_namespace(%{}, %{}, opts)

    with {:ok, records, metadata} <- Project.records_from_path(path, namespace, opts),
         {:ok, config} <- resolve_context(%{}, %{namespace: namespace}, opts),
         :ok <- maybe_upsert_identity(config),
         {:ok, stored_records} <- store_record_attrs(records, config) do
      {:ok,
       IngestResult.new!(%{
         accepted_count: length(stored_records),
         records: stored_records,
         scope: scope(config),
         provider: provider_info!(Jido.Memory.Provider.MemPalace, config),
         metadata: metadata
       })}
    end
  end

  @spec import_conversations(Path.t() | String.t(), keyword()) ::
          {:ok, IngestResult.t()} | {:error, term()}
  def import_conversations(path, opts) when is_list(opts) do
    namespace = resolve_namespace(%{}, %{}, opts)

    with {:ok, records, metadata} <- Conversations.records_from_path(path, namespace, opts),
         {:ok, config} <- resolve_context(%{}, %{namespace: namespace}, opts),
         :ok <- maybe_upsert_identity(config),
         {:ok, stored_records} <- store_record_attrs(records, config) do
      {:ok,
       IngestResult.new!(%{
         accepted_count: length(stored_records),
         records: stored_records,
         scope: scope(config),
         provider: provider_info!(Jido.Memory.Provider.MemPalace, config),
         metadata: metadata
       })}
    end
  end

  @spec taxonomy(map() | struct(), keyword()) :: {:ok, TaxonomyTree.t()} | {:error, term()}
  def taxonomy(target, opts) when is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config) do
      config.backend.taxonomy(config.namespace, config.backend_opts)
    end
  end

  @spec traverse(map() | struct(), keyword()) :: {:ok, map()} | {:error, term()}
  def traverse(target, opts) when is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config) do
      config.backend.traverse(config.namespace, config.backend_opts ++ traversal_opts(opts))
    end
  end

  @spec graph_query(map() | struct(), keyword()) :: {:ok, [Fact.t()]} | {:error, term()}
  def graph_query(target, opts) when is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config) do
      config.backend.graph_query(config.namespace, graph_query_opts(opts) ++ config.backend_opts)
    end
  end

  @spec graph_add(map() | struct(), map() | keyword(), keyword()) ::
          {:ok, Fact.t()} | {:error, term()}
  def graph_add(target, attrs, opts) when (is_map(attrs) or is_list(attrs)) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, attrs, opts),
         {:ok, fact} <- build_fact(attrs, config.namespace),
         :ok <- maybe_upsert_identity(config) do
      config.backend.graph_add(fact, config.backend_opts)
    end
  end

  @spec graph_invalidate(map() | struct(), map() | keyword(), keyword()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def graph_invalidate(target, attrs, opts)
      when (is_map(attrs) or is_list(attrs)) and is_list(opts) do
    with {:ok, config} <- resolve_context(target, attrs, opts),
         :ok <- maybe_upsert_identity(config) do
      config.backend.graph_invalidate(
        config.namespace,
        normalize_graph_invalidate(attrs),
        config.backend_opts
      )
    end
  end

  @spec wake_up(map() | struct(), keyword()) :: {:ok, WakeUpContext.t()} | {:error, term()}
  def wake_up(target, opts) when is_list(opts) do
    with {:ok, config} <- resolve_context(target, %{}, opts),
         :ok <- maybe_upsert_identity(config) do
      if Keyword.get(opts, :refresh, false) do
        build_and_persist_wake_up(config)
      else
        case config.backend.fetch_wake_up_snapshot(config.namespace, config.backend_opts) do
          {:ok, %WakeUpContext{} = snapshot} -> {:ok, snapshot}
          {:ok, nil} -> build_and_persist_wake_up(config)
          {:error, _reason} = error -> error
        end
      end
    end
  end

  @spec compress_aaak(binary() | map() | struct(), keyword()) ::
          {:ok, binary()} | {:error, term()}
  def compress_aaak(value, opts) when is_binary(value) and is_list(opts) do
    AAAK.encode(value, opts)
  end

  def compress_aaak(%WakeUpContext{} = context, opts) when is_list(opts) do
    AAAK.encode(context, opts)
  end

  def compress_aaak(%{} = value, opts) when is_list(opts) do
    AAAK.encode(value, opts)
  end

  def compress_aaak(_value, _opts), do: {:error, :invalid_aaak_input}

  defp normalize_config(opts) do
    opts
    |> provider_opts()
    |> Config.normalize()
  end

  defp resolve_context(target, attrs, opts) do
    with {:ok, config} <- normalize_config(opts) do
      namespace = resolve_namespace(target, attrs, config.opts)

      {:ok, %{config | namespace: namespace}}
    end
  end

  defp resolve_namespace(target, attrs, opts) do
    Helpers.normalize_optional_string(Helpers.pick_value(opts, normalize_map(attrs), :namespace)) ||
      target_namespace(target) ||
      Helpers.normalize_optional_string(Keyword.get(opts, :namespace)) ||
      @default_namespace
  end

  defp target_namespace(target) do
    case Helpers.target_id(target) do
      nil -> nil
      id -> "agent:" <> id
    end
  end

  defp build_record(attrs, namespace) do
    attrs =
      attrs
      |> normalize_map()
      |> Map.drop([:provider, "provider", :provider_opts, "provider_opts", :backend, "backend"])
      |> Map.put(:namespace, namespace)

    Record.new(attrs)
  end

  defp build_drawer(%Record{} = record, config) do
    text = embedding_text(record)

    with {:ok, [embedding]} <- config.embedder.embed([text], config.embedder_opts) do
      {:ok, Drawer.from_record(record, embedding: embedding)}
    end
  end

  defp build_query(%Query{} = query, namespace) do
    query
    |> Map.from_struct()
    |> Map.put(:namespace, query.namespace || namespace)
    |> normalize_query_attrs()
    |> Query.new()
  end

  defp build_query(attrs, namespace) when is_list(attrs),
    do: build_query(Map.new(attrs), namespace)

  defp build_query(attrs, namespace) when is_map(attrs) do
    attrs
    |> Map.put_new(:namespace, namespace)
    |> normalize_query_attrs()
    |> Query.new()
  end

  defp build_ingest_request(%IngestRequest{} = request, namespace) do
    attrs =
      request
      |> Map.from_struct()
      |> Map.put(:scope, %{namespace: scope_namespace(request.scope) || namespace})

    IngestRequest.new(attrs)
  end

  defp build_ingest_request(attrs, namespace) when is_list(attrs),
    do: build_ingest_request(Map.new(attrs), namespace)

  defp build_ingest_request(attrs, namespace) when is_map(attrs) do
    attrs
    |> Map.put_new(:scope, %{namespace: namespace})
    |> IngestRequest.new()
  end

  defp store_records(records, config) do
    records
    |> Enum.reduce_while({:ok, []}, fn record, {:ok, acc} ->
      with {:ok, drawer} <- build_drawer(record, config),
           {:ok, stored} <- config.backend.put_drawer(drawer, config.backend_opts) do
        {:cont, {:ok, [Drawer.to_record(stored) | acc]}}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, records} -> {:ok, Enum.reverse(records)}
      {:error, _reason} = error -> error
    end
  end

  defp store_record_attrs(attrs_list, config) do
    attrs_list
    |> Enum.reduce_while({:ok, []}, fn attrs, {:ok, acc} ->
      with {:ok, record} <- build_record(attrs, config.namespace),
           {:ok, drawer} <- build_drawer(record, config),
           {:ok, stored} <- config.backend.put_drawer(drawer, config.backend_opts) do
        {:cont, {:ok, [Drawer.to_record(stored) | acc]}}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, records} -> {:ok, Enum.reverse(records)}
      {:error, _reason} = error -> error
    end
  end

  defp build_search_input(%Query{} = query, config) do
    if query.text_contains do
      with {:ok, [embedding]} <-
             config.embedder.embed([query.text_contains], config.embedder_opts) do
        {:ok, Map.put(Map.from_struct(query), :query_embedding, embedding)}
      end
    else
      {:ok, Map.put(Map.from_struct(query), :query_embedding, [])}
    end
  end

  defp build_retrieve_result(provider, results, query, config) do
    hits =
      results
      |> Enum.with_index(1)
      |> Enum.map(fn {result, rank} ->
        hit_extensions = %{
          "mempalace" => %{
            "wing" => result.drawer.wing,
            "hall" => result.drawer.hall,
            "room" => result.drawer.room,
            "layer" => result.drawer.layer
          }
        }

        Hit.new!(%{
          record: Drawer.to_record(result.drawer),
          score: result.score,
          rank: rank,
          matched_on: result.matched_on,
          metadata: result.metadata,
          extensions: hit_extensions
        })
      end)

    RetrieveResult.new!(%{
      hits: hits,
      query: query,
      scope: scope(config),
      provider: provider_info!(provider, config),
      total_count: length(hits),
      metadata: %{backend: backend_name(config.backend)},
      extensions: %{
        "mempalace" => %{
          "taxonomy_filters" =>
            query.extensions["mempalace"] || query.extensions[:mempalace] || %{}
        }
      }
    })
  end

  defp build_fact(attrs, namespace) when is_list(attrs), do: build_fact(Map.new(attrs), namespace)

  defp build_fact(attrs, namespace) when is_map(attrs) do
    attrs
    |> Map.put(:namespace, namespace)
    |> Fact.new()
  end

  defp maybe_ingest_facts(%IngestRequest{} = request, config) do
    facts =
      request.extensions
      |> mempalace_extension()
      |> Map.get("facts", Map.get(mempalace_extension(request.extensions), :facts, []))

    facts
    |> List.wrap()
    |> Enum.reduce_while(:ok, fn fact_attrs, :ok ->
      with {:ok, fact} <- build_fact(fact_attrs, config.namespace),
           {:ok, _stored} <- config.backend.graph_add(fact, config.backend_opts) do
        {:cont, :ok}
      else
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp maybe_upsert_identity(config) do
    case Helpers.normalize_optional_string(config.identity) do
      nil ->
        :ok

      identity ->
        config.backend.upsert_identity(config.namespace, identity, %{}, config.backend_opts)
    end
  end

  defp build_and_persist_wake_up(config) do
    with {:ok, context} <- build_wake_up_context(config),
         :ok <- config.backend.upsert_wake_up_snapshot(context, config.backend_opts) do
      {:ok, context}
    end
  end

  defp build_wake_up_context(config) do
    with {:ok, identity_record} <-
           config.backend.fetch_identity(config.namespace, config.backend_opts),
         {:ok, taxonomy_tree} <- config.backend.taxonomy(config.namespace, config.backend_opts),
         {:ok, top_hits} <-
           config.backend.search(
             %{
               namespace: config.namespace,
               classes: [],
               kinds: [],
               tags_any: [],
               tags_all: [],
               text_contains: nil,
               since: nil,
               until: nil,
               limit: 12,
               order: :desc,
               extensions: %{}
             },
             config.backend_opts
           ),
         {:ok, registry} <- wake_up_registry(config, taxonomy_tree, top_hits),
         {:ok, aaak} <-
           AAAK.encode(
             %{
               identity: identity_text(identity_record, config.namespace),
               essential_story: render_essential_story(top_hits),
               on_demand: render_on_demand(taxonomy_tree),
               deep_search: render_deep_search(config.namespace)
             },
             registry: registry
           ) do
      identity = identity_text(identity_record, config.namespace)
      essential_story = render_essential_story(top_hits)
      on_demand = render_on_demand(taxonomy_tree)
      deep_search = render_deep_search(config.namespace)

      context = %WakeUpContext{
        namespace: config.namespace,
        identity: identity,
        essential_story: essential_story,
        on_demand: on_demand,
        deep_search: deep_search,
        aaak: aaak,
        metadata: %{
          drawer_count: taxonomy_tree.total_drawers,
          backend: backend_name(config.backend)
        }
      }

      :ok = config.backend.upsert_registry(config.namespace, registry, config.backend_opts)
      {:ok, context}
    end
  end

  defp wake_up_registry(config, %TaxonomyTree{} = taxonomy_tree, hits) do
    case config.backend.fetch_registry(config.namespace, config.backend_opts) do
      {:ok, %{} = registry} ->
        {:ok, registry}

      {:ok, nil} ->
        {:ok,
         %{
           "namespace" => config.namespace,
           "wings" => Enum.map(taxonomy_tree.wings, & &1.name),
           "rooms" =>
             taxonomy_tree.wings
             |> Enum.flat_map(fn wing ->
               Enum.flat_map(wing.halls, fn hall ->
                 Enum.map(hall.rooms, & &1.name)
               end)
             end)
             |> Enum.uniq()
             |> Enum.sort(),
           "top_drawers" => Enum.map(hits, & &1.drawer.id)
         }}

      {:error, _reason} = error ->
        error
    end
  end

  defp render_essential_story(hits) do
    grouped =
      hits
      |> Enum.group_by(& &1.drawer.room)

    lines =
      grouped
      |> Enum.sort_by(fn {room, _entries} -> room end)
      |> Enum.flat_map(fn {room, entries} ->
        [
          "[#{room}]"
          | Enum.map(entries, fn entry ->
              snippet =
                entry.drawer.text
                |> to_string()
                |> String.replace("\n", " ")
                |> String.slice(0, 180)

              "  - " <> snippet
            end)
        ]
      end)

    Enum.join(["## L1 - ESSENTIAL STORY" | lines], "\n")
  end

  defp render_on_demand(%TaxonomyTree{} = taxonomy_tree) do
    wings =
      taxonomy_tree.wings
      |> Enum.map(&"#{&1.name}(#{&1.count})")
      |> Enum.join(", ")

    Enum.join(
      [
        "## L2 - ON DEMAND",
        "Top wings: #{wings}",
        "Use Runtime.retrieve/3 with query.extensions[\"mempalace\"] => %{wing: ..., hall: ..., room: ...}"
      ],
      "\n"
    )
  end

  defp render_deep_search(namespace) do
    Enum.join(
      [
        "## L3 - DEEP SEARCH",
        "Namespace: #{namespace}",
        "Use Runtime.retrieve/3 with text_contains plus optional MemPalace wing/hall/room filters."
      ],
      "\n"
    )
  end

  defp traversal_opts(opts) do
    []
    |> maybe_put(:room, Keyword.get(opts, :room) || Keyword.get(opts, :start_room))
    |> maybe_put(:max_hops, Keyword.get(opts, :max_hops, 2))
  end

  defp graph_query_opts(opts) do
    []
    |> maybe_put(:subject, Keyword.get(opts, :subject))
    |> maybe_put(:predicate, Keyword.get(opts, :predicate))
    |> maybe_put(:object, Keyword.get(opts, :object))
    |> maybe_put(:as_of, normalize_graph_date(Keyword.get(opts, :as_of)))
    |> maybe_put(:limit, Keyword.get(opts, :limit))
  end

  defp normalize_graph_invalidate(attrs) when is_list(attrs),
    do: normalize_graph_invalidate(Map.new(attrs))

  defp normalize_graph_invalidate(attrs) when is_map(attrs) do
    %{
      subject: Helpers.map_get(attrs, :subject),
      predicate: Helpers.map_get(attrs, :predicate),
      object: Helpers.map_get(attrs, :object),
      valid_to:
        normalize_graph_date(Helpers.map_get(attrs, :valid_to) || Helpers.map_get(attrs, :ended)) ||
          Date.utc_today() |> Date.to_iso8601()
    }
  end

  defp normalize_query_attrs(attrs) do
    extensions =
      attrs
      |> Helpers.map_get(:extensions, %{})
      |> normalize_map()

    mempalace =
      extensions
      |> mempalace_extension()
      |> Map.merge(
        %{}
        |> maybe_put_map("wing", Helpers.map_get(attrs, :wing))
        |> maybe_put_map("hall", Helpers.map_get(attrs, :hall))
        |> maybe_put_map("room", Helpers.map_get(attrs, :room))
        |> maybe_put_map("layer", Helpers.map_get(attrs, :layer))
      )

    attrs
    |> Map.drop([:wing, "wing", :hall, "hall", :room, "room", :layer, "layer"])
    |> Map.put(:extensions, Map.put(extensions, "mempalace", mempalace))
  end

  defp provider_info!(provider, config) do
    ProviderInfo.new!(%{
      name: "mempalace",
      provider: provider,
      version: version(),
      description: "Native MemPalace provider",
      capabilities: @capabilities,
      scope: scope(config),
      metadata: %{backend: backend_name(config.backend)}
    })
  end

  defp scope(config) do
    Scope.new!(%{
      namespace: config.namespace,
      provider: Jido.Memory.Provider.MemPalace,
      metadata: %{backend: backend_name(config.backend)}
    })
  end

  defp scope_opts(config) do
    []
    |> maybe_put(:namespace, config.namespace)
  end

  defp embedding_text(%Record{text: text}) when is_binary(text) and text != "", do: text
  defp embedding_text(%Record{content: %{} = content}), do: inspect(content)
  defp embedding_text(%Record{} = record), do: inspect(record)

  defp provider_opts(opts) when is_list(opts) do
    case Keyword.get(opts, :provider_opts) do
      values when is_list(values) -> values
      _ -> opts
    end
  end

  defp provider_opts(_opts), do: []

  defp mempalace_extension(extensions) do
    Map.get(extensions, "mempalace", Map.get(extensions, :mempalace, %{}))
    |> normalize_map()
  end

  defp normalize_map(%{} = map), do: map
  defp normalize_map(_value), do: %{}

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp maybe_put_map(map, _key, nil), do: map
  defp maybe_put_map(map, key, value), do: Map.put(map, key, value)

  defp scope_namespace(%Scope{namespace: namespace}), do: namespace
  defp scope_namespace(_scope), do: nil

  defp normalize_graph_date(nil), do: nil
  defp normalize_graph_date(%Date{} = date), do: Date.to_iso8601(date)
  defp normalize_graph_date(%DateTime{} = date), do: DateTime.to_date(date) |> Date.to_iso8601()

  defp normalize_graph_date(%NaiveDateTime{} = date),
    do: NaiveDateTime.to_date(date) |> Date.to_iso8601()

  defp normalize_graph_date(value) when is_binary(value), do: String.trim(value)
  defp normalize_graph_date(value), do: to_string(value)

  defp backend_name(module) when is_atom(module) do
    module
    |> Module.split()
    |> List.last()
    |> Macro.underscore()
  end

  defp backend_name(value) when is_binary(value), do: value
  defp backend_name(_value), do: "unknown"

  defp config_backend(%ProviderInfo{metadata: metadata}) when is_map(metadata) do
    Map.get(metadata, :backend, Map.get(metadata, "backend", :unknown))
  end

  defp config_backend(_value), do: :unknown

  defp identity_text(%{"text" => text}, _namespace) when is_binary(text), do: text
  defp identity_text(%{text: text}, _namespace) when is_binary(text), do: text
  defp identity_text(_identity_record, namespace), do: "## L0 - IDENTITY\nNamespace: #{namespace}"

  defp version do
    case Application.spec(:jido_memory_mempalace, :vsn) do
      nil -> nil
      value when is_list(value) -> to_string(value)
      value when is_binary(value) -> value
      _ -> nil
    end
  end
end
