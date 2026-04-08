defmodule Jido.Memory.MemPalace.Drawer do
  @moduledoc """
  Canonical MemPalace drawer representation.
  """

  alias Jido.Memory.Helpers
  alias Jido.Memory.Record
  alias Jido.Memory.MemPalace.Heuristics

  @type t :: %__MODULE__{
          id: String.t(),
          namespace: String.t(),
          wing: String.t(),
          hall: String.t(),
          room: String.t(),
          layer: String.t() | nil,
          text: String.t() | nil,
          content: map(),
          source_file: String.t() | nil,
          source_kind: String.t() | nil,
          class: Record.class(),
          kind: Record.kind(),
          tags: [String.t()],
          source: String.t() | nil,
          observed_at: integer(),
          expires_at: integer() | nil,
          importance: float(),
          metadata: map(),
          embedding: [float()]
        }

  defstruct [
    :id,
    :namespace,
    :wing,
    :hall,
    :room,
    :layer,
    :text,
    :content,
    :source_file,
    :source_kind,
    :class,
    :kind,
    :tags,
    :source,
    :observed_at,
    :expires_at,
    :importance,
    :metadata,
    :embedding
  ]

  @spec from_record(Record.t(), keyword()) :: t()
  def from_record(%Record{} = record, opts \\ []) do
    placement = placement_from_record(record, opts)

    %__MODULE__{
      id: record.id,
      namespace: record.namespace,
      wing: placement.wing,
      hall: placement.hall,
      room: placement.room,
      layer: placement.layer,
      text: record.text,
      content: Helpers.normalize_map(record.content),
      source_file: placement.source_file,
      source_kind: placement.source_kind,
      class: record.class,
      kind: record.kind,
      tags: record.tags,
      source: record.source,
      observed_at: record.observed_at,
      expires_at: record.expires_at,
      importance: placement.importance,
      metadata: placement.metadata,
      embedding: Keyword.get(opts, :embedding, [])
    }
  end

  @spec to_record(t()) :: Record.t()
  def to_record(%__MODULE__{} = drawer) do
    mempalace =
      %{
        "wing" => drawer.wing,
        "hall" => drawer.hall,
        "room" => drawer.room,
        "layer" => drawer.layer,
        "importance" => drawer.importance,
        "source_file" => drawer.source_file,
        "source_kind" => drawer.source_kind
      }
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)
      |> Map.new()

    metadata =
      drawer.metadata
      |> Helpers.normalize_map()
      |> Map.put("mempalace", mempalace)

    Record.new!(%{
      id: drawer.id,
      namespace: drawer.namespace,
      class: drawer.class,
      kind: drawer.kind,
      text: drawer.text,
      content: drawer.content,
      tags: drawer.tags,
      source: drawer.source,
      observed_at: drawer.observed_at,
      expires_at: drawer.expires_at,
      metadata: metadata
    })
  end

  @spec placement_from_record(Record.t(), keyword()) :: map()
  def placement_from_record(%Record{} = record, opts \\ []) do
    mempalace =
      case record.metadata do
        %{} = metadata -> Map.get(metadata, :mempalace, Map.get(metadata, "mempalace", %{}))
        _ -> %{}
      end
      |> Helpers.normalize_map()

    wing =
      Helpers.normalize_optional_string(Keyword.get(opts, :wing)) ||
        Helpers.normalize_optional_string(Helpers.map_get(mempalace, :wing)) ||
        Heuristics.wing_from_namespace(record.namespace)

    hall =
      Helpers.normalize_optional_string(Keyword.get(opts, :hall)) ||
        Helpers.normalize_optional_string(Helpers.map_get(mempalace, :hall)) ||
        Heuristics.hall_for_record(record)

    room =
      Helpers.normalize_optional_string(Keyword.get(opts, :room)) ||
        Helpers.normalize_optional_string(Helpers.map_get(mempalace, :room)) ||
        Heuristics.room_for_record(record)

    %{
      wing: wing || "general",
      hall: hall || "hall_events",
      room: room || "general",
      layer:
        Helpers.normalize_optional_string(Keyword.get(opts, :layer)) ||
          Helpers.normalize_optional_string(Helpers.map_get(mempalace, :layer)),
      source_file:
        Helpers.normalize_optional_string(Keyword.get(opts, :source_file)) ||
          Helpers.normalize_optional_string(Helpers.map_get(mempalace, :source_file)),
      source_kind:
        Helpers.normalize_optional_string(Keyword.get(opts, :source_kind)) ||
          Helpers.normalize_optional_string(Helpers.map_get(mempalace, :source_kind)) ||
          "record",
      importance:
        normalize_importance(
          Keyword.get(opts, :importance) || Helpers.map_get(mempalace, :importance)
        ),
      metadata: record.metadata
    }
  end

  defp normalize_importance(value) when is_integer(value), do: value / 1
  defp normalize_importance(value) when is_float(value), do: value
  defp normalize_importance(_value), do: 1.0
end
