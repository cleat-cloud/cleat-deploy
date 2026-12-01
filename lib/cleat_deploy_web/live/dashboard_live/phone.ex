defmodule CleatDeployWeb.DashboardLive.Phone do
  @moduledoc false
  use Phoenix.Component

  alias CleatDeploy.Servers.{Server, Termux}

  def spec(server, resources) do
    if Server.termux?(server), do: phone_spec(server, resources), else: hetzner_spec(server)
  end

  def services([_ | _] = services, _server), do: services

  def services(_, server) do
    Termux.parse_services(get_in(server.device_status || %{}, ["services"]))
  end

  defp phone_spec(server, %{disk: %{total: disk}, memory: %{total: ram}})
       when is_integer(disk) and is_integer(ram) do
    join(server, [
      server.bundle_name,
      nucleos(server.cpu_count),
      "#{gb(ram)} GB",
      "#{gb(disk)} GB",
      server.region
    ])
  end

  defp phone_spec(server, _) do
    join(server, [
      server.bundle_name,
      nucleos(server.cpu_count),
      ram_label(server.ram_mb),
      disk_label(server.disk_gb),
      server.region
    ])
  end

  defp hetzner_spec(server) do
    join(server, [
      server.bundle_name,
      cpu_label(server.cpu_count),
      ram_label(server.ram_mb),
      disk_label(server.disk_gb),
      server.region
    ])
  end

  defp join(server, parts) do
    parts = Enum.reject(parts, &is_nil/1)
    if parts == [], do: server.host_ip || "—", else: Enum.join(parts, " · ")
  end

  defp nucleos(n) when is_integer(n) and n > 0, do: "#{n} núcleos"
  defp nucleos(_), do: nil

  defp cpu_label(n) when is_integer(n) and n > 0, do: "#{n} vCPU"
  defp cpu_label(_), do: nil

  defp ram_label(mb) when is_integer(mb) and mb >= 1024, do: "#{div(mb, 1024)} GB RAM"
  defp ram_label(mb) when is_integer(mb) and mb > 0, do: "#{mb} MB RAM"
  defp ram_label(_), do: nil

  defp disk_label(gb) when is_integer(gb) and gb > 0, do: "#{gb} GB disk"
  defp disk_label(_), do: nil

  defp gb(bytes) when is_integer(bytes) do
    :erlang.float_to_binary(bytes / 1_073_741_824, decimals: 1)
  end

  attr :apps, :integer, required: true
  attr :disk_pct, :string, required: true
  attr :disk_hint, :string, required: true
  attr :mem_pct, :string, required: true
  attr :mem_hint, :string, required: true
  attr :cpu, :string, required: true
  attr :network, :string, required: true
  attr :services, :list, default: []

  def panel(assigns) do
    ~H"""
    <div id="phone-stats" class="paas-card">
      <div class="grid grid-cols-3">
        <.stat
          id="metric-apps"
          label="Apps"
          value={to_string(@apps)}
          hint="deployed"
          class="border-r border-b border-hd-border/60 p-5"
        />
        <.stat
          id="metric-disk"
          label="Disk used"
          value={@disk_pct}
          hint={@disk_hint}
          class="border-r border-b border-hd-border/60 p-5"
        />
        <.stat
          id="metric-memory"
          label="Memory used"
          value={@mem_pct}
          hint={@mem_hint}
          class="border-b border-hd-border/60 p-5"
        />
      </div>
      <div class="grid grid-cols-2">
        <.stat
          id="metric-cpu"
          label="CPU"
          value={@cpu}
          hint="load × 100 · 1 vCPU"
          class="border-r border-hd-border/60 p-5"
        />
        <.stat id="metric-network" label="Network" value={@network} class="p-5" />
      </div>
    </div>

    <div
      :if={@services != []}
      id="phone-sv"
      class="paas-card flex flex-wrap gap-x-5 gap-y-2 px-5 py-3.5"
    >
      <span
        :for={svc <- @services}
        class="inline-flex items-center gap-1.5 font-mono text-[13px] text-hd-text"
      >
        <span class={["size-1.5 rounded-full", service_dot(svc.state)]} />
        <span class="font-medium">{svc.name}</span>
        <span class="text-hd-muted">{svc.state}</span>
      </span>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :hint, :string, default: nil
  attr :class, :string, required: true

  defp stat(assigns) do
    ~H"""
    <div id={@id} class={@class}>
      <p class="text-[13px] text-hd-secondary">{@label}</p>
      <div class="mt-1.5 flex items-baseline gap-2">
        <p class="font-mono text-[28px] leading-8 font-medium tabular-nums tracking-tight text-hd-text">
          {@value}
        </p>
        <p :if={@hint} class="text-xs text-hd-muted">{@hint}</p>
      </div>
    </div>
    """
  end

  defp service_dot("run"), do: "bg-hd-green"
  defp service_dot(_), do: "bg-hd-muted/50"
end
