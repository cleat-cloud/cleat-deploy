defmodule CleatDeploy.Apps.RuntimeLogsSshTest do
  use ExUnit.Case, async: true

  alias CleatDeploy.Apps.RuntimeLogsSsh
  alias CleatDeploy.Servers.Server

  describe "termux_argv/2" do
    test "tails the svlogd log file with the requested line count" do
      argv = [
        "sudo",
        "journalctl",
        "-u",
        "node-waha",
        "-n",
        "50",
        "--no-pager",
        "-o",
        "short-iso",
        "--utc"
      ]

      assert RuntimeLogsSsh.termux_argv("waha", argv) == [
               "tail",
               "-n",
               "50",
               "/data/data/com.termux/files/home/cleat/waha/log/current"
             ]
    end

    test "defaults to 200 lines when the argv has no -n" do
      assert RuntimeLogsSsh.termux_argv("waha", ["sudo", "journalctl", "--no-pager"]) == [
               "tail",
               "-n",
               "200",
               "/data/data/com.termux/files/home/cleat/waha/log/current"
             ]
    end
  end

  test "run/2 refuses host logs for a bare Termux server" do
    server = %Server{
      name: "gestaobem-s9",
      provider: "termux",
      host_ip: "127.0.0.1",
      ssh_port: 22022
    }

    assert {:error, "Termux servers have no host journal"} =
             RuntimeLogsSsh.run(server, ["sudo", "journalctl"])
  end
end
