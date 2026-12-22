defmodule CleatDeploy.Deploy.Target do
  @moduledoc false

  alias CleatDeploy.Apps
  alias CleatDeploy.Deploy.Dns
  alias CleatDeploy.Servers
  alias CleatDeploy.Servers.Server

  # Termux apps publish through the edge Caddy, so the app host's DNS resolves
  # to the edge VM. The phone is only reachable over the reverse hop at its
  # stored host_ip (127.0.0.1 + ssh_port), so never follow the app host there.
  def ssh_host_ip(app, server) do
    if Server.termux?(server) do
      server.host_ip
    else
      case Dns.first_ipv4(app.host) do
        {:ok, ip} -> ip
        {:error, _reason} -> server.host_ip
      end
    end
  end

  def sync_server_host_ip(%Server{} = server, ip) when is_binary(ip) do
    cond do
      Server.termux?(server) ->
        {:ok, server}

      server.host_ip == ip ->
        {:ok, server}

      conflicting_ips(server, ip) != [] ->
        {:ok, server}

      true ->
        Servers.update_host_ip(server, ip)
    end
  end

  def reconcile_server_ips do
    Apps.list_all_with_servers()
    |> Enum.group_by(& &1.server_id)
    |> Enum.map(fn {_server_id, apps} -> reconcile_group(apps) end)
  end

  defp reconcile_group([%{server: %Server{} = server} | _rest] = apps) do
    ips =
      apps
      |> Enum.flat_map(fn app ->
        case Dns.first_ipv4(app.host) do
          {:ok, ip} -> [ip]
          {:error, _} -> []
        end
      end)
      |> Enum.uniq()

    case ips do
      [] ->
        {server.name, :no_dns}

      [ip] when ip == server.host_ip ->
        {server.name, :ok}

      [ip] ->
        case sync_server_host_ip(server, ip) do
          {:ok, %Server{host_ip: ^ip}} ->
            if server.host_ip == ip do
              {server.name, :ok}
            else
              {server.name, {:updated, ip}}
            end

          {:ok, _unchanged} ->
            {server.name, :ok}

          {:error, reason} ->
            {server.name, {:error, reason}}
        end

      many ->
        {server.name, {:conflict, many}}
    end
  end

  defp conflicting_ips(%Server{id: server_id}, ip) do
    Apps.list_all_with_servers()
    |> Enum.filter(&(&1.server_id == server_id))
    |> Enum.flat_map(fn app ->
      case Dns.first_ipv4(app.host) do
        {:ok, resolved} when resolved != ip -> [resolved]
        _ -> []
      end
    end)
    |> Enum.uniq()
  end
end
