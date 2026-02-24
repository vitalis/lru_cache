# Architecture: LRU + TTL Cache

## Module Diagram

```mermaid
classDiagram
    class LruCache {
        +fetch(server, request) response
        +start_link(opts) GenServer.on_start()
    }

    class LruCache.Server {
        <<GenServer>>
        -store_mod : module
        -store_state : term
        -upstream_mod : module
        -in_flight : map
        +start_link(opts) GenServer.on_start()
        +fetch(server, request) response
        -handle_call(:fetch, from, state)
        -handle_cast(:promote, state)
        -handle_info(task_result, state)
        -try_fast_read(server, key_hash)
    }

    class LruCache.Hashable {
        <<protocol>>
        +hash(request) non_neg_integer
    }

    class LruCache.TTL {
        <<protocol>>
        +ttl(response) pos_integer
    }

    class LruCache.Upstream {
        <<behaviour>>
        +fetch(request) response
    }

    class LruCache.Store {
        <<behaviour>>
        +new(cap) state
        +lookup(state, key_hash) hit | miss
        +put(state, key_hash, response) state
    }

    class LruCache.Store.Capped {
        <<V1>>
        -queue : :queue.queue()
        -entries : map
        -size : non_neg_integer
        -cap : pos_integer
    }

    class LruCache.Store.LRU {
        <<V2>>
        -entries : map
        -order_to_hash : map
        -counter : non_neg_integer
        -size : non_neg_integer
        -cap : pos_integer
    }

    class LruCache.Store.LruTtl {
        <<V3>>
        -entries : map
        -order_to_hash : map
        -counter : non_neg_integer
        -now_fn : function
        -cap : pos_integer
    }

    class LruCache.Store.EtsLruTtl {
        <<V4>>
        -ets : :ets.tid()
        -order : :gb_trees.tree()
        -counter : non_neg_integer
        -now_fn : function
        -cap : pos_integer
        +read(ets, key_hash, now_fn) hit | miss
        +promote(state, key_hash) state
    }

    class LruCache.Application {
        <<OTP Application>>
        +start(type, args)
    }

    LruCache --> LruCache.Server : delegates to
    LruCache.Server --> LruCache.Hashable : hashes requests
    LruCache.Server --> LruCache.Store : reads/writes cache
    LruCache.Server --> LruCache.Upstream : calls on miss
    LruCache.Server --> LruCache.Store.EtsLruTtl : fast read path (V4)
    LruCache.Store.Capped ..|> LruCache.Store : implements
    LruCache.Store.LRU ..|> LruCache.Store : implements
    LruCache.Store.LruTtl ..|> LruCache.Store : implements
    LruCache.Store.EtsLruTtl ..|> LruCache.Store : implements
    LruCache.Store.LruTtl --> LruCache.TTL : reads TTL
    LruCache.Store.EtsLruTtl --> LruCache.TTL : reads TTL
    LruCache.Application --> LruCache.Server : supervises
```

## Data Flow (V1–V3)

```mermaid
sequenceDiagram
    participant C as Caller
    participant S as LruCache.Server
    participant H as Hashable
    participant St as Store
    participant U as Upstream

    C->>S: fetch(request)
    S->>H: hash(request)
    H-->>S: key_hash

    S->>St: lookup(state, key_hash)

    alt Cache Hit
        St-->>S: {:hit, response, new_state}
        S-->>C: response
    else Cache Miss (new key)
        St-->>S: {:miss, state}
        Note over S: Check in_flight map
        S->>U: Task.async → fetch(request)
        Note over S: Store caller in in_flight[key_hash]
        Note over S: GenServer available for other calls
        U-->>S: response (via handle_info)
        S->>St: put(state, key_hash, response)
        St-->>S: new_state
        S-->>C: response
    else Cache Miss (key already in-flight)
        St-->>S: {:miss, state}
        Note over S: key_hash found in in_flight
        Note over S: Add caller to waiters list
        Note over S: Wait for existing Task
        U-->>S: response (via handle_info)
        S-->>C: response (reply to all waiters)
    end
```

## Data Flow (V4 — ETS Fast Path)

