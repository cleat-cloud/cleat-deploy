defmodule CleatDeploy.Servers.Termux do
  @moduledoc false

  alias CleatDeploy.Deploy.Ssh
  alias CleatDeploy.Repo
  alias CleatDeploy.Servers.Server

  @required ~w(model cpu_count ram_mb disk_free_gb android)

  def sync_ficha(%Server{} = server, runner \\ &Ssh.run_on_server/2) do
    case runner.(server, ["bash", "-lc", "~/cleat/host-status.sh"]) do
      {:ok, stdout} ->
        with {:ok, attrs} <- parse_ficha(stdout) do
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

  defp device_status(map) do
    map
    |> Map.take(
      ~w(android hardware knox_locked battery_pct battery_status stay_on sshd services wlan_ipv4)
    )
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
