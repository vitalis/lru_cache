defprotocol LruCache.Hashable do
  @moduledoc """
  Protocol for computing a nearly-unique integer hash from a request struct.

  Cache keys are derived from this hash. Implementations should produce
  consistent hashes for structurally equal requests.
  """

  @doc """
  Returns a nearly-unique non-negative integer hash for the given request.
  """
  @spec hash(t()) :: non_neg_integer()
  def hash(request)
end
