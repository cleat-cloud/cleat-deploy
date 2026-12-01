# Termux S9 as a Cleat server

Register the Galaxy S9+ (SM-G9650, Termux) as a real Cleat deploy target, show a device ficha, and move WAHA (`slug=waha`, id 53) there. Three PRs. The personal WhatsApp session only stops in PR3.

Approved recorte (2026-12-01): S9 as a server (not a read-only gadget), reverse SSH with localhost lock, provider `termux` + `sv`, Redis on the phone, device ficha, WAHA cutover by copying `/opt/waha/data`.

## Current state

- Panel, Caddy and WAHA run on `gestaobem-cx43` (server id 5, Hetzner, `167.233.201.9`).
- WAHA: runtime `node`, unit `node-waha`, port 4050, host `waha.apps.gestaobem.com`, data `/opt/waha/data`, Redis addon, engine NOWEB, session `default`. Repo `puppe1990/waha-deploy`.
- SSH from the panel is `ssh -i key ubuntu@host_ip` with no `-p` (`CleatDeploy.Deploy.Ssh.Session.log_ssh_base/2`).
- `Server.changeset/2` allows `provider` in `["lightsail", "hetzner"]` only.
- `Cloud.sync_specs/1` and `Cloud.sync_inventory/1` talk to Hetzner/Lightsail. A Termux row would be marked `missing`.
- The S9 already has Termux, Node 26, `sshd` on LAN `192.168.15.4:8022`, `sv` for `sshd` / `tx11`. Knox locked. No Docker, no systemd, no public IP. The panel in Falkenstein cannot reach `192.168.15.4`.

## Architecture

The panel and Caddy stay on the CX43. The phone is reachable only through a reverse SSH hop that binds loopback on the CX43.

```
internet → Caddy :443 on CX43 → 127.0.0.1:<app.port>
Cleat panel on CX43 → ssh -p 22022 u0_a255@127.0.0.1 → Termux sshd :8022
S9 autossh (sv cleat-hop) → ubuntu@167.233.201.9:22
  -R 127.0.0.1:22022:localhost:8022
  -R 127.0.0.1:<app.port>:localhost:<app.port>
```

`servers.host_ip` for the S9 is `127.0.0.1`. That is the address the **panel** dials after the hop, not the phone's Wi-Fi IP. LAN `192.168.15.4` is telemetry only.

Caddy site blocks for Termux apps are identical to today (`reverse_proxy 127.0.0.1:<port>`). After WAHA moves, port 4050 on the CX43 is the tunnel, not `node-waha`.

### Two SSH keys

| Key | Direction | Where it lives |
| --- | --- | --- |
| hop | phone → `ubuntu@CX43:22` | Termux `~/.ssh/id_ed25519`; CX43 `~ubuntu/.ssh/authorized_keys` |
| deploy | panel → `u0_a255@127.0.0.1:22022` | `servers.ssh_private_key_encrypted`; Termux `~/.ssh/authorized_keys` |

### Cadeado (non-negotiable)

CX43 `sshd_config`:

- `GatewayPorts no`
- `AllowTcpForwarding yes`

Hop key options on CX43:

```
restrict,port-forwarding,permitlisten="127.0.0.1:*",no-pty,no-X11-forwarding,no-agent-forwarding
```

Every `-R` is `127.0.0.1:PORT:localhost:PORT`. Never `0.0.0.0`. Never `GatewayPorts yes`.

Termux `$PREFIX/etc/ssh/sshd_config`:

- `PasswordAuthentication no`
- `KbdInteractiveAuthentication no`
- `PubkeyAuthentication yes`
- `Port 8022`

### Build vs run

WAHA's `build.sh` sets `NODE_OPTIONS=--max-old-space-size=3072`. The phone has ~5.7 GB RAM. Compile on the **edge** (CX43), rsync the release to Termux, `sv restart` there. The phone runs the process; it does not compile it.

## Data model

Migration `add_termux_fields_to_servers`:

- `ssh_port` integer not null default 22
- `edge_server_id` integer null, FK `servers.id`

