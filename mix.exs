defmodule JidoMemoryMempalace.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/agentjido/jido_memory_mempalace"

  def project do
    [
      app: :jido_memory_mempalace,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "Jido Memory MemPalace",
      source_url: @source_url,
      description: "MemPalace provider adapter package for Jido.Memory",
      package: package()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {JidoMemoryMempalace.Application, []}
    ]
  end

  defp deps do
    [
      {:jido_memory, path: "../jido_memory"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, "~> 0.18"},
      {:postgrex, ">= 0.0.0"},
      {:jason, "~> 1.4"}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url}
    ]
  end
end
