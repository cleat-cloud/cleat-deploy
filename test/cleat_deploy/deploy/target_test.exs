defmodule CleatDeploy.Deploy.TargetTest do
  use CleatDeploy.DataCase, async: false

  import Mox

  alias CleatDeploy.Deploy.Target
  alias CleatDeploy.TenancyFixtures

  setup :verify_on_exit!

  setup do
    previous = Application.get_env(:cleat_deploy, :dns_resolver)
    Application.put_env(:cleat_deploy, :dns_resolver, CleatDeploy.Deploy.DnsMock)

    on_exit(fn ->
      if previous do
        Application.put_env(:cleat_deploy, :dns_resolver, previous)
      else
        Application.delete_env(:cleat_deploy, :dns_resolver)
      end
    end)

    scope = TenancyFixtures.scope_fixture()
    %{scope: scope}
  end

  test "ssh_host_ip/2 uses the DNS A record when it differs from the stored IP", %{scope: scope} do
    server = TenancyFixtures.server_fixture(scope, %{host_ip: "52.0.157.89"})
    app = TenancyFixtures.app_fixture(scope, server, %{host: "app.gestaobem.com"})

    expect(CleatDeploy.Deploy.DnsMock, :lookup_a, fn "app.gestaobem.com" ->
      {:ok, ["52.73.89.19"]}
    end)

    assert Target.ssh_host_ip(app, server) == "52.73.89.19"
  end

  test "ssh_host_ip/2 falls back to the stored server IP when DNS fails", %{scope: scope} do
    server = TenancyFixtures.server_fixture(scope, %{host_ip: "10.0.0.9"})
    app = TenancyFixtures.app_fixture(scope, server, %{host: "offline.example"})

    expect(CleatDeploy.Deploy.DnsMock, :lookup_a, fn "offline.example" ->
      {:error, :no_a_record}
    end)

    assert Target.ssh_host_ip(app, server) == "10.0.0.9"
  end

  test "ssh_host_ip/2 keeps the hop IP for Termux even when app DNS points at the edge", %{
    scope: scope
  } do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-ssh-host-edge",
        provider: "hetzner",
        region: "fsn1",
        host_ip: "203.0.113.9"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-s9-ssh-host",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id
      })

    app = TenancyFixtures.app_fixture(scope, phone, %{host: "s9-app.gestaobem.com"})

    # No DnsMock expectation: resolving the app host here must not happen.
    assert Target.ssh_host_ip(app, phone) == "127.0.0.1"
  end

  test "sync_server_host_ip/2 persists when DNS IP differs and no apps conflict", %{scope: scope} do
    server = TenancyFixtures.server_fixture(scope, %{host_ip: "52.0.157.89"})
    _app = TenancyFixtures.app_fixture(scope, server, %{host: "app.gestaobem.com"})

    expect(CleatDeploy.Deploy.DnsMock, :lookup_a, fn "app.gestaobem.com" ->
      {:ok, ["52.73.89.19"]}
    end)

    assert {:ok, updated} = Target.sync_server_host_ip(server, "52.73.89.19")
    assert updated.host_ip == "52.73.89.19"
  end

  test "sync_server_host_ip/2 does not overwrite a Termux hop IP", %{scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-hop-edge",
        provider: "hetzner",
        region: "fsn1",
        host_ip: "203.0.113.9"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-s9-hop",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id
      })

    assert {:ok, updated} = Target.sync_server_host_ip(phone, "203.0.113.9")
    assert updated.host_ip == "127.0.0.1"

    reloaded = CleatDeploy.Servers.get_server!(scope, phone.id)
    assert reloaded.host_ip == "127.0.0.1"
  end

  test "reconcile_server_ips/0 updates a server when every app host points at one IP", %{
    scope: scope
  } do
    server = TenancyFixtures.server_fixture(scope, %{name: "stale-vm", host_ip: "52.0.157.89"})

    TenancyFixtures.app_fixture(scope, server, %{
      host: "app.gestaobem.com",
      github_repo: "owner/app-#{System.unique_integer()}"
    })

    expect(CleatDeploy.Deploy.DnsMock, :lookup_a, 2, fn "app.gestaobem.com" ->
      {:ok, ["52.73.89.19"]}
    end)

    results = Target.reconcile_server_ips()
    assert {"stale-vm", {:updated, "52.73.89.19"}} in results

    reloaded = CleatDeploy.Servers.get_server!(scope, server.id)
    assert reloaded.host_ip == "52.73.89.19"
  end

  test "reconcile_server_ips/0 does not overwrite a Termux hop IP", %{scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-reconcile-edge",
        provider: "hetzner",
        region: "fsn1",
        host_ip: "203.0.113.9"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "gestaobem-s9-reconcile",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id
      })

    TenancyFixtures.app_fixture(scope, phone, %{
      host: "s9-app.gestaobem.com",
      github_repo: "owner/s9-#{System.unique_integer()}"
    })

    expect(CleatDeploy.Deploy.DnsMock, :lookup_a, fn "s9-app.gestaobem.com" ->
      {:ok, ["203.0.113.9"]}
    end)

    results = Target.reconcile_server_ips()
    assert {"gestaobem-s9-reconcile", :ok} in results

    reloaded = CleatDeploy.Servers.get_server!(scope, phone.id)
    assert reloaded.host_ip == "127.0.0.1"
  end

  test "reconcile_server_ips/0 does not change a shared server when app hosts disagree", %{
    scope: scope
  } do
    server = TenancyFixtures.server_fixture(scope, %{name: "shared-vm", host_ip: "10.0.0.1"})

    TenancyFixtures.app_fixture(scope, server, %{
      host: "app-a.example",
      github_repo: "owner/a-#{System.unique_integer()}"
    })

    TenancyFixtures.app_fixture(scope, server, %{
      host: "app-b.example",
      github_repo: "owner/b-#{System.unique_integer()}"
    })

    stub(CleatDeploy.Deploy.DnsMock, :lookup_a, fn
      "app-a.example" -> {:ok, ["1.1.1.1"]}
      "app-b.example" -> {:ok, ["2.2.2.2"]}
    end)

    results = Target.reconcile_server_ips()
    assert {"shared-vm", {:conflict, _ips}} = Enum.find(results, &(elem(&1, 0) == "shared-vm"))

    reloaded = CleatDeploy.Servers.get_server!(scope, server.id)
    assert reloaded.host_ip == "10.0.0.1"
  end
end
