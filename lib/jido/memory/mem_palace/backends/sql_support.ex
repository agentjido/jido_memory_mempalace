defmodule Jido.Memory.MemPalace.Backends.SQLSupport do
  @moduledoc false

  alias Ecto.Adapters.SQL

  @spec with_repo(module(), keyword(), (pid() -> term())) :: term()
  def with_repo(repo_module, repo_opts, fun)
      when is_atom(repo_module) and is_list(repo_opts) and is_function(fun, 1) do
    repo_opts =
      repo_opts
      |> Keyword.put(:name, nil)
      |> Keyword.put_new(:pool_size, 1)

    ensure_database_parent(repo_opts)

    {:ok, pid} = repo_module.start_link(repo_opts)

    try do
      fun.(pid)
    after
      shutdown_repo(pid)
    end
  end

  @spec query(term(), iodata(), list()) :: {:ok, map()} | {:error, term()}
  def query(repo, sql, params \\ []) when is_list(params) do
    case SQL.query(repo, sql, params) do
      {:ok, result} -> {:ok, result}
      {:error, error} -> {:error, normalize_error(error)}
    end
  end

  @spec execute(term(), iodata(), list()) :: :ok | {:error, term()}
  def execute(repo, sql, params \\ []) when is_list(params) do
    case query(repo, sql, params) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  @spec execute_many(term(), [iodata()]) :: :ok | {:error, term()}
  def execute_many(repo, statements) when is_list(statements) do
    Enum.reduce_while(statements, :ok, fn statement, :ok ->
      case execute(repo, statement, []) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  @spec query_value(term(), iodata(), list(), term()) :: {:ok, term()} | {:error, term()}
  def query_value(repo, sql, params \\ [], default \\ nil) do
    with {:ok, %{rows: rows}} <- query(repo, sql, params) do
      value =
        case rows do
          [[value | _rest] | _tail] -> value
          _ -> default
        end

      {:ok, value}
    end
  end

  @spec now_millis() :: integer()
  def now_millis, do: System.system_time(:millisecond)

  defp ensure_database_parent(repo_opts) do
    case Keyword.get(repo_opts, :database) do
      path when is_binary(path) and path not in [":memory:"] ->
        File.mkdir_p!(Path.dirname(path))

      _ ->
        :ok
    end
  end

  defp shutdown_repo(pid) do
    Process.unlink(pid)
    GenServer.stop(pid, :normal, 5_000)
  catch
    :exit, _reason -> :ok
  end

  defp normalize_error(%{postgres: %{message: message}}), do: message
  defp normalize_error(%{sqlite: %{message: message}}), do: message
  defp normalize_error(%{message: message}), do: message
  defp normalize_error(error), do: error
end
