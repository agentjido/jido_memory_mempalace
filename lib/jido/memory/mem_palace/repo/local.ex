defmodule Jido.Memory.MemPalace.Repo.Local do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :jido_memory_mempalace,
    adapter: Ecto.Adapters.SQLite3
end
