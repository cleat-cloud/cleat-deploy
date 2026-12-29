defmodule CleatDeploy.Deploy.Node do
  @moduledoc """
  Build and run a long-lived Node.js server: Next.js, TanStack Start (Nitro),
  or any project with an `npm run build` step and a start command.

  Unlike `static`, the whole project (including `node_modules`, `.next`, or
  `.output`) is published and a systemd unit keeps a Node process alive behind
  the Caddy reverse proxy. The start command is resolved at build time:

    1. `start_command` from `.cleat_deploy/deploy.json`, if set
    2. `npm run start`, if the project declares a `start` script
    3. `node .output/server/index.mjs`, for TanStack Start / Nitro output
    4. `npm exec -- next start`, for Next.js output
  """

  alias CleatDeploy.Apps.App
  alias CleatDeploy.Deploy.AppManifest
  alias CleatDeploy.Deploy.RuntimePackages
  alias CleatDeploy.Deploy.ServerProvision
  alias CleatDeploy.Deploy.Ssh.CpuLimit

  @default_node_version "22"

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

    """
    set -euo pipefail

    SECONDS=0
    log() { printf '==> [%3ds] %s\\n' "$SECONDS" "$*"; }
    #{CpuLimit.snippet()}

    #{RuntimePackages.install_script(runtime)}

    if ! swapon --show | grep -q /swapfile; then
      sudo fallocate -l 2G /swapfile || true
      sudo chmod 600 /swapfile || true
      sudo mkswap /swapfile || true
      sudo swapon /swapfile || true
    fi

    export PATH="/usr/local/bin:$HOME/.local/bin:$PATH"
    #{node_install(manifest.node_version)}

    BUILD_DIR="$HOME/cleat_deploy_build_#{sha}"
    rm -rf "$BUILD_DIR"
    mkdir -p "$BUILD_DIR"
    trap 'rm -rf "$BUILD_DIR"; rm -f #{remote_tar}' EXIT
    log "Unpacking source"
    tar -xzf #{remote_tar} -C "$BUILD_DIR"
    cd "$BUILD_DIR"
    #{project_cd(manifest)}

    if [[ ! -f package.json ]]; then
      echo "No package.json found in the Node project" >&2
      exit 1
    fi

    log "Probing environment"
    if ! command -v node >/dev/null 2>&1; then
      log "Node missing after install — PATH=${PATH}"
    else
      log "Node $(node -v), npm $(npm -v)"
    fi

    #{js_install_script()}

    #{build_step(manifest.build_command)}

    #{start_command_script(manifest.start_command)}

    #{next_standalone_assets_script()}

    #{shrink_release_script()}

    RELEASE_DIR="#{config.release_path}/releases/build"
    #{ServerProvision.clean_release_script("#{config.release_path}/releases/build")}
    log "Publishing $PWD to $RELEASE_DIR"
    sudo cp -a . "$RELEASE_DIR"/
    sudo ln -sfn "$RELEASE_DIR" #{config.release_path}/current
    #{ServerProvision.prune_releases_script(config.release_path)}

    log "Start command: $START_CMD"
    printf '%s' "$START_CMD" | sudo tee "$RELEASE_DIR/start.cmd" > /dev/null
    echo '#{Base.encode64(ServerProvision.start_script())}' | base64 -d | sudo tee "$RELEASE_DIR/start.sh" > /dev/null
    sudo chmod +x "$RELEASE_DIR/start.sh"
    #{ServerProvision.extra_start_commands(manifest, config)}

    #{ServerProvision.provision_script(app, config, manifest)}
    #{CleatDeploy.Deploy.Addons.provision_script(app, config, manifest)}
    #{CleatDeploy.Deploy.Ssh.env_sync_script(app, config)}
    #{ServerProvision.release_command_script(app, config, manifest)}
    #{ServerProvision.service_ownership_script(app, config, manifest)}

    #{ServerProvision.restart_units_script(config, manifest)}

    #{ServerProvision.reload_caddy_script()}

    log "Done in ${SECONDS}s"
    """
  end

  defp node_install(version) do
    major = normalize_major(version)

    """
    NODE_MAJOR="#{major}"
    if ! command -v node >/dev/null 2>&1 || ! node -v | grep -q "v${NODE_MAJOR}"; then
      log "Installing Node.js ${NODE_MAJOR}.x"
      curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | sudo -E bash -
      sudo DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs
    fi
    """
  end

  defp normalize_major(version) when is_binary(version) do
    case Regex.run(~r/^v?(\d+)/, String.trim(version)) do
      [_, major] -> major
      _ -> @default_node_version
    end
  end

  defp normalize_major(_), do: @default_node_version

  defp js_install_script do
    """
    log "Installing JS dependencies"
    # A persistent cache outside BUILD_DIR (wiped every deploy) means a redeploy
    # only downloads what changed. Registry tarballs dominate install time.
    export npm_config_cache="$HOME/.npm"
    export HUSKY=0

    enable_package_manager() {
      sudo corepack enable >/dev/null 2>&1 || true
      command -v "$1" >/dev/null 2>&1 || sudo npm install -g "$1" >/dev/null 2>&1 || true
    }

    if [[ -f yarn.lock ]]; then
      enable_package_manager yarn
      log "Installing JS dependencies (yarn)"
      yarn install --immutable || yarn install --frozen-lockfile || yarn install
    elif [[ -f pnpm-lock.yaml ]]; then
      enable_package_manager pnpm
      log "Installing JS dependencies (pnpm)"
      pnpm install --frozen-lockfile || pnpm install
    elif [[ -f bun.lock || -f bun.lockb ]]; then
      enable_package_manager bun
      log "Installing JS dependencies (bun)"
      bun install --frozen-lockfile || bun install
    elif [[ -f package-lock.json ]]; then
      if ! npm ci --no-audit --no-fund; then
        log "package-lock.json out of sync (npm ci failed); falling back to npm install"
        npm install --no-audit --no-fund
      fi
    else
      log "No package-lock.json; using npm install"
      npm install --no-audit --no-fund
    fi
    """
  end

  defp project_cd(%AppManifest{build_dir: dir}) when is_binary(dir) and dir != "" do
    """
    log "Using Node project in #{dir}"
    cd #{shell_escape(dir)}
    """
  end

  defp project_cd(%AppManifest{}) do
    """
    if [[ ! -f package.json ]]; then
      nested=$(find . -maxdepth 2 -name package.json -not -path '*/node_modules/*' | head -1)
      if [[ -n "$nested" ]]; then
        log "Using Node project in $(dirname "$nested")"
        cd "$(dirname "$nested")"
      fi
    fi
    """
  end

  defp build_step(command) when is_binary(command) and command != "" do
    """
    log "Building (custom build_command)"
    #{CpuLimit.wrap(command)}
    """
  end

  defp build_step(_) do
    """
    if node -e "const s=(require('./package.json').scripts)||{};process.exit(s.build?0:1)"; then
      log "Building"
      #{CpuLimit.wrap("npm run build")}
    else
      log "No build script found; skipping build"
    fi
    """
  end

  defp start_command_script(command) when is_binary(command) and command != "" do
    """
    START_CMD=#{shell_escape(command)}
    """
    |> String.trim()
  end

  defp start_command_script(_) do
    """
    # Self-contained outputs win over a `start` script: a Next standalone build
    # (or a Nitro `.output`) ships its own server, so `start: next start` would
    # needlessly pull the project node_modules back in.
    if [[ -f .output/server/index.mjs ]]; then
      START_CMD="node .output/server/index.mjs"
    elif [[ -f .next/standalone/server.js ]]; then
      START_CMD="node .next/standalone/server.js"
    elif node -e "const s=(require('./package.json').scripts)||{};process.exit(s.start?0:1)"; then
      START_CMD="npm run start"
    elif [[ -f .next/BUILD_ID ]]; then
      START_CMD="npm exec -- next start"
    else
      echo "Could not determine a start command. Add a \\"start\\" script, a .output/server/index.mjs, a Next standalone build, or set start_command in .cleat_deploy/deploy.json." >&2
      exit 1
    fi
    """
    |> String.trim()
  end

  # Next standalone traces its own node_modules (into .next/standalone), but it
  # does not copy public/ or .next/static — do that so the standalone server can
  # serve assets, then the project node_modules can be dropped.
  defp next_standalone_assets_script do
    """
    if [[ "$START_CMD" == "node .next/standalone/server.js" ]]; then
      log "Copying public and static assets into the standalone output"
      if [[ -d public ]]; then
        mkdir -p .next/standalone/public
        cp -a public/. .next/standalone/public/
      fi
      if [[ -d .next/static ]]; then
        mkdir -p .next/standalone/.next/static
        cp -a .next/static/. .next/standalone/.next/static/
      fi
    fi
    """
    |> String.trim()
  end

  # devDependencies are only needed to build. Publishing them multiplied the
  # release size on disk (~100MB for a Vite/TanStack app), so prune them before
  # the copy. TanStack Start / Nitro output is self-contained — native deps are
  # traced into `.output/server/node_modules` — so its project node_modules can
  # be dropped entirely.
  defp shrink_release_script do
    """
    # .next/cache holds the build cache (hundreds of MB); it is not needed to
    # run the server and should never be published.
    if [[ -d .next/cache ]]; then
      log "Dropping the Next build cache before publish"
      rm -rf .next/cache
    fi

    if [[ "$START_CMD" == "node "*.output/server/index.mjs ]]; then
      log "Self-contained Nitro output; dropping node_modules before publish"
      rm -rf node_modules
    elif [[ "$START_CMD" == "node "*.next/standalone/server.js ]]; then
      log "Self-contained Next standalone output; dropping node_modules before publish"
      rm -rf node_modules
    elif [[ -d node_modules ]]; then
      log "Pruning dev dependencies for the release"
      if [[ -f pnpm-lock.yaml ]]; then
        CI=true pnpm install --prod --frozen-lockfile --ignore-scripts --config.confirmModulesPurge=false
      elif [[ -f yarn.lock ]]; then
        yarn install --production --frozen-lockfile --ignore-scripts || yarn install --production --ignore-scripts
      elif [[ -f bun.lock || -f bun.lockb ]]; then
        bun install --production --ignore-scripts
      else
        npm prune --omit=dev --ignore-scripts
      fi
    fi
    """
    |> String.trim()
  end

  defp shell_escape(value) when is_binary(value) do
    "'" <> String.replace(value, "'", "'\\''") <> "'"
  end
end
