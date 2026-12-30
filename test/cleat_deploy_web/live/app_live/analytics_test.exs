defmodule CleatDeployWeb.AppLive.AnalyticsTest do
  use CleatDeployWeb.ConnCase, async: false

  import Mox
  import Phoenix.LiveViewTest

  alias CleatDeploy.Apps
  alias CleatDeploy.RuntimeLogsFixtures
  alias CleatDeploy.TenancyFixtures

  setup :register_and_log_in_user
  setup :verify_on_exit!

  setup %{scope: scope} do
    stub(CleatDeploy.Apps.RuntimeControlMock, :run, fn _subject, _argv -> {:ok, ""} end)
    RuntimeLogsFixtures.stub_success()

    server = TenancyFixtures.server_fixture(scope)
    %{server: server}
  end

  test "analytics tab shows off state for static", %{conn: conn, scope: scope, server: server} do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "static", slug: "memo-z"})
    {:ok, view, html} = live(conn, ~p"/apps/#{app.id}?tab=analytics")
    assert html =~ "Not measuring"
    assert has_element?(view, "#analytics-inject-toggle")
  end

  test "analytics tab shows stubbed totals when on", %{conn: conn, scope: scope, server: server} do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "phoenix", slug: "nfe-z"})

    Application.put_env(:cleat_deploy, :analytics_app_stub, %{
      pageviews: 12,
      uniques: 4,
      series: [],
      paths: [%{path: "/login", pageviews: 8}],
      referrers: [%{referrer: "google.com", pageviews: 3}],
      utm: [%{source: "google", medium: "cpc", campaign: "a", pageviews: 2}],
      stale: false
    })

    {:ok, view, html} = live(conn, ~p"/apps/#{app.id}?tab=analytics")
    assert html =~ "12"
    assert html =~ "/login"
    assert html =~ "hash per UTC day"
    assert has_element?(view, "#analytics-inject-toggle")
  after
    Application.delete_env(:cleat_deploy, :analytics_app_stub)
  end

  test "shows the collection broken banner when log has traffic and pageviews are zero", %{
    conn: conn,
    scope: scope,
    server: server
  } do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "phoenix", slug: "nfe-health"})

    path =
      Path.join(
        System.tmp_dir!(),
        "cleat-analytics-health-#{System.unique_integer([:positive])}.log"
      )

    File.write!(
      path,
      Jason.encode!(%{
        ts: System.os_time(:second),
        request: %{
          host: app.host,
          method: "GET",
          uri: "/",
          headers: %{
            "User-Agent" => [
              "Mozilla/5.0 (Macintosh) AppleWebKit/537.36 Chrome/120 Safari/537.36"
            ]
          }
        },
        resp_headers: %{"Content-Type" => ["text/html; charset=utf-8"]}
      }) <> "\n"
    )

    previous = Application.get_env(:cleat_deploy, :caddy_access_log_path)
    Application.put_env(:cleat_deploy, :caddy_access_log_path, path)

    Application.put_env(:cleat_deploy, :analytics_app_stub, %{
      pageviews: 0,
      uniques: 0,
      series: [],
      paths: [],
      referrers: [],
      utm: [],
      stale: false
    })

    on_exit(fn ->
      File.rm(path)
      Application.delete_env(:cleat_deploy, :analytics_app_stub)

      if previous do
        Application.put_env(:cleat_deploy, :caddy_access_log_path, previous)
      else
        Application.delete_env(:cleat_deploy, :caddy_access_log_path)
      end
    end)

    {:ok, view, html} = live(conn, ~p"/apps/#{app.id}?tab=analytics")

    assert has_element?(view, "#analytics-collection-broken")
    assert html =~ "Coleta quebrada"
  end

  test "does not show the collection broken banner for bot-only traffic", %{
    conn: conn,
    scope: scope,
    server: server
  } do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "phoenix", slug: "nfe-bot"})

    path =
      Path.join(
        System.tmp_dir!(),
        "cleat-analytics-bot-#{System.unique_integer([:positive])}.log"
      )

    File.write!(
      path,
      Jason.encode!(%{
        ts: System.os_time(:second),
        request: %{
          host: app.host,
          method: "GET",
          uri: "/",
          headers: %{"User-Agent" => ["Mozilla/5.0 (compatible; Googlebot/2.1)"]}
        },
        resp_headers: %{"Content-Type" => ["text/html; charset=utf-8"]}
      }) <> "\n"
    )

    previous = Application.get_env(:cleat_deploy, :caddy_access_log_path)
    Application.put_env(:cleat_deploy, :caddy_access_log_path, path)

    Application.put_env(:cleat_deploy, :analytics_app_stub, %{
      pageviews: 0,
      uniques: 0,
      series: [],
      paths: [],
      referrers: [],
      utm: [],
      stale: false
    })

    on_exit(fn ->
      File.rm(path)
      Application.delete_env(:cleat_deploy, :analytics_app_stub)

      if previous do
        Application.put_env(:cleat_deploy, :caddy_access_log_path, previous)
      else
        Application.delete_env(:cleat_deploy, :caddy_access_log_path)
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/apps/#{app.id}?tab=analytics")
    refute has_element?(view, "#analytics-collection-broken")
  end

  test "toggle persists analytics_inject", %{conn: conn, scope: scope, server: server} do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "static", slug: "memo-t"})
    {:ok, view, _} = live(conn, ~p"/apps/#{app.id}?tab=analytics")
    view |> element("#analytics-inject-toggle") |> render_click()
    assert Apps.get_app!(scope, app.id).analytics_inject
  end

  test "analytics tab shows previous period, events, funnel and alerts", %{
    conn: conn,
    scope: scope,
    server: server
  } do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "phoenix", slug: "nfe-z"})

    Application.put_env(:cleat_deploy, :analytics_app_stub, %{
      pageviews: 5,
      uniques: 2,
      previous: %{pageviews: 3, uniques: 1},
      series: [],
      paths: [%{path: "/projetos/:id/dossie", pageviews: 3}],
      referrers: [%{referrer: "", pageviews: 2}, %{referrer: "(internal)", pageviews: 1}],
      utm: [],
      events: [%{name: "signup_failed", count: 1}],
      funnel: [
        %{
          referrer: "www.google.com",
          source: "google",
          medium: "cpc",
          campaign: "launch",
          visits: 4,
          signup_started: 2,
          signup_completed: 1,
          signup_failed: 1
        }
      ],
      landings: [
        %{
          landing: "/compare/bling-vs-purple-stock",
          visits: 3,
          signup_started: 2,
          signup_completed: 1,
          signup_failed: 0
        }
      ],
      alerts: [%{rule: "signup_failed", count: 1}],
      stale: false
    })

    {:ok, view, html} = live(conn, ~p"/apps/#{app.id}?tab=analytics")
    assert html =~ "prev 24h: 3"
    assert html =~ "+67%"
    assert html =~ "/projetos/:id/dossie"
    assert html =~ "(direct)"
    assert html =~ "(internal)"
    assert has_element?(view, "#analytics-alerts")
    assert html =~ "signup_failed event"
    assert has_element?(view, "#analytics-events")
    assert has_element?(view, "#analytics-funnel")
    assert has_element?(view, "#analytics-landings")
    assert html =~ "/compare/bling-vs-purple-stock"
    assert html =~ "google / cpc / launch"
  after
    Application.delete_env(:cleat_deploy, :analytics_app_stub)
  end

  test "saves logged-in prefixes to ignore", %{conn: conn, scope: scope, server: server} do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "phoenix", slug: "nfe-z"})
    {:ok, view, _} = live(conn, ~p"/apps/#{app.id}?tab=analytics")

    view
    |> form("#analytics-prefixes-form", prefixes: "/projetos, admin")
    |> render_submit()

    assert Apps.get_app!(scope, app.id).analytics_ignore_prefixes == "/projetos,/admin"
  end

  test "analytics tab exposes 28d range", %{conn: conn, scope: scope, server: server} do
    app = TenancyFixtures.app_fixture(scope, server, %{runtime: "phoenix", slug: "nfe-28d"})
    {:ok, view, _html} = live(conn, ~p"/apps/#{app.id}?tab=analytics")
    assert has_element?(view, "#analytics-range-28d")
  end
end
