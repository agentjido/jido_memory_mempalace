defmodule Jido.Memory.MemPalace.Adapter.Basic do
  @moduledoc """
  Legacy compatibility marker for callers that still configure MemPalace through
  `adapter: Jido.Memory.MemPalace.Adapter.Basic`.

  The native provider now maps this adapter alias to the local MemPalace backend.
  """

  @doc false
  @spec backend_alias() :: :local
  def backend_alias, do: :local
end
