defmodule CleatDeployWeb.ServerLiveShowTest do
  use CleatDeployWeb.ConnCase, async: false

  import Mox
  import Phoenix.LiveViewTest

  alias CleatDeploy.AWS.Lightsail.Catalog
  alias CleatDeploy.AWS.Lightsail.InstanceSpec
  alias CleatDeploy.AWS.LightsailMock
  alias CleatDeploy.HetznerMock
  alias CleatDeploy.TenancyFixtures

  setup :verify_on_exit!

  setup :register_and_log_in_user

  setup do
    stub(LightsailMock, :list_bundles, fn _region -> {:ok, Catalog.all_bundles()} end)

    stub(HetznerMock, :list_bundles, fn _location ->
      {:ok, CleatDeploy.Hetzner.Catalog.all_bundles()}
    end)

    :ok
  end

  test "shows machine specs on server detail page", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{
        name: "prod-lightsail",
        aws_instance_name: "trip-lightsail",
        bundle_id: "nano_3_0",
        bundle_name: "Nano",
        cpu_count: 2,
        ram_mb: 512,
        disk_gb: 20,
        instance_status: "running",
        blueprint_name: "Ubuntu"
      })

    {:ok, view, html} = live(conn, ~p"/servers/#{server.id}")

    assert html =~ "prod-lightsail"
    assert has_element?(view, "#server-specs")
    assert render(view) =~ "Nano"
    assert render(view) =~ "512 MB"
    assert render(view) =~ "20 GB"
  end

  test "sync specs button refreshes machine info", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{
        aws_instance_name: "trip-lightsail",
        region: "us-east-1"
      })

    spec = %InstanceSpec{
      bundle_id: "micro_3_0",
      bundle_name: "Micro",
      cpu_count: 2,
      ram_mb: 1024,
      disk_gb: 40,
      status: "running",
      blueprint_name: "Ubuntu",
      monthly_price_usd: Decimal.new("7.00")
    }

    expect(LightsailMock, :get_instance, fn "us-east-1", "trip-lightsail" ->
      {:ok, spec}
    end)

    {:ok, view, _html} = live(conn, ~p"/servers/#{server.id}")

    view |> element("#sync-specs-button") |> render_click()

    assert render(view) =~ "Micro"
    assert render(view) =~ "1 GB"
  end

  test "resize bundle upgrades instance plan", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{
        aws_instance_name: "trip-lightsail",
        region: "us-east-1",
        bundle_id: "nano_3_0",
        bundle_name: "Nano",
        cpu_count: 2,
        ram_mb: 512,
        disk_gb: 20
      })

    upgraded = %InstanceSpec{
      bundle_id: "micro_3_0",
      bundle_name: "Micro",
      cpu_count: 2,
      ram_mb: 1024,
      disk_gb: 40,
      status: "running",
      blueprint_name: "Ubuntu",
      monthly_price_usd: Decimal.new("7.00")
    }

    expect(LightsailMock, :change_bundle, fn "us-east-1", "trip-lightsail", "micro_3_0" -> :ok end)

    expect(LightsailMock, :get_instance, fn "us-east-1", "trip-lightsail" -> {:ok, upgraded} end)

    {:ok, view, _html} = live(conn, ~p"/servers/#{server.id}")

    view
    |> element("#resize-bundle-form")
    |> render_change(%{"bundle_id" => "micro_3_0"})

    view |> element("#resize-bundle-button") |> render_click()

    assert render(view) =~ "Micro"
    assert render(view) =~ "Instance plan updated"
  end

  test "sync specs reloads Termux status when the hop is unreachable", %{conn: conn, scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-show-edge",
        provider: "hetzner",
        region: "fsn1"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "s9-show-down",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id,
        bundle_name: "SM-G9650",
        instance_status: "running"
      })

    {:ok, view, html} = live(conn, ~p"/servers/#{phone.id}")
    assert html =~ "SM-G9650"
    assert html =~ "running"

    view |> element("#sync-specs-button") |> render_click()

    html = render(view)
    assert html =~ "Could not reach the Termux hop"
    assert html =~ "unreachable"
    assert html =~ "SM-G9650"
  end

  test "termux ficha shows device telemetry and hides resize", %{conn: conn, scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-show",
        provider: "hetzner",
        region: "fsn1"
      })

    server =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-s9-show",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id,
        bundle_name: "SM-G9650",
        cpu_count: 8,
        ram_mb: 5724,
        disk_gb: 102,
        blueprint_name: "Android 10",
        instance_status: "running",
        device_status: %{
          "android" => "10",
          "hardware" => "qcom",
          "knox_locked" => true,
          "battery_pct" => 100,
          "battery_status" => "Charging",
          "stay_on" => "7",
          "sshd" => "run",
          "services" => [%{"name" => "sshd", "state" => "run"}],
          "wlan_ipv4" => "192.168.15.4"
        }
      })

    {:ok, view, html} = live(conn, ~p"/servers/#{server.id}")

    assert html =~ "gestaobem-s9-show"
    assert has_element?(view, "#server-device-telemetry")
    refute has_element?(view, "#resize-bundle-button")
    refute has_element?(view, "#resize-bundle-form")
    assert render(view) =~ "SM-G9650"
    assert render(view) =~ "100%"
    assert render(view) =~ "stay_on"
    assert render(view) =~ "127.0.0.1:22022"
  end

  test "hetzner show still has resize", %{conn: conn, scope: scope} do
    server =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-resize-still",
        provider: "hetzner",
        region: "fsn1",
        aws_instance_name: "cx43-resize-still",
        bundle_id: "cx33",
        bundle_name: "CX33",
        cpu_count: 4,
        ram_mb: 8192,
        disk_gb: 80
      })

    {:ok, view, _html} = live(conn, ~p"/servers/#{server.id}")
    assert has_element?(view, "#resize-bundle-form")
    refute has_element?(view, "#server-device-telemetry")
  end
end
