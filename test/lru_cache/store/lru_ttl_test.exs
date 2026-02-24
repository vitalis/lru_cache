defmodule LruCache.Store.LruTtlTest do
  use ExUnit.Case, async: true

  alias LruCache.Store.LruTtl
  alias LruCache.Test.Response

  defp new_clock(initial \\ 0) do
    clock = :atomics.new(1, signed: true)
    :atomics.put(clock, 1, initial)
    clock
  end

  defp advance(clock, seconds) do
    :atomics.add(clock, 1, seconds)
  end

  defp new_store(cap, clock) do
    LruTtl.new(cap, now_fn: fn -> :atomics.get(clock, 1) end)
  end

  defp response(id, ttl) do
    %Response{request_id: id, data: "data_#{id}", ttl: ttl}
  end

  describe "new/1" do
    test "creates a store with the given capacity" do
      state = LruTtl.new(10)
      assert %LruTtl{cap: 10, size: 0} = state
    end
  end

  describe "new/2" do
    test "accepts a custom now_fn" do
      clock = new_clock()
      state = new_store(10, clock)
      assert %LruTtl{cap: 10, now_fn: now_fn} = state
      assert is_function(now_fn, 0)
    end
  end

  describe "lookup/2" do
    test "returns miss on empty store" do
      clock = new_clock()
      state = new_store(3, clock)
      assert {:miss, ^state} = LruTtl.lookup(state, 42)
    end

    test "returns hit for non-expired entry" do
      clock = new_clock()
      state = new_store(3, clock)
      resp = response(1, 60)

      state = LruTtl.put(state, 1, resp)
      advance(clock, 30)

      assert {:hit, ^resp, _state} = LruTtl.lookup(state, 1)
    end

    test "returns miss for expired entry and removes it" do
      clock = new_clock()
      state = new_store(3, clock)
      resp = response(1, 60)

      state = LruTtl.put(state, 1, resp)
      advance(clock, 60)

      assert {:miss, state} = LruTtl.lookup(state, 1)
      assert %LruTtl{size: 0} = state
    end

    test "returns miss for entry past expiry" do
      clock = new_clock()
      state = new_store(3, clock)

      state = LruTtl.put(state, 1, response(1, 10))
      advance(clock, 100)

      assert {:miss, _state} = LruTtl.lookup(state, 1)
    end
  end

  describe "TTL expiry" do
    test "entries with different TTLs expire independently" do
      clock = new_clock()
      state = new_store(5, clock)

      state = LruTtl.put(state, 1, response(1, 10))
      state = LruTtl.put(state, 2, response(2, 100))

      advance(clock, 10)

      # Entry 1 expires at t=10 (now_fn returns 10, expires_at is 10 → expired)
      assert {:miss, state} = LruTtl.lookup(state, 1)
      # Entry 2 still alive (expires at t=100)
      assert {:hit, _, _state} = LruTtl.lookup(state, 2)
    end

    test "expired entry frees a slot for new entries" do
      clock = new_clock()
      state = new_store(2, clock)

      state = LruTtl.put(state, 1, response(1, 10))
      state = LruTtl.put(state, 2, response(2, 100))

      assert %LruTtl{size: 2} = state

      advance(clock, 10)

      # Expire entry 1 via lookup
      {:miss, state} = LruTtl.lookup(state, 1)
      assert %LruTtl{size: 1} = state

      # Now there's room for entry 3 without evicting entry 2
      state = LruTtl.put(state, 3, response(3, 60))
      assert %LruTtl{size: 2} = state

      assert {:hit, _, state} = LruTtl.lookup(state, 2)
      assert {:hit, _, _state} = LruTtl.lookup(state, 3)
    end

    test "promote does NOT reset TTL" do
      clock = new_clock()
      state = new_store(3, clock)

      state = LruTtl.put(state, 1, response(1, 20))

      # Access at t=10 — promotes but TTL still 20 from t=0
      advance(clock, 10)
      assert {:hit, _, state} = LruTtl.lookup(state, 1)

      # At t=20, entry should be expired (set at t=0, TTL=20)
      advance(clock, 10)
      assert {:miss, _state} = LruTtl.lookup(state, 1)
    end
  end

  describe "LRU eviction with TTL" do
    test "evicts LRU entry when at capacity (all entries alive)" do
      clock = new_clock()
      state = new_store(3, clock)

      state = LruTtl.put(state, 1, response(1, 100))
      state = LruTtl.put(state, 2, response(2, 100))
      state = LruTtl.put(state, 3, response(3, 100))

      # 4th entry evicts entry 1 (oldest/LRU)
      state = LruTtl.put(state, 4, response(4, 100))

      assert {:miss, state} = LruTtl.lookup(state, 1)
      assert {:hit, _, state} = LruTtl.lookup(state, 2)
      assert {:hit, _, _state} = LruTtl.lookup(state, 4)
    end

    test "accessing an entry promotes it — prevents eviction" do
      clock = new_clock()
      state = new_store(3, clock)

      state = LruTtl.put(state, 1, response(1, 100))
      state = LruTtl.put(state, 2, response(2, 100))
      state = LruTtl.put(state, 3, response(3, 100))

      # Access entry 1 — promotes to most recent
      {:hit, _, state} = LruTtl.lookup(state, 1)

      # Add entry 4 — should evict entry 2 (now LRU), not entry 1
      state = LruTtl.put(state, 4, response(4, 100))

      assert {:hit, _, state} = LruTtl.lookup(state, 1)
      assert {:miss, state} = LruTtl.lookup(state, 2)
      assert {:hit, _, state} = LruTtl.lookup(state, 3)
      assert {:hit, _, _state} = LruTtl.lookup(state, 4)
    end

    test "put on existing key updates response and TTL" do
      clock = new_clock()
      state = new_store(3, clock)

      state = LruTtl.put(state, 1, response(1, 10))

      advance(clock, 5)

      # Update with new response and longer TTL
      new_resp = %Response{request_id: 1, data: "updated", ttl: 100}
      state = LruTtl.put(state, 1, new_resp)

      assert %LruTtl{size: 1} = state

      # At t=10, original would expire, but updated TTL is 100 from t=5 → expires at 105
      advance(clock, 5)
      assert {:hit, ^new_resp, _state} = LruTtl.lookup(state, 1)
    end

    test "put on expired entry re-inserts with new TTL" do
      clock = new_clock()
      state = new_store(3, clock)

      state = LruTtl.put(state, 1, response(1, 10))
      advance(clock, 15)

      # Entry 1 is expired but hasn't been cleaned up yet (no lookup)
      # Put should update it in place
      new_resp = %Response{request_id: 1, data: "refreshed", ttl: 100}
      state = LruTtl.put(state, 1, new_resp)

      assert {:hit, ^new_resp, _state} = LruTtl.lookup(state, 1)
    end
  end
end
