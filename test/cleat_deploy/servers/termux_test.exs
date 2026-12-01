defmodule CleatDeploy.Servers.TermuxTest do
  use ExUnit.Case, async: true

  alias CleatDeploy.Servers.Termux

  @payload %{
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
  }

  test "parse_ficha maps JSON onto server attrs" do
    assert {:ok, attrs} = Termux.parse_ficha(Jason.encode!(@payload))
    assert attrs.bundle_name == "SM-G9650"
    assert attrs.cpu_count == 8
    assert attrs.ram_mb == 5724
    assert attrs.disk_gb == 102
    assert attrs.blueprint_name == "Android 10"
    assert attrs.instance_status == "running"
    assert attrs.device_status["battery_pct"] == 100
    assert attrs.device_status["stay_on"] == "7"
    assert attrs.device_status["knox_locked"] == true
    assert attrs.device_status["sshd"] == "run"
    assert attrs.device_status["wlan_ipv4"] == "192.168.15.4"
    assert attrs.device_status["hardware"] == "qcom"
    assert attrs.device_status["android"] == "10"
    assert attrs.device_status["services"] == [%{"name" => "sshd", "state" => "run"}]
  end

  test "parse_ficha omits stay_on when the phone skipped it" do
    json = @payload |> Map.delete("stay_on") |> Jason.encode!()
    assert {:ok, attrs} = Termux.parse_ficha(json)
    refute Map.has_key?(attrs.device_status, "stay_on")
  end

  test "parse_ficha rejects invalid JSON" do
    assert {:error, :invalid_ficha} = Termux.parse_ficha("nope")
  end

  test "parse_ficha rejects a payload without model" do
    json = @payload |> Map.delete("model") |> Jason.encode!()
    assert {:error, :invalid_ficha} = Termux.parse_ficha(json)
  end

  @live_payload Map.merge(@payload, %{
                  "disk_used_bytes" => 12_937_964 * 1024,
                  "disk_total_bytes" => 117_228_792 * 1024,
                  "disk_pct" => 12,
                  "mem_used_bytes" => 2_476_796 * 1024,
                  "mem_total_bytes" => 5_713_076 * 1024,
                  "mem_pct" => 43,
                  "load1" => 0.12,
                  "wlan_rx_bytes" => 2_275_587_173,
                  "wlan_tx_bytes" => 158_141_213
                })

  test "parse_ficha keeps working when live counters are present" do
    assert {:ok, attrs} = Termux.parse_ficha(Jason.encode!(@live_payload))
    assert attrs.bundle_name == "SM-G9650"
    assert attrs.disk_gb == 102
  end

  test "parse_resources maps disk and memory onto HostStats usage maps" do
    resources = Termux.parse_resources(Jason.encode!(@live_payload))

    assert resources.disk.used == 12_937_964 * 1024
    assert resources.disk.total == 117_228_792 * 1024
    assert resources.disk.pct == 12.0
    assert resources.memory.used == 2_476_796 * 1024
    assert resources.memory.total == 5_713_076 * 1024
    assert resources.memory.pct == 43.0
  end

  test "parse_resources is nil without disk and memory counters" do
    assert Termux.parse_resources(Jason.encode!(@payload)) == nil
  end

  test "parse_live uses load × 100 as Hetzner-scale CPU" do
    assert {:ok, live} = Termux.parse_live(Jason.encode!(@live_payload))
    assert live.cpu_pct == 12.0
    assert live.net == %{in: 2_275_587_173, out: 158_141_213}
    assert is_integer(live.at)
  end

  test "parse_live rejects a payload without load1" do
    json = @live_payload |> Map.delete("load1") |> Jason.encode!()
    assert {:error, :invalid_live} = Termux.parse_live(json)
  end

  test "diff_live keeps cpu_pct and turns byte counters into bytes/s" do
    {:ok, prev} = Termux.parse_live(Jason.encode!(@live_payload))
    later = %{@live_payload | "load1" => 0.4, "wlan_rx_bytes" => 2_275_587_173 + 5_000}

    {:ok, now} = Termux.parse_live(Jason.encode!(later))
    now = %{now | at: prev.at + 5_000}

    stats = Termux.diff_live(prev, now)
    assert stats.cpu_pct == 40.0
    assert_in_delta stats.net_in, 1_000.0, 0.01
    assert_in_delta stats.net_out, 0.0, 0.01
  end

  test "host-status.sh emits live counters from df -k and sysfs" do
    script = File.read!(Path.expand("../../../priv/termux/host-status.sh", __DIR__))

    for key <-
          ~w(disk_used_bytes disk_total_bytes disk_pct mem_used_bytes mem_total_bytes mem_pct load1 wlan_rx_bytes wlan_tx_bytes) do
      assert script =~ key
    end

    assert script =~ ~s[df -k "$HOME"]
    refute script =~ ~r/disk_used_bytes=\$\(df -P/
    assert script =~ "wlan0/statistics/rx_bytes"
    assert script =~ "load average"
  end

  test "parse_services keeps sv order and drops junk" do
    json =
      Jason.encode!(%{
        "services" => [
          %{"name" => "cleat-hop", "state" => "run"},
          %{"name" => "redis", "state" => "run"},
          %{"nope" => true},
          %{"name" => "waha", "state" => "run"}
        ]
      })

    assert Termux.parse_services(json) == [
             %{name: "cleat-hop", state: "run"},
             %{name: "redis", state: "run"},
             %{name: "waha", state: "run"}
           ]
  end

  test "sample SSHes host-status.sh and returns resources plus live counters" do
    runner = fn _server, argv ->
      assert argv == ["bash", "-lc", "~/cleat/host-status.sh"]
      {:ok, Jason.encode!(@live_payload)}
    end

    assert {:ok, %{resources: resources, live: live, services: services}} =
             Termux.sample(%{provider: "termux"}, runner)

    assert resources.disk.pct == 12.0
    assert live.cpu_pct == 12.0
    assert live.net.in == 2_275_587_173
    assert services == [%{name: "sshd", state: "run"}]
  end
end
