defmodule LruCache.Store.LRUTest do
  use ExUnit.Case, async: true

  alias LruCache.Store.LRU

  describe "new/1" do
    test "creates a store with the given capacity" do
      state = LRU.new(10)
      assert %LRU{cap: 10, size: 0} = state
    end
  end

  describe "lookup/2" do
    test "returns miss on empty store" do
      state = LRU.new(3)
      assert {:miss, ^state} = LRU.lookup(state, 42)
    end

    test "returns hit after put" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :response_a)
      assert {:hit, :response_a, _state} = LRU.lookup(state, 1)
    end

    test "returns miss for unknown key" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :response_a)
      assert {:miss, _state} = LRU.lookup(state, 999)
    end
  end

  describe "LRU eviction" do
    test "entries within cap are all accessible" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 2, :r2)
      state = LRU.put(state, 3, :r3)

      assert {:hit, :r1, state} = LRU.lookup(state, 1)
      assert {:hit, :r2, state} = LRU.lookup(state, 2)
      assert {:hit, :r3, _state} = LRU.lookup(state, 3)
    end

    test "exceeding cap evicts the least recently used entry" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 2, :r2)
      state = LRU.put(state, 3, :r3)

      # 4th entry evicts entry 1 (oldest/LRU)
      state = LRU.put(state, 4, :r4)

      assert {:miss, state} = LRU.lookup(state, 1)
      assert {:hit, :r2, state} = LRU.lookup(state, 2)
      assert {:hit, :r4, _state} = LRU.lookup(state, 4)
    end

    test "accessing an entry promotes it — prevents eviction" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 2, :r2)
      state = LRU.put(state, 3, :r3)

      # Access entry 1 — promotes to most recent
      # Order is now: 2 < 3 < 1
      {:hit, :r1, state} = LRU.lookup(state, 1)

      # Add entry 4 — should evict entry 2 (now LRU), not entry 1
      state = LRU.put(state, 4, :r4)

      assert {:hit, :r1, state} = LRU.lookup(state, 1)
      assert {:miss, state} = LRU.lookup(state, 2)
      assert {:hit, :r3, state} = LRU.lookup(state, 3)
      assert {:hit, :r4, _state} = LRU.lookup(state, 4)
    end

    test "put on existing key updates response without increasing size" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 1, :r1_updated)

      assert %LRU{size: 1} = state
      assert {:hit, :r1_updated, _state} = LRU.lookup(state, 1)
    end

    test "cap of 1 always holds only the most recent entry" do
      state = LRU.new(1)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 2, :r2)

      assert {:miss, state} = LRU.lookup(state, 1)
      assert {:hit, :r2, _state} = LRU.lookup(state, 2)
    end

    test "repeated access keeps entry alive through multiple evictions" do
      state = LRU.new(2)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 2, :r2)

      # Access 1, making 2 the LRU
      {:hit, :r1, state} = LRU.lookup(state, 1)

      # Add 3 — evicts 2 (LRU)
      state = LRU.put(state, 3, :r3)

      assert {:hit, :r1, state} = LRU.lookup(state, 1)
      assert {:miss, state} = LRU.lookup(state, 2)

      # Access 1 again, making 3 the LRU
      {:hit, :r1, state} = LRU.lookup(state, 1)

      # Add 4 — evicts 3 (LRU)
      state = LRU.put(state, 4, :r4)

      assert {:hit, :r1, state} = LRU.lookup(state, 1)
      assert {:miss, _state} = LRU.lookup(state, 3)
    end

    test "eviction order reflects access pattern, not insertion order" do
      state = LRU.new(3)
      state = LRU.put(state, 1, :r1)
      state = LRU.put(state, 2, :r2)
      state = LRU.put(state, 3, :r3)

      # Access in reverse: 3, 2, 1 — now LRU order is 3 < 2 < 1
      {:hit, _, state} = LRU.lookup(state, 3)
      {:hit, _, state} = LRU.lookup(state, 2)
      {:hit, _, state} = LRU.lookup(state, 1)

      # Add 4 — evicts 3 (least recently used after reverse access)
      state = LRU.put(state, 4, :r4)

      assert {:miss, state} = LRU.lookup(state, 3)
      assert {:hit, :r2, state} = LRU.lookup(state, 2)
      assert {:hit, :r1, state} = LRU.lookup(state, 1)
      assert {:hit, :r4, _state} = LRU.lookup(state, 4)
    end
  end
end
