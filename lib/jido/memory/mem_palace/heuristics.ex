defmodule Jido.Memory.MemPalace.Heuristics do
  @moduledoc false

  alias Jido.Memory.Record

  @room_keywords [
    {"auth", "auth"},
    {"oauth", "auth"},
    {"billing", "billing"},
    {"invoice", "billing"},
    {"database", "database"},
    {"postgres", "database"},
    {"queue", "queue"},
    {"deploy", "deploy"},
    {"infra", "infrastructure"},
    {"infrastructure", "infrastructure"},
    {"test", "testing"},
    {"benchmark", "benchmarks"},
    {"memory", "memory"},
    {"graph", "knowledge-graph"},
    {"search", "search"}
  ]

  @spec wing_from_namespace(String.t()) :: String.t()
  def wing_from_namespace(namespace) when is_binary(namespace) do
    namespace
    |> String.split(":")
    |> List.last()
    |> Kernel.||("general")
  end

  @spec hall_for_record(Record.t()) :: String.t()
  def hall_for_record(%Record{} = record) do
    cond do
      record.kind in [:fact, "decision", "fact"] -> "hall_facts"
      record.kind in [:preference, "preference"] -> "hall_preferences"
      record.kind in [:advice, "advice", :recommendation] -> "hall_advice"
      record.class == :episodic -> "hall_events"
      record.class == :semantic -> "hall_discoveries"
      true -> hall_for_text(record.text || inspect(record.content))
    end
  end

  @spec hall_for_text(String.t()) :: String.t()
  def hall_for_text(text) when is_binary(text) do
    downcased = String.downcase(text)

    cond do
      contains_any?(downcased, ["prefer", "favorite", "likes", "dislikes"]) ->
        "hall_preferences"

      contains_any?(downcased, ["recommend", "should", "advice"]) ->
        "hall_advice"

      contains_any?(downcased, ["decide", "decision", "choose", "switch"]) ->
        "hall_facts"

      contains_any?(downcased, ["error", "bug", "issue", "incident", "milestone", "session"]) ->
        "hall_events"

      true ->
        "hall_discoveries"
    end
  end

  @spec room_for_record(Record.t()) :: String.t()
  def room_for_record(%Record{} = record) do
    room_for_text((record.text || "") <> " " <> inspect(record.content))
  end

  @spec room_for_text(String.t()) :: String.t()
  def room_for_text(text) when is_binary(text) do
    downcased = String.downcase(text)

    Enum.find_value(@room_keywords, "general", fn {keyword, room} ->
      if String.contains?(downcased, keyword), do: room, else: nil
    end)
  end

  @spec room_for_path(Path.t() | String.t()) :: String.t()
  def room_for_path(path) do
    path
    |> to_string()
    |> String.replace(~r/[_\-\.]/u, " ")
    |> room_for_text()
  end

  defp contains_any?(text, terms), do: Enum.any?(terms, &String.contains?(text, &1))
end