```mermaid
sequenceDiagram
    participant C as Caller
    participant E as ETS Table
    participant S as LruCache.Server
    participant St as Store.EtsLruTtl
    participant U as Upstream

    C->>E: :ets.lookup(key_hash)

    alt ETS Hit (not expired)
        E-->>C: {response, expires_at, order}
        C-->>C: response returned immediately
        C-)S: cast {:promote, key_hash}
        Note over S: Async — does not block caller
        S->>St: promote(state, key_hash)
        Note over St: Update :gb_trees order
    else ETS Miss or Expired
        E-->>C: [] or expired
        C->>S: call {:fetch, request}
        S->>St: lookup(state, key_hash)
        St-->>S: {:miss, state}
        Note over S: Check in_flight map
        S->>U: Task.async → fetch(request)
        U-->>S: response (via handle_info)
        S->>St: put(state, key_hash, response)
        Note over St: Write to ETS + :gb_trees
        S-->>C: response
    end
```

## Version Progression

```mermaid
graph TD
    V0[V0: Interface Layer]
    V1[V1: Basic Cache — Capped Capacity]
    V2[V2: LRU Cache — Distinct Entries]
    V3[V3: LRU + TTL — Expiry]
    V4[V4: Near Real-Time — O&#40;1&#41;]

    V0 --> V1
    V1 --> V2
    V2 --> V3
    V3 --> V4

    V0_D["Hashable protocol\nUpstream behaviour\nStore behaviour"]
    V1_D["Store.Capped\nServer GenServer\n:queue + Map"]
    V2_D["Store.LRU\nMap + counter + order_map\nLRU eviction on put"]
    V3_D["TTL protocol\nStore.LruTtl\nTime injection via :now_fn"]
    V4_D["Store.EtsLruTtl\nETS for O(1) reads\n:gb_trees for O(log n) eviction\nAsync promote via cast"]

    V0 --- V0_D
    V1 --- V1_D
    V2 --- V2_D
    V3 --- V3_D
    V4 --- V4_D

    style V0 fill:#4CAF50,color:#fff
    style V1 fill:#4CAF50,color:#fff
    style V2 fill:#4CAF50,color:#fff
    style V3 fill:#4CAF50,color:#fff
    style V4 fill:#4CAF50,color:#fff
    style V0_D fill:#E8F5E9
    style V1_D fill:#E8F5E9
    style V2_D fill:#E8F5E9
    style V3_D fill:#E8F5E9
    style V4_D fill:#E8F5E9
```

## Key Design Decisions

| Decision             | Choice                               | Rationale                                                            |
| -------------------- | ------------------------------------ | -------------------------------------------------------------------- |
| Request hashing      | `Hashable` protocol                  | Type-dispatch; exercise requires explicit hash function              |
| Upstream integration | `Upstream` behaviour                 | Configuration concern, compiler-checked contract                     |
| Storage abstraction  | `Store` behaviour                    | Swap V1/V2/V3/V4 without changing GenServer                          |
| V1 data structure    | `:queue` + Map with ref counts       | O(1) push/pop; duplicate tracking in window                          |
| V2 data structure    | Two Maps + monotonic counter         | Simplest correct LRU; O(n) eviction acceptable                       |
| V3 TTL design        | `TTL` protocol + `:now_fn` injection | Protocol for type-dispatch; injectable clock for deterministic tests |
| V3 promote semantics | Promote does NOT reset TTL           | Expiry is based on fetch time, not access time                       |
| Concurrency          | GenServer + in-flight coalescing     | Simple, correct, prevents cache stampede                             |
| V4 read path         | Direct ETS reads bypass GenServer    | O(1) cache hits without serialization bottleneck                     |
| V4 eviction          | `:gb_trees.take_smallest`            | O(log n) vs O(n) `Enum.min_by` on plain map                          |
| V4 promotion         | Async cast after ETS read            | Non-blocking; eventually consistent LRU order                        |
| V4 registry          | `:lru_cache_read_config` ETS table   | Lets `fetch/2` discover the data ETS table without a GenServer call  |

## Complexity Summary

| Operation     | V1 (Capped)        | V2 (LRU)           | V3 (LruTtl)        | V4 (EtsLruTtl)          |
| ------------- | ------------------ | ------------------ | ------------------ | ----------------------- |
| Cache hit     | O(1) via GenServer | O(1) via GenServer | O(1) via GenServer | O(1) direct ETS         |
| Cache miss    | O(1)               | O(1)               | O(1)               | O(1)                    |
| Eviction      | O(1) queue pop     | O(n) `Enum.min_by` | O(n) `Enum.min_by` | O(log n) `gb_trees`     |
| Promotion     | N/A                | O(1) map swap      | O(1) map swap      | O(log n) tree rebalance |
| TTL check     | N/A                | N/A                | O(1) comparison    | O(1) comparison         |
| Serialization | All ops            | All ops            | All ops            | Writes only             |
