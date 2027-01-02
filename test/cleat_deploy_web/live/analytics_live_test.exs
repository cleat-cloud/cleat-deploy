defmodule CleatDeployWeb.AnalyticsLiveTest do
  use CleatDeployWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CleatDeploy.TenancyFixtures

  setup :register_and_log_in_user

  setup do
    on_exit(fn ->
      Application.delete_env(:cleat_deploy, :analytics_visited_stub)
      Application.delete_env(:cleat_deploy, :analytics_visited_stale)
    end)

    :ok
  end

  test "redirects when not logged in" do
    assert {:error, {:redirect, %{to: "/users/log-in"}}} = live(build_conn(), ~p"/analytics")
  end

  test "renders the tenant analytics overview and leads to the app tab", %{
    conn: conn,
    scope: scope
  } do
    server = TenancyFixtures.server_fixture(scope)

    nfe =
      TenancyFixtures.app_fixture(scope, server, %{
        name: "NFe Fácil",
        slug: "nfe-facil",
        host: "nfe.gestaobem.com",
        runtime: "phoenix"
      })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Memo",
      slug: "memo",
      host: "memo.sites.gestaobem.com",
      runtime: "static"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "nfe.gestaobem.com", slug: "nfe-facil", pageviews: 40, uniques: 12}
    ])

    {:ok, view, _html} = live(conn, ~p"/analytics")

    assert has_element?(view, "#nav-analytics")
    assert has_element?(view, "#nav-analytics-mobile")
    assert has_element?(view, "#analytics-overview")
    assert has_element?(view, "#analytics-apps")

    assert has_element?(view, "#analytics-overview-pageviews", "40")
    assert has_element?(view, "#analytics-overview-uniques", "12")
    assert has_element?(view, "#analytics-overview-measuring", "1 / 2")

    assert has_element?(view, "#analytics-app-nfe-facil", "Elixir")
    assert has_element?(view, "#analytics-apps-summary", "1 of 2 apps · 24h")
    refute has_element?(view, "#analytics-app-memo")
    refute has_element?(view, "#analytics-apps th", "Status")
    assert has_element?(view, "#analytics-apps th", "Language")
    assert has_element?(view, "#analytics-filter-form")
    assert has_element?(view, "#analytics-filter-all")
    assert has_element?(view, "#analytics-filter-golang")

    assert has_element?(
             view,
             ~s(#analytics-app-link-nfe-facil[href="/apps/#{nfe.id}?tab=analytics"])
           )

    refute has_element?(view, "#analytics-overview-stale")
  end

  test "switches range through the query string", %{conn: conn, scope: scope} do
    server = TenancyFixtures.server_fixture(scope)

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Hora Solar",
      slug: "hora-solar",
      host: "horasolar.com",
      runtime: "golang"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [])

    {:ok, view, _html} = live(conn, ~p"/analytics")

    view |> element("#analytics-overview-range-28d") |> render_click()

    assert_patch(view, ~p"/analytics?range=28d")
    assert has_element?(view, "#analytics-apps-summary", "1 of 1 apps · 28d")
    assert has_element?(view, "#analytics-overview-range-28d.bg-hd-raised")
  end

  test "searches apps by name or host and recomputes the cards", %{
    conn: conn,
    scope: scope
  } do
    server = TenancyFixtures.server_fixture(scope)

    TenancyFixtures.app_fixture(scope, server, %{
      name: "NFe Fácil",
      slug: "nfe-facil",
      host: "nfe.gestaobem.com",
      runtime: "phoenix"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Hora Solar",
      slug: "hora-solar",
      host: "horasolar.com",
      runtime: "golang"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "nfe.gestaobem.com", slug: "nfe-facil", pageviews: 40, uniques: 12},
      %{host: "horasolar.com", slug: "hora-solar", pageviews: 100, uniques: 30}
    ])

    {:ok, view, _html} = live(conn, ~p"/analytics?range=7d")

    assert has_element?(view, "#analytics-overview-pageviews", "140")

    view |> form("#analytics-filter-form", %{query: "solar"}) |> render_change()

    assert_patch(view, ~p"/analytics?query=solar&range=7d")
    assert has_element?(view, "#analytics-app-hora-solar")
    refute has_element?(view, "#analytics-app-nfe-facil")
    assert has_element?(view, "#analytics-overview-pageviews", "100")
    assert has_element?(view, "#analytics-overview-measuring", "1 / 1")
    assert has_element?(view, "#analytics-apps-summary", "1 of 2 apps · 7d")

    view |> form("#analytics-filter-form", %{query: "nfe.gestaobem"}) |> render_change()

    assert has_element?(view, "#analytics-app-nfe-facil")
    refute has_element?(view, "#analytics-app-hora-solar")

    view |> form("#analytics-filter-form", %{query: "missing"}) |> render_change()

    assert has_element?(view, "#analytics-filter-empty", "No apps match this filter")
    assert has_element?(view, "#analytics-overview-pageviews", "0")

    view |> form("#analytics-filter-form", %{query: ""}) |> render_change()

    assert_patch(view, ~p"/analytics?range=7d")
    assert has_element?(view, "#analytics-app-nfe-facil")
    assert has_element?(view, "#analytics-app-hora-solar")
    assert has_element?(view, "#analytics-overview-pageviews", "140")
  end

  test "filters apps by language and keeps the range", %{conn: conn, scope: scope} do
    server = TenancyFixtures.server_fixture(scope)

    TenancyFixtures.app_fixture(scope, server, %{
      name: "NFe Fácil",
      slug: "nfe-facil",
      host: "nfe.gestaobem.com",
      runtime: "phoenix"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Hora Solar",
      slug: "hora-solar",
      host: "horasolar.com",
      runtime: "golang"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Memo",
      slug: "memo",
      host: "memo.sites.gestaobem.com",
      runtime: "static"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "nfe.gestaobem.com", slug: "nfe-facil", pageviews: 40, uniques: 12},
      %{host: "horasolar.com", slug: "hora-solar", pageviews: 100, uniques: 30}
    ])

    {:ok, view, _html} = live(conn, ~p"/analytics?range=28d")

    view |> element("#analytics-filter-golang") |> render_click()

    assert_patch(view, ~p"/analytics?range=28d&runtime=golang")
    assert has_element?(view, "#analytics-filter-golang.bg-hd-raised")
    assert has_element?(view, "#analytics-app-hora-solar")
    refute has_element?(view, "#analytics-app-nfe-facil")
    refute has_element?(view, "#analytics-app-memo")
    assert has_element?(view, "#analytics-overview-pageviews", "100")
    assert has_element?(view, "#analytics-apps-summary", "1 of 3 apps · 28d")

    view |> element("#analytics-filter-all") |> render_click()

    assert_patch(view, ~p"/analytics?range=28d")
    assert has_element?(view, "#analytics-app-nfe-facil")
    refute has_element?(view, "#analytics-app-memo")
    assert has_element?(view, "#analytics-overview-pageviews", "140")
    assert has_element?(view, "#analytics-overview-measuring", "2 / 3")
    assert has_element?(view, "#analytics-apps-summary", "2 of 3 apps · 28d")
  end

  test "sorts apps by column and toggles direction", %{conn: conn, scope: scope} do
    server = TenancyFixtures.server_fixture(scope)

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Zeta",
      slug: "zeta",
      host: "zeta.example.com",
      runtime: "phoenix"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Alpha",
      slug: "alpha",
      host: "alpha.example.com",
      runtime: "golang"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      name: "Mid",
      slug: "mid",
      host: "mid.example.com",
      runtime: "rust"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "zeta.example.com", slug: "zeta", pageviews: 50, uniques: 5},
      %{host: "alpha.example.com", slug: "alpha", pageviews: 30, uniques: 99},
      %{host: "mid.example.com", slug: "mid", pageviews: 10, uniques: 1}
    ])

    {:ok, view, html} = live(conn, ~p"/analytics")

    assert analytics_order(html) == ["zeta", "alpha", "mid"]

    html = view |> element("#sort-analytics-name") |> render_click()
    assert analytics_order(html) == ["alpha", "mid", "zeta"]

    html = view |> element("#sort-analytics-name") |> render_click()
    assert analytics_order(html) == ["zeta", "mid", "alpha"]

    html = view |> element("#sort-analytics-pageviews") |> render_click()
    assert analytics_order(html) == ["zeta", "alpha", "mid"]

    html = view |> element("#sort-analytics-pageviews") |> render_click()
    assert analytics_order(html) == ["mid", "alpha", "zeta"]

    html = view |> element("#sort-analytics-uniques") |> render_click()
    assert analytics_order(html) == ["alpha", "zeta", "mid"]
  end

  test "shows the stale banner when a sidecar does not answer", %{conn: conn, scope: scope} do
    server = TenancyFixtures.server_fixture(scope)

    TenancyFixtures.app_fixture(scope, server, %{
      name: "NFe Fácil",
      slug: "nfe-facil",
      host: "nfe.gestaobem.com",
      runtime: "phoenix"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [])
    Application.put_env(:cleat_deploy, :analytics_visited_stale, true)

    {:ok, view, _html} = live(conn, ~p"/analytics")

    assert has_element?(view, "#analytics-overview-stale")
  end

  test "renders the empty state for a tenant without apps", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/analytics")

    assert has_element?(view, "#analytics-overview-empty")
    assert has_element?(view, "#analytics-overview-pageviews", "0")
  end

  defp analytics_order(html) do
    ~r/analytics-app-link-([a-z0-9-]+)/
    |> Regex.scan(html)
    |> Enum.map(fn [_, slug] -> slug end)
  end
end
