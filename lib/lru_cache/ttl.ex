defprotocol LruCache.TTL do
  @moduledoc """
  Protocol for extracting the time-to-live from a response struct.

  The TTL determines how long a cached response remains valid.
  After the TTL expires, the response is considered stale and
  must be re-fetched from upstream.

  No default implementation is provided — each response struct must
  explicitly implement this protocol.
  """

  @fallback_to_any true

  @doc """
  Returns the TTL in seconds for the given response.
  """
  @spec ttl(t()) :: pos_integer()
  def ttl(response)
end

defimpl LruCache.TTL, for: Any do
  def ttl(response) do
    raise Protocol.UndefinedError,
      protocol: LruCache.TTL,
      value: response,
      description: "the LruCache.TTL protocol must be implemented for your response struct"
  end
end