Schema `CleatDeploy.Servers.Server`:

- `field :ssh_port, :integer, default: 22`
- `belongs_to :edge_server, Server`

Changeset:

- `provider` inclusion `["lightsail", "hetzner", "termux"]`
- `ssh_port` required, integer 1..65535
- when `provider == "termux"`: `edge_server_id` required, `deploy_mode` must be `"dedicated"`, `ssh_user` default `"u0_a255"` if blank
- `edge_server_id` must point at a same-tenant server whose provider is `hetzner` or `lightsail`
- Hetzner create-in-cloud form stays `provider=hetzner`. Termux is register-existing only.

`Cloud.sync_specs/1`, `list_resize_options/1`, `resize_bundle/2`, `power/2`, `sync_inventory/1`: skip `provider == "termux"` (do not mark `missing`). Refresh on a Termux server calls `Servers.Termux.sync_ficha/1` instead.

API serializer (`CleatDeployWeb.Api.Serializer` + contract): add `ssh_port`, `edge_server_id`.

## SSH client

`CleatDeploy.Deploy.Ssh.Session.log_ssh_base/2` and `ssh_base/2` (and `scp_base/1`) take the server (or `ssh_port`). When `ssh_port != 22`, insert `-p`, `Integer.to_string(port)` before the target.

Every caller that builds ssh/scp args (`Deploy.Ssh`, `Apps.RuntimeControlSsh`, `RuntimeLogsSsh`, `IdleShutdownSsh`, `QuerySsh`, `AddonsSsh`, analytics summary SSH) uses the shared helper. No hardcoded port 22.

ConnectTimeout stays 8s. If the hop is down, ficha refresh and deploys fail with the existing SSH error flash.

## PR1 — provider + ficha

WAHA stays on the CX43. Goal: card + ficha over the hop.

### Register form

On `/servers/new`, register-existing grows a provider select: Hetzner / Lightsail / Termux.

Termux fields: name (`gestaobem-s9`), host IP (`127.0.0.1`), SSH port (`22022`), SSH user (`u0_a255`), region (`puppe`), deploy mode dedicated (hidden/forced), edge server (select of tenant Hetzner/Lightsail servers), SSH private key (deploy key). No bundle/plan/resize. No “Create in cloud” for Termux.

Directory card (`ServerLive.Index.Directory`): for `provider=termux`, the footer label is `Hop` and the value is `127.0.0.1:22022` (host_ip + ssh_port). Status dot uses `instance_status` from the last ficha SSH (`running` or `unreachable`).

### Ficha (`ServerLive.Show`)

For `provider=termux` the resize form is omitted (`#resize-bundle-button` absent). Tiles:

- model / Android / hardware
- RAM / disk free
- battery % and charging
- `stay_on`
- Knox (`ro.boot.flash.locked`)
- sshd `sv` state
- hop `127.0.0.1:<ssh_port>`
- `sv` list (`name` + `run|down`)
- last wlan IPv4 (display only)

Button `#sync-specs-button` stays; it runs `Servers.Termux.sync_ficha/1`.

### Telemetry command

On the phone, `~/cleat/host-status.sh` prints one JSON object on stdout (no secrets):

```json
{
  "model": "SM-G9650",
  "android": "10",
  "hardware": "qcom",
  "cpu_count": 8,
  "knox_locked": true,
  "ram_mb": 5724,
  "disk_free_gb": 102,
  "battery_pct": 100,
  "battery_status": "Charging",
  "stay_on": "7",
  "sshd": "run",
  "services": [{"name": "sshd", "state": "run"}],
  "wlan_ipv4": "192.168.15.4"
}
```

Sources: `getprop`, `/proc/cpuinfo` (`cpu_count` = processor lines), `/proc/meminfo`, `df`, `/sys/class/power_supply/battery/{capacity,status}`, `settings get global stay_on_while_plugged_in` (omit `stay_on` if the command fails), `sv status` under `$PREFIX/var/service`, `ip -4 addr show wlan0`. No ADB. No root.

