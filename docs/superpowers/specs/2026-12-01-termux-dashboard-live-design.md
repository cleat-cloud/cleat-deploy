# Termux dashboard live disk / RAM / CPU / net

Approved recorte (2026-12-01): on the dashboard, when the active server is `provider=termux`, fill **Disk used**, **Memory used**, and the **live current** on CPU / Network. No 24h series. No `apps.server_id` move. No HCloud.

## Why the cards are empty today

`HostStats.local?(%{provider: "termux"})` is false so the panel does not read CX43 `/proc` as the phone. `Insights.remote_metrics/1` only talks to Hetzner. The ficha (`SM-G9650 · 8 vCPU · 5 GB RAM · N GB disk`) already comes from `~/cleat/host-status.sh`.

## Sources on the phone (Termux uid, no ADB, no root)

| Card | Source |
| --- | --- |
| Disk used | `df -k "$HOME"` (never `df -P`: toybox `-P` is 512-byte blocks) |
| Memory used | `/proc/meminfo` MemTotal − MemAvailable |
| CPU current | 1-minute load from `uptime` × 100 (Hetzner scale: 100% = 1 vCPU). `/proc/stat` and `/proc/loadavg` are permission-denied. |
| Network current | `/sys/class/net/wlan0/statistics/{rx,tx}_bytes` deltas between ticks |

## JSON extras on `host-status.sh`

Existing keys stay. New keys (integers, `load1` float, null when missing):

`disk_used_bytes`, `disk_total_bytes`, `disk_pct`, `mem_used_bytes`, `mem_total_bytes`, `mem_pct`, `load1`, `wlan_rx_bytes`, `wlan_tx_bytes`.

`parse_ficha/1` ignores them. `disk_gb` stays `disk_free_gb`.

## Panel

`Termux.sample/1` SSHes the same `~/cleat/host-status.sh` (injectable runner, default `Ssh.run_on_server`, tests stub `:termux_runner`).

Dashboard:

- `arm_live` / `apply_live` for Termux use `Termux.sample` + `Termux.diff_live`, never `HostStats.sample`.
- First sample paints disk/RAM and CPU current; network current waits for a second sample.
- `live_host?` true → hints `Live · 100% = 1 vCPU` / `Live in / out`.
- 24h plots stay “No samples yet”.
- SSH failure on a tick keeps the last sample; does not mark the server unreachable.

## Out of scope

24h SQLite collector, `waha.server_id`, pageviews, deploys, ADB, `/proc/stat`, header `disk_gb` semantics.
