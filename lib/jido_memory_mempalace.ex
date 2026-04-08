defmodule JidoMemoryMempalace do
  @moduledoc """
  Entry point for the MemPalace provider package.
  """

  @doc "Returns the provider module exported by this package."
  @spec provider() :: module()
  def provider, do: Jido.Memory.Provider.MemPalace
end
