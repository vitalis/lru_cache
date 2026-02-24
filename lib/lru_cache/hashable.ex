defprotocol LruCache.Hashable do
  @moduledoc """
  Protocol for computing a nearly-unique integer hash from a request struct.

  Cache keys are derived from this hash. Implementations should produce
  consistent hashes for structurally equal requests.

  A default implementation is provided for all types via `:erlang.phash2/2`.
  Override with a specific `defimpl` for custom hashing logic.
  """

  @fallback_to_any true

  @doc """
  Returns a nearly-unique non-negative integer hash for the given request.
  """
  @spec hash(t()) :: non_neg_integer()
  def hash(request)
end

defimpl LruCache.Hashable, for: Any do
  import Bitwise

  def hash(request), do: :erlang.phash2(request, 1 <<< 32)
end
