defmodule CleatDeployWeb.AnalyticsLive do
  use CleatDeployWeb, :live_view

  alias CleatDeploy.Analytics
  alias CleatDeploy.Analytics.Overview

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Analytics")
     |> assign(:active_tab, :analytics)
     |> assign(:range, "24h")
     |> assign(:overview, nil)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = Analytics.normalize_range(params["range"])
    overview = Overview.load(socket.assigns.current_scope, range)

    {:noreply,
     socket
     |> assign(:range, range)
     |> assign(:overview, overview)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active_tab={@active_tab}
      server_count={@server_count}
      app_count={@app_count}
    >
      <div id="analytics-overview" class="space-y-5">
        <div class="flex flex-wrap items-end justify-between gap-3">
          <div>
            <h2 class="text-xl font-medium tracking-tight">Analytics</h2>
            <p class="mt-1 text-xs text-hd-muted">
              Pageviews by app across this tenant. Open an app for paths, referrers and the signup funnel.
            </p>
          </div>
          <div class="flex flex-wrap items-center gap-1">
            <.link
              :for={range <- Analytics.ranges()}
              id={"analytics-overview-range-#{range}"}
              patch={~p"/analytics?#{[range: range]}"}
              class={[
                "rounded-lg border px-2.5 py-1 text-xs font-medium transition-colors",
                @range == range && "border-hd-text/25 bg-hd-raised text-hd-text",
                @range != range && "border-transparent text-hd-muted hover:text-hd-text"
              ]}
            >
              {range}
            </.link>
          </div>
        </div>

        <div
          :if={@overview.stale}
          id="analytics-overview-stale"
          class="rounded-lg border border-hd-orange/30 px-4 py-3 text-[13px] text-hd-orange"
        >
          Sidecar did not answer for at least one server — numbers may be stale.
        </div>

        <div class="grid gap-3 sm:grid-cols-3">
          <div class="paas-card px-4 py-3.5">
            <p class="text-[13px] text-hd-secondary">
              Pageviews
            </p>
            <p
              id="analytics-overview-pageviews"
              class="mt-1 font-mono text-2xl tabular-nums text-hd-text"
            >
              {@overview.totals.pageviews}
            </p>
            <p class="text-xs text-hd-muted">last {@overview.range}</p>
          </div>
          <div class="paas-card px-4 py-3.5">
            <p class="text-[13px] text-hd-secondary">
              Uniques
            </p>
            <p
              id="analytics-overview-uniques"
              class="mt-1 font-mono text-2xl tabular-nums text-hd-text"
            >
              {@overview.totals.uniques}
            </p>
            <p class="text-xs text-hd-muted">hash per UTC day · summed by app</p>
          </div>
          <div class="paas-card px-4 py-3.5">
            <p class="text-[13px] text-hd-secondary">
              Measuring
            </p>
            <p
              id="analytics-overview-measuring"
              class="mt-1 font-mono text-2xl tabular-nums text-hd-text"
            >
              {@overview.totals.measuring} / {@overview.totals.apps}
            </p>
            <p class="text-xs text-hd-muted">apps with inject on</p>
          </div>
        </div>

        <section class="paas-card overflow-hidden">
          <div class="border-b border-hd-border px-5 py-3.5">
            <h3 class="text-sm font-medium text-hd-text">Apps</h3>
            <p class="text-xs text-hd-muted">
              Sorted by pageviews · {@overview.range}
            </p>
          </div>
          <div
            :if={@overview.rows == []}
            id="analytics-overview-empty"
            class="px-4 py-10 text-center text-[13px] text-hd-muted"
          >
            No apps in this tenant.
          </div>
          <div :if={@overview.rows != []} class="overflow-x-auto">
            <table id="analytics-apps" class="paas-table w-full text-left">
              <thead>
                <tr>
                  <th>App</th>
                  <th>Host</th>
                  <th>Pageviews</th>
                  <th>Uniques</th>
                  <th>Status</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- @overview.rows} id={"analytics-app-#{row.app.slug}"}>
                  <td>
                    <.link
                      id={"analytics-app-link-#{row.app.slug}"}
                      navigate={~p"/apps/#{row.app.id}?tab=analytics"}
                      class="font-medium text-hd-text transition-colors hover:text-hd-orange"
                    >
                      {row.app.name}
                    </.link>
                  </td>
                  <td class="font-mono text-xs text-hd-muted">{row.app.host}</td>
                  <td class="font-mono tabular-nums text-hd-text">
                    {if row.measuring?, do: row.pageviews, else: "—"}
                  </td>
                  <td class="font-mono tabular-nums text-hd-muted">
                    {if row.measuring?, do: row.uniques, else: "—"}
                  </td>
                  <td>
                    <span class={[
                      "inline-flex items-center gap-1.5 text-xs",
                      row.measuring? && "text-hd-text",
                      !row.measuring? && "text-hd-muted"
                    ]}>
                      <span class={[
                        "size-1.5 rounded-full",
                        row.measuring? && "bg-hd-orange",
                        !row.measuring? && "bg-hd-muted/50"
                      ]} />
                      {if row.measuring?, do: "Measuring", else: "Off"}
                    </span>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
