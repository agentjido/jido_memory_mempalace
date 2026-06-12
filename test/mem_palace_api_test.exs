defmodule JidoMemoryMempalace.MemPalaceApiTest do
  use ExUnit.Case, async: true

  alias Jido.Memory.MemPalace
  alias Jido.Memory.Runtime

  setup do
    namespace = "agent:mempalace-api:#{System.unique_integer([:positive])}"

    db_path =
      Path.join(System.tmp_dir!(), "mempalace_api_#{System.unique_integer([:positive])}.sqlite3")

    project_dir = temp_dir("project")
    convo_dir = temp_dir("conversations")

    File.mkdir_p!(Path.join(project_dir, "lib/auth"))

    File.write!(
      Path.join(project_dir, "lib/auth/login.ex"),
      "defmodule Login do\n  # auth and database login logic\nend\n"
    )

    File.write!(
      Path.join(project_dir, "README.md"),
      "# Memory palace project\nThis project documents deploy and search flows.\n"
    )

    File.mkdir_p!(convo_dir)

    File.write!(Path.join(convo_dir, "session.jsonl"), """
    {"role":"user","content":"I prefer postgres for memory storage and want a graph-backed search system."}
    {"role":"assistant","content":"Use a taxonomy and knowledge graph around the raw chunks."}
    """)

    opts = [backend: :local, backend_opts: [database: db_path], namespace: namespace]

    %{
      namespace: namespace,
      db_path: db_path,
      opts: opts,
      project_dir: project_dir,
      convo_dir: convo_dir
    }
  end

  test "import_project builds drawers and taxonomy with room filters", %{
    opts: opts,
    project_dir: project_dir
  } do
    assert {:ok, %Jido.Memory.IngestResult{accepted_count: accepted}} =
             MemPalace.import_project(project_dir, opts)

    assert accepted > 0

    assert {:ok, taxonomy} = MemPalace.taxonomy(%{}, opts)
    assert taxonomy.total_drawers >= accepted
    assert Enum.any?(taxonomy.wings, &(&1.name == Path.basename(project_dir)))

    assert {:ok, %Jido.Memory.RetrieveResult{hits: hits}} =
             Runtime.retrieve(
               %{},
               %{namespace: opts[:namespace], wing: Path.basename(project_dir), room: "auth"},
               provider: :mempalace,
               provider_opts: opts
             )

    assert Enum.any?(hits, fn hit ->
             get_in(hit.extensions, ["mempalace", "room"]) == "auth"
           end)

    assert {:ok, traversal} =
             MemPalace.traverse(%{}, Keyword.merge(opts, room: "auth", max_hops: 2))

    assert traversal.start_room == "auth"
  end

  test "runtime retrieval and explanation honor wing hall and room filters", %{opts: opts} do
    assert {:ok, _record} =
             Runtime.remember(
               %{},
               %{
                 namespace: opts[:namespace],
                 class: :semantic,
                 kind: :fact,
                 text: "Postgres stores raw memory chunks and keeps taxonomy metadata.",
                 metadata: %{
                   "mempalace" => %{
                     "wing" => "project-alpha",
                     "hall" => "hall_facts",
                     "room" => "database"
                   }
                 }
               },
               provider: :mempalace,
               provider_opts: opts
             )

    assert {:ok, %Jido.Memory.RetrieveResult{hits: [hit | _]}} =
             Runtime.retrieve(
               %{},
               %{namespace: opts[:namespace], hall: "hall_facts", room: "database"},
               provider: :mempalace,
               provider_opts: opts
             )

    assert get_in(hit.extensions, ["mempalace", "hall"]) == "hall_facts"
    assert get_in(hit.extensions, ["mempalace", "room"]) == "database"

    assert {:ok, %Jido.Memory.Explanation{reasons: [reason | _]}} =
             Runtime.explain_retrieval(
               %{},
               %{namespace: opts[:namespace], hall: "hall_facts", room: "database"},
               provider: :mempalace,
               provider_opts: opts
             )

    assert reason.hall == "hall_facts"
    assert reason.room == "database"
  end

  test "conversation import graph APIs wake-up and AAAK work together", %{
    opts: opts,
    convo_dir: convo_dir
  } do
    assert {:ok, %Jido.Memory.IngestResult{accepted_count: accepted}} =
             MemPalace.import_conversations(
               convo_dir,
               Keyword.put(opts, :identity, "I am a memory-focused Jido agent.")
             )

    assert accepted > 0

    assert {:ok, fact} =
             MemPalace.graph_add(
               %{},
               %{
                 subject: "jido_memory",
                 predicate: "uses",
                 object: "postgres",
                 valid_from: "2026-04-07"
               },
               opts
             )

    assert {:ok, facts} = MemPalace.graph_query(%{}, Keyword.merge(opts, subject: "jido_memory"))
    assert Enum.any?(facts, &(&1.id == fact.id))

    assert {:ok, 1} =
             MemPalace.graph_invalidate(
               %{},
               %{
                 subject: "jido_memory",
                 predicate: "uses",
                 object: "postgres",
                 ended: "2026-04-08"
               },
               opts
             )

    assert {:ok, wake_up} = MemPalace.wake_up(%{}, Keyword.put(opts, :refresh, true))
    assert wake_up.identity =~ "memory-focused"
    assert wake_up.essential_story =~ "## L1 - ESSENTIAL STORY"
    assert wake_up.aaak =~ "AAAK v1"

    assert {:ok, aaak} = MemPalace.compress_aaak(wake_up, [])
    assert aaak =~ "AAAK v1"
  end

  defp temp_dir(prefix) do
    path = Path.join(System.tmp_dir!(), "#{prefix}_#{System.unique_integer([:positive])}")
    File.mkdir_p!(path)
    path
  end
end
