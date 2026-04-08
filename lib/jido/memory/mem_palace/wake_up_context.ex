defmodule Jido.Memory.MemPalace.WakeUpContext do
  @moduledoc """
  Layered wake-up bundle for a MemPalace namespace.
  """

  @type t :: %__MODULE__{
          namespace: String.t(),
          identity: String.t(),
          essential_story: String.t(),
          on_demand: String.t(),
          deep_search: String.t(),
          aaak: String.t() | nil,
          metadata: map()
        }

  defstruct namespace: nil,
            identity: "",
            essential_story: "",
            on_demand: "",
            deep_search: "",
            aaak: nil,
            metadata: %{}
end
