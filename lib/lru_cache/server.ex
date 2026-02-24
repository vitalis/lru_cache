defmodule LruCache.Server do
  @moduledoc """
  GenServer that coordinates cache access with high concurrency support.

  Handles:

  - Cache hit/miss routing via the configured `LruCache.Store`
  - Async upstream calls on cache miss via `Task.Supervisor`
  - In-flight request coalescing (prevents cache stampede)

  When multiple concurrent callers request the same uncached key, only one
  upstream call is made. All callers receive the response once it arrives.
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
    GenServer.call(server, {:fetch, request})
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

  # --- Private ---

  defp handle_miss(state, key_hash, request, from) do
    case Map.fetch(state.in_flight, key_hash) do
      {:ok, {waiters, request}} ->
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
