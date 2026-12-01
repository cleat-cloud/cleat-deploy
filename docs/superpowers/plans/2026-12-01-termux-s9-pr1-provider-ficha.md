# Termux S9 PR1 (provider + ficha) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Register the Galaxy S9+ as a Cleat `provider=termux` server behind a localhost reverse-SSH hop and show a device ficha. WAHA stays on the CX43.

**Architecture:** Panel SSH uses `ssh_port` (22022) to `host_ip` `127.0.0.1`. `edge_server_id` points at `gestaobem-cx43`. Cloud inventory/resize/power skip Termux. Ficha refresh runs `~/cleat/host-status.sh` over that hop and stores extras in `device_status`.

**Tech Stack:** Phoenix 1.8, Ecto, LiveView, ExUnit, Mox. Repo: `gestaobem/cleat/cleat-web`. Tests: `mix test path/to/test.exs`. Finish with `mix precommit`.

**Spec:** `docs/superpowers/specs/2026-12-01-termux-s9-server-design.md` (PR1 only). PR2 (`sv` deploy) and PR3 (WAHA cutover) are later plans.

**Cwd:** `/Users/matheuspuppe/Desktop/Projetos/gestaobem/cleat/cleat-web`

---

## File map

| File | Role |
| --- | --- |
| `priv/repo/migrations/*_add_termux_fields_to_servers.exs` | `ssh_port`, `edge_server_id`, `device_status` |
| `lib/cleat_deploy/servers/server.ex` | schema, changeset, `termux?/1`, `hop_address/1` |
| `lib/cleat_deploy/servers.ex` | create validation for edge, `sync_specs` dispatch |
| `lib/cleat_deploy/servers/termux.ex` | `parse_ficha/1`, `sync_ficha/2` |
| `lib/cleat_deploy/deploy/ssh/session.ex` | `-p` / scp `-P` |
| `lib/cleat_deploy/deploy/ssh.ex` | pass server into session helpers; `run_on_server/2` |
| `lib/cleat_deploy/cloud.ex` | skip termux in inventory/specs/resize/power |
| `lib/cleat_deploy_web/api/serializer.ex` | `ssh_port`, `edge_server_id` |
| `lib/cleat_deploy_web/api/contract.ex` | same keys |
| `priv/api_contract.json` | same keys |
| `../cleat-cli/test/fixtures/api_contract.json` | vendored copy |
| `lib/cleat_deploy_web/live/server_live/index.ex` | edge_servers assign |
| `lib/cleat_deploy_web/live/server_live/index/form.ex` | Termux register fields |
| `lib/cleat_deploy_web/live/server_live/index/helpers.ex` | termux defaults |
| `lib/cleat_deploy_web/live/server_live/index/directory.ex` | Hop footer |
| `lib/cleat_deploy_web/live/server_live/show.ex` | device tiles, hide resize |
| `priv/termux/host-status.sh` | script copied to the phone |
| `docs/termux-s9-hop.md` | cadeado + autossh runbook |

Do not edit the other dirty files already in the tree (`provisioning.ex`, `seeds.ex`, `release.ex`, …).

---

### Task 1: Migration

**Files:**
- Create: `priv/repo/migrations/YYYYMMDDHHMMSS_add_termux_fields_to_servers.exs` (timestamp from `mix ecto.gen.migration`)
- Modify: `lib/cleat_deploy/servers/server.ex` (schema fields only so the app compiles)

- [ ] **Step 1: Generate the migration**

```bash
mix ecto.gen.migration add_termux_fields_to_servers
```

Replace the generated `change/0` with:

```elixir
def change do
  alter table(:servers) do
    add :ssh_port, :integer, null: false, default: 22
    add :edge_server_id, references(:servers, on_delete: :restrict)
    add :device_status, :map
  end
end
```

`device_status` holds ficha extras the existing columns cannot store (battery, stay_on, Knox, sshd, services, wlan, android, hardware). Spec PR1 listed those tiles; this is the column.

- [ ] **Step 2: Add schema fields (no changeset rules yet)**

In `lib/cleat_deploy/servers/server.ex` schema, after `deploy_mode`:

```elixir
field :ssh_port, :integer, default: 22
field :device_status, :map
belongs_to :edge_server, __MODULE__
```

Add `:ssh_port`, `:device_status`, `:edge_server_id` to `cast/2`.

- [ ] **Step 3: Migrate and run the existing server tests**

```bash
mix test test/cleat_deploy/servers_test.exs test/cleat_deploy/cloud_test.exs
```

Expected: PASS (default 22, nullable edge, existing providers unchanged).

- [ ] **Step 4: Commit**

```bash
git add priv/repo/migrations/*_add_termux_fields_to_servers.exs lib/cleat_deploy/servers/server.ex
git commit -m "feat(servers): add ssh_port, edge_server_id, device_status"
```

---

### Task 2: Termux changeset

**Files:**
- Modify: `lib/cleat_deploy/servers/server.ex`
- Modify: `lib/cleat_deploy/servers.ex`
- Test: `test/cleat_deploy/servers_test.exs`

- [ ] **Step 1: Write the failing tests**

Append inside `describe "create_server/2"` in `test/cleat_deploy/servers_test.exs`:

