defmodule LruCache.Store.LRU do
  @moduledoc """
  V2 LRU cache store with distinct entries.

  Stores at most CAP distinct request-response pairs. On cache hit,
  the entry is promoted to most-recently-used. When the store is full,
  the least recently used entry is evicted.

  ## Data Structure

  - `:entries` — map of `hash => {response, order_key}` for O(1) lookup
  - `:order_to_hash` — map of `order_key => hash` for finding the LRU entry
  - `:counter` — monotonically increasing integer for ordering access recency
  """

  @behaviour LruCache.Store

  defstruct [:cap, entries: %{}, order_to_hash: %{}, counter: 0, size: 0]

  @impl true
  def new(cap) when is_integer(cap) and cap > 0 do
    %__MODULE__{cap: cap}
  end

  @impl true
  def lookup(%__MODULE__{entries: entries} = state, key_hash) do
    case Map.fetch(entries, key_hash) do
      {:ok, {response, _order_key}} ->
        {:hit, response, promote(state, key_hash)}

      :error ->
        {:miss, state}
    end
  end

  @impl true
  def put(%__MODULE__{entries: entries} = state, key_hash, response) do
    case Map.fetch(entries, key_hash) do
      {:ok, _} ->
        # Key already exists — update response and promote
        state
        |> update_response(key_hash, response)
        |> promote(key_hash)

      :error ->
        # New key — evict if full, then insert
        state
        |> maybe_evict()
        |> insert(key_hash, response)
    end
  end

  # Moves an existing entry to the most-recently-used position.
  defp promote(
         %__MODULE__{entries: entries, order_to_hash: order_to_hash, counter: counter} = state,
         key_hash
       ) do
    {response, old_order} = Map.fetch!(entries, key_hash)
    new_counter = counter + 1

    %{
      state
      | entries: Map.put(entries, key_hash, {response, new_counter}),
        order_to_hash: order_to_hash |> Map.delete(old_order) |> Map.put(new_counter, key_hash),
        counter: new_counter
    }
  end

  defp update_response(%__MODULE__{entries: entries} = state, key_hash, response) do
    {_old_response, order_key} = Map.fetch!(entries, key_hash)
    %{state | entries: Map.put(entries, key_hash, {response, order_key})}
  end

  defp insert(
         %__MODULE__{
           entries: entries,
           order_to_hash: order_to_hash,
           counter: counter,
           size: size
         } = state,
         key_hash,
         response
       ) do
    new_counter = counter + 1

    %{
      state
      | entries: Map.put(entries, key_hash, {response, new_counter}),
        order_to_hash: Map.put(order_to_hash, new_counter, key_hash),
        counter: new_counter,
        size: size + 1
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
