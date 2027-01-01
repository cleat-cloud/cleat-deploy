defmodule CleatDeployWeb.AnalyticsLive do
  use CleatDeployWeb, :live_view

  alias CleatDeploy.Analytics
  alias CleatDeploy.Analytics.Overview
  alias CleatDeploy.Apps.App
  alias CleatDeployWeb.AnalyticsLive.Table

  @default_totals %{pageviews: 0, uniques: 0, measuring: 0, apps: 0}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Analytics")
     |> assign(:active_tab, :analytics)
     |> assign(:range, "24h")
     |> assign(:overview, nil)
     |> assign(:overview_range, nil)
     |> assign(:query, "")
     |> assign(:runtime, "all")
     |> assign(:sort, :pageviews)
     |> assign(:sort_dir, :desc)
     |> assign(:visible_rows, [])
     |> assign(:visible_totals, @default_totals)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = Analytics.normalize_range(params["range"])

    socket =
      socket
      |> maybe_load_overview(range)
      |> assign(:range, range)
      |> assign(:query, Table.parse_query(params["query"]))
      |> assign(:runtime, Table.parse_runtime(params["runtime"]))
      |> assign_visible()

    {:noreply, socket}
  end

  @impl true
  def handle_event("filter_query", %{"query" => query}, socket) do
    query = Table.parse_query(query)

    {:noreply,
     push_patch(socket,
       to: analytics_path(socket.assigns.range, query, socket.assigns.runtime)
     )}
  end

  def handle_event("filter_language", %{"runtime" => runtime}, socket) do
    runtime = Table.parse_runtime(runtime)

    {:noreply,
     push_patch(socket,
       to: analytics_path(socket.assigns.range, socket.assigns.query, runtime)
     )}
  end

  def handle_event("sort", %{"by" => by}, socket) do
    field = Table.parse_sort(by)

    {sort, dir} =
      if socket.assigns.sort == field do
        {field, Table.toggle_dir(socket.assigns.sort_dir)}
      else
        {field, Table.default_dir(field)}
      end

    {:noreply,
     socket
     |> assign(:sort, sort)
     |> assign(:sort_dir, dir)
     |> assign_visible()}
  end

  defp maybe_load_overview(socket, range) do
    if socket.assigns.overview_range == range and socket.assigns.overview do
      socket
    else
      overview = Overview.load(socket.assigns.current_scope, range)

      socket
      |> assign(:overview, overview)
      |> assign(:overview_range, range)
    end
  end

  defp assign_visible(socket) do
    assigns = socket.assigns
    rows = Table.filter(assigns.overview.rows, assigns.query, assigns.runtime)

    socket
    |> assign(:visible_rows, Table.sort(rows, assigns.sort, assigns.sort_dir))
    |> assign(:visible_totals, Table.totals(rows))
  end

  defp analytics_path(range, query, runtime, overrides \\ %{}) do
    attrs = Map.merge(%{range: range, query: query, runtime: runtime}, overrides)

    params =
      %{}
      |> put_param(:range, attrs.range, "24h")
      |> put_param(:query, attrs.query, "")
      |> put_param(:runtime, attrs.runtime, "all")

    if map_size(params) == 0, do: ~p"/analytics", else: ~p"/analytics?#{params}"
  end

  defp put_param(params, _key, value, default) when value in [default, "", nil], do: params
  defp put_param(params, key, value, _default), do: Map.put(params, key, value)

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
              patch={analytics_path(@range, @query, @runtime, %{range: range})}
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
              {@visible_totals.pageviews}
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
              {@visible_totals.uniques}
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
              {@visible_totals.measuring} / {@visible_totals.apps}
            </p>
            <p class="text-xs text-hd-muted">apps with inject on</p>
          </div>
        </div>

        <section class="paas-card overflow-hidden">
          <div class="border-b border-hd-border px-5 py-3.5">
            <h3 class="text-sm font-medium text-hd-text">Apps</h3>
            <p id="analytics-apps-summary" class="text-xs text-hd-muted">
              {length(@visible_rows)} of {@overview.totals.apps} apps · {@overview.range}
            </p>
          </div>

          <div
            :if={@overview.rows != []}
            class="space-y-2.5 border-b border-hd-border bg-hd-aside/40 px-4 py-3"
          >
            <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <.form
                for={to_form(%{"query" => @query})}
                id="analytics-filter-form"
                phx-change="filter_query"
                class="min-w-0 flex-1"
              >
                <label class="relative block max-w-md">
                  <span class="sr-only">Search apps</span>
                  <.icon
                    name="hero-magnifying-glass"
                    class="pointer-events-none absolute top-1/2 left-3 size-4 -translate-y-1/2 text-hd-muted"
                  />
                  <input
                    type="search"
                    name="query"
                    id="analytics-query"
                    value={@query}
                    phx-debounce="150"
                    placeholder="Search apps"
                    class="paas-input w-full pl-9"
                  />
                </label>
              </.form>
              <div class="flex flex-wrap items-center gap-1.5">
                <.language_chip
                  :for={{runtime, label} <- Table.runtimes()}
                  id={"analytics-filter-#{runtime}"}
                  runtime={runtime}
                  current={@runtime}
                >
                  {label}
                </.language_chip>
              </div>
            </div>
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
                  <.sort_header field={:name} label="App" sort={@sort} dir={@sort_dir} />
                  <.sort_header field={:host} label="Host" sort={@sort} dir={@sort_dir} />
                  <.sort_header
                    field={:language}
                    label="Language"
                    sort={@sort}
                    dir={@sort_dir}
                  />
                  <.sort_header
                    field={:pageviews}
                    label="Pageviews"
                    sort={@sort}
                    dir={@sort_dir}
                  />
                  <.sort_header
                    field={:uniques}
                    label="Uniques"
                    sort={@sort}
                    dir={@sort_dir}
                  />
                  <.sort_header field={:status} label="Status" sort={@sort} dir={@sort_dir} />
                </tr>
              </thead>
              <tbody>
                <tr :if={@visible_rows == []} id="analytics-filter-empty">
                  <td colspan="6" class="py-10 text-center text-[13px] text-hd-muted">
                    No apps match this filter
                  </td>
                </tr>
                <tr :for={row <- @visible_rows} id={"analytics-app-#{row.app.slug}"}>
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
                  <td class="font-mono text-xs text-hd-muted">{App.main_language(row.app)}</td>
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

  attr :field, :atom, required: true
  attr :label, :string, required: true
  attr :sort, :atom, required: true
  attr :dir, :atom, required: true

  defp sort_header(assigns) do
    active? = assigns.sort == assigns.field
    assigns = assign(assigns, :active?, active?)

    ~H"""
    <th>
      <button
        id={"sort-analytics-#{@field}"}
        type="button"
        phx-click="sort"
        phx-value-by={@field}
        class={[
          "inline-flex items-center gap-1 transition-colors",
          @active? && "text-hd-text",
          not @active? && "text-hd-muted hover:text-hd-text"
        ]}
      >
        {@label}
        <.icon
          :if={@active?}
          name={if @dir == :asc, do: "hero-chevron-up", else: "hero-chevron-down"}
          class="size-3"
        />
      </button>
    </th>
    """
  end

  attr :id, :string, required: true
  attr :runtime, :string, required: true
  attr :current, :string, required: true
  slot :inner_block, required: true

  defp language_chip(assigns) do
    assigns = assign(assigns, :active?, assigns.runtime == assigns.current)

    ~H"""
    <button
      id={@id}
      type="button"
      phx-click="filter_language"
      phx-value-runtime={@runtime}
      aria-pressed={@active?}
      class={[
        "rounded-lg border px-2.5 py-1 text-xs font-medium transition-colors",
        @active? && "border-hd-text/25 bg-hd-raised text-hd-text",
        not @active? && "border-hd-border bg-hd-card text-hd-muted hover:text-hd-text"
      ]}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end
end
