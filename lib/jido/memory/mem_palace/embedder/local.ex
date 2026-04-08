defmodule Jido.Memory.MemPalace.Embedder.Local do
  @moduledoc """
  Offline deterministic embedder used as the package default.
  """

  @behaviour Jido.Memory.MemPalace.Embedder

  @default_dimensions 32

  @impl true
  def embed(texts, opts \\ []) when is_list(texts) do
    dimensions = Keyword.get(opts, :dimensions, @default_dimensions)

    {:ok,
     Enum.map(texts, fn text ->
       text
       |> normalize_text()
       |> tokenize()
       |> to_vector(dimensions)
     end)}
  end

  defp normalize_text(nil), do: ""
  defp normalize_text(text) when is_binary(text), do: text
  defp normalize_text(text), do: inspect(text)

  defp tokenize(text) do
    Regex.scan(~r/[a-zA-Z0-9_:-]+/u, String.downcase(text))
    |> List.flatten()
  end

  defp to_vector([], dimensions), do: List.duplicate(0.0, dimensions)

  defp to_vector(tokens, dimensions) do
    counts =
      Enum.reduce(tokens, %{}, fn token, acc ->
        index = :erlang.phash2(token, dimensions)
        Map.update(acc, index, 1.0, &(&1 + 1.0))
      end)

    magnitude =
      counts
      |> Map.values()
      |> Enum.reduce(0.0, fn value, acc -> acc + value * value end)
      |> :math.sqrt()

    magnitude = if magnitude == 0.0, do: 1.0, else: magnitude

    for idx <- 0..(dimensions - 1) do
      Map.get(counts, idx, 0.0) / magnitude
    end
  end
end