```elixir
test "accepts a termux provider with an edge server", %{scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-cx43-edge",
      provider: "hetzner",
      region: "fsn1",
      host_ip: "203.0.113.40"
    })

  attrs = %{
    name: "gestaobem-s9",
    host_ip: "127.0.0.1",
    ssh_user: "u0_a255",
    region: "puppe",
    provider: "termux",
    ssh_port: 22022,
    deploy_mode: "dedicated",
    edge_server_id: edge.id
  }

  assert {:ok, server} = Servers.create_server(scope, attrs)
  assert server.provider == "termux"
  assert server.ssh_port == 22022
  assert server.edge_server_id == edge.id
  assert server.deploy_mode == "dedicated"
  assert Servers.Server.termux?(server)
  assert Servers.Server.hop_address(server) == "127.0.0.1:22022"
end

test "rejects termux without an edge server", %{scope: scope} do
  attrs = %{
    name: "s9-no-edge",
    host_ip: "127.0.0.1",
    ssh_user: "u0_a255",
    region: "puppe",
    provider: "termux",
    deploy_mode: "dedicated"
  }

  assert {:error, changeset} = Servers.create_server(scope, attrs)
  assert "can't be blank" in errors_on(changeset).edge_server_id
end

test "rejects termux whose edge is another termux box", %{scope: scope} do
  hetzner =
    TenancyFixtures.server_fixture(scope, %{
      name: "real-edge",
      provider: "hetzner",
      region: "fsn1"
    })

  phone =
    TenancyFixtures.server_fixture(scope, %{
      name: "phone-one",
      provider: "termux",
      host_ip: "127.0.0.1",
      ssh_user: "u0_a255",
      region: "puppe",
      deploy_mode: "dedicated",
      ssh_port: 22022,
      edge_server_id: hetzner.id
    })

  attrs = %{
    name: "phone-two",
    host_ip: "127.0.0.1",
    ssh_user: "u0_a255",
    region: "puppe",
    provider: "termux",
    deploy_mode: "dedicated",
    ssh_port: 22023,
    edge_server_id: phone.id
  }

  assert {:error, changeset} = Servers.create_server(scope, attrs)
  assert "must be a Hetzner or Lightsail server" in errors_on(changeset).edge_server_id
end

test "rejects termux on shared deploy_mode", %{scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "shared-edge",
      provider: "hetzner",
      region: "fsn1"
    })

  attrs = %{
    name: "s9-shared",
    host_ip: "127.0.0.1",
    ssh_user: "u0_a255",
    region: "puppe",
    provider: "termux",
    deploy_mode: "shared",
    ssh_port: 22022,
    edge_server_id: edge.id
  }

  assert {:error, changeset} = Servers.create_server(scope, attrs)
  assert "is invalid" in errors_on(changeset).deploy_mode
end

test "rejects ssh_port outside 1..65535", %{scope: scope} do
  attrs = %{
    name: "bad-port",
    host_ip: "10.0.0.9",
    ssh_user: "ubuntu",
    region: "fsn1",
    ssh_port: 0
  }

  assert {:error, changeset} = Servers.create_server(scope, attrs)
  assert "must be greater than or equal to 1" in errors_on(changeset).ssh_port
end
```

The second termux fixture in "edge is another termux" needs Task 2 implementation before it can insert. Write that test after the happy-path test will pass; keep it in this task.

- [ ] **Step 2: Run tests to verify they fail**

```bash
mix test test/cleat_deploy/servers_test.exs
```

Expected: FAIL — `provider` "is invalid" for termux; `termux?/1` UndefinedFunctionError.

- [ ] **Step 3: Implement changeset + helpers + edge check**

`lib/cleat_deploy/servers/server.ex`:

- `validate_inclusion(:provider, ["lightsail", "hetzner", "termux"])`
- `validate_number(:ssh_port, greater_than_or_equal_to: 1, less_than_or_equal_to: 65535)`
- After the existing validations, pipe `maybe_require_termux/1`:

```elixir
def termux?(%__MODULE__{provider: "termux"}), do: true
def termux?(_), do: false

def hop_address(%__MODULE__{host_ip: ip, ssh_port: port})
    when is_binary(ip) and is_integer(port),
    do: "#{ip}:#{port}"

def hop_address(%__MODULE__{host_ip: ip}), do: ip

defp maybe_require_termux(changeset) do
  if get_field(changeset, :provider) == "termux" do
    changeset
    |> validate_required([:edge_server_id])
    |> validate_inclusion(:deploy_mode, ["dedicated"])
  else
    changeset
  end
end
```

`lib/cleat_deploy/servers.ex` `create_server/2` — after `Server.changeset(attrs)`, before `Repo.insert()`:

```elixir
|> validate_termux_edge()
```

```elixir
defp validate_termux_edge(changeset) do
  if Ecto.Changeset.get_field(changeset, :provider) == "termux" do
    tenant_id = Ecto.Changeset.get_field(changeset, :tenant_id)
    edge_id = Ecto.Changeset.get_field(changeset, :edge_server_id)

    cond do
      is_nil(edge_id) ->
        changeset

      true ->
        case Repo.get_by(Server, id: edge_id, tenant_id: tenant_id) do
          %Server{provider: provider} when provider in ["hetzner", "lightsail"] ->
            changeset

          %Server{} ->
            Ecto.Changeset.add_error(
              changeset,
              :edge_server_id,
              "must be a Hetzner or Lightsail server"
            )

          nil ->
            Ecto.Changeset.add_error(changeset, :edge_server_id, "is invalid")
        end
    end
  else
    changeset
  end
end
```

Update the `@moduledoc` of `CleatDeploy.Servers` to "Lightsail, Hetzner, and Termux deploy targets."

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy/servers_test.exs
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy/servers/server.ex lib/cleat_deploy/servers.ex test/cleat_deploy/servers_test.exs
git commit -m "feat(servers): accept provider termux with an edge VM"
```

---

### Task 3: SSH `-p` / scp `-P`

**Files:**
- Modify: `lib/cleat_deploy/deploy/ssh/session.ex`
- Modify: `lib/cleat_deploy/deploy/ssh.ex`
- Test: `test/cleat_deploy/deploy/ssh/session_test.exs`

- [ ] **Step 1: Write the failing test**

Create `test/cleat_deploy/deploy/ssh/session_test.exs`:

```elixir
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
```

- [ ] **Step 2: Run test to verify it fails**

```bash
mix test test/cleat_deploy/deploy/ssh/session_test.exs
```

Expected: FAIL — `log_ssh_base/3` UndefinedFunctionError (current arity is 2).

- [ ] **Step 3: Implement**

Replace the three builders in `lib/cleat_deploy/deploy/ssh/session.ex`:

```elixir
def log_ssh_base(key_path, target, server \\ %{}) do
  ssh_port_args(server) ++
    [
      "-i",
      key_path,
      "-o",
      "StrictHostKeyChecking=accept-new",
      "-o",
      "BatchMode=yes",
      "-o",
      "ConnectTimeout=8",
      target
    ]
end

def ssh_base(key_path, target, server \\ %{}) do
  ssh_port_args(server) ++
    [
      "-i",
      key_path,
      "-o",
      "StrictHostKeyChecking=accept-new",
      "-o",
      "BatchMode=yes",
      "-o",
      "ServerAliveInterval=30",
      "-o",
      "ServerAliveCountMax=120",
      target
    ]
