defmodule Jido.Memory.MemPalace.Config do
  @moduledoc false

  alias Jido.Memory.MemPalace.Backends.{Local, Postgres}
  alias Jido.Memory.MemPalace.Embedder.Local, as: LocalEmbedder
  alias Jido.Memory.MemPalace.Adapter.Basic

  @default_local_path Path.join(System.tmp_dir!(), "jido_memory_mempalace.sqlite3")

  @spec normalize(keyword()) :: {:ok, map()} | {:error, term()}
  def normalize(opts) when is_list(opts) do
    backend_input = Keyword.get(opts, :backend, legacy_backend(Keyword.get(opts, :adapter)))
    backend_opts = Keyword.get(opts, :backend_opts, Keyword.get(opts, :adapter_opts, []))
    embedder_input = Keyword.get(opts, :embedder, LocalEmbedder)
    embedder_opts = Keyword.get(opts, :embedder_opts, [])

    with {:ok, backend} <- resolve_backend(backend_input || :local),
         :ok <- validate_keyword(backend_opts, :invalid_backend_opts),
         {:ok, embedder} <- resolve_embedder(embedder_input),
         :ok <- validate_keyword(embedder_opts, :invalid_embedder_opts) do
      {:ok,
       %{
         backend: backend,
         backend_opts: normalize_backend_opts(backend, backend_opts),
         embedder: embedder,
         embedder_opts: embedder_opts,
         namespace: Keyword.get(opts, :namespace),
         identity: Keyword.get(opts, :identity),
         opts: opts
       }}
    end
  end

  def normalize(_opts), do: {:error, :invalid_provider_opts}

  @spec legacy_backend(term()) :: term()
  def legacy_backend(nil), do: nil
  def legacy_backend(:local), do: :local
  def legacy_backend(:postgres), do: :postgres
  def legacy_backend(Basic), do: :local
  def legacy_backend(module) when is_atom(module), do: module
  def legacy_backend(_other), do: nil

  @spec normalize_backend_opts(module(), keyword()) :: keyword()
  def normalize_backend_opts(Local, opts) do
    opts
    |> Keyword.put_new(:database, Keyword.get(opts, :path, @default_local_path))
  end

  def normalize_backend_opts(_backend, opts), do: opts

  @spec resolve_backend(atom() | module()) :: {:ok, module()} | {:error, term()}
  def resolve_backend(:local), do: {:ok, Local}
  def resolve_backend(:postgres), do: {:ok, Postgres}

  def resolve_backend(module) when is_atom(module) do
    with {:module, loaded} <- Code.ensure_loaded(module),
         true <- function_exported?(loaded, :validate_config, 1) do
      {:ok, loaded}
    else
      _ -> {:error, :invalid_backend}
    end
  end

  def resolve_backend(_backend), do: {:error, :invalid_backend}

  @spec resolve_embedder(atom() | module()) :: {:ok, module()} | {:error, term()}
  def resolve_embedder(module) when is_atom(module) do
    with {:module, loaded} <- Code.ensure_loaded(module),
         true <- function_exported?(loaded, :embed, 2) do
      {:ok, loaded}
    else
      _ -> {:error, :invalid_embedder}
    end
  end

  def resolve_embedder(_embedder), do: {:error, :invalid_embedder}

  defp validate_keyword(opts, _reason) when is_list(opts), do: :ok
  defp validate_keyword(_opts, reason), do: {:error, reason}
end
