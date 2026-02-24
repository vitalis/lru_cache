defmodule LruCache.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    # Registry for V4 fast-read config: maps server pid → {ets_table, now_fn}
    :ets.new(:lru_cache_read_config, [:set, :public, :named_table, read_concurrency: true])

    children = [
      {Task.Supervisor, name: LruCache.TaskSupervisor}
    ]

    opts = [strategy: :one_for_one, name: LruCache.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
