defmodule LruCache.Store.Capped do
  @moduledoc """
  V1 cache store with capped capacity.

  Tracks the last CAP requests in a FIFO queue, including duplicate requests.
  A cached entry is valid as long as its request hash appears at least once
  in the queue window.

  ## Data Structure

  - `:queue` — FIFO of size CAP recording every request hash (including dupes)
  - `:entries` — map of `hash => {response, ref_count}` where ref_count
    tracks how many times this hash appears in the queue
  """

  @behaviour LruCache.Store

  defstruct [:cap, queue: :queue.new(), entries: %{}, size: 0]

  @impl true
  def new(cap) when is_integer(cap) and cap > 0 do
    %__MODULE__{cap: cap}
  end

  @impl true
  def lookup(%__MODULE__{entries: entries} = state, key_hash) do
    case Map.fetch(entries, key_hash) do
      {:ok, {response, _ref_count}} ->
        {:hit, response, record_access(state, key_hash)}

      :error ->
        {:miss, state}
    end
  end

  @impl true
  def put(%__MODULE__{} = state, key_hash, response) do
    state
    |> store_entry(key_hash, response)
    |> record_access(key_hash)
  end

  # Stores or updates the response for a key hash without touching the queue.
  # Preserves existing ref_count if the entry already exists.
  defp store_entry(%__MODULE__{entries: entries} = state, key_hash, response) do
    new_entries =
      case Map.fetch(entries, key_hash) do
        {:ok, {_old_response, ref_count}} -> Map.put(entries, key_hash, {response, ref_count})
        :error -> Map.put(entries, key_hash, {response, 0})
      end

    %{state | entries: new_entries}
  end

  # Pushes key_hash onto the queue, increments its ref_count, and evicts if over capacity.
  defp record_access(%__MODULE__{queue: queue, entries: entries, size: size} = state, key_hash) do
    {response, ref_count} = Map.fetch!(entries, key_hash)

    %{
      state
      | queue: :queue.in(key_hash, queue),
        entries: Map.put(entries, key_hash, {response, ref_count + 1}),
        size: size + 1
    }
    |> maybe_evict()
  end

  defp maybe_evict(%__MODULE__{size: size, cap: cap} = state) when size <= cap, do: state

  defp maybe_evict(%__MODULE__{queue: queue, entries: entries, size: size} = state) do
    {{:value, evicted_hash}, new_queue} = :queue.out(queue)
    {response, ref_count} = Map.fetch!(entries, evicted_hash)

    new_entries =
      if ref_count <= 1 do
        Map.delete(entries, evicted_hash)
      else
        Map.put(entries, evicted_hash, {response, ref_count - 1})
      end

    %{state | queue: new_queue, entries: new_entries, size: size - 1}
  end
end
