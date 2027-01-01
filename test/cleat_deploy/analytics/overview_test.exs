defmodule CleatDeploy.Analytics.OverviewTest do
  use CleatDeploy.DataCase, async: false

  alias CleatDeploy.Analytics.Overview
  alias CleatDeploy.TenancyFixtures

  setup do
    scope = TenancyFixtures.scope_fixture()
    server = TenancyFixtures.server_fixture(scope)

    on_exit(fn ->
      Application.delete_env(:cleat_deploy, :analytics_visited_stub)
      Application.delete_env(:cleat_deploy, :analytics_visited_stale)
    end)

    %{scope: scope, server: server}
  end

  test "joins visited hosts to tenant apps, sums uniques and keeps inject-off apps", %{
    scope: scope,
    server: server
  } do
    nfe =
      TenancyFixtures.app_fixture(scope, server, %{
        name: "NFe Fácil",
        slug: "nfe-facil",
        host: "nfe.gestaobem.com",
        runtime: "phoenix"
      })

    solar =
      TenancyFixtures.app_fixture(scope, server, %{
        name: "Hora Solar",
        slug: "hora-solar",
        host: "horasolar.com",
        runtime: "golang"
      })

    memo =
      TenancyFixtures.app_fixture(scope, server, %{
        name: "Memo",
        slug: "memo",
        host: "memo.sites.gestaobem.com",
        runtime: "static"
      })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "nfe.gestaobem.com", slug: "nfe-facil", pageviews: 40, uniques: 12},
      %{host: "nfe.gestaobem.com", slug: "", pageviews: 5, uniques: 3},
      %{host: "solar-custom.com", slug: "hora-solar", pageviews: 100, uniques: 30},
      %{host: "memo.sites.gestaobem.com", slug: "memo", pageviews: 7, uniques: 2},
      %{host: "unknown.example.com", slug: "nope", pageviews: 9, uniques: 9}
    ])

    overview = Overview.load(scope, "28d")

    assert overview.range == "28d"
    assert overview.stale == false

    assert Enum.map(overview.rows, &{&1.app.id, &1.pageviews, &1.uniques, &1.measuring?}) == [
             {solar.id, 100, 30, true},
             {nfe.id, 45, 15, true},
             {memo.id, 0, 0, false}
           ]

    assert overview.totals == %{pageviews: 145, uniques: 45, measuring: 2, apps: 3}
  end

  test "normalizes an unknown range and flags stale sidecars", %{
    scope: scope,
    server: server
  } do
    TenancyFixtures.app_fixture(scope, server, %{
      name: "NFe Fácil",
      slug: "nfe-facil",
      host: "nfe.gestaobem.com",
      runtime: "phoenix"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [])
    Application.put_env(:cleat_deploy, :analytics_visited_stale, true)

    overview = Overview.load(scope, "forever")

    assert overview.range == "24h"
    assert overview.stale == true
    assert [%{pageviews: 0, measuring?: true}] = overview.rows
  end

  test "does not include apps from another tenant", %{scope: scope, server: server} do
    TenancyFixtures.app_fixture(scope, server, %{
      name: "Mine",
      slug: "mine",
      host: "mine.example.com",
      runtime: "phoenix"
    })

    other_scope = TenancyFixtures.scope_fixture()
    other_server = TenancyFixtures.server_fixture(other_scope)

    TenancyFixtures.app_fixture(other_scope, other_server, %{
      name: "Theirs",
      slug: "theirs",
      host: "theirs.example.com",
      runtime: "phoenix"
    })

    Application.put_env(:cleat_deploy, :analytics_visited_stub, [
      %{host: "theirs.example.com", slug: "theirs", pageviews: 80, uniques: 20},
      %{host: "mine.example.com", slug: "mine", pageviews: 10, uniques: 4}
    ])

    overview = Overview.load(scope, "24h")

    assert Enum.map(overview.rows, & &1.app.slug) == ["mine"]
    assert overview.totals.pageviews == 10
  end
end
