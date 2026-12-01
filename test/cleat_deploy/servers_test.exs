defmodule CleatDeploy.ServersTest do
  use CleatDeploy.DataCase

  import Mox

  alias CleatDeploy.AWS.Lightsail.InstanceSpec
  alias CleatDeploy.HetznerMock
  alias CleatDeploy.Servers
  alias CleatDeploy.Servers.SshKeys
  alias CleatDeploy.TenancyFixtures

  setup :verify_on_exit!

  setup do
    %{scope: TenancyFixtures.scope_fixture()}
  end

  describe "write authorization" do
    test "members cannot mutate servers", %{scope: scope} do
      member = %{scope | role: "member"}

      assert {:error, :unauthorized} =
               Servers.create_server(member, %{
                 name: "denied",
                 host_ip: "203.0.113.10",
                 ssh_user: "ubuntu",
                 region: "us-east-1"
               })

      assert Servers.list_servers(scope) == []
    end
  end

  describe "create_server/2" do
    test "persists a valid server", %{scope: scope} do
      attrs = %{
        name: "trip-planner",
        host_ip: "100.59.80.29",
        ssh_user: "ubuntu",
        region: "us-east-1"
      }

      assert {:ok, server} = Servers.create_server(scope, attrs)
      assert server.name == "trip-planner"
      assert server.tenant_id == scope.tenant.id
    end

    test "encrypts SSH private key", %{scope: scope} do
      attrs = %{
        name: "trip-planner",
        host_ip: "100.59.80.29",
        ssh_user: "ubuntu",
        region: "us-east-1",
        ssh_private_key: "-----BEGIN TEST KEY-----\nsecret\n-----END TEST KEY-----"
      }

      assert {:ok, server} = Servers.create_server(scope, attrs)
      server = Servers.get_server!(scope, server.id)
      assert Servers.ssh_key_configured?(server)
    end

    test "accepts a hetzner provider", %{scope: scope} do
      attrs = %{
        name: "gestaobem-cx33",
        host_ip: "203.0.113.10",
        ssh_user: "ubuntu",
        region: "fsn1",
        provider: "hetzner",
        aws_instance_name: "gestaobem-cx33"
      }

      assert {:ok, server} = Servers.create_server(scope, attrs)
      assert server.provider == "hetzner"
      assert server.region == "fsn1"
    end

    test "formats hetzner prices in euro", %{scope: scope} do
      attrs = %{
        name: "gestaobem-cx33-price",
        host_ip: "203.0.113.11",
        ssh_user: "ubuntu",
        region: "fsn1",
        provider: "hetzner",
        monthly_price_usd: Decimal.new("7.59")
      }

      assert {:ok, server} = Servers.create_server(scope, attrs)
      assert Servers.Server.format_price(server) == "€7.59/mo"
    end

    test "rejects unknown provider", %{scope: scope} do
      attrs = %{
        name: "bad-provider",
        host_ip: "10.0.0.1",
        ssh_user: "ubuntu",
        region: "fsn1",
        provider: "digitalocean"
      }

      assert {:error, changeset} = Servers.create_server(scope, attrs)
      assert "is invalid" in errors_on(changeset).provider
    end

    test "rejects invalid IP", %{scope: scope} do
      attrs = %{
        name: "bad",
        host_ip: "not-an-ip",
        ssh_user: "ubuntu",
        region: "us-east-1"
      }

      assert {:error, changeset} = Servers.create_server(scope, attrs)
      assert "is invalid" in errors_on(changeset).host_ip
    end

    test "accepts a termux provider with an edge server", %{scope: scope} do
      edge =
        TenancyFixtures.server_fixture(scope, %{
          name: "gestaobem-cx43-edge",
          provider: "hetzner",
          region: "fsn1",
          host_ip: "203.0.113.40"
        })

      attrs = %{
        name: "gestaobem-s9",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        provider: "termux",
        ssh_port: 22022,
        deploy_mode: "dedicated",
        edge_server_id: edge.id
      }

      assert {:ok, server} = Servers.create_server(scope, attrs)
      assert server.provider == "termux"
      assert server.ssh_port == 22022
      assert server.edge_server_id == edge.id
      assert server.deploy_mode == "dedicated"
      assert Servers.Server.termux?(server)
      assert Servers.Server.hop_address(server) == "127.0.0.1:22022"
    end

    test "rejects termux without an edge server", %{scope: scope} do
      attrs = %{
        name: "s9-no-edge",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        provider: "termux",
        deploy_mode: "dedicated"
      }

      assert {:error, changeset} = Servers.create_server(scope, attrs)
      assert "can't be blank" in errors_on(changeset).edge_server_id
    end

    test "rejects termux whose edge is another termux box", %{scope: scope} do
      hetzner =
        TenancyFixtures.server_fixture(scope, %{
          name: "real-edge",
          provider: "hetzner",
          region: "fsn1"
        })

      phone =
        TenancyFixtures.server_fixture(scope, %{
          name: "phone-one",
          provider: "termux",
          host_ip: "127.0.0.1",
          ssh_user: "u0_a255",
          region: "puppe",
          deploy_mode: "dedicated",
          ssh_port: 22022,
          edge_server_id: hetzner.id
        })

      attrs = %{
        name: "phone-two",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        provider: "termux",
        deploy_mode: "dedicated",
        ssh_port: 22023,
        edge_server_id: phone.id
      }

      assert {:error, changeset} = Servers.create_server(scope, attrs)
      assert "must be a Hetzner or Lightsail server" in errors_on(changeset).edge_server_id
    end

    test "rejects termux on shared deploy_mode", %{scope: scope} do
      edge =
        TenancyFixtures.server_fixture(scope, %{
          name: "shared-edge",
          provider: "hetzner",
          region: "fsn1"
        })

      attrs = %{
        name: "s9-shared",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        provider: "termux",
        deploy_mode: "shared",
        ssh_port: 22022,
        edge_server_id: edge.id
      }

      assert {:error, changeset} = Servers.create_server(scope, attrs)
      assert "is invalid" in errors_on(changeset).deploy_mode
    end

    test "rejects ssh_port outside 1..65535", %{scope: scope} do
      attrs = %{
        name: "bad-port",
        host_ip: "10.0.0.9",
        ssh_user: "ubuntu",
        region: "fsn1",
        ssh_port: 0
      }

      assert {:error, changeset} = Servers.create_server(scope, attrs)
      assert "must be greater than or equal to 1" in errors_on(changeset).ssh_port
    end
  end

  describe "provision_server/2" do
    test "creates a Hetzner VM and stores the assigned IP", %{scope: scope} do
      {:ok, keys} = SshKeys.generate()

      TenancyFixtures.server_fixture(scope, %{
        name: "seed-key",
        ssh_private_key: keys.private
      })

      expect(HetznerMock, :create_instance, fn attrs ->
        assert attrs.name == "app-box"
        assert attrs.location == "fsn1"
        assert attrs.server_type == "cx33"
        assert attrs.ssh_public_keys == [keys.public]

        {:ok,
         %InstanceSpec{
           bundle_id: "cx33",
           bundle_name: "CX33",
           cpu_count: 4,
           ram_mb: 8192,
           disk_gb: 80,
           status: "running",
           blueprint_name: "Ubuntu 24.04",
           monthly_price_usd: Decimal.new("7.59"),
           name: "app-box",
           public_ip: "167.233.201.44",
           region: "fsn1"
         }}
      end)

      assert {:ok, server} =
               Servers.provision_server(scope, %{
                 "name" => "App Box",
                 "region" => "fsn1",
                 "bundle_id" => "cx33",
                 "deploy_mode" => "shared"
               })

      assert server.name == "app-box"
      assert server.host_ip == "167.233.201.44"
      assert server.provider == "hetzner"
      assert server.bundle_id == "cx33"
      assert server.instance_status == "running"
      assert Servers.ssh_key_configured?(server)
    end

    test "rejects an invalid server name without calling Hetzner", %{scope: scope} do
      assert {:error, changeset} =
               Servers.provision_server(scope, %{
                 "name" => "1box",
                 "region" => "fsn1",
                 "bundle_id" => "cx33",
                 "deploy_mode" => "shared"
               })

      assert changeset.action == :insert
    end
  end

  describe "update_host_ip/2" do
    test "updates the stored IPv4 address", %{scope: scope} do
      server = TenancyFixtures.server_fixture(scope, %{host_ip: "52.0.157.89"})

      assert {:ok, updated} = Servers.update_host_ip(server, "52.73.89.19")
      assert updated.host_ip == "52.73.89.19"
    end

    test "rejects an invalid IP", %{scope: scope} do
      server = TenancyFixtures.server_fixture(scope, %{host_ip: "10.0.0.1"})
      assert {:error, changeset} = Servers.update_host_ip(server, "not-an-ip")
      assert "is invalid" in errors_on(changeset).host_ip
    end
  end

  describe "provision cloud-init" do
    test "opens every port Caddy needs, HTTP/3 included" do
      user_data = CleatDeploy.Servers.Provision.user_data("ssh-ed25519 AAAA test@cleat")

      assert user_data =~ "ssh_authorized_keys"
      assert user_data =~ "- [ufw, allow, OpenSSH]"
      assert user_data =~ "- [ufw, allow, 80/tcp]"
      assert user_data =~ "- [ufw, allow, 443/tcp]"
      # Caddy serves HTTP/3 on UDP 443 and advertises it via `alt-svc`: with the
      # port closed a browser that takes the offer fails with
      # ERR_SSL_PROTOCOL_ERROR even though HTTPS over TCP answers fine.
      assert user_data =~ "- [ufw, allow, 443/udp]"
    end

    test "installs and enables fail2ban" do
      user_data = CleatDeploy.Servers.Provision.user_data("ssh-ed25519 AAAA test@cleat")

      assert user_data =~ "- fail2ban"
      assert user_data =~ "- [systemctl, enable, --now, fail2ban]"
    end

    test "disables SSH password auth and root login" do
      user_data = CleatDeploy.Servers.Provision.user_data("ssh-ed25519 AAAA test@cleat")

      assert user_data =~ "PasswordAuthentication no"
      assert user_data =~ "PermitRootLogin no"
      assert user_data =~ "MaxAuthTries 3"
      assert user_data =~ "AllowUsers ubuntu"
    end

    test "configures a progressive sshd jail and never bans the host itself" do
      user_data = CleatDeploy.Servers.Provision.user_data("ssh-ed25519 AAAA test@cleat")

      assert user_data =~ "maxretry = 3"
      assert user_data =~ "bantime.increment = true"
      assert user_data =~ "ignoreip"
      assert user_data =~ "hostname -I"
      assert user_data =~ "cleat-ignore.local"
      # Ubuntu 24 logs sshd as unit ssh.service, not sshd.service.
      assert user_data =~ "journalmatch = _COMM=sshd"
    end
  end

  describe "hetzner host bootstrap" do
    test "bootstrap and one-off provision install fail2ban and harden sshd" do
      bootstrap = File.read!("scripts/deploy/bootstrap-hetzner-server.sh")
      one_off = File.read!("scripts/deploy/provision-hetzner-cx33.sh")

      for script <- [bootstrap, one_off] do
        assert script =~ "fail2ban"
        assert script =~ "PasswordAuthentication no"
        assert script =~ "PermitRootLogin no"
        assert script =~ "MaxAuthTries 3"
      end
    end
  end

  describe "sync_specs/2 termux" do
    test "writes ficha attrs from the SSH runner", %{scope: scope} do
      edge =
        TenancyFixtures.server_fixture(scope, %{
          name: "cx43-ficha-edge",
          provider: "hetzner",
          region: "fsn1"
        })

      phone =
        TenancyFixtures.server_fixture(scope, %{
          name: "s9-ficha",
          provider: "termux",
          host_ip: "127.0.0.1",
          ssh_user: "u0_a255",
          region: "puppe",
          deploy_mode: "dedicated",
          ssh_port: 22022,
          edge_server_id: edge.id
        })

      json =
        Jason.encode!(%{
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
          "sshd" => "run",
          "services" => [%{"name" => "sshd", "state" => "run"}],
          "wlan_ipv4" => "192.168.15.4"
        })

      runner = fn server, argv ->
        assert server.id == phone.id
        assert argv == ["bash", "-lc", "~/cleat/host-status.sh"]
        {:ok, json}
      end

      assert {:ok, updated} = Servers.sync_specs(scope, phone, runner)
      assert updated.bundle_name == "SM-G9650"
      assert updated.cpu_count == 8
      assert updated.ram_mb == 5724
      assert updated.disk_gb == 102
      assert updated.instance_status == "running"
      assert updated.device_status["battery_pct"] == 100
      assert updated.specs_synced_at
    end

    test "marks unreachable when SSH fails", %{scope: scope} do
      edge =
        TenancyFixtures.server_fixture(scope, %{
          name: "cx43-down-edge",
          provider: "hetzner",
          region: "fsn1"
        })

      phone =
        TenancyFixtures.server_fixture(scope, %{
          name: "s9-down",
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

      runner = fn _server, _argv -> {:error, "Connection timed out"} end

      assert {:error, :unreachable} = Servers.sync_specs(scope, phone, runner)
      reloaded = Servers.get_server!(scope, phone.id)
      assert reloaded.instance_status == "unreachable"
      assert reloaded.bundle_name == "SM-G9650"
    end

    test "parses ficha when SSH stdout has a host-key warning prefix", %{scope: scope} do
      edge =
        TenancyFixtures.server_fixture(scope, %{
          name: "cx43-warn-edge",
          provider: "hetzner",
          region: "fsn1"
        })

      phone =
        TenancyFixtures.server_fixture(scope, %{
          name: "s9-warn",
          provider: "termux",
          host_ip: "127.0.0.1",
          ssh_user: "u0_a255",
          region: "puppe",
          deploy_mode: "dedicated",
          ssh_port: 22022,
          edge_server_id: edge.id
        })

      json =
        Jason.encode!(%{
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
          "sshd" => "run",
          "services" => [%{"name" => "sshd", "state" => "run"}],
          "wlan_ipv4" => "192.168.15.4"
        })

      runner = fn _server, argv ->
        assert argv == ["bash", "-lc", "~/cleat/host-status.sh"]

        {:ok,
         "Warning: Permanently added '127.0.0.1' (ED25519) to the list of known hosts.\n" <> json}
      end

      assert {:ok, updated} = Servers.sync_specs(scope, phone, runner)
      assert updated.bundle_name == "SM-G9650"
    end
  end
end
