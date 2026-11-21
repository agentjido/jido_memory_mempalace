# Jido Memory MemPalace

> [!IMPORTANT]
> **This standalone provider is planned for deprecation.** [Jido Memory](https://github.com/agentjido/jido_memory) is the destination for the MemPalace provider.
>
> Verify provider availability, configuration, and access to existing data before changing dependencies.

`jido_memory_mempalace` provides a `Jido.Memory.Provider` implementation for
MemPalace-style memory systems.

## Current State

The package is wired to the canonical `jido_memory` provider contract and ships
with a development shim adapter:

- provider module: `Jido.Memory.Provider.MemPalace`
- default adapter: `Jido.Memory.MemPalace.Adapter.Basic`
- runtime alias support: `provider: :mempalace`

The shim uses `Jido.Memory.Provider.Basic` underneath so the package is fully
contract-testable before a real MemPalace transport is added.

## Installation

Add the dependency alongside `jido_memory`:

```elixir
defp deps do
  [
    {:jido_memory, path: "../jido_memory"},
    {:jido_memory_mempalace, path: "../jido_memory_mempalace"}
  ]
end
```

## Usage

```elixir
{:ok, result} =
  Jido.Memory.Runtime.retrieve(%{id: "agent-1"}, %{text_contains: "memory"},
    provider: :mempalace,
    provider_opts: [
      namespace: "agent:agent-1",
      store: {Jido.Memory.Store.ETS, [table: :mempalace_demo]}
    ]
  )
```

To integrate a real backend later, provide an adapter module through
`provider_opts[:adapter]`.
