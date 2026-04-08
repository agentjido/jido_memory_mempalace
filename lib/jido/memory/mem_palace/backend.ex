defmodule Jido.Memory.MemPalace.Backends.Backend do
  @moduledoc """
  Internal backend contract for MemPalace storage engines.
  """

  alias Jido.Memory.MemPalace.{Drawer, Fact, TaxonomyTree, WakeUpContext}

  @callback validate_config(keyword()) :: :ok | {:error, term()}
  @callback put_drawer(Drawer.t(), keyword()) :: {:ok, Drawer.t()} | {:error, term()}
  @callback get_drawer(String.t(), String.t(), keyword()) ::
              {:ok, Drawer.t()} | :not_found | {:error, term()}
  @callback delete_drawer(String.t(), String.t(), keyword()) ::
              {:ok, boolean()} | {:error, term()}
  @callback prune_expired(String.t() | nil, keyword()) ::
              {:ok, non_neg_integer()} | {:error, term()}

  @callback search(map(), keyword()) ::
              {:ok,
               [%{drawer: Drawer.t(), score: float(), matched_on: [String.t()], metadata: map()}]}
              | {:error, term()}

  @callback taxonomy(String.t(), keyword()) :: {:ok, TaxonomyTree.t()} | {:error, term()}
  @callback traverse(String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  @callback graph_query(String.t(), keyword()) :: {:ok, [Fact.t()]} | {:error, term()}
  @callback graph_add(Fact.t(), keyword()) :: {:ok, Fact.t()} | {:error, term()}
  @callback graph_invalidate(String.t(), map(), keyword()) ::
              {:ok, non_neg_integer()} | {:error, term()}
  @callback upsert_identity(String.t(), String.t(), map(), keyword()) :: :ok | {:error, term()}
  @callback fetch_identity(String.t(), keyword()) :: {:ok, map() | nil} | {:error, term()}
  @callback upsert_registry(String.t(), map(), keyword()) :: :ok | {:error, term()}
  @callback fetch_registry(String.t(), keyword()) :: {:ok, map() | nil} | {:error, term()}
  @callback upsert_wake_up_snapshot(WakeUpContext.t(), keyword()) :: :ok | {:error, term()}
  @callback fetch_wake_up_snapshot(String.t(), keyword()) ::
              {:ok, WakeUpContext.t() | nil} | {:error, term()}
  @callback consolidate(String.t(), keyword()) :: {:ok, non_neg_integer()} | {:error, term()}
end
