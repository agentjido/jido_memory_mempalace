defmodule JidoMemoryMempalace.PostgresProviderContractTest do
  use ExUnit.Case, async: false

  @database_url (case System.get_env("JIDO_MEMORY_MEMPALACE_DATABASE_URL") do
                   nil -> nil
                   "" -> nil
                   value -> value
                 end)
  @moduletag skip:
               if(is_nil(@database_url),
                 do: "set JIDO_MEMORY_MEMPALACE_DATABASE_URL to run Postgres MemPalace tests",
                 else: false
               )

  use Jido.Memory.Testing.ProviderContractCase

  def provider_under_test, do: Jido.Memory.Provider.MemPalace

  setup do
    %{
      url: @database_url,
      namespace: "agent:mempalace-postgres:#{System.unique_integer([:positive])}"
    }
  end

  def provider_opts(context) do
    [
      backend: :postgres,
      backend_opts: [url: context.url, pool_size: 1],
      namespace: context.namespace
    ]
  end

  def remember_attrs(context) do
    %{
      namespace: context.namespace,
      class: :semantic,
      kind: :fact,
      text: "postgres mempalace memory about graphs and search",
      tags: ["postgres", "mempalace"],
      metadata: %{
        "mempalace" => %{
          "wing" => "postgres",
          "hall" => "hall_facts",
          "room" => "search"
        }
      }
    }
  end

  test "postgres backend exposes taxonomy and wake-up APIs", context do
    assert {:ok, _record} =
             Jido.Memory.Runtime.remember(%{}, remember_attrs(context),
               provider: :mempalace,
               provider_opts: provider_opts(context)
             )

    assert {:ok, taxonomy} = Jido.Memory.MemPalace.taxonomy(%{}, provider_opts(context))
    assert taxonomy.total_drawers >= 1

    assert {:ok, wake_up} =
             Jido.Memory.MemPalace.wake_up(
               %{},
               Keyword.merge(provider_opts(context),
                 refresh: true,
                 identity: "Postgres-backed memory agent"
               )
             )

    assert wake_up.aaak =~ "AAAK v1"
  end
end
