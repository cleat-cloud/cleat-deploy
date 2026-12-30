defmodule CleatDeploy.Analytics do
  @moduledoc """
  Spine analytics defaults. Collection lives on the VPS sidecar, not in cleat.db.
  """

  alias CleatDeploy.Analytics.Summary
  alias CleatDeploy.Apps.App

  @runtimes ~w(phoenix golang node rails rust gleam python)
  @ranges ~w(24h 7d 28d 90d)

  def listen_port do
    Application.get_env(:cleat_deploy, :analytics_listen_port, 8799)
  end

  def product_lp_slugs do
    Application.get_env(:cleat_deploy, :analytics_product_lp_slugs, [])
  end

  def default_inject?(runtime, slug) when is_binary(runtime) and is_binary(slug) do
    runtime in @runtimes or slug in product_lp_slugs()
  end

  def default_inject?(_, _), do: false

  def ranges, do: @ranges

  def normalize_range(range) when range in @ranges, do: range
  def normalize_range(_), do: "24h"

  def empty_summary(stale \\ false) do
    %{
      pageviews: 0,
      uniques: 0,
      series: [],
      paths: [],
      referrers: [],
      utm: [],
      events: [],
      funnel: [],
      landings: [],
      previous: %{pageviews: 0, uniques: 0},
      alerts: [],
      stale: stale
    }
  end

  @doc """
  First public host of the app, normalized for the sidecar.
  """
  def summary_host(%{host: host}) when is_binary(host) do
    host
    |> String.split(",")
    |> Enum.map(&normalize_host/1)
    |> Enum.find("", &(&1 != ""))
  end

  def summary_host(_app), do: ""

  @doc """
  Pageview summary for one app, read from the sidecar.

  The sidecar unreachable returns an empty summary with `stale: true`: the
  tenant's site keeps serving and the caller can tell the numbers are missing
  instead of reading zero as a clean day.
  """
  def app_summary(%App{} = app, range) do
    range = normalize_range(range)

    case summary_host(app) do
      "" ->
        empty_summary(true)

      host ->
        case Summary.app(app.server, host, range) do
          {:ok, map} when is_map(map) -> normalize_summary(map)
          _ -> empty_summary(true)
        end
    end
  end

  defp normalize_summary(map) do
    defaults = empty_summary(false)

    defaults
    |> Map.merge(map)
    |> Map.put_new(:stale, false)
    |> normalize_previous(defaults.previous)
  end

  defp normalize_previous(summary, default) do
    summary
    |> Map.put(:previous, Map.merge(default, Map.get(summary, :previous) || %{}))
    |> Map.update(:events, [], &List.wrap/1)
    |> Map.update(:funnel, [], &List.wrap/1)
    |> Map.update(:landings, [], &List.wrap/1)
    |> Map.update(:alerts, [], &List.wrap/1)
  end

  defp normalize_host(host) when is_binary(host) do
    host
    |> String.trim()
    |> String.downcase()
    |> String.replace_prefix("http://", "")
    |> String.replace_prefix("https://", "")
    |> String.split(":")
    |> hd()
  end
end
