# Termux dashboard: painel do telefone

Approved recorte (2026-12-01): when the active server is `provider=termux`, the dashboard is a **phone panel**. Honest spec line, four live stats (disk / RAM / CPU / net), sv strip from the same `host-status.sh` sample. Hide the Hetzner 24h / apps / deploys / pageviews chrome. CX43 path unchanged.

Live counters already ship (PR #259). This spec only changes how Termux paints them.

## Why the screen is meia boca

The print of `gestaobem-s9` shows the right live numbers (12% disk, 51% RAM, 31% CPU, ~600 B/s) inside a CX43 layout: empty `CPU · 24h` / `Network · 24h`, tenant Apps 307, `SM-G9650 · 8 vCPU · 5 GB RAM · 204 GB disk`, plus empty deploys and pageviews.

## When

`Server.termux?(insights.server)` is true. Switching the picker back to a Hetzner server restores today's dashboard (fleet row, 24h charts, `N vCPU`).

## Header

Picker and `running` stay.

Spec line, same `gb/1` as the cards (bytes / 1_073_741_824, 1 decimal):

`{bundle_name} · {cpu_count} núcleos · {mem_total} GB · {disk_total} GB · {region}`

Example with the live sample: `SM-G9650 · 8 núcleos · 5.4 GB · 111.8 GB · puppe`.

- Totals come from `Termux.sample` `resources.memory.total` and `resources.disk.total`.
- Label is `núcleos`, never `vCPU`.
- Ficha columns `disk_gb` / `ram_mb` stay as they are in the DB (`disk_gb` is still `disk_free_gb`). Display does not write them.
- If there is no sample yet, fall back to ficha: `{bundle_name} · {cpu_count} núcleos · {ram_label} · {disk_label} · {region}` (`ram_label` / `disk_label` as today, still `núcleos`).

## Four stats

Replace `#fleet-stats` (Servers / Apps / Disk / Memory) with `#phone-stats`:

| id | Label | Figure | Hint |
| --- | --- | --- | --- |
| `#metric-disk` | Disk used | `usage_pct` | `usage_hint` (`12.3 / 111.8 GB` in the fixture) |
| `#metric-memory` | Memory used | `usage_pct` | `usage_hint` |
| `#metric-cpu` | CPU | `format_cpu` | `load × 100 · 1 vCPU` |
| `#metric-network` | Network | `format_net` | first tick `—`; then `603.7 B/s in · 826.0 B/s out` |

Same card type as today's disk/RAM cells. CPU current no longer lives on `#chart-cpu-current`. Network current no longer lives on `#chart-network-current`.

Sources stay PR #259: `df -k "$HOME"`, meminfo, `uptime` load1 × 100, wlan sysfs deltas. First sample paints disk/RAM/CPU; net waits for the second sample (`:tick_hetzner` on connected mount, then `:tick_live`).

## sv strip

`#phone-sv`, one wrapping row, order of the JSON array from `host-status.sh` (`sv` status).

Each item: status dot + `name` + `state`. `run` → green (`bg-hd-green`). Anything else → muted.

Same SSH as `Termux.sample` — `host-status.sh` already emits `services`. Extend `sample/1` to return them (`[%{name: "waha", state: "run"}, ...]`). Do not SSH twice.

SSH fail on a later tick keeps the last sample, including services.

If the sample has no services, fall back to `server.device_status["services"]`. If that is empty too, omit `#phone-sv`.

## Hidden on Termux

The whole `#server-charts` block: CPU 24h, Network 24h, Apps by language, Deploys · 14 days, Most visited, access bars.

Tenant Servers `2` and Apps `307` are gone from this view. The picker is the fleet switcher.

## Hetzner

No sv strip. Fleet row stays. Charts stay. Spec keeps `N vCPU`. `HostStats.sample` path untouched. `apply_live` still branches on `Server.termux?`.

## Tests

Extend `test/cleat_deploy_web/live/dashboard_live_test.exs` (payload already has `services`).

Termux active:

- `#phone-stats` has disk 12% `12.3 / 111.8 GB`, memory, `#metric-cpu` `12.0%`, `#metric-network` after the connected `:tick_hetzner`
- spec line has `8 núcleos` and `111.8 GB`; no `vCPU`, no `204 GB`
- `#phone-sv` shows `waha` `run` (fixture lists hop / redis / waha / sshd)
- refute `#fleet-stats`, `#chart-cpu`, `#chart-network`, `No samples yet`, `CPU · 24h`, tenant app count in the stats row

Switch to Hetzner: `#chart-cpu` is back, spec uses `vCPU`, `#phone-stats` / `#phone-sv` gone, live 12.0% does not leak.

SSH fail: last disk / CPU / sv remain.

`Termux.sample/1` returns `:services`. `parse_ficha/1` still ignores the extra resource keys.

## Files

- `lib/cleat_deploy_web/live/dashboard_live.ex` — Termux branch in `render/1` and `server_spec/1`. Keep the file under 500 lines; if the branch would exceed it, extract the Termux markup to `lib/cleat_deploy_web/live/dashboard_live/phone.ex` (function component).
- `lib/cleat_deploy/servers/termux.ex` — `sample/1` includes `services`
- `test/cleat_deploy_web/live/dashboard_live_test.exs`
- `test/cleat_deploy/servers/termux_test.exs`

## Out of scope

24h sample store, `waha.server_id = 6`, battery on the dashboard (stays on `/servers/:id`), writing `disk_gb` / `ram_mb`, ADB, PR2 sv deploy adapter, hiding `tx11` from the JSON (show what `sv` reports).
