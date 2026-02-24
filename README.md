# LruCache

A progressive LRU + TTL cache implementation in Elixir, built as a technical exercise advancing through five versions (V0–V4).

## Prerequisites

This project uses [mise](https://mise.jdx.dev) to manage tool versions:

```bash
mise install
```

This installs the pinned versions of Erlang and Elixir from `mise.toml`.

## Quick Start

```bash
mix deps.get
mix test
```

## Architecture

See [docs/architecture.md](docs/architecture.md) for module diagrams, data flow sequences, and a complexity summary.

## Versions

| Version | Description                                                               | Store Module      |
| ------- | ------------------------------------------------------------------------- | ----------------- |
| V0      | Cache interface — `Hashable` protocol, `Upstream` and `Store` behaviours  | —                 |
| V1      | Basic cache with capped capacity (last CAP requests including duplicates) | `Store.Capped`    |
| V2      | LRU cache with distinct entries and recency promotion                     | `Store.LRU`       |
| V3      | LRU + TTL — responses expire after a configurable TTL                     | `Store.LruTtl`    |
| V4      | Near real-time O(1) reads via ETS, O(log n) eviction via `:gb_trees`      | `Store.EtsLruTtl` |
