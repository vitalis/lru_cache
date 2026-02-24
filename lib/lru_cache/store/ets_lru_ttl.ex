defmodule LruCache.Store.EtsLruTtl do
  @moduledoc """
  V4 LRU+TTL store backed by ETS for O(1) reads and `:gb_trees` for O(log n) eviction.

  Cache hits read directly from ETS without going through the GenServer,
  achieving near real-time O(1) amortized lookups. Only cache misses and
  writes are serialized through the GenServer.

  ## Data Structure

  - ETS table — `{key_hash, response, expires_at, order_key}` with `:read_concurrency`
  - `:gb_trees` — ordered tree of `order_key => key_hash` for O(log n) LRU eviction
  - `:counter` — monotonically increasing integer for access ordering
  - `:now_fn` — injectable clock for deterministic testing

  ## Read Path (O(1), no GenServer)

  `read/3` performs a direct ETS lookup + TTL check from the caller's process.
  On hit, the caller sends an async promote cast to the GenServer.

  ## Write Path (serialized through GenServer)

  `put/3` and `promote/2` are called within the GenServer process.
  Eviction uses `:gb_trees.take_smallest/1` for O(log n) min extraction.
  """

  @behaviour LruCache.Store

  alias LruCache.TTL

  defstruct [:cap, :now_fn, :ets, order: :gb_trees.empty(), counter: 0, size: 0]

  @impl true
  def new(cap) when is_integer(cap) and cap > 0 do
    new(cap, [])
  end

  @spec new(pos_integer(), keyword()) :: %__MODULE__{}
  def new(cap, opts) when is_integer(cap) and cap > 0 do
    now_fn = Keyword.get(opts, :now_fn, fn -> System.monotonic_time(:second) end)
    ets = :ets.new(:lru_cache_data, [:set, :public, read_concurrency: true])

    %__MODULE__{cap: cap, now_fn: now_fn, ets: ets}
  end

  @doc """
  Fast read path — callable from any process, no state mutation.

  Returns `{:hit, response}` or `:miss`.
  """
  @spec read(:ets.tid(), non_neg_integer(), (-> integer())) :: {:hit, term()} | :miss
  def read(ets, key_hash, now_fn) do
    case :ets.lookup(ets, key_hash) do
      [{^key_hash, response, expires_at, _order}] ->
        if now_fn.() >= expires_at, do: :miss, else: {:hit, response}

      [] ->
        :miss
    end
  end

  @impl true
  def lookup(%__MODULE__{ets: ets, now_fn: now_fn} = state, key_hash) do
    case :ets.lookup(ets, key_hash) do
      [{^key_hash, response, expires_at, _order}] ->
        if now_fn.() >= expires_at do
          {:miss, remove_entry(state, key_hash)}
        else
          {:hit, response, promote(state, key_hash)}
        end

      [] ->
        {:miss, state}
    end
  end

  @impl true
  def put(%__MODULE__{ets: ets, now_fn: now_fn} = state, key_hash, response) do
    expires_at = now_fn.() + TTL.ttl(response)

    case :ets.lookup(ets, key_hash) do
      [{^key_hash, _, _, _}] ->
        state
        |> update_entry(key_hash, response, expires_at)
        |> promote(key_hash)

      [] ->
        state
        |> maybe_evict()
        |> insert(key_hash, response, expires_at)
    end
  end

  @doc """
  Promotes an entry to most-recently-used position.

  Safe to call even if the entry has been evicted since the read
  (no-op in that case). Called by the GenServer on async promote casts.
  """
  @spec promote(%__MODULE__{}, non_neg_integer()) :: %__MODULE__{}
  def promote(%__MODULE__{ets: ets, order: tree, counter: counter} = state, key_hash) do
    case :ets.lookup(ets, key_hash) do
      [{^key_hash, response, expires_at, old_order}] ->
        new_counter = counter + 1
        new_tree = :gb_trees.insert(new_counter, key_hash, :gb_trees.delete(old_order, tree))
        :ets.insert(ets, {key_hash, response, expires_at, new_counter})
        %{state | order: new_tree, counter: new_counter}

      [] ->
        state
    end
  end

  defp update_entry(%__MODULE__{ets: ets} = state, key_hash, response, expires_at) do
    [{^key_hash, _old_response, _old_expires, order_key}] = :ets.lookup(ets, key_hash)
    :ets.insert(ets, {key_hash, response, expires_at, order_key})
    state
  end

  defp insert(
         %__MODULE__{ets: ets, order: tree, counter: counter, size: size} = state,
         key_hash,
         response,
         expires_at
       ) do
    new_counter = counter + 1
    :ets.insert(ets, {key_hash, response, expires_at, new_counter})
    new_tree = :gb_trees.insert(new_counter, key_hash, tree)
    %{state | order: new_tree, counter: new_counter, size: size + 1}
  end

  defp remove_entry(%__MODULE__{ets: ets, order: tree, size: size} = state, key_hash) do
    case :ets.lookup(ets, key_hash) do
      [{^key_hash, _response, _expires_at, order_key}] ->
        :ets.delete(ets, key_hash)
        new_tree = :gb_trees.delete(order_key, tree)
        %{state | order: new_tree, size: size - 1}

      [] ->
        state
    end
  end

  defp maybe_evict(%__MODULE__{size: size, cap: cap} = state) when size < cap, do: state

  defp maybe_evict(%__MODULE__{ets: ets, order: tree, size: size} = state) do
    {_min_order, evicted_hash, new_tree} = :gb_trees.take_smallest(tree)
    :ets.delete(ets, evicted_hash)
    %{state | order: new_tree, size: size - 1}
  end
end