end

def scp_base(key_path, server \\ %{}) do
  scp_port_args(server) ++
    [
      "-i",
      key_path,
      "-o",
      "StrictHostKeyChecking=accept-new",
      "-o",
      "BatchMode=yes",
      "-o",
      "ServerAliveInterval=30",
      "-o",
      "ServerAliveCountMax=120"
    ]
end

defp ssh_port_args(%{ssh_port: port}) when is_integer(port) and port != 22,
  do: ["-p", Integer.to_string(port)]

defp ssh_port_args(_), do: []

defp scp_port_args(%{ssh_port: port}) when is_integer(port) and port != 22,
  do: ["-P", Integer.to_string(port)]

defp scp_port_args(_), do: []
```

In `lib/cleat_deploy/deploy/ssh.ex`:

1. `run/3` (~line 49) — `Session.log_ssh_base(key_path, target, server)`
2. `scp/4` (~line 180) becomes `scp(local, remote, key_path, target, server)`:

```elixir
defp scp(local, remote, key_path, target, server) do
  case cmd("scp", Session.scp_base(key_path, server) ++ [local, "#{target}:#{remote}"]) do
    {:ok, output} -> {:ok, output}
    {:error, output} -> {:error, "scp failed:\n#{output}"}
  end
end
```

Call sites: ~line 160 (`scp(tarball, remote_tar, key_path, target, server)`) and ~line 212 (`scp(artifact, remote_tar, key_path, target, server)`).

3. `run_remote_script/5` (~line 250) takes `server`:

```elixir
defp run_remote_script(script, key_path, target, server, label, _sha) do
  args = Session.ssh_base(key_path, target, server) ++ ["bash", "-s"]

  case Session.run_with_stdin("ssh", args, script) do
    {:ok, output} -> {:ok, output}
    {:error, output} -> {:error, "#{label} failed:\n#{output}"}
  end
end
```

Call sites: ~line 190 (`"remote build"`) and ~line 215 (`"remote publish"`). Pass `server` in both.

4. Delete the `defp ssh_base/2`, `defp scp_base/1`, `defp log_ssh_base/2` wrappers at the bottom of `ssh.ex` once every call uses `Session.*` with `server`.

5. Add `run_on_server/2` (no app, uses `server.host_ip`):

```elixir
def run_on_server(server, argv) when is_list(argv) do
  with :ok <- ensure_commands(["ssh"]),
       {:ok, key_path} <- write_temp_key(server) do
    try do
      target = "#{server.ssh_user}@#{server.host_ip}"
      args = log_ssh_base(key_path, target, server) ++ [command(argv)]
      cmd("ssh", args)
    after
      File.rm(key_path)
    end
  end
end
```

Keep the `defp ssh_base/2`, `defp scp_base/1`, `defp log_ssh_base/2` wrappers in `ssh.ex` or delete them and call `Session.*` with `server` at each site. Prefer calling `Session` directly so the port cannot be dropped.

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy/deploy/ssh/session_test.exs
```

Expected: PASS. Then `mix test test/cleat_deploy/deploy/` if that directory has more tests, to catch arity mistakes.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy/deploy/ssh/session.ex lib/cleat_deploy/deploy/ssh.ex test/cleat_deploy/deploy/ssh/session_test.exs
git commit -m "feat(ssh): pass ssh_port as -p / scp -P"
```

---

### Task 4: Cloud skips Termux

**Files:**
- Modify: `lib/cleat_deploy/cloud.ex`
- Test: `test/cleat_deploy/cloud_test.exs`

- [ ] **Step 1: Write the failing test**

In `test/cleat_deploy/cloud_test.exs`, add (reuse the existing `spec/1` helper). The termux row must not appear in `missing` even when Hetzner/Lightsail inventories are empty. Create the Hetzner edge first so the termux fixture is valid:

```elixir
test "sync_inventory leaves termux servers out of missing/updated", %{scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "cx43-for-termux",
      provider: "hetzner",
      aws_instance_name: "cx43-for-termux",
      host_ip: "10.0.0.9",
      region: "fsn1"
    })

  phone =
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-s9",
      provider: "termux",
      host_ip: "127.0.0.1",
      ssh_user: "u0_a255",
      region: "puppe",
      deploy_mode: "dedicated",
      ssh_port: 22022,
      edge_server_id: edge.id,
      instance_status: "running"
    })

  expect(LightsailMock, :list_instances, fn "us-east-1" -> {:ok, []} end)
  expect(HetznerMock, :list_instances, fn "fsn1" -> {:ok, []} end)

  result = Cloud.sync_inventory([edge, phone])

  assert Enum.map(result.missing, & &1.id) == [edge.id]
  refute Enum.any?(result.missing, &(&1.id == phone.id))
  refute Enum.any?(result.updated, &(&1.id == phone.id))
  assert Servers.get_server!(scope, phone.id).instance_status == "running"
end

test "sync_specs on termux does not call Hetzner or Lightsail", %{scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "cx43-specs-edge",
      provider: "hetzner",
      region: "fsn1"
    })

  phone =
    TenancyFixtures.server_fixture(scope, %{
      name: "s9-specs",
      provider: "termux",
      host_ip: "127.0.0.1",
      ssh_user: "u0_a255",
      region: "puppe",
      deploy_mode: "dedicated",
      ssh_port: 22022,
      edge_server_id: edge.id
    })

  assert {:error, :unsupported_provider} = Cloud.sync_specs(phone)
end
```

Alias `CleatDeploy.Servers` at the top of the test module if missing.

- [ ] **Step 2: Run test to verify it fails**

```bash
mix test test/cleat_deploy/cloud_test.exs
```

Expected: FAIL — 127.0.0.1 is not in the CGNAT private range, so the phone is marked `missing`. `sync_specs` tries Lightsail/Hetzner.

- [ ] **Step 3: Implement**

In `lib/cleat_deploy/cloud.ex`:

`sync_specs/1` — first clause:

```elixir
def sync_specs(%Server{provider: "termux"}), do: {:error, :unsupported_provider}
```

`list_resize_options/1` — first clause: `def list_resize_options(%Server{provider: "termux"}), do: []`

`resize_bundle/2` — first clause: `def resize_bundle(%Server{provider: "termux"}, _), do: {:error, :unsupported_provider}`

`power/2` — first clause: `def power(%Server{provider: "termux"}, _), do: {:error, :unsupported_provider}`

In `reconcile_registered/3`, add a cond clause **before** `private_network?`:

```elixir
server.provider == "termux" ->
  {updated, missing, private, errors}
