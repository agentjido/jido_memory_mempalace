defmodule JidoMemoryMempalace.ProviderContractTest do
  use ExUnit.Case, async: true
  use Jido.Memory.Testing.ProviderContractCase

  def provider_under_test, do: Jido.Memory.Provider.MemPalace
  def provider_target(_context), do: %{id: "mempalace-agent"}

  setup do
    namespace = "agent:mempalace-contract:#{System.unique_integer([:positive])}"
    db_path = temp_db_path("contract")
    %{db_path: db_path, namespace: namespace}
  end

  def provider_opts(context) do
    [
      backend: :local,
      backend_opts: [database: context.db_path],
      namespace: context.namespace
    ]
  end

  def remember_attrs(context) do
    %{
      namespace: context.namespace,
      class: :semantic,
      kind: :fact,
      text: "mempalace contract memory about auth and database retrieval",
      tags: ["contract", "mempalace"],
      metadata: %{
        "mempalace" => %{
          "wing" => "contract",
          "hall" => "hall_facts",
          "room" => "database"
        }
      }
    }
  end

  test "provider alias resolves through runtime registry", context do
    assert {:ok,
            %Jido.Memory.ProviderInfo{name: "mempalace", provider: Jido.Memory.Provider.MemPalace}} =
             Jido.Memory.Runtime.info(%{},
               provider: :mempalace,
               provider_opts: provider_opts(context)
             )
  end

  test "legacy adapter option still resolves to the local backend", %{
    db_path: db_path,
    namespace: namespace
  } do
    assert {:ok, %Jido.Memory.ProviderInfo{metadata: metadata}} =
             Jido.Memory.Runtime.info(%{},
               provider: :mempalace,
               provider_opts: [
                 adapter: Jido.Memory.MemPalace.Adapter.Basic,
                 adapter_opts: [database: db_path],
                 namespace: namespace
               ]
             )

    assert metadata.backend == "local"
  end

  defp temp_db_path(prefix) do
    Path.join(System.tmp_dir!(), "#{prefix}_#{System.unique_integer([:positive])}.sqlite3")
  end
end
