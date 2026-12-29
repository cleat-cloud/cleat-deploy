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
      Jason.encode!(%{ts: System.os_time(:second), request: %{host: "horasolar.com"}}) <> "\n"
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
  end

  test "ignores apps with pageviews or stale summary", %{scope: scope} do
    Application.put_env(:cleat_deploy, :analytics_app_stub, summary(3, false))
    assert Health.broken(scope) == []

    Application.put_env(:cleat_deploy, :analytics_app_stub, summary(0, true))
    assert Health.broken(scope) == []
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
