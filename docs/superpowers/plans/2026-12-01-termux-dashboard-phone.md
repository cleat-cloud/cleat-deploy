# Termux phone dashboard Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the active server is Termux, the dashboard is a phone panel: honest spec line, four live stats, sv strip; Hetzner chrome stays hidden.

**Architecture:** `Termux.sample/1` already SSHes `host-status.sh`. It also returns `services`. `DashboardLive` branches on `Server.termux?`: Termux markup lives in `DashboardLive.Phone`; Hetzner keeps `#fleet-stats` and `#server-charts`. Spec line uses live disk/RAM totals when a sample exists.

**Tech Stack:** Phoenix 1.8 LiveView, ExUnit + LiveViewTest, `mix test` / `mix precommit`.

**Worktree:** `/Users/matheuspuppe/Desktop/Projetos/gestaobem/cleat/cleat-web/.worktrees/feat-termux-dashboard-phone` branch `feat/termux-dashboard-phone`. Do not touch dirty `main`.

---

## File map

- Modify: `lib/cleat_deploy/servers/termux.ex` — `parse_services/1`, `sample/1` includes `:services`
- Create: `lib/cleat_deploy_web/live/dashboard_live/phone.ex` — `#phone-stats` + `#phone-sv`
- Modify: `lib/cleat_deploy_web/live/dashboard_live.ex` — Termux branch, `server_spec/2`, `:phone_services` assign
- Modify: `test/cleat_deploy/servers/termux_test.exs`
- Modify: `test/cleat_deploy_web/live/dashboard_live_test.exs`

`dashboard_live.ex` stays under 500 lines.

---

### Task 1: `Termux.sample` returns services

**Files:**
- Modify: `lib/cleat_deploy/servers/termux.ex`
- Test: `test/cleat_deploy/servers/termux_test.exs`

- [ ] **Step 1: Failing test**

In `termux_test.exs`, after the existing `sample SSHes` test, assert services. Also add `parse_services/1`.

```elixir
test "parse_services keeps sv order and drops junk" do
  json =
    Jason.encode!(%{
      "services" => [
        %{"name" => "cleat-hop", "state" => "run"},
        %{"name" => "redis", "state" => "run"},
        %{"nope" => true},
        %{"name" => "waha", "state" => "run"}
      ]
    })

  assert Termux.parse_services(json) == [
           %{name: "cleat-hop", state: "run"},
           %{name: "redis", state: "run"},
           %{name: "waha", state: "run"}
         ]
end
```

In `sample SSHes host-status.sh...`, add:

```elixir
assert {:ok, %{resources: resources, live: live, services: services}} =
         Termux.sample(%{provider: "termux"}, runner)

assert services == [%{name: "sshd", state: "run"}]
```

(`@live_payload` already has `services: [%{"name" => "sshd", "state" => "run"}]`.)

- [ ] **Step 2: Run RED**

```
cd .worktrees/feat-termux-dashboard-phone
mix test test/cleat_deploy/servers/termux_test.exs
```

Expected: `UndefinedFunctionError` `parse_services/1` and sample pattern missing `:services`.

- [ ] **Step 3: Implement**

```elixir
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
     when is_binary(name) and is_binary(state),
     do: [%{name: name, state: state}]

defp service_item(%{name: name, state: state})
     when is_binary(name) and is_binary(state),
     do: [%{name: name, state: state}]

defp service_item(_), do: []
```

`sample/1` success:

```elixir
{:ok, %{resources: resources, live: live, services: parse_services(stdout)}}
```

- [ ] **Step 4: GREEN** — same mix test, 0 failures.

- [ ] **Step 5: Commit** `feat(servers): include sv services in Termux.sample`

---

### Task 2: Phone dashboard layout

**Files:**
- Create: `lib/cleat_deploy_web/live/dashboard_live/phone.ex`
- Modify: `lib/cleat_deploy_web/live/dashboard_live.ex`
- Test: `test/cleat_deploy_web/live/dashboard_live_test.exs`

- [ ] **Step 1: Failing tests**

Replace `@termux_live_payload["services"]` with:

```elixir
"services" => [
  %{"name" => "cleat-hop", "state" => "run"},
  %{"name" => "redis", "state" => "run"},
  %{"name" => "waha", "state" => "run"},
  %{"name" => "sshd", "state" => "down"}
]
```

Rewrite the three Termux LiveView tests:

1. `"termux paints a phone panel"` — `#phone-stats` disk 12% `12.3 / 111.8 GB`, memory 43% `2.4 / 5.4 GB`, `#metric-cpu` `12.0%` + `load × 100 · 1 vCPU`, `#metric-network` after connected tick has `in ·` and `out` and not `—`. Spec line `8 núcleos` and `111.8 GB`, refute `vCPU` and `204 GB`. `#phone-sv` has `waha` and `run`. refute `#fleet-stats`, `#chart-cpu`, `#chart-network`, `No samples yet`, `CPU · 24h`, `#metric-apps`.

2. `"switching off termux restores the Hetzner dashboard"` — after switch + `:tick_hetzner`, `#chart-cpu-current` is `14.0%`, html has `vCPU`, refute `#phone-stats`, `#phone-sv`, `12.0%`.

3. `"termux live tick keeps the last sample when SSH fails"` — after fail tick, disk 12%, `#metric-cpu` `12.0%`, `#phone-sv` still has `waha`.

- [ ] **Step 2: Run RED**

```
mix test test/cleat_deploy_web/live/dashboard_live_test.exs
```

Expected: missing `#phone-stats` / `#phone-sv` / `núcleos`.

- [ ] **Step 3: Implement**

`phone.ex` function component `panel/1`: `#phone-stats` 4 cells (`#metric-disk` `#metric-memory` `#metric-cpu` `#metric-network`) matching fleet-stats cell classes; `#phone-sv` wrapping row, `run` → `bg-hd-green`, else `bg-hd-muted/50`.

`DashboardLive`:

- `assign(:phone_services, [])` in mount and on server switch (with `host_sample: nil`).
- `server_spec(server, resources)`: Termux + resources totals → `{model} · {n} núcleos · {gb mem} GB · {gb disk} GB · {region}`. Termux without sample → núcleos + ficha ram/disk labels. Else today's `vCPU` path.
- `arm_termux` / `apply_termux_live` assign `:phone_services` from `sample.services`, or `Termux.parse_services(server.device_status["services"])` when empty. SSH fail leaves assigns.
- `render/1`: if `Server.termux?(@insights.server)` render `<.panel>` and skip `#fleet-stats` + `#server-charts`.

Keep `dashboard_live.ex` under 500 lines.

- [ ] **Step 4: GREEN**

```
mix test test/cleat_deploy_web/live/dashboard_live_test.exs test/cleat_deploy/servers/termux_test.exs
```

- [ ] **Step 5: Commit** `feat(panel): Termux dashboard as a phone panel`

---

### Task 3: Format and precommit

- [ ] `mix format`
- [ ] `mix precommit` — 0 failures
- [ ] Confirm `dashboard_live.ex` line count < 500
- [ ] Commit format only if it dirties files

---

## Out of scope

24h store, `waha.server_id`, battery on dashboard, writing `disk_gb`, ADB, PR2, hiding tx11.
