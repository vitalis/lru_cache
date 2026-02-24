defmodule LruCache.Store.CappedTest do
  use ExUnit.Case, async: true

  alias LruCache.Store.Capped

  describe "new/1" do
    test "creates a store with the given capacity" do
      state = Capped.new(10)
      assert %Capped{cap: 10, size: 0} = state
    end
  end

  describe "lookup/2" do
    test "returns miss on empty store" do
      state = Capped.new(3)
      assert {:miss, ^state} = Capped.lookup(state, 42)
    end

    test "returns hit after put" do
      state = Capped.new(3)
      state = Capped.put(state, 1, :response_a)
      assert {:hit, :response_a, _state} = Capped.lookup(state, 1)
    end

    test "returns miss for unknown key" do
      state = Capped.new(3)
      state = Capped.put(state, 1, :response_a)
      assert {:miss, _state} = Capped.lookup(state, 999)
    end
  end

  describe "capped eviction" do
    test "entries within cap are all accessible" do
      state = Capped.new(3)
      state = Capped.put(state, 1, :r1)
      state = Capped.put(state, 2, :r2)
      state = Capped.put(state, 3, :r3)

      assert {:hit, :r1, state} = Capped.lookup(state, 1)
      assert {:hit, :r2, state} = Capped.lookup(state, 2)
      assert {:hit, :r3, _state} = Capped.lookup(state, 3)
    end

    test "exceeding cap evicts the oldest entry" do
      state = Capped.new(3)
      state = Capped.put(state, 1, :r1)
      state = Capped.put(state, 2, :r2)
      state = Capped.put(state, 3, :r3)

      # 4th distinct entry evicts entry 1
      state = Capped.put(state, 4, :r4)

      assert {:miss, state} = Capped.lookup(state, 1)
      assert {:hit, :r2, state} = Capped.lookup(state, 2)
      assert {:hit, :r4, _state} = Capped.lookup(state, 4)
    end

    test "cache hits consume window slots (duplicate tracking)" do
      state = Capped.new(3)
      state = Capped.put(state, 1, :r1)
      state = Capped.put(state, 2, :r2)

      # Hit on 1 — adds a duplicate slot to queue: [1, 2, 1]
      {:hit, :r1, state} = Capped.lookup(state, 1)

      # Put 3 — queue overflows, oldest (first 1) evicted: [2, 1, 3]
      # Entry 1 survives because it still has one position in queue
      state = Capped.put(state, 3, :r3)

      assert {:hit, :r1, _state} = Capped.lookup(state, 1)
    end

    test "entry removed when all its queue positions are evicted" do
      state = Capped.new(2)
      state = Capped.put(state, 1, :r1)

      # Hit on 1 gives it two queue positions: [1, 1]
      {:hit, :r1, state} = Capped.lookup(state, 1)

      # Two new puts evict both positions of 1
      state = Capped.put(state, 2, :r2)
      state = Capped.put(state, 3, :r3)

      assert {:miss, _state} = Capped.lookup(state, 1)
    end

    test "cap of 1 evicts immediately on next entry" do
      state = Capped.new(1)
      state = Capped.put(state, 1, :r1)

      assert {:hit, :r1, state} = Capped.lookup(state, 1)

      state = Capped.put(state, 2, :r2)

      assert {:miss, state} = Capped.lookup(state, 1)
      assert {:hit, :r2, _state} = Capped.lookup(state, 2)
    end
  end
end
