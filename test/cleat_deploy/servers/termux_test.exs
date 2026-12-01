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
end
