defmodule Jido.Memory.MemPalace.Embedder do
  @moduledoc """
  Behaviour for MemPalace embedding providers.
  """

  @callback embed([String.t()], keyword()) :: {:ok, [[float()]]} | {:error, term()}
end
