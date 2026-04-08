defmodule Jido.Memory.MemPalace.Fact do
  @moduledoc """
  Temporal knowledge-graph fact for MemPalace.
  """

  alias Jido.Memory.Helpers

  @type t :: %__MODULE__{
          id: String.t() | nil,
          namespace: String.t(),
          wing: String.t() | nil,
          subject: String.t(),
          predicate: String.t(),
          object: String.t(),
          valid_from: String.t() | nil,
          valid_to: String.t() | nil,
          confidence: float(),
          source_drawer_id: String.t() | nil,
          metadata: map()
        }

  defstruct [
    :id,
    :namespace,
    :wing,
    :subject,
    :predicate,
    :object,
    :valid_from,
    :valid_to,
    :confidence,
    :source_drawer_id,
    :metadata
  ]

  @spec new(map() | keyword()) :: {:ok, t()} | {:error, term()}
  def new(attrs) when is_list(attrs), do: new(Map.new(attrs))

  def new(attrs) when is_map(attrs) do
    namespace = Helpers.normalize_optional_string(Helpers.map_get(attrs, :namespace))
    subject = Helpers.normalize_optional_string(Helpers.map_get(attrs, :subject))
    predicate = Helpers.normalize_optional_string(Helpers.map_get(attrs, :predicate))
    object = Helpers.normalize_optional_string(Helpers.map_get(attrs, :object))

    cond do
      is_nil(namespace) ->
        {:error, :namespace_required}

      is_nil(subject) ->
        {:error, :subject_required}

      is_nil(predicate) ->
        {:error, :predicate_required}

      is_nil(object) ->
        {:error, :object_required}

      true ->
        {:ok,
         %__MODULE__{
           id: Helpers.normalize_optional_string(Helpers.map_get(attrs, :id)),
           namespace: namespace,
           wing: Helpers.normalize_optional_string(Helpers.map_get(attrs, :wing)),
           subject: subject,
           predicate: predicate,
           object: object,
           valid_from: normalize_optional_date(Helpers.map_get(attrs, :valid_from)),
           valid_to: normalize_optional_date(Helpers.map_get(attrs, :valid_to)),
           confidence: normalize_confidence(Helpers.map_get(attrs, :confidence, 1.0)),
           source_drawer_id:
             Helpers.normalize_optional_string(Helpers.map_get(attrs, :source_drawer_id)),
           metadata: Helpers.normalize_map(Helpers.map_get(attrs, :metadata, %{}))
         }}
    end
  end

  def new(_attrs), do: {:error, :invalid_fact}

  @spec new!(map() | keyword()) :: t()
  def new!(attrs) do
    case new(attrs) do
      {:ok, fact} -> fact
      {:error, reason} -> raise ArgumentError, "invalid MemPalace fact: #{inspect(reason)}"
    end
  end

  defp normalize_optional_date(nil), do: nil
  defp normalize_optional_date(%Date{} = date), do: Date.to_iso8601(date)

  defp normalize_optional_date(%DateTime{} = date),
    do: DateTime.to_date(date) |> Date.to_iso8601()

  defp normalize_optional_date(%NaiveDateTime{} = date),
    do: NaiveDateTime.to_date(date) |> Date.to_iso8601()

  defp normalize_optional_date(value) when is_binary(value), do: String.trim(value)
  defp normalize_optional_date(value), do: to_string(value)

  defp normalize_confidence(value) when is_integer(value), do: value / 1
  defp normalize_confidence(value) when is_float(value), do: value
  defp normalize_confidence(_value), do: 1.0
end
