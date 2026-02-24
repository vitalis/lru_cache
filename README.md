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

## Production Roadmap

Things I would add before deploying this to production:

- **Observability** — `:telemetry` events on cache hit, miss, eviction, and upstream latency
- **Logging** — `Logger` for upstream failures and cache lifecycle events
- **Benchmarks** — Benchee suite comparing V1–V4 throughput under concurrent load
- **Static analysis** — `mix dialyzer` for type checking, `mix credo --strict` for linting
- **CI** — GitHub Actions running `mix test --cover`, format check, and credo on every push
- **Metrics** — hit rate, eviction rate, and TTL expiry rate as Telemetry.Metrics for dashboards
