defmodule LruCache.Test.Request do
  @moduledoc false
  defstruct [:id, :payload]
end

defmodule LruCache.Test.Response do
  @moduledoc false
  defstruct [:request_id, :data]
end

defimpl LruCache.Hashable, for: LruCache.Test.Request do
  import Bitwise

  @spec hash(LruCache.Test.Request.t()) :: non_neg_integer()
  def hash(%LruCache.Test.Request{} = request) do
    :erlang.phash2(request, 1 <<< 32)
  end
end
