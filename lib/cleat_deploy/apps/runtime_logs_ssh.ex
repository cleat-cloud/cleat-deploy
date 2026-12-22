defmodule CleatDeploy.Apps.RuntimeLogsSsh do
  @moduledoc false
  @behaviour CleatDeploy.Apps.RuntimeLogs

  alias CleatDeploy.Deploy.Ssh
  alias CleatDeploy.Servers.HostStats
  alias CleatDeploy.Servers.Server

  @termux_home "/data/data/com.termux/files/home"
  @default_tail 200

  @impl true
  def run(subject, argv) when is_list(argv) do
    server = server_for(subject)

    cond do
      local_journal?(server) ->
        run_local(argv)

      Server.termux?(server) ->
        run_termux(subject, server, argv)

      true ->
        Ssh.run(server, ssh_subject(subject, server), argv)
    end
  end

  # Termux apps have no systemd journal: svlogd writes the app log to
  # `$HOME/cleat/<slug>/log/current` on the phone.
  defp run_termux(%{slug: slug} = subject, server, argv) when is_binary(slug) do
    Ssh.run(server, ssh_subject(subject, server), termux_argv(slug, argv))
  end

  defp run_termux(_subject, _server, _argv) do
    {:error, "Termux servers have no host journal"}
  end

  @doc """
  Rewrites a `journalctl` argv into a `tail` of the Termux svlogd log file.
  """
  def termux_argv(slug, argv) when is_binary(slug) and is_list(argv) do
    ["tail", "-n", Integer.to_string(tail_lines(argv)), termux_log_path(slug)]
  end

  defp termux_log_path(slug), do: Path.join([@termux_home, "cleat", slug, "log", "current"])

  defp tail_lines(argv) do
    argv
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.find_value(@default_tail, fn
      ["-n", value] -> parse_tail(value)
      _ -> nil
    end)
  end

  defp parse_tail(value) do
    case Integer.parse(value) do
      {tail, ""} when tail > 0 -> tail
      _ -> nil
    end
  end

  # The subject may be an app (which owns a `:server`) or a bare server.
  defp server_for(%{server: server}), do: server
  defp server_for(server), do: server

  # `Ssh.run/3` resolves the SSH host from the app's public host. A bare server
  # has no `:host`, so fall back to its stored IP.
  defp ssh_subject(%Server{host_ip: host_ip}, _server), do: %{host: host_ip}
  defp ssh_subject(subject, _server), do: subject

  defp local_journal?(server) do
    System.find_executable("journalctl") != nil and HostStats.local?(server)
  end

  defp run_local(argv) do
    {bin, args} = local_cmd(argv)

    case System.cmd(bin, args, stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      {output, _status} -> {:error, output}
    end
  end

  defp local_cmd(["sudo", "journalctl" | args]) do
    if running_as_root?() do
      {"journalctl", args}
    else
      {"sudo", ["journalctl" | args]}
    end
  end

  defp local_cmd([bin | args]), do: {bin, args}

  defp running_as_root? do
    case System.cmd("id", ["-u"], stderr_to_stdout: true) do
      {"0\n", 0} -> true
      _ -> false
    end
  end
end