```

`provider_label/1`:

```elixir
def provider_label("termux"), do: "Termux"
def provider_label("hetzner"), do: "Hetzner Cloud"
def provider_label(_), do: "AWS Lightsail"
```

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy/cloud_test.exs
```

Expected: PASS (including the existing Lightsail/Hetzner inventory test).

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy/cloud.ex test/cleat_deploy/cloud_test.exs
git commit -m "fix(cloud): skip Termux in inventory, specs, resize, power"
```

---

### Task 5: `parse_ficha/1`

**Files:**
- Create: `lib/cleat_deploy/servers/termux.ex`
- Test: `test/cleat_deploy/servers/termux_test.exs`

- [ ] **Step 1: Write the failing test**

Create `test/cleat_deploy/servers/termux_test.exs`:

```elixir
defmodule CleatDeploy.Servers.TermuxTest do
  use ExUnit.Case, async: true

  alias CleatDeploy.Servers.Termux

  @payload %{
    "model" => "SM-G9650",
    "android" => "10",
    "hardware" => "qcom",
    "cpu_count" => 8,
    "knox_locked" => true,
    "ram_mb" => 5724,
    "disk_free_gb" => 102,
    "battery_pct" => 100,
    "battery_status" => "Charging",
    "stay_on" => "7",
    "sshd" => "run",
    "services" => [%{"name" => "sshd", "state" => "run"}],
    "wlan_ipv4" => "192.168.15.4"
  }

  test "parse_ficha maps JSON onto server attrs" do
    assert {:ok, attrs} = Termux.parse_ficha(Jason.encode!(@payload))
    assert attrs.bundle_name == "SM-G9650"
    assert attrs.cpu_count == 8
    assert attrs.ram_mb == 5724
    assert attrs.disk_gb == 102
    assert attrs.blueprint_name == "Android 10"
    assert attrs.instance_status == "running"
    assert attrs.device_status["battery_pct"] == 100
    assert attrs.device_status["stay_on"] == "7"
    assert attrs.device_status["knox_locked"] == true
    assert attrs.device_status["sshd"] == "run"
    assert attrs.device_status["wlan_ipv4"] == "192.168.15.4"
    assert attrs.device_status["hardware"] == "qcom"
    assert attrs.device_status["android"] == "10"
    assert attrs.device_status["services"] == [%{"name" => "sshd", "state" => "run"}]
  end

  test "parse_ficha omits stay_on when the phone skipped it" do
    json = @payload |> Map.delete("stay_on") |> Jason.encode!()
    assert {:ok, attrs} = Termux.parse_ficha(json)
    refute Map.has_key?(attrs.device_status, "stay_on")
  end

  test "parse_ficha rejects invalid JSON" do
    assert {:error, :invalid_ficha} = Termux.parse_ficha("nope")
  end

  test "parse_ficha rejects a payload without model" do
    json = @payload |> Map.delete("model") |> Jason.encode!()
    assert {:error, :invalid_ficha} = Termux.parse_ficha(json)
  end
end
```

- [ ] **Step 2: Run test to verify it fails**

```bash
mix test test/cleat_deploy/servers/termux_test.exs
```

Expected: FAIL — module `CleatDeploy.Servers.Termux` is missing.

- [ ] **Step 3: Implement**

Create `lib/cleat_deploy/servers/termux.ex`:

```elixir
defmodule CleatDeploy.Servers.Termux do
  @moduledoc false

  @required ~w(model cpu_count ram_mb disk_free_gb android)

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
    |> Map.take(~w(android hardware knox_locked battery_pct battery_status stay_on sshd services wlan_ipv4))
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end
end
```

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy/servers/termux_test.exs
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy/servers/termux.ex test/cleat_deploy/servers/termux_test.exs
git commit -m "feat(servers): parse Termux host-status JSON"
```

---

### Task 6: `sync_ficha/2` and `Servers.sync_specs/1` dispatch

**Files:**
- Modify: `lib/cleat_deploy/servers/termux.ex`
- Modify: `lib/cleat_deploy/servers.ex`
- Modify: `lib/cleat_deploy_web/live/server_live/show.ex` (flash copy)
- Test: `test/cleat_deploy/servers_test.exs`

- [ ] **Step 1: Write the failing tests**

In `test/cleat_deploy/servers_test.exs` add a new describe:

```elixir
describe "sync_specs/2 termux" do
  test "writes ficha attrs from the SSH runner", %{scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-ficha-edge",
        provider: "hetzner",
        region: "fsn1"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "s9-ficha",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id
      })

    json =
      Jason.encode!(%{
        "model" => "SM-G9650",
        "android" => "10",
        "hardware" => "qcom",
        "cpu_count" => 8,
        "knox_locked" => true,
        "ram_mb" => 5724,
        "disk_free_gb" => 102,
        "battery_pct" => 100,
        "battery_status" => "Charging",
        "stay_on" => "7",
        "sshd" => "run",
        "services" => [%{"name" => "sshd", "state" => "run"}],
        "wlan_ipv4" => "192.168.15.4"
      })

    runner = fn server, argv ->
      assert server.id == phone.id
      assert argv == ["bash", "-lc", "~/cleat/host-status.sh"]
      {:ok, json}
    end

    assert {:ok, updated} = Servers.sync_specs(scope, phone, runner)
    assert updated.bundle_name == "SM-G9650"
    assert updated.cpu_count == 8
    assert updated.ram_mb == 5724
    assert updated.disk_gb == 102
    assert updated.instance_status == "running"
    assert updated.device_status["battery_pct"] == 100
    assert updated.specs_synced_at
  end

  test "marks unreachable when SSH fails", %{scope: scope} do
    edge =
      TenancyFixtures.server_fixture(scope, %{
        name: "cx43-down-edge",
        provider: "hetzner",
        region: "fsn1"
      })

    phone =
      TenancyFixtures.server_fixture(scope, %{
        name: "s9-down",
        provider: "termux",
        host_ip: "127.0.0.1",
        ssh_user: "u0_a255",
        region: "puppe",
        deploy_mode: "dedicated",
        ssh_port: 22022,
        edge_server_id: edge.id,
        bundle_name: "SM-G9650",
        instance_status: "running"
      })

    runner = fn _server, _argv -> {:error, "Connection timed out"} end

    assert {:error, :unreachable} = Servers.sync_specs(scope, phone, runner)
    reloaded = Servers.get_server!(scope, phone.id)
    assert reloaded.instance_status == "unreachable"
    assert reloaded.bundle_name == "SM-G9650"
  end
end
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
mix test test/cleat_deploy/servers_test.exs
```

