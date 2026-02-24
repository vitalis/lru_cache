defmodule LruCache.Store.LruTtl do
  @moduledoc """
  V3 LRU cache store with TTL expiry.

  Extends the V2 LRU eviction with time-based expiry. A cached entry is
  served only if it is within the last CAP distinct requests AND its
  response TTL has not expired.

  Expired entries are removed eagerly on lookup, freeing slots for new entries.

  ## Data Structure

  - `:entries` — map of `hash => {response, order_key, expires_at}`
  - `:order_to_hash` — map of `order_key => hash` for finding the LRU entry
  - `:counter` — monotonically increasing integer for ordering access recency
  - `:now_fn` — zero-arity function returning current time in seconds

  ## Time Injection

  For deterministic testing, pass a custom `:now_fn` via `new/2`:

      clock = :atomics.new(1, signed: true)
      state = LruTtl.new(100, now_fn: fn -> :atomics.get(clock, 1) end)

  """

  @behaviour LruCache.Store

  alias LruCache.TTL

  defstruct [:cap, :now_fn, entries: %{}, order_to_hash: %{}, counter: 0, size: 0]

  @impl true
  def new(cap) when is_integer(cap) and cap > 0 do
    new(cap, [])
  end

  @doc """
  Creates a new store with the given capacity and options.

  ## Options

    * `:now_fn` — zero-arity function returning current time in seconds.
      Defaults to `System.monotonic_time(:second)`.

  """
  @spec new(pos_integer(), keyword()) :: %__MODULE__{}
  def new(cap, opts) when is_integer(cap) and cap > 0 do
    now_fn = Keyword.get(opts, :now_fn, fn -> System.monotonic_time(:second) end)
    %__MODULE__{cap: cap, now_fn: now_fn}
  end

  @impl true
  def lookup(%__MODULE__{entries: entries, now_fn: now_fn} = state, key_hash) do
    case Map.fetch(entries, key_hash) do
      {:ok, {response, _order_key, expires_at}} ->
        if now_fn.() >= expires_at do
          {:miss, remove_entry(state, key_hash)}
        else
          {:hit, response, promote(state, key_hash)}
        end

      :error ->
        {:miss, state}
    end
  end

  @impl true
  def put(%__MODULE__{entries: entries, now_fn: now_fn} = state, key_hash, response) do
    expires_at = now_fn.() + TTL.ttl(response)

    case Map.fetch(entries, key_hash) do
      {:ok, _} ->
        state
        |> update_entry(key_hash, response, expires_at)
        |> promote(key_hash)

      :error ->
        state
        |> maybe_evict()
        |> insert(key_hash, response, expires_at)
    end
  end

  # Moves an existing entry to the most-recently-used position.
  # Does NOT reset the TTL — expiry is based on when the response was fetched.
  defp promote(
         %__MODULE__{entries: entries, order_to_hash: order_to_hash, counter: counter} = state,
         key_hash
       ) do
    {response, old_order, expires_at} = Map.fetch!(entries, key_hash)
    new_counter = counter + 1

    %{
      state
      | entries: Map.put(entries, key_hash, {response, new_counter, expires_at}),
        order_to_hash: order_to_hash |> Map.delete(old_order) |> Map.put(new_counter, key_hash),
        counter: new_counter
    }
  end

  defp update_entry(%__MODULE__{entries: entries} = state, key_hash, response, expires_at) do
    {_old_response, order_key, _old_expires_at} = Map.fetch!(entries, key_hash)
    %{state | entries: Map.put(entries, key_hash, {response, order_key, expires_at})}
  end

  defp insert(
         %__MODULE__{
           entries: entries,
           order_to_hash: order_to_hash,
           counter: counter,
           size: size
         } = state,
         key_hash,
         response,
         expires_at
       ) do
    new_counter = counter + 1

    %{
      state
      | entries: Map.put(entries, key_hash, {response, new_counter, expires_at}),
        order_to_hash: Map.put(order_to_hash, new_counter, key_hash),
        counter: new_counter,
        size: size + 1
    }
  end

  defp remove_entry(
         %__MODULE__{entries: entries, order_to_hash: order_to_hash, size: size} = state,
         key_hash
       ) do
    {_response, order_key, _expires_at} = Map.fetch!(entries, key_hash)

    %{
      state
      | entries: Map.delete(entries, key_hash),
        order_to_hash: Map.delete(order_to_hash, order_key),
        size: size - 1
    }
  end

  defp maybe_evict(%__MODULE__{size: size, cap: cap} = state) when size < cap, do: state

  defp maybe_evict(
         %__MODULE__{entries: entries, order_to_hash: order_to_hash, size: size} = state
       ) do
    {min_order, evicted_hash} = Enum.min_by(order_to_hash, fn {order, _hash} -> order end)

    %{
      state
      | entries: Map.delete(entries, evicted_hash),
        order_to_hash: Map.delete(order_to_hash, min_order),
        size: size - 1
    }
  end
end
