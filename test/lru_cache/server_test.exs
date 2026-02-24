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
end
