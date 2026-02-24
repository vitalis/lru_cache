defmodule LruCache.Test.Upstream do
  @moduledoc false
  @behaviour LruCache.Upstream

  @doc """
  Starts the upstream agent with a function that generates responses.

  The `response_fn` receives a request and returns a response.
  """
  @spec start_link((term() -> term())) :: Agent.on_start()
  def start_link(response_fn) when is_function(response_fn, 1) do
    Agent.start_link(fn -> %{response_fn: response_fn, call_counts: %{}} end, name: __MODULE__)
  end

  @impl LruCache.Upstream
  def fetch(request) do
    response_fn =
      Agent.get_and_update(__MODULE__, fn %{response_fn: response_fn, call_counts: counts} = state ->
        new_counts = Map.update(counts, request, 1, &(&1 + 1))
        {response_fn, %{state | call_counts: new_counts}}
      end)

    response_fn.(request)
  end

  @doc """
  Returns the number of times `fetch/1` was called for the given request.
  """
  @spec call_count(term()) :: non_neg_integer()
  def call_count(request) do
    Agent.get(__MODULE__, fn %{call_counts: counts} -> Map.get(counts, request, 0) end)
  end

  @doc """
  Returns the total number of `fetch/1` calls across all requests.
  """
  @spec total_calls() :: non_neg_integer()
  def total_calls do
    Agent.get(__MODULE__, fn %{call_counts: counts} ->
      counts |> Map.values() |> Enum.sum()
    end)
  end

  @doc """
  Resets call counts.
  """
  @spec reset() :: :ok
  def reset do
    Agent.update(__MODULE__, fn state -> %{state | call_counts: %{}} end)
  end
end
