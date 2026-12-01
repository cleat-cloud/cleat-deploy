defmodule CleatDeploy.Servers.Termux do
  @moduledoc false

  alias CleatDeploy.Deploy.Ssh
  alias CleatDeploy.Repo
  alias CleatDeploy.Servers.Server

  @required ~w(model cpu_count ram_mb disk_free_gb android)

  def sync_ficha(%Server{} = server, runner \\ &Ssh.run_on_server/2) do
    case runner.(server, ["bash", "-lc", "~/cleat/host-status.sh"]) do
      {:ok, stdout} ->
        with {:ok, attrs} <- parse_ficha(json_payload(stdout)) do
          server
          |> Server.changeset(Map.put(attrs, :specs_synced_at, DateTime.utc_now(:second)))
          |> Repo.update()
        end

      {:error, _reason} ->
        case server
             |> Server.changeset(%{instance_status: "unreachable"})
             |> Repo.update() do
          {:ok, _} -> {:error, :unreachable}
          other -> other
        end
    end
  end

  def parse_ficha(stdout) when is_binary(stdout) do
    with {:ok, map} <- Jason.decode(stdout),
         true <- is_map(map),
         true <- Enum.all?(@required, &Map.has_key?(map, &1)) do
      {:ok,
       %{
         bundle_name: map["model"],
         cpu_count: map["cpu_count"],
         ram_mb: map["ram_mb"],
         disk_gb: map["disk_free_gb"],
         blueprint_name: "Android #{map["android"]}",
         instance_status: "running",
         device_status: device_status(map)
       }}
    else
      _ -> {:error, :invalid_ficha}
    end
  end

  def parse_ficha(_), do: {:error, :invalid_ficha}

  def parse_resources(stdout) when is_binary(stdout) do
    with {:ok, map} <- decode_map(stdout),
         used when is_integer(used) <- map["disk_used_bytes"],
         total when is_integer(total) <- map["disk_total_bytes"],
         disk_pct when is_number(disk_pct) <- map["disk_pct"],
         mem_used when is_integer(mem_used) <- map["mem_used_bytes"],
         mem_total when is_integer(mem_total) <- map["mem_total_bytes"],
         mem_pct when is_number(mem_pct) <- map["mem_pct"] do
      %{
        disk: usage(used, total, disk_pct),
        memory: usage(mem_used, mem_total, mem_pct)
      }
    else
      _ -> nil
    end
  end

  def parse_resources(_), do: nil

  def parse_live(stdout) when is_binary(stdout) do
    with {:ok, map} <- decode_map(stdout),
         load1 when is_number(load1) <- map["load1"],
         rx when is_integer(rx) <- map["wlan_rx_bytes"],
         tx when is_integer(tx) <- map["wlan_tx_bytes"] do
      {:ok,
       %{
         cpu_pct: load1 * 100.0,
         net: %{in: rx, out: tx},
         at: System.monotonic_time(:millisecond)
       }}
    else
      _ -> {:error, :invalid_live}
    end
  end

  def parse_live(_), do: {:error, :invalid_live}

  def parse_services(stdout) when is_binary(stdout) do
    with {:ok, map} <- decode_map(stdout) do
      parse_services(map["services"])
    else
      _ -> []
    end
  end

  def parse_services(list) when is_list(list) do
    Enum.flat_map(list, &service_item/1)
  end

  def parse_services(_), do: []

  defp service_item(%{"name" => name, "state" => state})
       when is_binary(name) and is_binary(state) do
    [%{name: name, state: state}]
  end

  defp service_item(%{name: name, state: state})
       when is_binary(name) and is_binary(state) do
    [%{name: name, state: state}]
  end

  defp service_item(_), do: []

  def diff_live(%{net: prev_net, at: prev_at}, %{cpu_pct: cpu, net: now_net, at: now_at}) do
    dt_s = max(now_at - prev_at, 1) / 1000

    %{
      cpu_pct: cpu * 1.0,
      net_in: bytes_per_sec(prev_net.in, now_net.in, dt_s),
      net_out: bytes_per_sec(prev_net.out, now_net.out, dt_s)
    }
  end

  def sample(server, runner \\ nil) do
    run = runner || Application.get_env(:cleat_deploy, :termux_runner, &Ssh.run_on_server/2)

    case run.(server, ["bash", "-lc", "~/cleat/host-status.sh"]) do
      {:ok, stdout} ->
        with resources when is_map(resources) <- parse_resources(stdout),
             {:ok, live} <- parse_live(stdout) do
          {:ok, %{resources: resources, live: live, services: parse_services(stdout)}}
        else
          _ -> {:error, :invalid_live}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp decode_map(stdout) do
    with {:ok, map} <- Jason.decode(json_payload(stdout)),
         true <- is_map(map) do
      {:ok, map}
    else
      _ -> {:error, :invalid_ficha}
    end
  end

  defp usage(used, total, pct) when total > 0 and is_number(pct) do
    %{used: used, total: total, pct: pct * 1.0}
  end

  defp usage(_used, _total, _pct), do: nil

  defp bytes_per_sec(prev, now, dt_s) when now >= prev and dt_s > 0, do: (now - prev) / dt_s
  defp bytes_per_sec(_, _, _), do: 0.0

  defp json_payload(stdout) when is_binary(stdout) do
    with {from, _} <- :binary.match(stdout, "{"),
         {to, _} <- last_match(stdout, "}"),
         true <- to >= from do
      binary_part(stdout, from, to - from + 1)
    else
      _ -> stdout
    end
  end

  defp last_match(bin, pattern) do
    case :binary.matches(bin, pattern) do
      [] -> :nomatch
      matches -> List.last(matches)
    end
  end

  defp device_status(map) do
    map
    |> Map.take(
      ~w(android hardware knox_locked battery_pct battery_status stay_on sshd services wlan_ipv4)
    )
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
