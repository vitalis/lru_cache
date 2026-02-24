defmodule LruCache.Server do
  @moduledoc """
  GenServer that coordinates cache access with high concurrency support.

  Handles:

  - Cache hit/miss routing via the configured `LruCache.Store`
  - Async upstream calls on cache miss via `Task.Supervisor`
  - In-flight request coalescing (prevents cache stampede)
  - V4 fast-read path: ETS reads bypass the GenServer entirely

  When multiple concurrent callers request the same uncached key, only one
  upstream call is made. All callers receive the response once it arrives.

  ## V4 Fast Path

  When the store supports direct reads (e.g. `Store.EtsLruTtl`), `fetch/2`
  reads from ETS in the caller's process. Cache hits never touch the GenServer.
  LRU promotion is sent as an async cast. Only misses go through GenServer.
  """

  use GenServer

  alias LruCache.Hashable

  defstruct [:store_mod, :store_state, :upstream_mod, in_flight: %{}, refs: %{}]

  # --- Public API ---

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name)
    server_opts = if name, do: [name: name], else: []
    GenServer.start_link(__MODULE__, opts, server_opts)
  end

  @spec fetch(GenServer.server(), term()) :: term()
  def fetch(server, request) do
    key_hash = Hashable.hash(request)

    case try_fast_read(server, key_hash) do
      {:hit, response} ->
        GenServer.cast(server, {:promote, key_hash})
        response

      :miss ->
        GenServer.call(server, {:fetch, request})
    end
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(opts) do
    store_mod = Keyword.fetch!(opts, :store)
    upstream_mod = Keyword.fetch!(opts, :upstream)
    cap = Keyword.fetch!(opts, :cap)
    store_opts = Keyword.get(opts, :store_opts, [])

    store_state =
      case store_opts do
        [] -> store_mod.new(cap)
        opts -> store_mod.new(cap, opts)
      end

    # Register V4 fast-read config if the store supports direct reads
    if function_exported?(store_mod, :read, 3) do
      :ets.insert(:lru_cache_read_config, {self(), store_state.ets, store_state.now_fn})
    end

    state = %__MODULE__{
      store_mod: store_mod,
      store_state: store_state,
      upstream_mod: upstream_mod
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:fetch, request}, from, state) do
    key_hash = Hashable.hash(request)

    case state.store_mod.lookup(state.store_state, key_hash) do
      {:hit, response, new_store_state} ->
        {:reply, response, %{state | store_state: new_store_state}}

      {:miss, new_store_state} ->
        handle_miss(%{state | store_state: new_store_state}, key_hash, request, from)
    end
  end

  # Task completed successfully
  @impl true
  def handle_info({ref, response}, state) when is_reference(ref) do
    case Map.pop(state.refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {key_hash, new_refs} ->
        Process.demonitor(ref, [:flush])

        {waiters, _request} = Map.fetch!(state.in_flight, key_hash)
        new_store_state = state.store_mod.put(state.store_state, key_hash, response)

        for waiter <- waiters, do: GenServer.reply(waiter, response)

        {:noreply,
         %{
           state
           | refs: new_refs,
             in_flight: Map.delete(state.in_flight, key_hash),
             store_state: new_store_state
         }}
    end
  end

  # Task failed
  @impl true
  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case Map.pop(state.refs, ref) do
      {nil, _refs} ->
        {:noreply, state}

      {key_hash, new_refs} ->
        {waiters, _request} = Map.fetch!(state.in_flight, key_hash)

        for waiter <- waiters do
          GenServer.reply(waiter, {:error, {:upstream_failure, reason}})
        end

        {:noreply, %{state | refs: new_refs, in_flight: Map.delete(state.in_flight, key_hash)}}
    end
  end

  # Async LRU promotion from V4 fast-read path
  @impl true
  def handle_cast({:promote, key_hash}, state) do
    new_store_state = state.store_mod.promote(state.store_state, key_hash)
    {:noreply, %{state | store_state: new_store_state}}
  end

  @impl true
  def terminate(_reason, _state) do
    :ets.delete(:lru_cache_read_config, self())
  rescue
    ArgumentError -> :ok
  end

  # --- Private ---

  # Attempts a direct ETS read for V4 stores that support it.
  # Returns {:hit, response} or :miss.
  defp try_fast_read(server, key_hash) do
    case :ets.whereis(:lru_cache_read_config) do
      :undefined ->
        :miss

      table ->
        case :ets.lookup(table, server) do
          [{_, ets, now_fn}] ->
            LruCache.Store.EtsLruTtl.read(ets, key_hash, now_fn)

          [] ->
            :miss
        end
    end
  rescue
    ArgumentError -> :miss
  end

  defp handle_miss(state, key_hash, request, from) do
    case Map.fetch(state.in_flight, key_hash) do
      {:ok, {waiters, _request}} ->
        # Same key already in-flight — join the wait list
        new_in_flight = Map.put(state.in_flight, key_hash, {[from | waiters], request})
        {:noreply, %{state | in_flight: new_in_flight}}

      :error ->
        # New miss — spawn async upstream call
        task =
          Task.Supervisor.async_nolink(LruCache.TaskSupervisor, fn ->
            state.upstream_mod.fetch(request)
          end)

        new_in_flight = Map.put(state.in_flight, key_hash, {[from], request})
        new_refs = Map.put(state.refs, task.ref, key_hash)
        {:noreply, %{state | in_flight: new_in_flight, refs: new_refs}}
    end
  end
end
