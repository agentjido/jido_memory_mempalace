defmodule Jido.Memory.MemPalace.Import.Conversations do
  @moduledoc false

  alias Jido.Memory.Helpers
  alias Jido.Memory.MemPalace.Heuristics

  @ignored_dirs MapSet.new([".git", "_build", "deps", "node_modules"])
  @max_file_size 512_000

  @spec records_from_path(Path.t() | String.t(), String.t(), keyword()) ::
          {:ok, [map()], map()} | {:error, term()}
  def records_from_path(path, namespace, opts \\ []) do
    root = Path.expand(to_string(path))
    wing = Keyword.get(opts, :wing, Path.basename(root))

    with true <- File.dir?(root) or {:error, :invalid_conversation_path} do
      files =
        root
        |> Path.join("**/*")
        |> Path.wildcard(match_dot: true)
        |> Enum.filter(&(File.regular?(&1) and not ignored_path?(&1)))

      {records, imported_files} =
        Enum.reduce(files, {[], 0}, fn file, {acc, count} ->
          case build_records_for_file(file, root, namespace, wing) do
            [] -> {acc, count}
            entries -> {acc ++ entries, count + 1}
          end
        end)

      {:ok, records, %{imported_files: imported_files, import_mode: :conversations}}
    end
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
         true <- String.valid?(content),
         {:ok, messages} <- parse_messages(path, content) do
      relative_path = Path.relative_to(path, root)

      messages
      |> pair_messages()
      |> Enum.with_index(1)
      |> Enum.map(fn {pair, index} ->
        chunk = Enum.map_join(pair, "\n", &"#{String.capitalize(&1.role)}: #{&1.content}")
        room = Heuristics.room_for_text(chunk)
        hall = Heuristics.hall_for_text(chunk)

        %{
          namespace: namespace,
          class: :episodic,
          kind: :conversation,
          text: chunk,
          content: %{
            source_file: relative_path,
            exchange_index: index,
            import_mode: "conversations",
            messages: pair
          },
          tags: [wing, room, hall, "conversation"],
          metadata: %{
            "mempalace" => %{
              "wing" => wing,
              "hall" => hall,
              "room" => room,
              "source_file" => relative_path,
              "source_kind" => "conversation",
              "importance" => 1.2
            }
          }
        }
      end)
    else
      _ -> []
    end
  end

  defp parse_messages(path, content) do
    case Path.extname(path) do
      ".jsonl" -> parse_jsonl_messages(content)
      ".json" -> parse_json_messages(content)
      _ -> parse_text_messages(content)
    end
  end

  defp parse_jsonl_messages(content) do
    messages =
      content
      |> String.split("\n", trim: true)
      |> Enum.map(&Jason.decode/1)
      |> Enum.filter(&match?({:ok, _}, &1))
      |> Enum.map(fn {:ok, item} -> to_message(item) end)
      |> Enum.reject(&is_nil/1)

    {:ok, messages}
  end

  defp parse_json_messages(content) do
    case Jason.decode(content) do
      {:ok, %{"messages" => messages}} -> {:ok, normalize_messages(messages)}
      {:ok, messages} when is_list(messages) -> {:ok, normalize_messages(messages)}
      {:ok, %{"conversation" => %{"messages" => messages}}} -> {:ok, normalize_messages(messages)}
      _ -> parse_text_messages(content)
    end
  end

  defp parse_text_messages(content) do
    messages =
      content
      |> String.split("\n")
      |> Enum.reduce({[], nil}, fn line, {acc, current} ->
        case Regex.run(~r/^(user|assistant|human|ai|system)\s*:\s*(.*)$/iu, line) do
          [_, role, text] ->
            next =
              case current do
                nil -> acc
                _ -> [current | acc]
              end

            {next, %{role: normalize_role(role), content: String.trim(text)}}

          _ ->
            case current do
              nil ->
                {acc, current}

              %{content: existing} = current ->
                {acc, %{current | content: String.trim(existing <> "\n" <> line)}}
            end
        end
      end)
      |> then(fn {acc, current} ->
        acc = if current, do: [current | acc], else: acc
        Enum.reverse(acc)
      end)

    {:ok, messages}
  end

  defp normalize_messages(messages) do
    messages
    |> Enum.map(&to_message/1)
    |> Enum.reject(&is_nil/1)
  end

  defp to_message(%{} = item) do
    role =
      Helpers.map_get(item, :role) ||
        Helpers.map_get(item, :speaker) ||
        Helpers.map_get(item, :author)

    content =
      Helpers.map_get(item, :content) ||
        Helpers.map_get(item, :text) ||
        Helpers.map_get(item, :message)

    case {normalize_role(role), normalize_content(content)} do
      {nil, _} ->
        nil

      {_, nil} ->
        nil

      {normalized_role, normalized_content} ->
        %{role: normalized_role, content: normalized_content}
    end
  end

  defp to_message(_item), do: nil

  defp pair_messages(messages) do
    messages
    |> Enum.chunk_by(& &1.role)
    |> Enum.flat_map(fn
      [%{role: "user"} | _] = chunk -> [chunk]
      [%{role: "assistant"} | _] = chunk -> [chunk]
      chunk -> [chunk]
    end)
    |> Enum.chunk_every(2)
    |> Enum.map(&List.flatten/1)
  end

  defp normalize_role(role) when is_binary(role) do
    role
    |> String.downcase()
    |> case do
      "human" -> "user"
      "ai" -> "assistant"
      "bot" -> "assistant"
      value -> value
    end
  end

  defp normalize_role(_role), do: nil

  defp normalize_content(nil), do: nil
  defp normalize_content(value) when is_binary(value), do: String.trim(value)
  defp normalize_content(value), do: inspect(value)
end
