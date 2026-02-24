defmodule LruCache.Store.EtsLruTtlTest do
  use ExUnit.Case, async: true

  alias LruCache.Store.EtsLruTtl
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
    EtsLruTtl.new(cap, now_fn: fn -> :atomics.get(clock, 1) end)
  end

  defp response(id, ttl) do
    %Response{request_id: id, data: "data_#{id}", ttl: ttl}
  end

  describe "new/1" do
    test "creates a store with the given capacity" do
      state = EtsLruTtl.new(10)
      assert %EtsLruTtl{cap: 10, size: 0} = state
      assert is_reference(state.ets)
    end
  end

  describe "read/3 (fast path)" do
    test "returns miss on empty store" do
      clock = new_clock()
      state = new_store(3, clock)
      assert :miss = EtsLruTtl.read(state.ets, 42, state.now_fn)
    end

    test "returns hit for non-expired entry" do
      clock = new_clock()
      state = new_store(3, clock)
      resp = response(1, 60)

      EtsLruTtl.put(state, 1, resp)
      advance(clock, 30)

      assert {:hit, ^resp} = EtsLruTtl.read(state.ets, 1, state.now_fn)
    end

    test "returns miss for expired entry" do
      clock = new_clock()
      state = new_store(3, clock)

      EtsLruTtl.put(state, 1, response(1, 10))
      advance(clock, 10)

      assert :miss = EtsLruTtl.read(state.ets, 1, state.now_fn)
    end

    test "is callable from any process" do
      clock = new_clock()
      state = new_store(3, clock)
      resp = response(1, 60)
      EtsLruTtl.put(state, 1, resp)

      # Read from a spawned process (not the ETS owner)
      parent = self()

      spawn(fn ->
        result = EtsLruTtl.read(state.ets, 1, state.now_fn)
        send(parent, {:result, result})
      end)

      assert_receive {:result, {:hit, ^resp}}
    end
  end

  describe "lookup/2" do
    test "returns miss on empty store" do
      clock = new_clock()
      state = new_store(3, clock)
      assert {:miss, ^state} = EtsLruTtl.lookup(state, 42)
    end

    test "returns hit for non-expired entry" do
      clock = new_clock()
      state = new_store(3, clock)
      resp = response(1, 60)

      state = EtsLruTtl.put(state, 1, resp)
      advance(clock, 30)

      assert {:hit, ^resp, _state} = EtsLruTtl.lookup(state, 1)
    end

    test "returns miss for expired entry and removes it" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 60))
      advance(clock, 60)

      assert {:miss, state} = EtsLruTtl.lookup(state, 1)
      assert %EtsLruTtl{size: 0} = state
      assert :ets.lookup(state.ets, 1) == []
    end
  end

  describe "TTL expiry" do
    test "entries with different TTLs expire independently" do
      clock = new_clock()
      state = new_store(5, clock)

      state = EtsLruTtl.put(state, 1, response(1, 10))
      state = EtsLruTtl.put(state, 2, response(2, 100))

      advance(clock, 10)

      assert {:miss, state} = EtsLruTtl.lookup(state, 1)
      assert {:hit, _, _state} = EtsLruTtl.lookup(state, 2)
    end

    test "expired entry frees a slot for new entries" do
      clock = new_clock()
      state = new_store(2, clock)

      state = EtsLruTtl.put(state, 1, response(1, 10))
      state = EtsLruTtl.put(state, 2, response(2, 100))

      advance(clock, 10)
      {:miss, state} = EtsLruTtl.lookup(state, 1)
      assert %EtsLruTtl{size: 1} = state

      state = EtsLruTtl.put(state, 3, response(3, 60))
      assert %EtsLruTtl{size: 2} = state

      assert {:hit, _, state} = EtsLruTtl.lookup(state, 2)
      assert {:hit, _, _state} = EtsLruTtl.lookup(state, 3)
    end

    test "promote does NOT reset TTL" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 20))

      advance(clock, 10)
      assert {:hit, _, state} = EtsLruTtl.lookup(state, 1)

      advance(clock, 10)
      assert {:miss, _state} = EtsLruTtl.lookup(state, 1)
    end
  end

  describe "LRU eviction (gb_trees)" do
    test "evicts LRU entry when at capacity" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 100))
      state = EtsLruTtl.put(state, 2, response(2, 100))
      state = EtsLruTtl.put(state, 3, response(3, 100))

      state = EtsLruTtl.put(state, 4, response(4, 100))

      assert {:miss, state} = EtsLruTtl.lookup(state, 1)
      assert {:hit, _, state} = EtsLruTtl.lookup(state, 2)
      assert {:hit, _, _state} = EtsLruTtl.lookup(state, 4)
    end

    test "accessing an entry promotes it — prevents eviction" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 100))
      state = EtsLruTtl.put(state, 2, response(2, 100))
      state = EtsLruTtl.put(state, 3, response(3, 100))

      {:hit, _, state} = EtsLruTtl.lookup(state, 1)

      state = EtsLruTtl.put(state, 4, response(4, 100))

      assert {:hit, _, state} = EtsLruTtl.lookup(state, 1)
      assert {:miss, state} = EtsLruTtl.lookup(state, 2)
      assert {:hit, _, state} = EtsLruTtl.lookup(state, 3)
      assert {:hit, _, _state} = EtsLruTtl.lookup(state, 4)
    end

    test "put on existing key updates response and TTL" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 10))

      advance(clock, 5)

      new_resp = %Response{request_id: 1, data: "updated", ttl: 100}
      state = EtsLruTtl.put(state, 1, new_resp)

      assert %EtsLruTtl{size: 1} = state

      advance(clock, 5)
      assert {:hit, ^new_resp, _state} = EtsLruTtl.lookup(state, 1)
    end
  end

  describe "promote/2 (async)" do
    test "promotes entry to most recently used" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 100))
      state = EtsLruTtl.put(state, 2, response(2, 100))
      state = EtsLruTtl.put(state, 3, response(3, 100))

      # Promote 1 via the public function (used by cast handler)
      state = EtsLruTtl.promote(state, 1)

      # Add 4 — should evict 2 (LRU after promote), not 1
      state = EtsLruTtl.put(state, 4, response(4, 100))

      assert {:hit, _, state} = EtsLruTtl.lookup(state, 1)
      assert {:miss, _state} = EtsLruTtl.lookup(state, 2)
    end

    test "no-ops if entry has been evicted" do
      clock = new_clock()
      state = new_store(2, clock)

      state = EtsLruTtl.put(state, 1, response(1, 100))
      state = EtsLruTtl.put(state, 2, response(2, 100))

      # Evict entry 1 by adding entry 3
      state = EtsLruTtl.put(state, 3, response(3, 100))

      # Promote 1 (already evicted) — should not crash
      state = EtsLruTtl.promote(state, 1)

      assert %EtsLruTtl{size: 2} = state
    end
  end

  describe "put on expired entry" do
    test "re-inserts with new TTL" do
      clock = new_clock()
      state = new_store(3, clock)

      state = EtsLruTtl.put(state, 1, response(1, 10))
      advance(clock, 15)

      # Entry 1 is expired but hasn't been cleaned up (no lookup)
      new_resp = %Response{request_id: 1, data: "refreshed", ttl: 100}
      state = EtsLruTtl.put(state, 1, new_resp)

      assert {:hit, ^new_resp, _state} = EtsLruTtl.lookup(state, 1)
    end
  end
end
