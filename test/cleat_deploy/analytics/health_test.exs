defmodule CleatDeploy.Analytics.HealthTest do
  use CleatDeploy.DataCase, async: false

  alias CleatDeploy.Analytics.Health
  alias CleatDeploy.TenancyFixtures

  setup do
    scope = TenancyFixtures.scope_fixture()
    server = TenancyFixtures.server_fixture(scope)

    app =
      TenancyFixtures.app_fixture(scope, server, %{
        slug: "hora-solar",
        host: "horasolar.com",
        runtime: "golang"
      })

    path = Path.join(System.tmp_dir!(), "cleat-health-#{System.unique_integer([:positive])}.log")

    File.write!(
      path,
      Jason.encode!(%{
        ts: System.os_time(:second),
        request: %{
          host: "horasolar.com",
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

    previous_log = Application.get_env(:cleat_deploy, :caddy_access_log_path)
    Application.put_env(:cleat_deploy, :caddy_access_log_path, path)
    Application.put_env(:cleat_deploy, :analytics_app_stub, summary(0, false))

    on_exit(fn ->
      File.rm(path)
      Application.delete_env(:cleat_deploy, :analytics_app_stub)

      if previous_log do
        Application.put_env(:cleat_deploy, :caddy_access_log_path, previous_log)
      else
        Application.delete_env(:cleat_deploy, :caddy_access_log_path)
      end
    end)

    %{scope: scope, app: app}
  end

  test "flags inject-on app with access-log traffic and zero pageviews", %{scope: scope, app: app} do
    assert [row] = Health.broken(scope)
    assert row.app_id == app.id
    assert row.slug == "hora-solar"
    assert row.requests == 1
    assert row.human_requests == 1
    assert row.bot_requests == 0
  end

  test "ignores apps with pageviews or stale summary", %{scope: scope} do
    Application.put_env(:cleat_deploy, :analytics_app_stub, summary(3, false))
    assert Health.broken(scope) == []

    Application.put_env(:cleat_deploy, :analytics_app_stub, summary(0, true))
    assert Health.broken(scope) == []
  end

  test "does not flag apps with only bot traffic and reports human vs bot evidence", %{
    scope: scope
  } do
    path = Application.fetch_env!(:cleat_deploy, :caddy_access_log_path)
    now = System.os_time(:second)

    File.write!(
      path,
      Jason.encode!(%{
        ts: now,
        request: %{
          host: "horasolar.com",
          method: "GET",
          uri: "/",
          headers: %{"User-Agent" => ["Mozilla/5.0 (compatible; Googlebot/2.1)"]}
        },
        resp_headers: %{"Content-Type" => ["text/html"]}
      }) <> "\n"
    )

    assert Health.broken(scope) == []

    File.write!(
      path,
      Jason.encode!(%{
        ts: now,
        request: %{
          host: "horasolar.com",
          method: "GET",
          uri: "/",
          headers: %{"User-Agent" => ["curl/8.4.0"]}
        },
        resp_headers: %{"Content-Type" => ["text/html"]}
      }) <>
        "\n" <>
        Jason.encode!(%{
          ts: now,
          request: %{
            host: "horasolar.com",
            method: "GET",
            uri: "/",
            headers: %{"User-Agent" => ["Mozilla/5.0 (X11) Firefox/121.0"]}
          },
          resp_headers: %{"Content-Type" => ["text/html"]}
        }) <> "\n"
    )

    assert [row] = Health.broken(scope)
    assert row.human_requests == 1
    assert row.bot_requests == 1
  end

  defp summary(pageviews, stale) do
    %{
      pageviews: pageviews,
      uniques: 0,
      series: [],
      paths: [],
      referrers: [],
      utm: [],
      stale: stale
    }
  end
end
