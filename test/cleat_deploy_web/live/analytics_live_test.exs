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

    assert has_element?(view, "#analytics-app-nfe-facil", "Measuring")
    assert has_element?(view, "#analytics-app-memo", "Off")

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
    assert render(view) =~ "Sorted by pageviews · 28d"
    assert has_element?(view, "#analytics-overview-range-28d.bg-hd-raised")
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
end