Expected: FAIL — `sync_specs/3` UndefinedFunctionError.

- [ ] **Step 3: Implement**

`lib/cleat_deploy/servers/termux.ex` add (keep `parse_ficha`):

```elixir
alias CleatDeploy.Deploy.Ssh
alias CleatDeploy.Repo
alias CleatDeploy.Servers.Server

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
```

`lib/cleat_deploy/servers.ex` — keep 2-arity (`Servers.sync_specs(scope, server)` is used by `show.ex`, `api/server_controller.ex`, and `test/cleat_deploy/servers_specs_test.exs`). Add 3-arity for the injected runner. Replace the body of the authorized 2-arity so it dispatches Termux vs cloud:

```elixir
def sync_specs(%Scope{tenant: tenant} = scope, %Server{tenant_id: tenant_id} = server)
    when tenant_id == tenant.id do
  sync_specs(scope, server, &CleatDeploy.Deploy.Ssh.run_on_server/2)
end

def sync_specs(%Scope{}, %Server{}), do: {:error, :unauthorized}

def sync_specs(%Scope{tenant: tenant} = scope, %Server{tenant_id: tenant_id} = server, runner)
    when tenant_id == tenant.id do
  with :ok <- authorize_write(scope) do
    if Server.termux?(server) do
      CleatDeploy.Servers.Termux.sync_ficha(server, runner)
    else
      Cloud.sync_specs(server)
    end
  end
end

def sync_specs(%Scope{}, %Server{}, _runner), do: {:error, :unauthorized}

def sync_specs(%Server{} = server), do: Cloud.sync_specs(server)
```

The 1-arity stays for any internal cloud-only caller. `servers_specs_test.exs` keeps calling 2-arity and must still pass.

LiveView `handle_event("sync_specs")` in `show.ex`: add clauses for `{:error, :unreachable}` flash `"Could not reach the Termux hop"` and `{:error, :invalid_ficha}` flash `"Termux host-status.sh returned invalid JSON"`. Keep the existing missing-instance flash for cloud VMs.

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy/servers_test.exs test/cleat_deploy/servers_specs_test.exs test/cleat_deploy_web/live/server_live_show_test.exs
```

Expected: PASS. Lightsail `sync_specs/2` tests still use Mox on `LightsailMock`.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy/servers/termux.ex lib/cleat_deploy/servers.ex lib/cleat_deploy_web/live/server_live/show.ex test/cleat_deploy/servers_test.exs
git commit -m "feat(servers): refresh Termux ficha over SSH"
```

---

### Task 7: API contract

**Files:**
- Modify: `lib/cleat_deploy_web/api/contract.ex`
- Modify: `lib/cleat_deploy_web/api/serializer.ex`
- Modify: `priv/api_contract.json`
- Modify: `../cleat-cli/test/fixtures/api_contract.json` (copy)
- Test: `test/cleat_deploy_web/api/contract_test.exs` (already asserts keys)

- [ ] **Step 1: Write the failing expectation**

In `lib/cleat_deploy_web/api/contract.ex` the `"server"` list is the source of truth. Add `ssh_port` and `edge_server_id` after `ssh_user`. Run:

```bash
mix test test/cleat_deploy_web/api/contract_test.exs
```

This step is the test: it will fail until serializer + JSON match.

- [ ] **Step 2: Confirm failure**

Expected: FAIL — `priv/api_contract.json` ≠ Contract, and/or serializer keys ≠ contract.

- [ ] **Step 3: Implement**

`contract.ex` `"server"`:

```elixir
"server" => ~w(
  id name host_ip ssh_user ssh_port region provider deploy_mode instance_status
  bundle_id bundle_name cpu_count ram_mb disk_gb monthly_price_usd
  specs_synced_at edge_server_id inserted_at
),
```

`serializer.ex` `server/1` add:

```elixir
ssh_port: server.ssh_port,
edge_server_id: server.edge_server_id,
```

Update `priv/api_contract.json` `"server"` array to the same keys in the same order as `Contract`.

```bash
cp priv/api_contract.json ../cleat-cli/test/fixtures/api_contract.json
```

CLI `@used` does not need `ssh_port`; extra keys are allowed.

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy_web/api/contract_test.exs
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy_web/api/contract.ex lib/cleat_deploy_web/api/serializer.ex priv/api_contract.json ../cleat-cli/test/fixtures/api_contract.json
git commit -m "feat(api): expose ssh_port and edge_server_id on servers"
```

The CLI fixture lives in a sibling git repo (`cleat-cli`). If that repo is separate, commit it there in the same task with `git -C ../cleat-cli add test/fixtures/api_contract.json && git -C ../cleat-cli commit -m "chore: refresh api_contract fixture for ssh_port"`. If `cleat-cli` is not a repo, skip that commit and still copy the file.

---

### Task 8: Register form

**Files:**
- Modify: `lib/cleat_deploy_web/live/server_live/index.ex`
- Modify: `lib/cleat_deploy_web/live/server_live/index/form.ex`
- Modify: `lib/cleat_deploy_web/live/server_live/index/helpers.ex`
- Test: `test/cleat_deploy_web/live/server_live_test.exs`

- [ ] **Step 1: Write the failing test**

In `test/cleat_deploy_web/live/server_live_test.exs` add:

```elixir
test "registers a termux server against an edge VM", %{conn: conn, scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-cx43",
      provider: "hetzner",
      region: "fsn1",
      host_ip: "203.0.113.9"
    })

  {:ok, view, _html} = live(conn, ~p"/servers/new")

  view
  |> element("#form-mode-register")
  |> render_click()

  assert has_element?(view, "#server-form")
  assert has_element?(view, "#server_provider")

  assert view
         |> form("#server-form",
           server: %{
             name: "gestaobem-s9",
             host_ip: "127.0.0.1",
             provider: "termux",
             ssh_user: "u0_a255",
             region: "puppe",
             ssh_port: "22022",
             edge_server_id: "#{edge.id}"
           }
         )
         |> render_submit()

  assert_redirect(view, ~p"/servers")

  [phone] =
    scope
    |> Servers.list_servers()
    |> Enum.filter(&(&1.name == "gestaobem-s9"))

  assert phone.provider == "termux"
  assert phone.ssh_port == 22022
  assert phone.edge_server_id == edge.id
  assert phone.deploy_mode == "dedicated"
