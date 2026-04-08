defmodule Jido.Memory.MemPalace.TaxonomyTree do
  @moduledoc """
  Materialized MemPalace taxonomy tree.
  """

  @type room_node :: %{name: String.t(), count: non_neg_integer()}
  @type hall_node :: %{name: String.t(), count: non_neg_integer(), rooms: [room_node()]}
  @type wing_node :: %{name: String.t(), count: non_neg_integer(), halls: [hall_node()]}

  @type t :: %__MODULE__{
          namespace: String.t(),
          wings: [wing_node()],
          tunnels: [map()],
          total_drawers: non_neg_integer(),
          metadata: map()
        }

  defstruct namespace: nil, wings: [], tunnels: [], total_drawers: 0, metadata: %{}
end
