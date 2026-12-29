defmodule CleatDeploy.Deploy.Golang do
  @moduledoc false

  alias CleatDeploy.Apps.App
  alias CleatDeploy.Deploy.AppManifest
  alias CleatDeploy.Deploy.RuntimePackages
  alias CleatDeploy.Deploy.ServerProvision
  alias CleatDeploy.Deploy.Ssh.CpuLimit

  def remote_build_script(
        _server,
        %App{} = app,
        config,
        sha,
        remote_tar,
        %AppManifest{} = manifest,
        runtime \\ nil
      ) do
    runtime = runtime || RuntimePackages.resolve(app)
    binaries = binaries(manifest)
    worker_units = Enum.reject(binaries, &(&1 == "server"))

    build_cmds =
      Enum.map_join(binaries, "\n", fn bin ->
        source = source_package(bin)

        """
        log "Building #{bin} (#{source})"
        #{CpuLimit.wrap("go build -o bin/#{bin} #{source}")}
        """
      end)

    restart_cmds =
      wait_for_unit(config.systemd_unit, http_port: app.port) <>
        Enum.map_join(worker_units, "\n", fn bin ->
          wait_for_unit("#{config.systemd_unit}-#{bin}")
        end)

    """
    set -euo pipefail

    log() { printf '==> %s\\n' "$*"; }
    #{CpuLimit.snippet()}

    #{RuntimePackages.install_script(runtime)}

    if ! swapon --show | grep -q /swapfile; then
      sudo fallocate -l 4G /swapfile || true
      sudo chmod 600 /swapfile || true
      sudo mkswap /swapfile || true
      sudo swapon /swapfile || true
    fi

    export PATH="/usr/local/go/bin:$HOME/go/bin:$PATH"
    GO_VER="1.26.4"
    if ! command -v go >/dev/null 2>&1 || ! go version | grep -qE 'go1\\.(2[6-9]|[3-9][0-9])'; then
      log "Installing Go ${GO_VER}"
      sudo apt-get update
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates tar build-essential
      curl -fsSL "https://go.dev/dl/go${GO_VER}.linux-amd64.tar.gz" -o /tmp/go.tgz
      sudo rm -rf /usr/local/go
      sudo tar -C /usr/local -xzf /tmp/go.tgz
      export PATH="/usr/local/go/bin:$HOME/go/bin:$PATH"
    fi

    if [[ -f package.json ]] && ! command -v npm >/dev/null 2>&1; then
      log "Installing Node.js"
      curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs
    fi

    BUILD_DIR="$HOME/cleat_deploy_build_#{sha}"
    rm -rf "$BUILD_DIR"
    mkdir -p "$BUILD_DIR"
    trap 'rm -rf "$BUILD_DIR"; rm -f #{remote_tar}' EXIT
    tar -xzf #{remote_tar} -C "$BUILD_DIR"
    cd "$BUILD_DIR"

    if [[ -f package.json ]]; then
      log "Installing JS dependencies"
      npm ci || npm install
      if npm run | grep -q " build"; then
        log "Building frontend assets"
        #{CpuLimit.wrap("npm run build")}
      fi
    fi

    mkdir -p bin
    #{build_cmds}

    RELEASE_DIR="#{config.release_path}/releases/build"
    sudo mkdir -p "$RELEASE_DIR/bin" #{config.release_path}/data
    sudo rm -rf "${RELEASE_DIR:?}/bin"/*
    sudo cp -a bin/. "$RELEASE_DIR/bin/"
    if [[ -d web/static ]]; then
      sudo rm -rf "$RELEASE_DIR/web"
      sudo mkdir -p "$RELEASE_DIR/web"
      sudo cp -a web/static "$RELEASE_DIR/web/"
    fi
    sudo ln -sfn "$RELEASE_DIR" #{config.release_path}/current
    #{ServerProvision.prune_releases_script(config.release_path)}

    #{ServerProvision.provision_script(app, config, manifest)}
    #{CleatDeploy.Deploy.Addons.provision_script(app, config, manifest)}
    #{CleatDeploy.Deploy.Ssh.env_sync_script(app, config)}
    #{ServerProvision.release_command_script(app, config, manifest)}

    #{restart_cmds}
    #{ServerProvision.reload_caddy_script()}
    """
  end

  defp binaries(%AppManifest{binaries: bins}) when is_list(bins) and bins != [], do: bins
  defp binaries(_), do: ["server"]

  # `sleep 1` + is-active is a false success: the unit can be active while the
  # process is still booting the wrong env, or about to crash-loop. Wait until
  # NRestarts stays 0 and (for the HTTP unit) the port answers.
  defp wait_for_unit(unit, opts \\ []) do
    http_check =
      case Keyword.get(opts, :http_port) do
        port when is_integer(port) ->
          """
              code=$(curl -sS -o /dev/null --max-time 2 -w '%{http_code}' "http://127.0.0.1:#{port}/" || true)
              if [[ "$code" == "000" || -z "$code" ]]; then
                sleep 1
                continue
              fi
          """

        _ ->
          ""
      end

    """
    log "Restarting #{unit}"
    if ! sudo grep -q 'Environment=CLEAT_DATA_DIR=' /etc/systemd/system/#{unit}.service; then
      log "unit #{unit} is missing CLEAT_DATA_DIR"
      sudo journalctl -u #{unit} -n 30 --no-pager
      exit 1
    fi
    sudo systemctl reset-failed #{unit} || true
    sudo systemctl restart #{unit}
    ready=0
    for i in $(seq 1 30); do
      if sudo systemctl is-active --quiet #{unit}; then
        n=$(systemctl show #{unit} -p NRestarts --value 2>/dev/null || echo 0)
        if [[ "${n:-0}" -ne 0 ]]; then
          sleep 1
          continue
        fi
    #{http_check}
        ready=1
        break
      fi
      sleep 1
    done
    if [[ "$ready" -ne 1 ]]; then
      sudo journalctl -u #{unit} -n 30 --no-pager
      exit 1
    fi
    log "Service #{unit} is active"
    """
  end

  defp source_package("server"), do: "./cmd/server"
  defp source_package("worker"), do: "./cmd/worker"
  defp source_package(bin) when is_binary(bin), do: "./cmd/#{bin}"
end