end
```

The existing "registers an existing server" test must keep passing (Lightsail/Hetzner defaults).

- [ ] **Step 2: Run test to verify it fails**

```bash
mix test test/cleat_deploy_web/live/server_live_test.exs
```

Expected: FAIL — provider select has no Termux; `ssh_port` / `edge_server_id` inputs missing.

- [ ] **Step 3: Implement**

`helpers.ex`:

```elixir
def apply_provider_defaults(%{"provider" => "termux"} = params) do
  params
  |> put_if_blank_or("ssh_user", "u0_a255", ["", nil])
  |> put_if_blank_or("region", "puppe", ["", "us-east-1", nil])
  |> put_if_blank_or("ssh_port", "22022", ["", nil])
  |> Map.put("deploy_mode", "dedicated")
end
```

Keep the existing hetzner clause and the catch-all.

`index.ex` `mount/3` and `sync_cloud` already load servers. Assign:

```elixir
|> assign(:edge_servers, edge_servers(scope))
```

```elixir
defp edge_servers(scope) do
  scope
  |> Servers.list_servers()
  |> Enum.filter(&(&1.provider in ["hetzner", "lightsail"]))
end
```

Refresh `:edge_servers` after register/delete.

`form.ex` `register_form/1` — add Termux to the provider options:

```elixir
options={[
  {"Hetzner Cloud", "hetzner"},
  {"AWS Lightsail", "lightsail"},
  {"Termux", "termux"}
]}
```

Add inputs (the form already uses `<.input field={@form[:...]}>`):

```elixir
<.input field={@form[:ssh_port]} type="number" label="SSH port" />
<.input
  field={@form[:edge_server_id]}
  type="select"
  label="Edge server (Caddy / hop)"
  prompt="Select the Ubuntu box that terminates TLS"
  options={Enum.map(@edge_servers, &{&1.name, &1.id})}
/>
```

The LiveView template that calls `<.register_form>` must pass `edge_servers={@edge_servers}`. Find the call in `index.ex` `render/1` and add the assign. Hide `aws_instance_name` when `@form[:provider].value == "termux"` with `:if`. Deploy mode select stays but helpers force dedicated on submit.

Give the register form `id="server-form"` (already present per the existing test).

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy_web/live/server_live_test.exs
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy_web/live/server_live/index.ex lib/cleat_deploy_web/live/server_live/index/form.ex lib/cleat_deploy_web/live/server_live/index/helpers.ex test/cleat_deploy_web/live/server_live_test.exs
git commit -m "feat(panel): register a Termux server against an edge VM"
```

---

### Task 9: Directory card Hop

**Files:**
- Modify: `lib/cleat_deploy_web/live/server_live/index/directory.ex`
- Test: `test/cleat_deploy_web/live/server_live_test.exs`

- [ ] **Step 1: Write the failing test**

```elixir
test "termux card shows hop instead of static IP", %{conn: conn, scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "cx43-dir",
      provider: "hetzner",
      region: "fsn1",
      host_ip: "203.0.113.9"
    })

  TenancyFixtures.server_fixture(scope, %{
    name: "gestaobem-s9-dir",
    provider: "termux",
    host_ip: "127.0.0.1",
    ssh_user: "u0_a255",
    region: "puppe",
    deploy_mode: "dedicated",
    ssh_port: 22022,
    edge_server_id: edge.id,
    instance_status: "running"
  })

  {:ok, view, _html} = live(conn, ~p"/servers")

  assert has_element?(view, "#servers-list", "gestaobem-s9-dir")
  html = render(view)
  assert html =~ "Hop"
  assert html =~ "127.0.0.1:22022"
end
```

- [ ] **Step 2: Run test to verify it fails**

```bash
mix test test/cleat_deploy_web/live/server_live_test.exs
```

Expected: FAIL — footer still says `Static IP` and copies `127.0.0.1` without the port.

- [ ] **Step 3: Implement**

In `directory.ex`, replace the footer label/value for the copy row:

```elixir
<% hop? = CleatDeploy.Servers.Server.termux?(server) %>
<span class="text-xs text-hd-muted">{if(hop?, do: "Hop", else: "Static IP")}</span>
<span class="flex items-center gap-1.5 font-mono text-xs text-hd-secondary">
  {if(hop?, do: CleatDeploy.Servers.Server.hop_address(server), else: server.host_ip)}
  <button
    id={"copy-ip-#{server.id}"}
    type="button"
    phx-hook=".Copy"
    data-clipboard={if(hop?, do: CleatDeploy.Servers.Server.hop_address(server), else: server.host_ip)}
    class="text-hd-muted transition-colors hover:text-hd-text"
    aria-label={if(hop?, do: "Copy hop", else: "Copy IP")}
  >
```

