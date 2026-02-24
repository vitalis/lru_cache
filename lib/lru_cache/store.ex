defmodule LruCache.Store do
  @moduledoc """
  Behaviour for cache storage backends.

  Stores are pure data structures with no process dependencies.
  Each version of the cache (V1 capped, V2 LRU, V3 LRU+TTL) is a
  different implementation of this behaviour, while the GenServer
  coordinator remains unchanged.

  ## Why `lookup` returns new state

  In LRU caches, a hit updates the recency order — the entry moves to
  "most recently used." By having `lookup` return new state in both
  the hit and miss cases, the interface is honest about this from day one.
  """

  @type state :: term()

  @doc """
  Creates a new store with the given maximum capacity.
  """
  @callback new(cap :: pos_integer()) :: state()

  @doc """
  Looks up a cached response by key hash.

  Returns `{:hit, response, new_state}` on cache hit, or
  `{:miss, state}` on cache miss. State may change on hit
  (e.g., LRU order update).
  """
  @callback lookup(state(), key_hash :: non_neg_integer()) ::
              {:hit, response :: term(), state()} | {:miss, state()}

  @doc """
  Stores a response for the given key hash, evicting entries if needed.
  """
  @callback put(state(), key_hash :: non_neg_integer(), response :: term()) :: state()
end
