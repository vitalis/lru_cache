defmodule LruCache do
  @moduledoc """
  An LRU + TTL cache that wraps an upstream service.

  The cache uses request structs as keys and response structs as values.
  On cache hit, responses are served directly. On cache miss, the request
  is forwarded to the configured upstream service and the response is cached.

  ## Usage

      {:ok, cache} = LruCache.start_link(
        upstream: MyUpstream,
        store: LruCache.Store.LRU,
        cap: 100
      )

      response = LruCache.fetch(cache, %MyRequest{id: 1})

  """

  @doc """
  Starts a cache server linked to the current process.

  ## Options

    * `:upstream` - module implementing `LruCache.Upstream` (required)
    * `:store` - module implementing `LruCache.Store` (required)
    * `:cap` - maximum cache capacity as a positive integer (required)
    * `:name` - optional registered name for the server

  """
  @spec start_link(keyword()) :: GenServer.on_start()
  defdelegate start_link(opts), to: LruCache.Server

  @doc """
  Fetches a response for the given request, serving from cache when possible.

  On cache hit, returns the cached response without calling upstream.
  On cache miss, delegates to the upstream service, caches the response,
  and returns it.
  """
  @spec fetch(GenServer.server(), term()) :: term()
  defdelegate fetch(server, request), to: LruCache.Server
end