Empty-state copy ("Hetzner Cloud or AWS Lightsail") can add "or a Termux hop" in the same file.

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy_web/live/server_live_test.exs
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy_web/live/server_live/index/directory.ex test/cleat_deploy_web/live/server_live_test.exs
git commit -m "feat(panel): show Termux hop on the server card"
```

---

### Task 10: Show ficha, hide resize

**Files:**
- Modify: `lib/cleat_deploy_web/live/server_live/show.ex`
- Test: `test/cleat_deploy_web/live/server_live_show_test.exs`

- [ ] **Step 1: Write the failing tests**

```elixir
test "termux ficha shows device telemetry and hides resize", %{conn: conn, scope: scope} do
  edge =
    TenancyFixtures.server_fixture(scope, %{
      name: "cx43-show",
      provider: "hetzner",
      region: "fsn1"
    })

  server =
    TenancyFixtures.server_fixture(scope, %{
      name: "gestaobem-s9-show",
      provider: "termux",
      host_ip: "127.0.0.1",
      ssh_user: "u0_a255",
      region: "puppe",
      deploy_mode: "dedicated",
      ssh_port: 22022,
      edge_server_id: edge.id,
      bundle_name: "SM-G9650",
      cpu_count: 8,
      ram_mb: 5724,
      disk_gb: 102,
      blueprint_name: "Android 10",
      instance_status: "running",
      device_status: %{
        "android" => "10",
        "hardware" => "qcom",
        "knox_locked" => true,
        "battery_pct" => 100,
        "battery_status" => "Charging",
        "stay_on" => "7",
        "sshd" => "run",
        "services" => [%{"name" => "sshd", "state" => "run"}],
        "wlan_ipv4" => "192.168.15.4"
      }
    })

  {:ok, view, html} = live(conn, ~p"/servers/#{server.id}")

  assert html =~ "gestaobem-s9-show"
  assert has_element?(view, "#server-device-telemetry")
  refute has_element?(view, "#resize-bundle-button")
  refute has_element?(view, "#resize-bundle-form")
  assert render(view) =~ "SM-G9650"
  assert render(view) =~ "100%"
  assert render(view) =~ "stay_on"
  assert render(view) =~ "127.0.0.1:22022"
end

test "hetzner show still has resize", %{conn: conn, scope: scope} do
  server =
    TenancyFixtures.server_fixture(scope, %{
      name: "cx43-resize-still",
      provider: "hetzner",
      region: "fsn1",
      aws_instance_name: "cx43-resize-still",
      bundle_id: "cx33",
      bundle_name: "CX33",
      cpu_count: 4,
      ram_mb: 8192,
      disk_gb: 80
    })

  {:ok, view, _html} = live(conn, ~p"/servers/#{server.id}")
  assert has_element?(view, "#resize-bundle-form")
  refute has_element?(view, "#server-device-telemetry")
end
```

The existing Lightsail resize test must keep passing.

- [ ] **Step 2: Run tests to verify they fail**

```bash
mix test test/cleat_deploy_web/live/server_live_show_test.exs
```

Expected: FAIL — no `#server-device-telemetry`; resize form still renders for termux.

- [ ] **Step 3: Implement**

In `show.ex` `render/1`:

Wrap the "Upgrade or downgrade plan" card:

```elixir
<div :if={not Server.termux?(@server)} class="paas-card space-y-4 p-5">
  ... existing resize form, keep ids #resize-bundle-form and #resize-bundle-button ...
</div>
```

Add a card **after** `#server-specs` (keep specs for RAM/disk/status):

```elixir
<div :if={Server.termux?(@server)} id="server-device-telemetry" class="paas-card p-5">
  <div class="grid gap-x-6 gap-y-5 sm:grid-cols-2 lg:grid-cols-4">
    <.info_tile label="Model" value={@server.bundle_name || "—"} mono />
    <.info_tile label="Android" value={get_in(@server.device_status || %{}, ["android"]) || "—"} />
    <.info_tile label="Hardware" value={get_in(@server.device_status || %{}, ["hardware"]) || "—"} />
    <.info_tile
      label="Battery"
      value={battery_value(@server.device_status)}
      sub={get_in(@server.device_status || %{}, ["battery_status"])}
    />
    <.info_tile label="stay_on" value={get_in(@server.device_status || %{}, ["stay_on"]) || "—"} mono />
    <.info_tile label="Knox" value={knox_value(@server.device_status)} />
    <.info_tile label="sshd" value={get_in(@server.device_status || %{}, ["sshd"]) || "—"} />
    <.info_tile label="Hop" value={Server.hop_address(@server)} mono />
    <.info_tile label="wlan" value={get_in(@server.device_status || %{}, ["wlan_ipv4"]) || "—"} mono />
    <.info_tile label="sv" value={sv_value(@server.device_status)} />
  </div>
</div>
```

Helpers in the same module:

```elixir
defp battery_value(%{"battery_pct" => pct}) when is_integer(pct), do: "#{pct}%"
defp battery_value(_), do: "—"

defp knox_value(%{"knox_locked" => true}), do: "locked"
defp knox_value(%{"knox_locked" => false}), do: "unlocked"
defp knox_value(_), do: "—"

defp sv_value(%{"services" => services}) when is_list(services) do
  Enum.map_join(services, ", ", fn
    %{"name" => name, "state" => state} -> "#{name}=#{state}"
    _ -> "?"
  end)
end

defp sv_value(_), do: "—"
```

`provider_label/1` in show.ex: add `defp provider_label(%Server{provider: "termux"}), do: "Termux"`.

Hide the Cost tile for termux (`:if={not Server.termux?(@server)}` on that `info_tile`) — spec ficha has no Hetzner price.

Refresh button label can stay "Refresh specs".

- [ ] **Step 4: Run tests**

```bash
mix test test/cleat_deploy_web/live/server_live_show_test.exs
```

Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add lib/cleat_deploy_web/live/server_live/show.ex test/cleat_deploy_web/live/server_live_show_test.exs
git commit -m "feat(panel): Termux device ficha without Hetzner resize"
```

---

### Task 11: host-status.sh + hop runbook

**Files:**
- Create: `priv/termux/host-status.sh`
- Create: `docs/termux-s9-hop.md`

No Elixir test. The JSON shape is already locked by Task 5. The script must print that object.

- [ ] **Step 1: Write `priv/termux/host-status.sh`**

```sh
#!/data/data/com.termux/files/usr/bin/sh
set -eu

