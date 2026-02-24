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
        -handle_info(task_result, state)
    }

    class LruCache.Hashable {
        <<protocol>>
        +hash(request) non_neg_integer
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

    class LruCache.Application {
        <<OTP Application>>
        +start(type, args)
    }

    LruCache --> LruCache.Server : delegates to
    LruCache.Server --> LruCache.Hashable : hashes requests
    LruCache.Server --> LruCache.Store : reads/writes cache
    LruCache.Server --> LruCache.Upstream : calls on miss
    LruCache.Store.Capped ..|> LruCache.Store : implements
    LruCache.Store.LRU ..|> LruCache.Store : implements
    LruCache.Application --> LruCache.Server : supervises
```

## Data Flow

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
    V3_D["TTL on response structs\nExpiry check in lookup\nRe-fetch on expiry"]
    V4_D["ETS for O(1) reads\n:gb_trees for ordering\nGenServer writes only"]

    V0 --- V0_D
    V1 --- V1_D
    V2 --- V2_D
    V3 --- V3_D
    V4 --- V4_D

    style V0 fill:#4CAF50,color:#fff
    style V1 fill:#4CAF50,color:#fff
    style V2 fill:#4CAF50,color:#fff
    style V3 fill:#90CAF9,color:#000
    style V4 fill:#90CAF9,color:#000
    style V0_D fill:#E8F5E9
    style V1_D fill:#E8F5E9
    style V2_D fill:#E8F5E9
    style V3_D fill:#E3F2FD
    style V4_D fill:#E3F2FD
```

## Key Design Decisions

| Decision             | Choice                           | Rationale                                               |
| -------------------- | -------------------------------- | ------------------------------------------------------- |
| Request hashing      | `Hashable` protocol              | Type-dispatch; exercise requires explicit hash function |
| Upstream integration | `Upstream` behaviour             | Configuration concern, compiler-checked contract        |
| Storage abstraction  | `Store` behaviour                | Swap V1/V2/V3/V4 without changing GenServer             |
| V1 data structure    | `:queue` + Map with counts       | O(1) push/pop; duplicate tracking in window             |
| V2 data structure    | Two Maps + monotonic counter     | Simplest correct LRU; O(n) eviction acceptable          |
| Concurrency          | GenServer + in-flight coalescing | Simple, correct, prevents cache stampede                |
| V4 upgrade path      | ETS reads + `:gb_trees`          | Designed for, not built yet                             |

### Legend

- **Green (V0–V2):** Current implementation scope
- **Blue (V3–V4):** Future scope, interfaces designed to accommodate
