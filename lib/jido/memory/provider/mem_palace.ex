defmodule Jido.Memory.Provider.MemPalace do
  @moduledoc """
  Native `Jido.Memory` provider backed by the `jido_memory_mempalace` package.

  Runtime callers can use `provider: :mempalace` with:

      provider_opts: [
        namespace: "agent:memory",
        backend: :local | :postgres | MyBackendModule,
        backend_opts: [...]
      ]

  The legacy `:adapter` / `:adapter_opts` options are still accepted as a
  compatibility alias to `:backend` / `:backend_opts`.
  """

  @behaviour Jido.Memory.Provider
  @behaviour Jido.Memory.Capability.ExplainableRetrieval
  @behaviour Jido.Memory.Capability.Ingestion
  @behaviour Jido.Memory.Capability.Lifecycle

  alias Jido.Memory.MemPalace.Service

  @impl true
  def validate_config(opts), do: Service.validate_config(opts)

  @impl true
  def capabilities(opts), do: Service.capabilities(__MODULE__, opts)

  @impl true
  def info(opts, _fields), do: Service.info(__MODULE__, opts)

  @impl true
  def remember(target, attrs, opts), do: Service.remember(__MODULE__, target, attrs, opts)

  @impl true
  def get(target, id, opts), do: Service.get(target, id, opts)

  @impl true
  def retrieve(target, query, opts), do: Service.retrieve(__MODULE__, target, query, opts)

  @impl true
  def forget(target, id, opts), do: Service.forget(target, id, opts)

  @impl true
  def prune(target, opts), do: Service.prune(target, opts)

  @impl true
  def ingest(target, request, opts), do: Service.ingest(__MODULE__, target, request, opts)

  @impl true
  def explain_retrieval(target, query, opts),
    do: Service.explain_retrieval(__MODULE__, target, query, opts)

  @impl true
  def consolidate(target, opts), do: Service.consolidate(__MODULE__, target, opts)

  @impl true
  def child_specs(_opts), do: []
end