`Servers.Termux.sync_ficha/1` SSHes `~/cleat/host-status.sh`, Jason-decodes, writes `bundle_name` (model), `cpu_count`, `ram_mb`, `disk_gb` (free, integer), `blueprint_name` (`Android <ver>`), `instance_status` (`running`), `specs_synced_at`. SSH failure → `instance_status=unreachable`, error flash, keep last tiles.

### Hop bootstrap (runbook, once)

Documented in the spec appendix and applied by hand on PR1 (not a Phoenix provisioner):

1. Termux: `pkg install openssh autossh termux-services`, `sv-enable sshd`, password off, deploy pubkey in `authorized_keys`.
2. Generate hop key on the phone; install pubkey on CX43 ubuntu with the cadeado options.
3. `sv-enable cleat-hop`. `run` script:

```sh
#!/data/data/com.termux/files/usr/bin/sh
exec autossh -M 0 -N \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=yes \
  -R 127.0.0.1:22022:localhost:8022 \
  ubuntu@167.233.201.9
```

4. From CX43: `ssh -p 22022 -i deploy_key u0_a255@127.0.0.1 true` succeeds.
5. Register the server in the panel.

`cleat-hop` extra `-R` lines from `~/cleat/forwards` appear in PR2. PR1 only forwards 22022.

## PR2 — deploy adapter (`sv`)

### Split host

For `server.provider == "termux"`:

| Step | SSH target |
| --- | --- |
| git clone + compile | `edge_server` (ubuntu, port 22) |
| rsync release, env, `sv` run script | Termux (`host_ip`/`ssh_port`) |
| Caddy site block + reload | `edge_server` |
| process start/stop/logs | Termux `sv` |

Release path on the phone: `$HOME/cleat/<slug>` (no `/opt`, no sudo). Data: `$HOME/cleat/<slug>/data`. Env file: `$HOME/cleat/<slug>/env`.

`sv` service name = app slug (`waha`). `run`:

```sh
#!/data/data/com.termux/files/usr/bin/sh
cd "$HOME/cleat/<slug>"
set -a
. "$HOME/cleat/<slug>/env"
set +a
exec <start_command>
```

`log/run` uses `svlogd` into `$HOME/cleat/<slug>/log`. Panel logs (`RuntimeLogsSsh`) become `tail` of that log, not `journalctl`. Runtime start/stop become `sv up|down <slug>`, not `systemctl`.

No `apt-get`, no `useradd`, no `ProtectHome`, no `systemd-run` CPUQuota on the phone. Edge build may still use the existing Ubuntu toolchain.

### Forwards file

On Termux, `~/cleat/forwards` is one `listen_port dest_port` pair per line. Always includes `22022 8022`. Each Termux-hosted app adds `<app.port> <app.port>`.

`CleatDeploy.Deploy.Termux.Hop` regenerates `~/cleat/forwards` and the `cleat-hop` `run` script (every `-R 127.0.0.1:LISTEN:localhost:DEST`) then `sv restart cleat-hop`. Parser rejects any bind host other than `127.0.0.1`.

Caddy on the edge keeps `reverse_proxy 127.0.0.1:<app.port>`. App ports must be free on CX43 loopback (the same uniqueness Cleat already uses for `apps.port`).

### Addons

Termux Redis: `pkg install redis` once; `sv redis` bound to `127.0.0.1:6379` on the phone. App env `REDIS_URL=redis://127.0.0.1:6379`. Skip the CX43 Redis apt addon for that app. Postgres addons stay on the edge and are **out of scope** for the first Termux app (WAHA only needs Redis).

Idle shutdown and Wake units are skipped on Termux.

## PR3 — WAHA cutover

Host `waha.apps.gestaobem.com` does not change. Session files are copied. Two NOWEB/Baileys processes on `default` at the same time are forbidden.

### Order

