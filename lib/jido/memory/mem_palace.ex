defmodule Jido.Memory.MemPalace do
  @moduledoc """
  Public MemPalace library surface built on top of `Jido.Memory.Provider.MemPalace`.
  """

  alias Jido.Memory.MemPalace.Service

  @type opts :: keyword()

  @doc "Imports project files into MemPalace drawers."
  @spec import_project(Path.t() | String.t(), opts()) ::
          {:ok, Jido.Memory.IngestResult.t()} | {:error, term()}
  def import_project(path, opts \\ []), do: Service.import_project(path, opts)

  @doc "Imports conversation transcripts into MemPalace drawers."
  @spec import_conversations(Path.t() | String.t(), opts()) ::
          {:ok, Jido.Memory.IngestResult.t()} | {:error, term()}
  def import_conversations(path, opts \\ []), do: Service.import_conversations(path, opts)

  @doc "Returns the current taxonomy tree for a namespace."
  @spec taxonomy(map() | struct(), opts()) ::
          {:ok, Jido.Memory.MemPalace.TaxonomyTree.t()} | {:error, term()}
  def taxonomy(target, opts \\ []), do: Service.taxonomy(target, opts)

  @doc "Traverses room tunnels and hall links from a starting room."
  @spec traverse(map() | struct(), opts()) :: {:ok, map()} | {:error, term()}
  def traverse(target, opts \\ []), do: Service.traverse(target, opts)

  @doc "Queries temporal graph facts for a namespace."
  @spec graph_query(map() | struct(), opts()) ::
          {:ok, [Jido.Memory.MemPalace.Fact.t()]} | {:error, term()}
  def graph_query(target, opts \\ []), do: Service.graph_query(target, opts)

  @doc "Adds a temporal graph fact."
  @spec graph_add(map() | struct(), map() | keyword(), opts()) ::
          {:ok, Jido.Memory.MemPalace.Fact.t()} | {:error, term()}
  def graph_add(target, attrs, opts \\ []), do: Service.graph_add(target, attrs, opts)

  @doc "Invalidates temporal graph facts that are no longer true."
  @spec graph_invalidate(map() | struct(), map() | keyword(), opts()) ::
          {:ok, non_neg_integer()} | {:error, term()}
  def graph_invalidate(target, attrs, opts \\ []),
    do: Service.graph_invalidate(target, attrs, opts)

  @doc "Builds wake-up context for a namespace."
  @spec wake_up(map() | struct(), opts()) ::
          {:ok, Jido.Memory.MemPalace.WakeUpContext.t()} | {:error, term()}
  def wake_up(target, opts \\ []), do: Service.wake_up(target, opts)

  @doc "Compresses text or wake-up context into the package AAAK format."
  @spec compress_aaak(binary() | map() | struct(), opts()) :: {:ok, binary()} | {:error, term()}
  def compress_aaak(value, opts \\ []), do: Service.compress_aaak(value, opts)
end
