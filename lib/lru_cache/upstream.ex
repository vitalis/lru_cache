defmodule LruCache.Upstream do
  @moduledoc """
  Behaviour for upstream services that the cache wraps.

  The cache delegates to an upstream module on cache miss. The upstream
  provides the same `fetch/1` interface that the cache exposes, making
  the cache a transparent wrapper.
  """

  @doc """
  Fetches a response for the given request from the upstream service.
  """
  @callback fetch(request :: term()) :: response :: term()
end
