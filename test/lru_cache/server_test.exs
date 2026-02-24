defmodule LruCache.ServerTest do
  use ExUnit.Case

  alias LruCache.Test.{Request, Response, Upstream}

  defp start_upstream(response_fn \\ nil) do
    if Process.whereis(Upstream), do: Agent.stop(Upstream)

    response_fn =
      response_fn ||
        fn %Request{id: id} ->
          %Response{request_id: id, data: "response_#{id}"}
        end

    {:ok, _} = Upstream.start_link(response_fn)
  end

  defp start_cache(opts \\ []) do
    cap = Keyword.get(opts, :cap, 3)

    {:ok, cache} =
      LruCache.start_link(
        upstream: Upstream,
        store: LruCache.Store.Capped,
        cap: cap
      )

    cache
  end

  setup do
    start_upstream()
    %{cache: start_cache()}
  end

  describe "cache miss" do
    test "calls upstream and returns response", %{cache: cache} do
      request = %Request{id: 1}
      response = LruCache.fetch(cache, request)

      assert %Response{request_id: 1, data: "response_1"} = response
      assert Upstream.call_count(request) == 1
    end

    test "different requests each call upstream", %{cache: cache} do
      LruCache.fetch(cache, %Request{id: 1})
      LruCache.fetch(cache, %Request{id: 2})

      assert Upstream.call_count(%Request{id: 1}) == 1
      assert Upstream.call_count(%Request{id: 2}) == 1
      assert Upstream.total_calls() == 2
    end
  end

  describe "cache hit" do
    test "returns cached response without calling upstream again", %{cache: cache} do
      request = %Request{id: 1}

      LruCache.fetch(cache, request)
      assert Upstream.call_count(request) == 1

      response = LruCache.fetch(cache, request)
      assert %Response{request_id: 1} = response
      assert Upstream.call_count(request) == 1
    end
  end

  describe "eviction" do
    test "evicts entries beyond capacity", %{cache: cache} do
      # Fill cache (cap=3)
      for id <- 1..3, do: LruCache.fetch(cache, %Request{id: id})

      # 4th entry should evict request 1
      LruCache.fetch(cache, %Request{id: 4})

      # Request 1 should require a new upstream call
      Upstream.reset()
      LruCache.fetch(cache, %Request{id: 1})

      assert Upstream.call_count(%Request{id: 1}) == 1
    end
  end

  describe "concurrency" do
    setup do
      slow_fn = fn %Request{id: id} ->
        Process.sleep(50)
        %Response{request_id: id, data: "response_#{id}"}
      end

      start_upstream(slow_fn)
      %{cache: start_cache(cap: 100)}
    end

    test "concurrent requests for same key only call upstream once", %{cache: cache} do
      request = %Request{id: 99}

      tasks =
        for _ <- 1..10 do
          Task.async(fn -> LruCache.fetch(cache, request) end)
        end

      responses = Task.await_many(tasks, 5_000)

      for response <- responses do
        assert %Response{request_id: 99} = response
      end

      # Stampede prevention: upstream called exactly once
      assert Upstream.call_count(request) == 1
    end

    test "concurrent requests for different keys all succeed", %{cache: cache} do
      tasks =
        for id <- 1..10 do
          Task.async(fn -> LruCache.fetch(cache, %Request{id: id}) end)
        end

      responses = Task.await_many(tasks, 5_000)

      for {response, id} <- Enum.zip(responses, 1..10) do
        assert %Response{request_id: ^id} = response
      end

      assert Upstream.total_calls() == 10
    end
  end

  describe "with LRU store" do
    setup do
      start_upstream()

      {:ok, cache} =
        LruCache.start_link(
          upstream: Upstream,
          store: LruCache.Store.LRU,
          cap: 3
        )

      %{cache: cache}
    end

    test "accessed entry survives eviction over unaccessed", %{cache: cache} do
      # Fill cache (cap=3)
      for id <- 1..3, do: LruCache.fetch(cache, %Request{id: id})

      # Access entry 1 (promotes to most recent)
      LruCache.fetch(cache, %Request{id: 1})

      # Add entry 4 — should evict entry 2 (LRU), not entry 1
      LruCache.fetch(cache, %Request{id: 4})

      Upstream.reset()

      # Entry 1 should be a cache hit (no upstream call)
      LruCache.fetch(cache, %Request{id: 1})
      assert Upstream.call_count(%Request{id: 1}) == 0

      # Entry 2 should be a cache miss (upstream call needed)
      LruCache.fetch(cache, %Request{id: 2})
      assert Upstream.call_count(%Request{id: 2}) == 1
    end

    test "duplicate requests don't evict other entries", %{cache: cache} do
      # Fill cache (cap=3)
      for id <- 1..3, do: LruCache.fetch(cache, %Request{id: id})

      # Repeated access to entry 1 should NOT evict anything
      for _ <- 1..5, do: LruCache.fetch(cache, %Request{id: 1})

      Upstream.reset()

      # All 3 original entries should still be cached
      for id <- 1..3 do
        LruCache.fetch(cache, %Request{id: id})
        assert Upstream.call_count(%Request{id: id}) == 0
      end
    end
  end

  describe "with LRU+TTL store" do
    setup do
      clock = :atomics.new(1, signed: true)
      :atomics.put(clock, 1, 0)

      response_fn = fn %Request{id: id} ->
        %Response{request_id: id, data: "response_#{id}", ttl: 30}
      end

      start_upstream(response_fn)

      {:ok, cache} =
        LruCache.start_link(
          upstream: Upstream,
          store: LruCache.Store.LruTtl,
          cap: 3,
          store_opts: [now_fn: fn -> :atomics.get(clock, 1) end]
        )

      %{cache: cache, clock: clock}
    end

    test "cached entry is returned before TTL expires", %{cache: cache} do
      LruCache.fetch(cache, %Request{id: 1})
      Upstream.reset()

      response = LruCache.fetch(cache, %Request{id: 1})
      assert %Response{request_id: 1} = response
      assert Upstream.call_count(%Request{id: 1}) == 0
    end

    test "expired entry triggers upstream call", %{cache: cache, clock: clock} do
      LruCache.fetch(cache, %Request{id: 1})
      Upstream.reset()

      # Advance past TTL (30s)
      :atomics.add(clock, 1, 30)

      LruCache.fetch(cache, %Request{id: 1})
      assert Upstream.call_count(%Request{id: 1}) == 1
    end

    test "non-expired entries survive while expired ones are re-fetched", %{
      cache: cache,
      clock: clock
    } do
      # Fetch two entries at t=0 (both TTL=30, expire at t=30)
      LruCache.fetch(cache, %Request{id: 1})
      LruCache.fetch(cache, %Request{id: 2})
      Upstream.reset()

      # At t=29, both should be cached
      :atomics.add(clock, 1, 29)
      LruCache.fetch(cache, %Request{id: 1})
      LruCache.fetch(cache, %Request{id: 2})
      assert Upstream.total_calls() == 0

      # At t=30, both expire
      :atomics.add(clock, 1, 1)
      LruCache.fetch(cache, %Request{id: 1})
      assert Upstream.call_count(%Request{id: 1}) == 1
    end

    test "LRU eviction still works with TTL", %{cache: cache} do
      # Fill cache (cap=3)
      for id <- 1..3, do: LruCache.fetch(cache, %Request{id: id})

      # Access entry 1 (promote)
      LruCache.fetch(cache, %Request{id: 1})

      # Add entry 4 — should evict entry 2 (LRU)
      LruCache.fetch(cache, %Request{id: 4})

      Upstream.reset()

      # Entry 1 should be cached
      LruCache.fetch(cache, %Request{id: 1})
      assert Upstream.call_count(%Request{id: 1}) == 0

      # Entry 2 should be evicted
      LruCache.fetch(cache, %Request{id: 2})
      assert Upstream.call_count(%Request{id: 2}) == 1
    end
  end

  describe "with ETS LRU+TTL store (V4)" do
    setup do
      clock = :atomics.new(1, signed: true)
      :atomics.put(clock, 1, 0)

      response_fn = fn %Request{id: id} ->
        %Response{request_id: id, data: "response_#{id}", ttl: 30}
      end

      start_upstream(response_fn)

      {:ok, cache} =
        LruCache.start_link(
          upstream: Upstream,
          store: LruCache.Store.EtsLruTtl,
          cap: 3,
          store_opts: [now_fn: fn -> :atomics.get(clock, 1) end]
        )

      %{cache: cache, clock: clock}
    end

    test "cache hit bypasses GenServer via fast ETS read", %{cache: cache} do
      LruCache.fetch(cache, %Request{id: 1})
      Upstream.reset()

      response = LruCache.fetch(cache, %Request{id: 1})
      assert %Response{request_id: 1} = response
      assert Upstream.call_count(%Request{id: 1}) == 0
    end

    test "expired entry triggers upstream call", %{cache: cache, clock: clock} do
      LruCache.fetch(cache, %Request{id: 1})
      Upstream.reset()

      :atomics.add(clock, 1, 30)

      LruCache.fetch(cache, %Request{id: 1})
      assert Upstream.call_count(%Request{id: 1}) == 1
    end

    test "LRU promotion via async cast preserves eviction order", %{cache: cache} do
      for id <- 1..3, do: LruCache.fetch(cache, %Request{id: id})

      # Access entry 1 (triggers async promote cast)
      LruCache.fetch(cache, %Request{id: 1})

      # Give promote cast time to be processed
      Process.sleep(10)

      # Add entry 4 — should evict entry 2 (LRU), not entry 1
      LruCache.fetch(cache, %Request{id: 4})

      Upstream.reset()

      LruCache.fetch(cache, %Request{id: 1})
      assert Upstream.call_count(%Request{id: 1}) == 0

      LruCache.fetch(cache, %Request{id: 2})
      assert Upstream.call_count(%Request{id: 2}) == 1
    end

    test "concurrent reads for same cached key don't bottleneck on GenServer", %{cache: cache} do
      # Prime the cache
      LruCache.fetch(cache, %Request{id: 1})
      Upstream.reset()

      tasks =
        for _ <- 1..50 do
          Task.async(fn -> LruCache.fetch(cache, %Request{id: 1}) end)
        end

      responses = Task.await_many(tasks, 5_000)

      for response <- responses do
        assert %Response{request_id: 1} = response
      end

      # All reads should have been served from ETS — zero upstream calls
      assert Upstream.total_calls() == 0
    end

    test "concurrent misses still coalesce through GenServer", %{cache: cache} do
      slow_fn = fn %Request{id: id} ->
        Process.sleep(50)
        %Response{request_id: id, data: "response_#{id}", ttl: 30}
      end

      start_upstream(slow_fn)

      request = %Request{id: 99}

      tasks =
        for _ <- 1..10 do
          Task.async(fn -> LruCache.fetch(cache, request) end)
        end

      responses = Task.await_many(tasks, 5_000)

      for response <- responses do
        assert %Response{request_id: 99} = response
      end

      assert Upstream.call_count(request) == 1
    end
  end

  describe "upstream failure" do
    @tag :capture_log
    test "crashed upstream returns error to caller", %{cache: cache} do
      failing_fn = fn _request -> raise "upstream exploded" end
      start_upstream(failing_fn)

      result = LruCache.fetch(cache, %Request{id: 1})

      assert {:error, {:upstream_failure, {%RuntimeError{message: "upstream exploded"}, _stack}}} =
               result
    end

    @tag :capture_log
    test "crashed upstream returns error to all coalesced callers" do
      failing_fn = fn _request ->
        Process.sleep(50)
        raise "upstream exploded"
      end

      start_upstream(failing_fn)

      {:ok, cache} =
        LruCache.start_link(
          upstream: Upstream,
          store: LruCache.Store.Capped,
          cap: 3
        )

      request = %Request{id: 99}

      tasks =
        for _ <- 1..5 do
          Task.async(fn -> LruCache.fetch(cache, request) end)
        end

      results = Task.await_many(tasks, 5_000)

      for result <- results do
        assert {:error, {:upstream_failure, _reason}} = result
      end

      # Only one upstream call despite 5 callers
      assert Upstream.call_count(request) == 1
    end

    @tag :capture_log
    test "cache remains functional after upstream failure", %{cache: cache} do
      # First: fail
      failing_fn = fn _request -> raise "temporary failure" end
      start_upstream(failing_fn)
      {:error, _} = LruCache.fetch(cache, %Request{id: 1})

      # Second: recover with working upstream
      start_upstream()
      response = LruCache.fetch(cache, %Request{id: 1})
      assert %Response{request_id: 1} = response
    end
  end

  describe "server lifecycle" do
    test "V4 server deregisters from read config on stop" do
      clock = :atomics.new(1, signed: true)

      {:ok, cache} =
        LruCache.start_link(
          upstream: Upstream,
          store: LruCache.Store.EtsLruTtl,
          cap: 3,
          store_opts: [now_fn: fn -> :atomics.get(clock, 1) end]
        )

      # Verify registered
      assert [{^cache, _ets, _now_fn}] = :ets.lookup(:lru_cache_read_config, cache)

      GenServer.stop(cache)

      # Verify deregistered
      assert [] = :ets.lookup(:lru_cache_read_config, cache)
    end
  end
end
