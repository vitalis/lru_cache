defmodule LruCacheTest do
  use ExUnit.Case

  alias LruCache.Test.{Request, Response, Upstream}
  alias LruCache.Hashable

  describe "Hashable protocol" do
    test "returns a non-negative integer for a request struct" do
      request = %Request{id: 1, payload: "test"}
      hash = Hashable.hash(request)

      assert is_integer(hash)
      assert hash >= 0
    end

    test "returns consistent hash for the same request" do
      request = %Request{id: 1, payload: "test"}

      assert Hashable.hash(request) == Hashable.hash(request)
    end

    test "returns different hashes for different requests" do
      req_a = %Request{id: 1, payload: "a"}
      req_b = %Request{id: 2, payload: "b"}

      assert Hashable.hash(req_a) != Hashable.hash(req_b)
    end
  end

  describe "Test.Upstream" do
    setup do
      response_fn = fn %Request{id: id} ->
        %Response{request_id: id, data: "response_#{id}"}
      end

      {:ok, _pid} = Upstream.start_link(response_fn)
      :ok
    end

    test "returns response from the configured function" do
      request = %Request{id: 42}
      response = Upstream.fetch(request)

      assert %Response{request_id: 42, data: "response_42"} = response
    end

    test "tracks call counts per request" do
      req_a = %Request{id: 1}
      req_b = %Request{id: 2}

      assert Upstream.call_count(req_a) == 0

      Upstream.fetch(req_a)
      Upstream.fetch(req_a)
      Upstream.fetch(req_b)

      assert Upstream.call_count(req_a) == 2
      assert Upstream.call_count(req_b) == 1
      assert Upstream.total_calls() == 3
    end

    test "reset clears call counts" do
      request = %Request{id: 1}
      Upstream.fetch(request)

      assert Upstream.call_count(request) == 1

      Upstream.reset()

      assert Upstream.call_count(request) == 0
    end
  end
end
