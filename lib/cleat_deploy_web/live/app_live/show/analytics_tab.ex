defmodule CleatDeployWeb.AppLive.Show.AnalyticsTab do
  @moduledoc false
  use CleatDeployWeb, :html

  def render(assigns) do
    ~H"""
    <div :if={@app_detail_tab == :analytics} id="app-analytics" class="space-y-6">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div class="space-y-0.5">
          <h3 class="text-sm font-medium text-hd-text">Analytics</h3>
          <p class="text-xs text-hd-muted">Applies on the next deploy.</p>
        </div>
        <button
          id="analytics-inject-toggle"
          type="button"
          phx-click="toggle_analytics_inject"
          data-state={if @app.analytics_inject, do: "on", else: "off"}
          title="First-party pageviews. Takes effect on the next deploy."
          class={[
            "inline-flex items-center gap-1.5 rounded-lg border border-hd-border bg-hd-card px-2.5 py-1.5 text-xs font-medium transition-colors",
            @app.analytics_inject && "text-hd-text",
            !@app.analytics_inject && "text-hd-muted hover:text-hd-text"
          ]}
        >
          <.icon name="hero-chart-bar" class="size-3" /> Analytics
          <span class={[
            "size-1.5 rounded-full",
            @app.analytics_inject && "bg-hd-orange",
            !@app.analytics_inject && "bg-hd-muted/50"
          ]} />
        </button>
      </div>

      <form
        id="analytics-prefixes-form"
        phx-change="analytics_ignore_prefixes_changed"
        phx-submit="save_analytics_ignore_prefixes"
        class="space-y-1.5"
      >
        <label for="analytics-ignore-prefixes" class="text-xs text-hd-muted">
          Logged-in prefixes to ignore
        </label>
        <div class="flex max-w-xl gap-2">
          <input
            id="analytics-ignore-prefixes"
            type="text"
            name="prefixes"
            value={@analytics_ignore_prefixes}
            placeholder="/projetos, /admin, /app"
            phx-debounce="300"
            class="w-full rounded-lg border border-hd-border bg-hd-card px-2.5 py-1.5 font-mono text-xs text-hd-text placeholder:text-hd-muted"
          />
          <button
            id="analytics-prefixes-save"
            type="submit"
            class="rounded-lg border border-hd-border bg-hd-raised px-2.5 py-1.5 text-xs font-medium text-hd-text transition-colors hover:bg-hd-card"
          >
            Save
          </button>
        </div>
        <p class="text-xs text-hd-muted">
          Comma-separated paths. Pageviews under these prefixes are not counted.
        </p>
      </form>

      <div class="flex flex-wrap items-center gap-1">
        <.link
          :for={range <- ~w(24h 7d 28d 90d)}
          id={"analytics-range-#{range}"}
          patch={~p"/apps/#{@app.id}?#{[tab: "analytics", range: range]}"}
          class={[
            "rounded-lg border px-2.5 py-1 text-xs font-medium transition-colors",
            @analytics_range == range && "border-hd-text/25 bg-hd-raised text-hd-text",
            @analytics_range != range && "border-transparent text-hd-muted hover:text-hd-text"
          ]}
        >
          {range}
        </.link>
      </div>

      <div
        :if={!@app.analytics_inject}
        class="rounded-lg border border-dashed border-hd-border px-4 py-6 text-center text-xs text-hd-muted"
      >
        Not measuring
      </div>

      <div :if={@app.analytics_inject && @analytics_summary} class="space-y-6">
        <div
          :if={@analytics_broken?}
          id="analytics-collection-broken"
          class="space-y-1 rounded-lg border border-red-500/40 bg-red-500/10 px-4 py-3 text-xs text-hd-text"
        >
          <p class="font-medium">Coleta quebrada</p>
          <p>
            Há tráfego HTML humano no access log nas últimas 24h, mas o sidecar registrou 0 pageviews.
            Verifique a injeção do script e o proxy do sidecar.
          </p>
        </div>

        <div
          :if={@analytics_summary.alerts != []}
          id="analytics-alerts"
          class="space-y-1 rounded-lg border border-hd-orange/40 bg-hd-orange/10 px-4 py-3 text-xs text-hd-text"
        >
          <p class="font-medium">Conversion alert · last 24h</p>
          <p :for={alert <- @analytics_summary.alerts}>{alert_message(alert)}</p>
        </div>

        <div class="grid gap-3 sm:grid-cols-2">
          <div class="paas-card px-4 py-3.5">
            <p class="text-[13px] text-hd-secondary">
              Pageviews
            </p>
            <p class="mt-1 font-mono text-2xl tabular-nums text-hd-text">
              {@analytics_summary.pageviews}
            </p>
            <p class="text-xs text-hd-muted">
              {comparison(
                @analytics_summary.pageviews,
                @analytics_summary.previous.pageviews,
                @analytics_range
              )}
            </p>
          </div>
          <div class="paas-card px-4 py-3.5">
            <p class="text-[13px] text-hd-secondary">
              Uniques
            </p>
            <p class="mt-1 font-mono text-2xl tabular-nums text-hd-text">
              {@analytics_summary.uniques}
            </p>
            <p class="text-xs text-hd-muted">hash per UTC day</p>
            <p class="text-xs text-hd-muted">
              {comparison(
                @analytics_summary.uniques,
                @analytics_summary.previous.uniques,
                @analytics_range
              )}
            </p>
          </div>
        </div>

        <div :if={@analytics_summary.events != []} class="space-y-2">
          <h4 class="text-xs text-hd-muted">
            Events
          </h4>
          <div class="overflow-hidden rounded-lg border border-hd-border">
            <table id="analytics-events" class="paas-table w-full text-left font-mono">
              <thead>
                <tr>
                  <th>Event</th>
                  <th>Count</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- @analytics_summary.events}>
                  <td class="text-xs text-hd-text">{row.name}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.count}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div :if={@analytics_summary.funnel != []} class="space-y-2">
          <h4 class="text-xs text-hd-muted">
            Signup funnel by origin
          </h4>
          <div class="overflow-hidden rounded-lg border border-hd-border">
            <table id="analytics-funnel" class="paas-table w-full text-left font-mono">
              <thead>
                <tr>
                  <th>Origin</th>
                  <th>UTM</th>
                  <th>Visits</th>
                  <th>Started</th>
                  <th>Completed</th>
                  <th>Failed</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- @analytics_summary.funnel}>
                  <td class="text-xs text-hd-text">{funnel_origin(row)}</td>
                  <td class="text-xs text-hd-muted">{funnel_utm(row)}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.visits}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.signup_started}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.signup_completed}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.signup_failed}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div :if={@analytics_summary.landings != []} class="space-y-2">
          <h4 class="text-xs text-hd-muted">
            Landing pages · signup funnel
          </h4>
          <div class="overflow-hidden rounded-lg border border-hd-border">
            <table id="analytics-landings" class="paas-table w-full text-left font-mono">
              <thead>
                <tr>
                  <th>Landing</th>
                  <th>Visits</th>
                  <th>Started</th>
                  <th>Completed</th>
                  <th>Failed</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- @analytics_summary.landings}>
                  <td class="text-xs text-hd-text">{row.landing}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.visits}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.signup_started}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.signup_completed}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.signup_failed}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div class="space-y-2">
          <h4 class="text-xs text-hd-muted">
            Paths
          </h4>
          <div class="overflow-hidden rounded-lg border border-hd-border">
            <table id="analytics-paths" class="paas-table w-full text-left font-mono">
              <thead>
                <tr>
                  <th>Path</th>
                  <th>Pageviews</th>
                </tr>
              </thead>
              <tbody>
                <tr :if={@analytics_summary.paths == []}>
                  <td colspan="2" class="text-xs text-hd-muted">No paths yet</td>
                </tr>
                <tr :for={row <- @analytics_summary.paths}>
                  <td class="text-xs text-hd-text">{row.path}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.pageviews}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div class="space-y-2">
          <h4 class="text-xs text-hd-muted">
            Referrers
          </h4>
          <div class="overflow-hidden rounded-lg border border-hd-border">
            <table id="analytics-referrers" class="paas-table w-full text-left font-mono">
              <thead>
                <tr>
                  <th>Referrer</th>
                  <th>Pageviews</th>
                </tr>
              </thead>
              <tbody>
                <tr :if={@analytics_summary.referrers == []}>
                  <td colspan="2" class="text-xs text-hd-muted">No referrers yet</td>
                </tr>
                <tr :for={row <- @analytics_summary.referrers}>
                  <td class="text-xs text-hd-text">{referrer_label(row.referrer)}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.pageviews}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>

        <div class="space-y-2">
          <h4 class="text-xs text-hd-muted">
            UTM
          </h4>
          <div class="overflow-hidden rounded-lg border border-hd-border">
            <table id="analytics-utm" class="paas-table w-full text-left font-mono">
              <thead>
                <tr>
                  <th>Source</th>
                  <th>Medium</th>
                  <th>Campaign</th>
                  <th>Pageviews</th>
                </tr>
              </thead>
              <tbody>
                <tr :if={@analytics_summary.utm == []}>
                  <td colspan="4" class="text-xs text-hd-muted">No UTM yet</td>
                </tr>
                <tr :for={row <- @analytics_summary.utm}>
                  <td class="text-xs text-hd-text">{row.source}</td>
                  <td class="text-xs text-hd-muted">{row.medium}</td>
                  <td class="text-xs text-hd-text">{row.campaign}</td>
                  <td class="tabular-nums text-xs text-hd-muted">{row.pageviews}</td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp comparison(current, previous, range) do
    base = "prev #{range}: #{previous}"

    cond do
      previous <= 0 and current > 0 ->
        base <> " · new"

      previous <= 0 ->
        base

      true ->
        pct = round((current - previous) * 100 / previous)
        sign = if pct > 0, do: "+", else: ""
        "#{base} · #{sign}#{pct}%"
    end
  end

  defp alert_message(%{rule: "signup_failed", count: count}),
    do: "#{count} signup_failed event(s) in the last 24h"

  defp alert_message(%{rule: "signup_incomplete", count: count}),
    do: "#{count} signup_started without any signup_completed in the last 24h"

  defp alert_message(%{rule: rule, count: count}), do: "#{rule}: #{count} in the last 24h"

  defp referrer_label(""), do: "(direct)"
  defp referrer_label(value), do: value

  defp funnel_origin(%{referrer: ref, source: source}) do
    cond do
      ref != "" -> ref
      source != "" -> source
      true -> "(direct)"
    end
  end

  defp funnel_utm(%{source: source, medium: medium, campaign: campaign}) do
    [source, medium, campaign]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" / ")
    |> case do
      "" -> "—"
      value -> value
    end
  end
end
