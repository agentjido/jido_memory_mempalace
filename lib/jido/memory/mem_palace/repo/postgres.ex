defmodule Jido.Memory.MemPalace.Repo.Postgres do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :jido_memory_mempalace,
    adapter: Ecto.Adapters.Postgres
end
