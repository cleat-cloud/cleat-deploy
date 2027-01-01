defmodule CleatDeploy.Analytics.Overview do
  @moduledoc """
  Tenant-wide analytics overview for the `/analytics` page.

  Reads each server's sidecar once per range (`/v1/visited`) and joins the
  hosts to tenant apps. Nothing is stored in `cleat.db`.
  """

  alias CleatDeploy.Accounts.Scope
  alias CleatDeploy.Analytics
  alias CleatDeploy.Analytics.Summary
  alias CleatDeploy.Apps
  alias CleatDeploy.Servers

  @visited_limit 200

  def load(%Scope{} = scope, range) do
    range = Analytics.normalize_range(range)
    apps = Apps.list_apps(scope)
    apps_by_server = Enum.group_by(apps, & &1.server_id)

    {rows_by_app, stale?} =
      Enum.reduce(Servers.list_servers(scope), {%{}, false}, fn server, acc ->
        collect_server(server, Map.get(apps_by_server, server.id, []), range, acc)
      end)

    rows = build_rows(apps, rows_by_app)

    %{
      range: range,
      rows: rows,
      totals: totals(rows),
      stale: stale?
    }
  end

  defp collect_server(_server, [], _range, acc), do: acc

  defp collect_server(server, apps, range, {rows_by_app, stale?}) do
    {visited, stale} = fetch_visited(server, range)

    {merge_visited(rows_by_app, visited, apps), stale? or stale}
  end

  defp fetch_visited(server, range) do
    case Summary.visited(server, range, @visited_limit) do
      {:ok, rows, stale: true} -> {List.wrap(rows), true}
      {:ok, rows} when is_list(rows) -> {rows, false}
      _ -> {[], false}
    end
  end

  defp merge_visited(rows_by_app, visited, apps) do
    by_slug = Map.new(apps, &{&1.slug, &1})
    by_host = for app <- apps, host <- app_hosts(app), into: %{}, do: {host, app}

    Enum.reduce(visited, rows_by_app, fn row, acc ->
      case match_app(row, by_slug, by_host) do
        %{analytics_inject: true} = app ->
          Map.update(acc, app.id, counts(row), fn existing ->
            add_counts(existing, counts(row))
          end)

        _ ->
          acc
      end
    end)
  end

  defp match_app(row, by_slug, by_host) do
    slug = string_field(row, :slug)
    host = row |> string_field(:host) |> normalize_host()

    cond do
      slug != "" and Map.has_key?(by_slug, slug) -> Map.fetch!(by_slug, slug)
      host != "" -> Map.get(by_host, host)
      true -> nil
    end
  end

  defp build_rows(apps, rows_by_app) do
    apps
    |> Enum.map(fn app ->
      {pageviews, uniques} = Map.get(rows_by_app, app.id, {0, 0})

      %{
        app: app,
        pageviews: pageviews,
        uniques: uniques,
        measuring?: app.analytics_inject
      }
    end)
    |> Enum.sort_by(&{-&1.pageviews, if(&1.measuring?, do: 0, else: 1), &1.app.name})
  end

  defp totals(rows) do
    %{
      pageviews: rows |> Enum.map(& &1.pageviews) |> Enum.sum(),
      uniques: rows |> Enum.map(& &1.uniques) |> Enum.sum(),
      measuring: Enum.count(rows, & &1.measuring?),
      apps: length(rows)
    }
  end

  defp counts(row), do: {count_field(row, :pageviews), count_field(row, :uniques)}

  defp add_counts({pageviews, uniques}, {more_pageviews, more_uniques}) do
    {pageviews + more_pageviews, uniques + more_uniques}
  end

  defp count_field(row, key) when is_map(row) do
    case Map.get(row, key) || Map.get(row, Atom.to_string(key)) do
      n when is_integer(n) -> n
      n when is_float(n) -> trunc(n)
      n when is_binary(n) -> parse_int(n)
      _ -> 0
    end
  end

  defp count_field(_row, _key), do: 0

  defp parse_int(value) do
    case Integer.parse(value) do
      {int, _} -> int
      :error -> 0
    end
  end

  defp string_field(row, key) when is_map(row) do
    case Map.get(row, key) || Map.get(row, Atom.to_string(key)) do
      value when is_binary(value) -> value
      _ -> ""
    end
  end

  defp string_field(_row, _key), do: ""

  defp app_hosts(%{host: host}) when is_binary(host) do
    host
    |> String.split(",")
    |> Enum.map(&normalize_host/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp app_hosts(_app), do: []

  defp normalize_host(host) when is_binary(host) do
    host
    |> String.trim()
    |> String.downcase()
    |> String.replace_prefix("http://", "")
    |> String.replace_prefix("https://", "")
    |> String.split(":")
    |> hd()
  end

  defp normalize_host(_host), do: ""
end
