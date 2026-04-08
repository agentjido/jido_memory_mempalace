defmodule Jido.Memory.MemPalace.Import.Project do
  @moduledoc false

  alias Jido.Memory.MemPalace.Heuristics

  @ignored_dirs MapSet.new([".git", "_build", "deps", "node_modules", ".elixir_ls", ".next"])
  @max_file_size 256_000

  @spec records_from_path(Path.t() | String.t(), String.t(), keyword()) ::
          {:ok, [map()], map()} | {:error, term()}
  def records_from_path(path, namespace, opts \\ []) do
    root = Path.expand(to_string(path))
    wing = Keyword.get(opts, :wing, Path.basename(root))

    with true <- File.dir?(root) or {:error, :invalid_project_path} do
      files =
        root
        |> scan_project()
        |> Enum.sort()

      {records, imported_files} =
        Enum.reduce(files, {[], 0}, fn file, {acc, count} ->
          case build_records_for_file(file, root, namespace, wing) do
            [] -> {acc, count}
            entries -> {acc ++ entries, count + 1}
          end
        end)

      {:ok, records, %{imported_files: imported_files, import_mode: :project}}
    end
  end

  defp scan_project(root) do
    root
    |> Path.join("**/*")
    |> Path.wildcard(match_dot: true)
    |> Enum.filter(fn path ->
      File.regular?(path) and not ignored_path?(path)
    end)
  end

  defp ignored_path?(path) do
    path
    |> Path.split()
    |> Enum.any?(&MapSet.member?(@ignored_dirs, &1))
  end

  defp build_records_for_file(path, root, namespace, wing) do
    with {:ok, stat} <- File.stat(path),
         true <- stat.size <= @max_file_size,
         {:ok, content} <- File.read(path),
         true <- String.valid?(content) do
      relative_path = Path.relative_to(path, root)
      room = Heuristics.room_for_path(relative_path)
      hall = hall_for_path(relative_path, content)

      chunk_text(content)
      |> Enum.with_index(1)
      |> Enum.map(fn {chunk, index} ->
        %{
          namespace: namespace,
          class: :semantic,
          kind: :document,
          text: chunk,
          content: %{
            source_file: relative_path,
            chunk_index: index,
            import_mode: "project"
          },
          tags: [wing, room, hall],
          metadata: %{
            "mempalace" => %{
              "wing" => wing,
              "hall" => hall,
              "room" => room,
              "source_file" => relative_path,
              "source_kind" => "project_file",
              "importance" => 1.0
            }
          }
        }
      end)
    else
      _ -> []
    end
  end

  defp hall_for_path(path, content) do
    downcased = String.downcase(path)

    cond do
      String.contains?(downcased, "test") -> "hall_events"
      String.contains?(downcased, "doc") or String.contains?(downcased, "readme") -> "hall_facts"
      true -> Heuristics.hall_for_text(content)
    end
  end

  defp chunk_text(content) do
    content
    |> String.split(~r/\n\s*\n/u, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.flat_map(&chunk_segment/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp chunk_segment(segment) when byte_size(segment) <= 900, do: [segment]

  defp chunk_segment(segment) do
    segment
    |> String.split("\n")
    |> Enum.chunk_every(24)
    |> Enum.map(&Enum.join(&1, "\n"))
  end
end