model=$(getprop ro.product.model 2>/dev/null || echo unknown)
android=$(getprop ro.build.version.release 2>/dev/null || echo unknown)
hardware=$(getprop ro.hardware 2>/dev/null || echo unknown)
knox=$(getprop ro.boot.flash.locked 2>/dev/null || echo)
cpu_count=$(grep -c "^processor" /proc/cpuinfo || echo 0)
ram_kb=$(awk '/MemTotal:/ {print $2}' /proc/meminfo)
ram_mb=$((ram_kb / 1024))
disk_free_gb=$(df -P "$HOME" | awk 'NR==2 {printf "%d", $4/1024/1024}')
battery_pct=$(cat /sys/class/power_supply/battery/capacity 2>/dev/null || echo)
battery_status=$(cat /sys/class/power_supply/battery/status 2>/dev/null || echo)
stay_on=$(settings get global stay_on_while_plugged_in 2>/dev/null || echo)
wlan=$(ip -4 addr show wlan0 2>/dev/null | awk "/inet / {print \$2}" | cut -d/ -f1 | head -1)

sshd_state=down
if sv status sshd >/dev/null 2>&1; then
  sshd_state=$(sv status sshd 2>/dev/null | awk '{print $1}' | tr -d ':')
fi

services="["
first=1
for svc in $PREFIX/var/service/*; do
  [ -d "$svc" ] || continue
  name=$(basename "$svc")
  state=$(sv status "$name" 2>/dev/null | awk '{print $1}' | tr -d ':' || echo down)
  if [ "$first" -eq 1 ]; then first=0; else services="$services,"; fi
  services="$services{\"name\":\"$name\",\"state\":\"$state\"}"
done
services="$services]"

knox_json=null
[ "$knox" = "1" ] && knox_json=true
[ "$knox" = "0" ] && knox_json=false

stay_json=null
[ -n "$stay_on" ] && [ "$stay_on" != "null" ] && stay_json="\"$stay_on\""

bat_json=null
[ -n "$battery_pct" ] && bat_json="$battery_pct"

bat_st_json=null
[ -n "$battery_status" ] && bat_st_json="\"$battery_status\""

wlan_json=null
[ -n "$wlan" ] && wlan_json="\"$wlan\""

printf '{"model":"%s","android":"%s","hardware":"%s","cpu_count":%s,"knox_locked":%s,"ram_mb":%s,"disk_free_gb":%s,"battery_pct":%s,"battery_status":%s,"stay_on":%s,"sshd":"%s","services":%s,"wlan_ipv4":%s}\n' \
  "$model" "$android" "$hardware" "$cpu_count" "$knox_json" "$ram_mb" "$disk_free_gb" \
  "$bat_json" "$bat_st_json" "$stay_json" "$sshd_state" "$services" "$wlan_json"
```

JSON `null` fields are dropped by `device_status/1` via `is_nil`. `parse_ficha` still requires `model`, `cpu_count`, `ram_mb`, `disk_free_gb`, `android`.

- [ ] **Step 2: Write `docs/termux-s9-hop.md`** with this exact runbook (no secrets):

1. Termux: `pkg install openssh autossh termux-services`; `sv-enable sshd`.
2. `$PREFIX/etc/ssh/sshd_config`: `Port 8022`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PubkeyAuthentication yes`. `sv restart sshd`.
3. Install the **deploy** pubkey in `~/.ssh/authorized_keys` (the PEM stored on the Cleat server row).
4. Generate the **hop** key on the phone (`ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519 -N ""`).
5. On CX43 ubuntu `authorized_keys`, one line:

```
restrict,port-forwarding,permitlisten="127.0.0.1:*",no-pty,no-X11-forwarding,no-agent-forwarding ssh-ed25519 AAAA... cleat-s9-hop
```

6. CX43 `/etc/ssh/sshd_config`: `GatewayPorts no`, `AllowTcpForwarding yes`. Never `GatewayPorts yes`.
7. `mkdir -p $PREFIX/var/service/cleat-hop` with `run`:

```sh
#!/data/data/com.termux/files/usr/bin/sh
exec autossh -M 0 -N \
  -o ServerAliveInterval=30 -o ServerAliveCountMax=3 \
  -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=yes \
  -R 127.0.0.1:22022:localhost:8022 \
  ubuntu@167.233.201.9
```

`sv-enable cleat-hop`. Extra `-R` lines wait for PR2.

8. Copy `priv/termux/host-status.sh` to `~/cleat/host-status.sh` and `chmod +x`.
9. From CX43: `ssh -p 22022 -i deploy_key u0_a255@127.0.0.1 true`.
10. `ss -lntp | grep 22022` must show `127.0.0.1:22022` only.
11. Register in the panel: name `gestaobem-s9`, provider Termux, host `127.0.0.1`, port `22022`, user `u0_a255`, region `puppe`, edge `gestaobem-cx43`, paste deploy private key. Refresh ficha.

- [ ] **Step 3: Commit**

```bash
git add priv/termux/host-status.sh docs/termux-s9-hop.md
git commit -m "docs: Termux hop cadeado and host-status.sh"
```

---

### Task 12: `mix precommit`

- [ ] **Step 1: Run**

```bash
mix precommit
```

Expected: compile warnings-as-errors, format, credo, `test --exclude integration` all green.

- [ ] **Step 2: Fix any format/credo fallout from the files this plan touched. Do not "fix" unrelated dirty files.**

- [ ] **Step 3: Commit only if there is a format diff**

```bash
git add -u
git commit -m "style: format Termux server changes"
```

---

## Follow-up (not this plan)

- **PR2:** `sv` deploy adapter, `~/cleat/forwards`, compile on edge, Caddy on edge, Redis `sv` on the phone.
- **PR3:** freeze MCP, stop `node-waha`, rsync `/opt/waha/data`, `sv up waha`, Caddy still on `127.0.0.1:4050`.

---

## Spec coverage (PR1)

| Spec item | Task |
| --- | --- |
| `ssh_port`, `edge_server_id` | 1–2 |
| `provider=termux`, dedicated, register existing | 2, 8 |
| SSH `-p` / scp `-P` | 3 |
| Cloud skip termux | 4 |
| `host-status.sh` JSON + `sync_ficha` | 5–6, 11 |
| API `ssh_port`, `edge_server_id` | 7 |
| Directory Hop | 9 |
| Ficha tiles, no resize | 10 |
| Cadeado + autossh runbook | 11 |
| Tests listed in spec PR1 | 2–10 |
| `device_status` map | 1, 5, 10 (needed to persist battery/Knox/sv) |
