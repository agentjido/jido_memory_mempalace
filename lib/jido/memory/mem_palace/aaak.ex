defmodule Jido.Memory.MemPalace.AAAK do
  @moduledoc """
  Small, deterministic AAAK-inspired text codec for offline wake-up compression.
  """

  @separator "\n---\n"

  @spec encode(binary(), keyword()) :: {:ok, binary()}
  def encode(text, opts \\ []) do
    text = normalize_text(text)
    max_terms = Keyword.get(opts, :max_terms, 12)

    tokens =
      Regex.scan(~r/[A-Za-z][A-Za-z0-9_:-]{3,}/u, text)
      |> List.flatten()

    replacements =
      tokens
      |> Enum.frequencies()
      |> Enum.filter(fn {_token, count} -> count > 1 end)
      |> Enum.sort_by(fn {token, count} -> {-count, token} end)
      |> Enum.take(max_terms)
      |> Enum.with_index(1)
      |> Enum.map(fn {{token, _count}, index} -> {"@#{index}", token} end)

    encoded =
      Enum.reduce(replacements, text, fn {code, token}, acc ->
        Regex.replace(~r/\b#{Regex.escape(token)}\b/u, acc, code)
      end)

    registry =
      replacements
      |> Enum.map_join("\n", fn {code, token} -> "#{code}=#{token}" end)

    body =
      case registry do
        "" -> text
        _ -> "AAAK v1\n" <> registry <> @separator <> encoded
      end

    {:ok, body}
  end

  @spec decode(binary()) :: {:ok, binary()} | {:error, term()}
  def decode("AAAK v1\n" <> rest) do
    case String.split(rest, @separator, parts: 2) do
      [registry, body] ->
        decoded =
          registry
          |> String.split("\n", trim: true)
          |> Enum.reverse()
          |> Enum.reduce(body, fn line, acc ->
            case String.split(line, "=", parts: 2) do
              [code, token] -> String.replace(acc, code, token)
              _ -> acc
            end
          end)

        {:ok, decoded}

      _ ->
        {:error, :invalid_aaak}
    end
  end

  def decode(text) when is_binary(text), do: {:ok, text}
  def decode(_text), do: {:error, :invalid_aaak}

  defp normalize_text(%Jido.Memory.MemPalace.WakeUpContext{} = context) do
    Enum.join(
      [
        context.identity,
        context.essential_story,
        context.on_demand,
        context.deep_search
      ],
      "\n"
    )
  end

  defp normalize_text(text) when is_binary(text), do: text
  defp normalize_text(text), do: inspect(text)
end