1. Deploy WAHA release to Termux (PR2 adapter) with Redis local. Do **not** `sv up waha` yet.
2. Freeze MCP senders (agents stop `send-text`).
3. `systemctl stop node-waha` on CX43 (frees `:4050`). Disable the unit so it does not race the tunnel.
4. rsync `/opt/waha/data/` → `u0_a255@127.0.0.1:22022:~/cleat/waha/data/`.
5. Add `4050 4050` to forwards; `sv restart cleat-hop`.
6. Point WAHA env `REDIS_URL=redis://127.0.0.1:6379`, `WHATSAPP_API_HOSTNAME=waha.apps.gestaobem.com`, same `WAHA_API_KEY`. `sv up redis`; `sv up waha`.
7. Caddy already proxies `waha.apps.gestaobem.com` → `127.0.0.1:4050`. Reload only if the site block was wrong.
8. `GET https://waha.apps.gestaobem.com/api/sessions/default` → `WORKING`. MCP `status` ok.
9. Set `apps.server_id` of `waha` to the Termux server. Keep slug, host, port 4050.
10. If step 8 fails: `sv down waha`, start `node-waha` again on CX43, remove `4050` from forwards, restore MCP. QR only after a failed copy, with CX43 fully stopped.

### Env

Copy non-secret env as-is (`WHATSAPP_DEFAULT_ENGINE=NOWEB`, `PUPPETEER_SKIP_DOWNLOAD=True`, …). `REDIS_URL` becomes the phone Redis. Do not print `WAHA_API_KEY` / dashboard password in logs, specs, or chat.

## Tests

PR1:

- `Servers.create_server` accepts `provider: "termux"` with `ssh_port: 22022`, `edge_server_id:` a Hetzner fixture; rejects termux without edge; rejects `provider: "termux"` on the Hetzner provision changeset.
- `Ssh.Session.log_ssh_base` includes `-p 22022` for that server and omits `-p` when port is 22.
- `Cloud.sync_inventory` leaves a termux server's `instance_status` alone.
- LiveView show: termux fixture has `#server-device-telemetry` and no `#resize-bundle-button`; hetzner fixture still has resize.
- `Servers.Termux.parse_ficha/1` maps the JSON above onto changeset fields; bad JSON is `{:error, :invalid_ficha}`.

PR2:

- Hop forwards renderer only emits `-R 127.0.0.1:…`. A dest/listen of `0.0.0.0` raises.
- Termux deploy plan SSH targets: compile/Caddy → edge, `sv` → termux.
- Node provision for termux writes `$HOME/cleat/<slug>/run` and never `systemctl`.

PR3:

- Cutover helper refuses to start Termux WAHA while the edge unit is still `active` (fake SSH status).
- No test talks to the real WhatsApp session.

`mix precommit` on each PR.

## Out of scope

- Magisk, Linux Deploy, proot-distro “fake Ubuntu”, Docker on the phone
- Pi-hole UDP 53
- Moving any of the other ~307 apps
- Tailscale / Cloudflare Tunnel
- Public bind of 22022 or 4050
- Second Baileys/Web client on `5511995597242` while CX43 is still up
- Changing `waha.apps.gestaobem.com`
- Termux Caddy on :443
- Postgres on the phone
- Building WAHA on the phone
- Power/resize/Hetzner inventory for Termux
- Pairing Hermes/GoWA on this chip

## Success

- `/servers` shows `gestaobem-s9` next to `gestaobem-cx43`.
- Show page refresh fills battery, `stay_on`, Knox, RAM, `sv`.
- `ssh -p 22022 u0_a255@127.0.0.1` from the CX43 works; `ss -lntp | grep 22022` shows `127.0.0.1` only.
- After PR3, `waha.apps.gestaobem.com` MCP works, session `WORKING`, `node-waha` inactive, `sv waha` and `sv redis` run on the phone.
- `curl -sS https://waha.apps.gestaobem.com/api/sessions/default` does not go to the old systemd unit.

## Appendix — first register values (Gestão Bem)

| Field | Value |
| --- | --- |
| name | `gestaobem-s9` |
| provider | `termux` |
| host_ip | `127.0.0.1` |
| ssh_port | `22022` |
| ssh_user | `u0_a255` |
| region | `puppe` |
| deploy_mode | `dedicated` |
| edge_server | `gestaobem-cx43` (id 5) |
| first app | `waha` (id 53, port 4050) |
