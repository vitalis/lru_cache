defprotocol LruCache.TTL do
  @moduledoc """
  Protocol for extracting the time-to-live from a response struct.

  The TTL determines how long a cached response remains valid.
  After the TTL expires, the response is considered stale and
  must be re-fetched from upstream.
  """

  @doc """
  Returns the TTL in seconds for the given response.
  """
  @spec ttl(t()) :: pos_integer()
  def ttl(response)
end
