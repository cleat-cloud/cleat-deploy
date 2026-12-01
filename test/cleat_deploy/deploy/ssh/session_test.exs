defmodule CleatDeploy.Deploy.Ssh.SessionTest do
  use ExUnit.Case, async: true

  alias CleatDeploy.Deploy.Ssh.Session

  test "log_ssh_base omits -p when ssh_port is 22" do
    args = Session.log_ssh_base("/tmp/key", "ubuntu@10.0.0.1", %{ssh_port: 22})
    refute "-p" in args
    assert List.last(args) == "ubuntu@10.0.0.1"
  end

  test "log_ssh_base adds -p for a non-22 port" do
    args = Session.log_ssh_base("/tmp/key", "u0_a255@127.0.0.1", %{ssh_port: 22022})
    assert ["-p", "22022" | _] = args
  end

  test "ssh_base adds -p for a non-22 port" do
    args = Session.ssh_base("/tmp/key", "u0_a255@127.0.0.1", %{ssh_port: 22022})
    assert ["-p", "22022" | _] = args
  end

  test "scp_base uses capital -P for a non-22 port" do
    args = Session.scp_base("/tmp/key", %{ssh_port: 22022})
    assert ["-P", "22022" | _] = args
  end

  test "port helpers treat a missing ssh_port as 22" do
    refute "-p" in Session.log_ssh_base("/tmp/key", "ubuntu@10.0.0.1", %{})
    refute "-P" in Session.scp_base("/tmp/key", %{})
  end
end
