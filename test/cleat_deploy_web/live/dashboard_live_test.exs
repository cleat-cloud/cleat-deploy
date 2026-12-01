defmodule CleatDeployWeb.DashboardLiveTest do
  use CleatDeployWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Mox

  alias CleatDeploy.Deployments
  alias CleatDeploy.HetznerMock
  alias CleatDeploy.Settings
  alias CleatDeploy.TenancyFixtures
  alias CleatDeployWeb.UserAuth

  setup :register_and_log_in_user

  test "redirects when not logged in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/")
  end

  test "renders dashboard when only remember-me cookie is present", %{user: user} do
    logged_in_conn =
      build_conn()
      |> Map.replace!(:secret_key_base, CleatDeployWeb.Endpoint.config(:secret_key_base))
      |> init_test_session(%{})
      |> fetch_cookies()
      |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

    %{value: signed_token} = logged_in_conn.resp_cookies["_cleat_deploy_web_user_remember_me"]

    conn =
      logged_in_conn
      |> recycle()
      |> Map.replace!(:secret_key_base, CleatDeployWeb.Endpoint.config(:secret_key_base))
      |> put_req_cookie("_cleat_deploy_web_user_remember_me", signed_token)
      |> init_test_session(%{user_remember_me: true})

    refute get_session(conn, :user_token)

    {:ok, view, html} = live(conn, ~p"/")
    assert has_element?(view, "#dashboard")
    assert has_element?(view, "#theme-toggle")
    assert has_element?(view, "#app-shell")
    assert has_element?(view, "#app-sidebar")
    assert has_element?(view, "#app-sidebar-actions")
    assert has_element?(view, "#app-footer")
    assert has_element?(view, "#nav-dashboard")
    assert has_element?(view, "#nav-servers")
    assert has_element?(view, "#nav-apps")
    assert has_element?(view, "#nav-deployments")
    assert has_element?(view, "#sidebar-toggle")
    assert html =~ "Cleat"
  end

  test "renders a hide-and-show arrow on the desktop sidebar", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, ~s(#sidebar-toggle[type="button"]))
    assert has_element?(view, ~s(#sidebar-toggle[aria-controls="app-sidebar"]))
    assert has_element?(view, ~s(#sidebar-toggle[aria-expanded="true"]))
    assert has_element?(view, ~s(#sidebar-toggle[aria-label="Hide sidebar"]))
    assert has_element?(view, ~s(#sidebar-toggle[phx-hook="SidebarToggle"]))
    assert has_element?(view, ~s(#sidebar-toggle [data-sidebar-icon="collapse"]))
    assert has_element?(view, ~s(#sidebar-toggle [data-sidebar-icon="expand"]))
    refute has_element?(view, "#app-shell.paas-shell--sidebar-collapsed")
  end

  test "renders dashboard when only user_id is present in session", %{user: user} do
    conn =
      build_conn()
      |> init_test_session(%{user_id: user.id})

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#dashboard")
  end

  test "renders dashboard overview for tenant", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{name: "lightsail-1", host_ip: "100.59.80.29"})

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Trip Planner",
      slug: "trip-planner",
      github_repo: "puppe1990/trip-planner-ia-phx",
      host: "trip.gestaobem.com"
    })

    {:ok, view, html} = live(conn, ~p"/")
    assert has_element?(view, "#dashboard")
    assert has_element?(view, "#fleet-stats", "Apps")
    refute has_element?(view, "#fleet-stats", "Servers")
    refute has_element?(view, "#fleet-stats", "registered")
    assert has_element?(view, "#metric-disk", "Disk used")
    assert has_element?(view, "#metric-memory", "Memory used")
    refute has_element?(view, "#dashboard-hero")
    refute html =~ "No Kubernetes Overheads"
    refute html =~ "HETZNER + LIGHTSAIL"
    assert has_element?(view, "#server-charts")
    assert has_element?(view, "#chart-cpu")
    assert has_element?(view, "#chart-network")
    assert has_element?(view, "#chart-runtimes")
    assert has_element?(view, "#chart-deploys", "No deploys in the last 14 days")
    assert has_element?(view, "#chart-access")
    assert has_element?(view, "#chart-visited", "No pageviews yet")
    refute has_element?(view, "#dashboard-apps-table")
    refute has_element?(view, "#apps-table")
    refute html =~ "Registered Phoenix Applications"
  end

  test "shows the active server without a switcher for a single server", %{
    conn: conn,
    scope: scope
  } do
    TenancyFixtures.server_fixture(scope, %{name: "gestaobem-cx33", instance_status: "running"})

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#active-server-name", "gestaobem-cx33")
    assert has_element?(view, "#active-server-status", "running")
    refute has_element?(view, "#active-server-select")
  end

  test "switches the active server when the tenant has more than one", %{conn: conn, scope: scope} do
    running =
      TenancyFixtures.server_fixture(scope, %{name: "aaa-primary", instance_status: "running"})

    stopped =
      TenancyFixtures.server_fixture(scope, %{name: "zzz-secondary", instance_status: "stopped"})

    {:ok, view, _html} = live(conn, ~p"/")

    # Without a choice the running server is the active one.
    assert has_element?(view, "#active-server-select option[selected]", running.name)
    refute has_element?(view, "#active-server-name")

    view
    |> element("#active-server-form")
    |> render_change(%{"server_id" => to_string(stopped.id)})

    assert has_element?(view, "#active-server-select option[selected]", stopped.name)
    assert has_element?(view, "#active-server-status", "stopped")
    assert Settings.get_setting(scope).active_server_id == stopped.id

    # The choice survives a reload.
    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "zzz-secondary"
  end

  test "ignores a server that is not part of the tenant", %{conn: conn, scope: scope} do
    mine = TenancyFixtures.server_fixture(scope, %{name: "mine", instance_status: "running"})
    TenancyFixtures.server_fixture(scope, %{name: "second", instance_status: "stopped"})
    other = TenancyFixtures.scope_fixture()
    foreign = TenancyFixtures.server_fixture(other, %{name: "foreign"})

    {:ok, view, _html} = live(conn, ~p"/")

    html =
      view
      |> element("#active-server-form")
      |> render_change(%{"server_id" => to_string(foreign.id)})

    assert html =~ "Unknown server"
    assert has_element?(view, "#active-server-select option[selected]", mine.name)
    assert Settings.get_setting(scope).active_server_id == nil
  end

  test "apps disk and memory cards follow the active server", %{
    conn: conn,
    scope: scope
  } do
    running =
      TenancyFixtures.server_fixture(scope, %{name: "aaa-primary", instance_status: "running"})

    stopped =
      TenancyFixtures.server_fixture(scope, %{name: "zzz-secondary", instance_status: "stopped"})

    TenancyFixtures.app_fixture(scope, running, %{
      runtime: "phoenix",
      slug: "on-primary",
      name: "Primary App"
    })

    TenancyFixtures.app_fixture(scope, stopped, %{
      runtime: "golang",
      slug: "on-secondary",
      name: "Secondary App"
    })

    TenancyFixtures.app_fixture(scope, stopped, %{
      runtime: "node",
      slug: "js-secondary",
      name: "JS App"
    })

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#metric-apps", "1")
    refute has_element?(view, "#metric-apps", "3")
    refute has_element?(view, "#fleet-stats", "Servers")
    assert has_element?(view, "#chart-runtimes", "1 registered on this server")

    view
    |> element("#active-server-form")
    |> render_change(%{"server_id" => to_string(stopped.id)})

    assert has_element?(view, "#metric-apps", "2")
    refute has_element?(view, "#metric-apps", "3")
    assert has_element?(view, "#chart-runtimes", "2 registered on this server")
  end

  test "counts static sites apart from Elixir in the language bars", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{name: "sites-host", instance_status: "running"})

    TenancyFixtures.app_fixture(scope, server, %{
      runtime: "phoenix",
      slug: "phx-host",
      name: "Phx"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      runtime: "golang",
      slug: "go-host",
      name: "GoApp"
    })

    TenancyFixtures.app_fixture(scope, server, %{runtime: "static", slug: "site-one", name: "One"})

    TenancyFixtures.app_fixture(scope, server, %{runtime: "static", slug: "site-two", name: "Two"})

    {:ok, view, _html} = live(conn, ~p"/")
    html = render(view)

    assert has_element?(view, "#chart-runtimes", "4 registered on this server")
    assert html =~ ~r/>Elixir<\/span>\s*<span[^>]*>1<\/span>/
    assert html =~ ~r/>Go<\/span>\s*<span[^>]*>1<\/span>/
    assert html =~ ~r/>Static<\/span>\s*<span[^>]*>2<\/span>/
  end

  test "counts gleam apps in their own language bar", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{name: "gleam-host", instance_status: "running"})

    TenancyFixtures.app_fixture(scope, server, %{
      runtime: "phoenix",
      slug: "phx-gleam-host",
      name: "Phx"
    })

    TenancyFixtures.app_fixture(scope, server, %{runtime: "gleam", slug: "gleam-one", name: "One"})

    TenancyFixtures.app_fixture(scope, server, %{runtime: "gleam", slug: "gleam-two", name: "Two"})

    {:ok, view, _html} = live(conn, ~p"/")
    html = render(view)

    assert has_element?(view, "#chart-runtimes", "3 registered on this server")
    assert html =~ ~r/>Elixir<\/span>\s*<span[^>]*>1<\/span>/
    assert html =~ ~r/>Gleam<\/span>\s*<span[^>]*>2<\/span>/
  end

  test "counts python apps in their own language bar", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{name: "python-host", instance_status: "running"})

    TenancyFixtures.app_fixture(scope, server, %{
      runtime: "phoenix",
      slug: "phx-python-host",
      name: "Phx"
    })

    TenancyFixtures.app_fixture(scope, server, %{runtime: "python", slug: "py-one", name: "One"})

    TenancyFixtures.app_fixture(scope, server, %{runtime: "python", slug: "py-two", name: "Two"})

    {:ok, view, _html} = live(conn, ~p"/")
    html = render(view)

    assert has_element?(view, "#chart-runtimes", "3 registered on this server")
    assert html =~ ~r/>Elixir<\/span>\s*<span[^>]*>1<\/span>/
    assert html =~ ~r/>Python<\/span>\s*<span[^>]*>2<\/span>/
  end

  test "language bars link to the apps index filtered by runtime", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{name: "filter-host", instance_status: "running"})

    TenancyFixtures.app_fixture(scope, server, %{
      runtime: "phoenix",
      slug: "phx-filter",
      name: "Phx"
    })

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#chart-runtimes a[href='/apps?runtime=phoenix']")
    # Zero-count languages stay out of the ranked list.
    refute has_element?(view, "#chart-runtimes a[href='/apps?runtime=golang']")
    refute has_element?(view, "#chart-runtimes a[href='/apps?runtime=static']")

    view |> element("#chart-runtimes a[href='/apps?runtime=phoenix']") |> render_click()

    assert_redirect(view, "/apps?runtime=phoenix")
  end

  test "deploy chart shows an empty state before the first deploy", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")

    assert has_element?(view, "#chart-deploys", "No deploys in the last 14 days")
    refute html =~ "chart-deploys-plot"
  end

  test "deploy chart hover points show counts on days with deploys", %{
    conn: conn,
    scope: scope
  } do
    server = TenancyFixtures.server_fixture(scope)
    app = TenancyFixtures.app_fixture(scope, server)
    {:ok, queued} = Deployments.create_deployment(app, %{git_sha: "ok"})
    {:ok, running} = Deployments.mark_running(queued)
    {:ok, _} = Deployments.mark_success(running, "ok")

    {:ok, _view, html} = live(conn, ~p"/")
    points = chart_points(html, "chart-deploys-plot")
    today = Date.utc_today() |> Date.to_iso8601()
    match = Enum.find(points, &(&1["label"] == today))

    assert match
    assert "1 success" in match["lines"]
    assert "0 failed" in match["lines"]
  end

  test "renders the dashboard before hetzner metrics return", %{conn: conn, scope: scope} do
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-cx33",
      provider: "hetzner",
      region: "fsn1",
      aws_instance_name: "gestaobem-cx33",
      instance_status: "running"
    })

    stub(HetznerMock, :get_metrics, fn "fsn1", "gestaobem-cx33", _start, _end ->
      {:ok,
       %{
         cpu: [%{t: 1, v: 33.3}],
         network_in: [%{t: 1, v: 1.0}],
         network_out: [%{t: 1, v: 2.0}]
       }}
    end)

    {:ok, view, html} = live(conn, ~p"/")
    assert has_element?(view, "#dashboard")
    refute html =~ "33.3%"
    assert render(view) =~ "33.3%"
  end

  test "plots hetzner cpu samples on the dashboard", %{conn: conn, scope: scope} do
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-cx33",
      provider: "hetzner",
      region: "fsn1",
      aws_instance_name: "gestaobem-cx33",
      bundle_name: "CX33",
      cpu_count: 4,
      ram_mb: 8192,
      disk_gb: 80,
      instance_status: "running"
    })

    stub(HetznerMock, :get_metrics, fn "fsn1", "gestaobem-cx33", _start, _end ->
      {:ok,
       %{
         cpu: [%{t: 1, v: 8.0}, %{t: 2, v: 21.5}, %{t: 3, v: 14.0}],
         network_in: [%{t: 1, v: 1_000.0}, %{t: 2, v: 2_000.0}, %{t: 3, v: 1_500.0}],
         network_out: [%{t: 1, v: 500.0}, %{t: 2, v: 800.0}, %{t: 3, v: 600.0}]
       }}
    end)

    {:ok, view, html} = live(conn, ~p"/")
    assert has_element?(view, "#chart-cpu")
    assert has_element?(view, "#chart-cpu-plot")
    assert has_element?(view, "#chart-network-plot")
    assert html =~ "gestaobem-cx33"
    assert html =~ "CX33"
    rendered = render(view)
    assert rendered =~ "14.0%"
    assert rendered =~ "21.5%"
    assert rendered =~ "data-points"
    assert has_element?(view, "#chart-cpu-current", "14.0%")
    refute render(view) =~ "Live · 100% = 1 vCPU"
  end

  test "live tick keeps hetzner current for a remote server", %{conn: conn, scope: scope} do
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-cx33",
      provider: "hetzner",
      region: "fsn1",
      aws_instance_name: "gestaobem-cx33",
      host_ip: "10.0.0.1",
      cpu_count: 4,
      instance_status: "running"
    })

    stub(HetznerMock, :get_metrics, fn "fsn1", "gestaobem-cx33", _start, _end ->
      {:ok,
       %{
         cpu: [%{t: 1, v: 8.0}, %{t: 2, v: 14.0}],
         network_in: [%{t: 1, v: 1_000.0}, %{t: 2, v: 1_500.0}],
         network_out: [%{t: 1, v: 500.0}, %{t: 2, v: 600.0}]
       }}
    end)

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#chart-cpu-current", "14.0%")

    send(view.pid, :tick_live)
    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#chart-cpu-current", "14.0%")

    send(view.pid, :tick_hetzner)
    _ = :sys.get_state(view.pid)
    assert has_element?(view, "#chart-cpu")
    assert has_element?(view, "#chart-cpu-current", "14.0%")
  end

  test "ranks apps by Caddy access log requests", %{conn: conn, scope: scope} do
    server = TenancyFixtures.server_fixture(scope, %{name: "cx33", instance_status: "running"})

    TenancyFixtures.app_fixture(scope, server, %{
      name: "NFe Fácil",
      slug: "nfe-facil",
      host: "nfe.gestaobem.com"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Plaza",
      slug: "plaza",
      host: "plaza.purplestock.com.br"
    })

    path =
      Path.join(System.tmp_dir!(), "cleat-dash-access-#{System.unique_integer([:positive])}.log")

    now = System.os_time(:second)

    File.write!(
      path,
      [
        Jason.encode!(%{ts: now, request: %{host: "plaza.purplestock.com.br"}}),
        Jason.encode!(%{ts: now, request: %{host: "plaza.purplestock.com.br"}}),
        Jason.encode!(%{ts: now, request: %{host: "nfe.gestaobem.com"}})
      ]
      |> Enum.join("\n")
    )

    previous = Application.get_env(:cleat_deploy, :caddy_access_log_path)
    Application.put_env(:cleat_deploy, :caddy_access_log_path, path)

    on_exit(fn ->
      File.rm(path)

      if previous do
        Application.put_env(:cleat_deploy, :caddy_access_log_path, previous)
      else
        Application.delete_env(:cleat_deploy, :caddy_access_log_path)
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/")
    html = render(view)

    assert has_element?(view, "#chart-access", "Plaza")
    assert has_element?(view, "#chart-access", "NFe Fácil")
    assert html =~ ~s|href="/apps/|
    refute has_element?(view, "#chart-access", "No request samples yet")
    assert has_element?(view, "#chart-visited", "No pageviews yet")
  end

  test "ranks apps by sidecar pageviews", %{conn: conn, scope: scope} do
    server = TenancyFixtures.server_fixture(scope, %{name: "cx33", instance_status: "running"})

    app =
      TenancyFixtures.app_fixture(scope, server, %{
        name: "NFe Fácil",
        slug: "nfe-facil",
        host: "nfe.gestaobem.com"
      })

    previous = Application.get_env(:cleat_deploy, :analytics_visited_stub)

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "nfe.gestaobem.com", slug: "nfe-facil", pageviews: 10},
      %{host: "secret.example.com", slug: "secret", pageviews: 99}
    ])

    on_exit(fn ->
      if previous do
        Application.put_env(:cleat_deploy, :analytics_visited_stub, previous)
      else
        Application.delete_env(:cleat_deploy, :analytics_visited_stub)
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#chart-visited", "NFe Fácil")
    assert has_element?(view, "#chart-access")
    refute has_element?(view, "#chart-visited", "No pageviews yet")
    refute has_element?(view, "#chart-visited", "secret")
    assert has_element?(view, ~s|#chart-visited-nfe-facil[href="/apps/#{app.id}?tab=analytics"]|)
  end

  test "visited bars mark stale summaries in the title" do
    html =
      render_component(&CleatDeployWeb.PaasComponents.Bars.visited_bars/1, %{
        id: "chart-visited",
        apps: [%{id: 1, name: "NFe Fácil", slug: "nfe-facil", pageviews: 10}],
        stale: true
      })

    assert html =~ "Most visited · 24h · stale"
    assert html =~ "10 pageviews"
    refute html =~ "No pageviews yet"
  end

  @termux_live_payload %{
    "model" => "SM-G9650",
    "android" => "10",
    "hardware" => "qcom",
    "cpu_count" => 8,
    "knox_locked" => true,
    "ram_mb" => 5724,
    "disk_free_gb" => 102,
    "battery_pct" => 100,
    "battery_status" => "Charging",
    "stay_on" => "7",
    "sshd" => "down",
    "services" => [
      %{"name" => "cleat-hop", "state" => "run"},
      %{"name" => "redis", "state" => "run"},
      %{"name" => "waha", "state" => "run"},
      %{"name" => "sshd", "state" => "down"}
    ],
    "wlan_ipv4" => "192.168.15.4",
    "disk_used_bytes" => 12_937_964 * 1024,
    "disk_total_bytes" => 117_228_792 * 1024,
    "disk_pct" => 12,
    "mem_used_bytes" => 2_476_796 * 1024,
    "mem_total_bytes" => 5_713_076 * 1024,
    "mem_pct" => 43,
    "load1" => 0.12,
    "wlan_rx_bytes" => 2_275_587_173,
    "wlan_tx_bytes" => 158_141_213
  }

  test "termux paints a phone panel", %{conn: conn, scope: scope} do
    phone = termux_phone!(scope)

    edge =
      Enum.find(CleatDeploy.Servers.list_servers(scope), &(&1.id == phone.edge_server_id))

    TenancyFixtures.app_fixture(scope, edge, %{name: "On CX43", slug: "on-cx43"})
    {:ok, _} = Settings.put_active_server(scope, phone.id)
    calls = start_supervised!({Agent, fn -> 0 end})

    stub_termux_runner(fn _server, argv ->
      assert argv == ["bash", "-lc", "~/cleat/host-status.sh"]
      n = Agent.get_and_update(calls, fn i -> {i, i + 1} end)

      {:ok,
       Jason.encode!(%{
         @termux_live_payload
         | "wlan_rx_bytes" => @termux_live_payload["wlan_rx_bytes"] + n * 5_000
       })}
    end)

    {:ok, view, html} = live(conn, ~p"/")

    assert has_element?(view, "#phone-stats")
    assert has_element?(view, "#metric-apps", "0")
    refute has_element?(view, "#metric-apps", "1")
    refute has_element?(view, "#phone-stats", "Servers")
    refute has_element?(view, "#phone-stats", "registered")
    assert has_element?(view, "#metric-disk", "12%")
    assert has_element?(view, "#metric-disk", "12.3 / 111.8 GB")
    assert has_element?(view, "#metric-memory", "43%")
    assert has_element?(view, "#metric-memory", "2.4 / 5.4 GB")
    assert has_element?(view, "#metric-cpu", "12.0%")
    assert has_element?(view, "#metric-cpu", "load × 100 · 1 vCPU")
    assert has_element?(view, "#metric-network", "in ·")
    assert has_element?(view, "#metric-network", "out")
    refute has_element?(view, "#metric-network", "—")
    assert html =~ "8 núcleos"
    assert html =~ "111.8 GB"
    refute html =~ "8 vCPU"
    refute html =~ "204 GB"
    assert has_element?(view, "#phone-sv", "waha")
    assert has_element?(view, "#phone-sv", "run")
    refute has_element?(view, "#fleet-stats")
    refute has_element?(view, "#chart-cpu")
    refute has_element?(view, "#chart-network")
    refute html =~ "No samples yet"
    refute html =~ "CPU · 24h"
  end

  test "switching off termux restores the Hetzner dashboard", %{conn: conn, scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-cx43",
        provider: "hetzner",
        region: "fsn1",
        host_ip: "203.0.113.40",
        aws_instance_name: "gestaobem-cx43",
        cpu_count: 4,
        ram_mb: 8192,
        disk_gb: 80,
        instance_status: "running"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-s9",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        provider: "termux",
        ssh_port: 22022,
        deploy_mode: "dedicated",
        edge_server_id: edge.id,
        bundle_name: "SM-G9650",
        cpu_count: 8,
        ram_mb: 5579,
        disk_gb: 102,
        instance_status: "running"
      })

    {:ok, _} = Settings.put_active_server(scope, phone.id)

    stub_termux_runner(fn _server, _argv ->
      {:ok, Jason.encode!(@termux_live_payload)}
    end)

    stub(HetznerMock, :get_metrics, fn "fsn1", "gestaobem-cx43", _start, _end ->
      {:ok,
       %{
         cpu: [%{t: 1, v: 8.0}, %{t: 2, v: 14.0}],
         network_in: [%{t: 1, v: 1_000.0}, %{t: 2, v: 1_500.0}],
         network_out: [%{t: 1, v: 500.0}, %{t: 2, v: 600.0}]
       }}
    end)

    {:ok, view, html} = live(conn, ~p"/")
    assert has_element?(view, "#phone-stats")
    assert has_element?(view, "#metric-cpu", "12.0%")
    assert html =~ "8 núcleos"

    view
    |> element("#active-server-form")
    |> render_change(%{"server_id" => to_string(edge.id)})

    refute has_element?(view, "#phone-stats")
    refute has_element?(view, "#phone-sv")
    refute render(view) =~ "12.0%"

    send(view.pid, :tick_hetzner)
    _ = :sys.get_state(view.pid)

    html = render(view)
    assert has_element?(view, "#chart-cpu")
    assert has_element?(view, "#chart-cpu-current", "14.0%")
    assert html =~ "4 vCPU"
    refute has_element?(view, "#phone-stats")
  end

  test "termux live tick keeps the last sample when SSH fails", %{conn: conn, scope: scope} do
    phone = termux_phone!(scope)
    {:ok, _} = Settings.put_active_server(scope, phone.id)
    calls = start_supervised!({Agent, fn -> :ok end})

    stub_termux_runner(fn _server, _argv ->
      Agent.get_and_update(calls, fn
        :ok -> {{:ok, Jason.encode!(@termux_live_payload)}, :fail}
        :fail -> {{:error, :econnrefused}, :fail}
      end)
    end)

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#metric-disk", "12%")
    assert has_element?(view, "#metric-cpu", "12.0%")
    assert has_element?(view, "#phone-sv", "waha")

    send(view.pid, :tick_live)
    _ = :sys.get_state(view.pid)

    assert has_element?(view, "#metric-disk", "12%")
    assert has_element?(view, "#metric-cpu", "12.0%")
    assert has_element?(view, "#phone-sv", "waha")
  end

  test "does not show other tenant apps", %{conn: conn, scope: scope} do
    other = TenancyFixtures.scope_fixture()
    server = TenancyFixtures.server_fixture(other)

    TenancyFixtures.app_fixture(other, server, %{
      name: "Secret App",
      slug: "secret",
      github_repo: "other/secret",
      host: "secret.example.com"
    })

    {:ok, view, _html} = live(conn, ~p"/")
    refute render(view) =~ "Secret App"
    assert scope.tenant.id != other.tenant.id
  end

  defp chart_points(html, id) do
    {:ok, regex} = Regex.compile(~s/id="#{id}"[^>]*data-points="([^"]+)"/)
    [_, encoded] = Regex.run(regex, html)
    encoded |> String.replace("&quot;", "\"") |> Jason.decode!()
  end

  defp termux_phone!(scope) do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-cx43-edge",
        provider: "hetzner",
        region: "fsn1",
        host_ip: "203.0.113.40",
        instance_status: "running"
      })

    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-s9",
      host_ip: "127.0.0.1",
      ssh_user: "u0_a255",
      region: "puppe",
      provider: "termux",
      ssh_port: 22022,
      deploy_mode: "dedicated",
      edge_server_id: edge.id,
      bundle_name: "SM-G9650",
      cpu_count: 8,
      ram_mb: 5579,
      disk_gb: 102,
      instance_status: "running"
    })
  end

  defp stub_termux_runner(runner) when is_function(runner, 2) do
    previous = Application.get_env(:cleat_deploy, :termux_runner)
    Application.put_env(:cleat_deploy, :termux_runner, runner)

    on_exit(fn ->
      if previous do
        Application.put_env(:cleat_deploy, :termux_runner, previous)
      else
        Application.delete_env(:cleat_deploy, :termux_runner)
      end
    end)
  end
end
