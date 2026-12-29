defmodule CleatDeploy.Analytics.Health do
  @moduledoc """
  Detects broken analytics collection.

  A healthy inject-on app can have Caddy access-log traffic and still report
  zero pageviews when the sidecar injection/proxy breaks. Those apps are
  returned so the panel and Signals can alert instead of silently showing zero.
  """

  alias CleatDeploy.Accounts.Scope
  alias CleatDeploy.Analytics
  alias CleatDeploy.Apps
  alias CleatDeploy.Servers.AccessCounts

  @table __MODULE__
  @ttl_ms 300_000

  @doc """
  Apps with inject on, requests in the Caddy access log (24h) and zero
  pageviews in the sidecar (24h). Pass `cache: true` for the periodic worker.
  """
  def broken(%Scope{} = scope, opts \\ []) do
    if Keyword.get(opts, :cache, false) do
      cached(scope, fn -> compute(scope) end)
    else
      compute(scope)
    end
  end

  def clear do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  def compute(%Scope{} = scope) do
    apps =
      scope
      |> Apps.list_apps()
      |> Enum.filter(&(&1.analytics_inject == true))

    apps
    |> Enum.group_by(& &1.server_id)
    |> Enum.flat_map(&broken_on_server/1)
  end

  defp broken_on_server({_server_id, [first | _] = server_apps}) do
    counts = AccessCounts.request_counts(Map.get(first, :server))

    server_apps
    |> Enum.map(fn app -> {app, app_requests(app, counts)} end)
    |> Enum.filter(fn {_app, requests} -> requests > 0 end)
    |> Enum.flat_map(&broken_row/1)
  end

  defp broken_row({app, requests}) do
    summary = Analytics.app_summary(app, "24h")

    if not summary.stale and summary.pageviews == 0 do
      [%{app_id: app.id, slug: app.slug, name: app.name, requests: requests}]
    else
      []
    end
  end

  defp app_requests(%{host: host}, counts) when is_binary(host) do
    host
    |> String.split(",")
    |> Enum.reduce(0, fn value, acc ->
      acc + Map.get(counts, normalize_host(value), 0)
    end)
  end

  defp app_requests(_app, _counts), do: 0

  defp normalize_host(host) do
    host
    |> String.trim()
    |> String.downcase()
    |> String.replace_prefix("http://", "")
    |> String.replace_prefix("https://", "")
    |> String.split(":")
    |> hd()
  end

  defp cached(scope, fun) do
    ensure_table()
    key = {:broken, scope.tenant.id}
    now = System.monotonic_time(:millisecond)

    case :ets.lookup(@table, key) do
      [{^key, value, inserted_at}] when now - inserted_at < @ttl_ms ->
        value

      _ ->
        value = fun.()
        :ets.insert(@table, {key, value, now})
        value
    end
  end

  defp ensure_table do
    case :ets.whereis(@table) do
      :undefined ->
        :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
        :ok

      _tid ->
        :ok
    end
  rescue
    ArgumentError -> :ok
  end
end
