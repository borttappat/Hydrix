{
  pkgs,
  lib,
}: let
  help = import ./lib/help.nix {inherit pkgs;};
  shardApp = pkgs.writeShellApplication {
    name = "shard";
    runtimeInputs = with pkgs; [
      age
      gawk
      jq
      nix-output-monitor
      socat
      openssl
      python3
      util-linux
    ];
    text = ''
      # shard - Simple microVM management with timing
      #
      # Every command below works as either a word or a same-letter flag; flags
      # combine and run in the order given (see: shard -h).
      #
      # Usage:
      #   shard -b|build <name>      Build microVM image
      #   shard -s|start <name>      Start microVM (waits until ready)
      #   shard -S|stop <name>       Stop microVM
      #   shard -R|restart <name>    Restart microVM
      #   shard -r|rebuild <name>    Build + live switch (no restart)
      #   shard -w|switch <name>     Live switch to (already-)built config
      #   shard -W|switch-status <name>  Show live vs built configuration paths
      #   shard -a|app <name> <cmd>  Launch app in microVM
      #   shard -c|console <name>    Attach to serial console (headless VMs)
      #   shard -i|status [name]     Show status of microVM(s)
      #   shard -l|logs <name>       View microVM logs (follow)
      #   shard -p|purge <name>      Delete all persistent data (fresh start)
      #   shard -t|test <name>       Full workflow test with timing
      #   shard list                 List all declared microVMs
      #
      # Examples:
      #   shard -bs surf         Build then start, one VM
      #   shard -bs surf tor Build both, then start both (flag-major order)
      #   shard build surf       Word form, equivalent to -b
      #
      # Shebang and set -euo pipefail are provided by writeShellApplication's
      # generated preamble (scripts/shard.nix), not repeated here.

      SCRIPT_DIR="$(cd "$(dirname "''${BASH_SOURCE[0]}")" && pwd)"
      readonly SCRIPT_DIR

      # Auto-detect flake directory (supports both architectures)
      # Priority: HYDRIX_FLAKE_DIR env > ~/hydrix-config > ~/Hydrix > script location
      detect_flake_dir() {
          local username="''${SUDO_USER:-$USER}"
          local home_dir="/home/$username"

          # Environment variable override (highest priority)
          if [[ -n "''${HYDRIX_FLAKE_DIR:-}" ]] && [[ -f "''${HYDRIX_FLAKE_DIR}/flake.nix" ]]; then
              echo "$HYDRIX_FLAKE_DIR"
              return
          fi

          # User mode: ~/hydrix-config (imports Hydrix from GitHub)
          if [[ -f "$home_dir/hydrix-config/flake.nix" ]]; then
              echo "$home_dir/hydrix-config"
              return
          fi

          # Fallback to script location (for direct execution)
          dirname "$SCRIPT_DIR"
      }

      FLAKE_DIR="$(detect_flake_dir)"
      readonly FLAKE_DIR

      # Load a vsock port from /etc/hydrix/ports.json, falling back to the default.
      # Fallbacks match the hydrix.networking.vsockPorts option defaults.
      PORTS_JSON="/etc/hydrix/ports.json"
      load_port() {
          local key="$1" default="$2"
          if [[ -f "$PORTS_JSON" ]]; then
              local val
              val=$(jq -r --arg k "$key" '.[$k] // empty' "$PORTS_JSON" 2>/dev/null)
              echo "''${val:-$default}"
          else
              echo "$default"
          fi
      }

      SWITCH_PORT=$(load_port switch 14504)
      DISPLAY_MODE_PORT=$(load_port displayMode 14509)
      WAYPIPE_LAUNCH_PORT=$(load_port waypipeLaunch 14508)
      readonly SUPPLY_NAME="microvm-supply"
      SUPPLY_BUILD_PORT=$(load_port supplyBuild 14510)
      SUPPLY_STATUS_PORT=$(load_port supplyStatus 14511)
      readonly GIT_NAME="microvm-git"

      # Router VM names, read from host-config.json so per-machine names work.
      # Falls back to the default names for fresh installs / pre-activation.
      ROUTER_NAME=$(jq -r '.routerVmName // "microvm-router"' /etc/hydrix/host-config.json 2>/dev/null || echo "microvm-router")
      STABLE_ROUTER_NAME=$(jq -r '.stableRouterVmName // "microvm-router-stable"' /etc/hydrix/host-config.json 2>/dev/null || echo "microvm-router-stable")
      # Generations each VM keeps, current included (hydrix.microvmHost.keepGenerations; 0: all)
      KEEP_GENERATIONS=$(jq -r '.keepGenerations // 10' /etc/hydrix/host-config.json 2>/dev/null || echo 10)
      [[ "$KEEP_GENERATIONS" =~ ^[0-9]+$ ]] || KEEP_GENERATIONS=10
      STATUS_COMMAND=$(jq -r '.statusCommand // empty' /etc/hydrix/host-config.json 2>/dev/null || true)

      # VM start stages go to hydrix.microvmHost.statusCommand when it is set and shard runs
      # without a terminal (launchers, scripts); in a terminal shard's own output says it.
      status_active() {
          [[ -n "$STATUS_COMMAND" ]] && ! [[ -t 1 || -t 2 ]]
      }

      # A VM's registry key (task slots: pentest-taskN), from its vmName.
      vm_registry_key() {
          local key
          key=$(jq -r --arg v "$1" 'first(to_entries[] | select(.value.vmName == $v) | .key) // empty' \
              "$VM_REGISTRY" 2>/dev/null || true)
          echo "''${key:-''${1#microvm-}}"
      }

      # $2: the VM the stage is about, passed as HYDRIX_STATUS_VM (its registry key), so
      # the command can show it where that VM's workspace is.
      vm_status() {
          status_active || return 0
          local key=""
          [[ -n "''${2:-}" ]] && key=$(vm_registry_key "$2")
          HYDRIX_STATUS_VM="$key" timeout 2 "$STATUS_COMMAND" "$1" </dev/null >/dev/null 2>&1 || true
      }

      # A starting VM's console (its microvm@ unit's journal) goes line by line to
      # hydrix.microvmHost.consoleCommand, gated like the stages, until its waypipe tunnel is
      # up: shard's own waypipe steps (console_note) and the waypipe-connect log
      # (console_follow_log) join it. console_follow_stop ends the followers and closes the
      # command's stdin; every side also ends on its own within 180s.
      CONSOLE_COMMAND=$(jq -r '.consoleCommand // empty' /etc/hydrix/host-config.json 2>/dev/null || true)
      CONSOLE_FD=""
      CONSOLE_PIDS=()
      # shellcheck disable=SC2329 # called from cmd_start/cmd_restart, dispatched by name
      console_follow_start() {
          local vm_name="$1" key
          [[ -n "$CONSOLE_COMMAND" ]] && status_active || return 0
          console_follow_stop
          # Registry key: the glitch takes that VM's border colors.
          key=$(vm_registry_key "$vm_name")
          exec {CONSOLE_FD}> >(timeout 180 "$CONSOLE_COMMAND" "$key" >/dev/null 2>&1)
          timeout 180 journalctl "_SYSTEMD_UNIT=microvm@''${vm_name}.service" \
              --follow --since "@$(date +%s)" --output cat --all --no-pager 1>&"$CONSOLE_FD" 2>/dev/null &
          CONSOLE_PIDS+=("$!")
      }

      # One line of shard's own into the console. In a subshell: a write after the command
      # has gone ends that subshell (SIGPIPE), not shard.
      # shellcheck disable=SC2329 # called from cmd_start/cmd_restart, dispatched by name
      console_note() {
          [[ -n "$CONSOLE_FD" ]] || return 0
          (printf '%s\n' "$1" 1>&"$CONSOLE_FD") 2>/dev/null || true
      }

      # A log file into the console from its start, each line prefixed.
      # shellcheck disable=SC2329 # called from connect_waypipe_tunnel, dispatched by name
      console_follow_log() {
          local file="$1" prefix="$2"
          [[ -n "$CONSOLE_FD" ]] || return 0
          {
              timeout 180 tail -n +1 -F "$file" 2>/dev/null | sed -u "s|^|''${prefix} |"
          } 1>&"$CONSOLE_FD" 2>/dev/null &
          CONSOLE_PIDS+=("$!")
      }

      # Becomes a command without the console's pipe: a process that outlives the start
      # (waypipe-connect) would otherwise hold the pipe open, and the block would stay up
      # until it exits. Only as a background job (`console_exec_detached cmd ... &`): it
      # replaces the job's shell.
      # shellcheck disable=SC2329 # called from connect_waypipe_tunnel, dispatched by name
      console_exec_detached() {
          [[ -z "$CONSOLE_FD" ]] || exec {CONSOLE_FD}>&-
          exec "$@"
      }

      # shellcheck disable=SC2329 # called from cmd_start/cmd_restart, dispatched by name
      console_follow_stop() {
          local pid
          for pid in "''${CONSOLE_PIDS[@]}"; do
              pkill -P "$pid" 2>/dev/null || true
              kill "$pid" 2>/dev/null || true
          done
          CONSOLE_PIDS=()
          if [[ -n "$CONSOLE_FD" ]]; then
              exec {CONSOLE_FD}>&-
              CONSOLE_FD=""
          fi
      }

      # Notification category: hydrix-log (kept in the history, not shown again) once the
      # stages have shown it, otherwise hydrix-host (an ordinary host notification).
      ready_category() {
          if status_active; then echo "--category=hydrix-log"; else echo "--category=hydrix-host"; fi
      }

      # A VM's display label from the registry (SURF), else its name.
      # shellcheck disable=SC2329 # called from cmd_start/cmd_restart, dispatched by name
      vm_label() {
          local label
          label=$(jq -r --arg v "$1" 'first(.[] | select(.vmName == $v) | .label) // empty' \
              "$VM_REGISTRY" 2>/dev/null)
          label="''${label:-''${1#microvm-}}"
          echo "''${label^^}"
      }
      GIT_PORT=$(load_port git 14512)
      # Reserved for parity with the documented vsock port table (git-status);
      # not queried directly by this script.
      GIT_STATUS_PORT=$(load_port gitStatus 14513)
      readonly SWITCH_PORT DISPLAY_MODE_PORT WAYPIPE_LAUNCH_PORT SUPPLY_BUILD_PORT \
          SUPPLY_STATUS_PORT ROUTER_NAME STABLE_ROUTER_NAME GIT_PORT
      # shellcheck disable=SC2034
      readonly GIT_STATUS_PORT

      # Colors (disabled when piped or NO_COLOR is set, matching rebuild/nh). rebuild pipes
      # shard through its activation filter and sets CLICOLOR_FORCE so the colors stay.
      if [[ ( -t 1 || "''${CLICOLOR_FORCE:-0}" != 0 ) && -z "''${NO_COLOR:-}" ]]; then
          readonly COLOR=1
          readonly RED=$'\e[31m'
          readonly GREEN=$'\e[32m'
          readonly YELLOW=$'\e[33m'
          readonly CYAN=$'\e[36m'
          readonly MAGENTA=$'\e[35m'
          readonly BOLD=$'\e[1m'
          readonly DIM=$'\e[2m'
          readonly NC=$'\e[0m'
      else
          readonly COLOR=0
          readonly RED="" GREEN="" YELLOW="" CYAN="" MAGENTA="" BOLD="" DIM="" NC=""
      fi

      # Detail lines (log_detail) show only with -v or SHARD_VERBOSE=1
      SHARD_VERBOSE="''${SHARD_VERBOSE:-0}"

      # nh/rebuild-style activation formatter (shared with scripts/rebuild)
      filter_activation() {
          awk -v color="$COLOR" -f ${./lib/activation-filter.awk}
      }

      # Timing helpers (LC_ALL=C for consistent decimal handling)
      timer_start() { date +%s; }
      timer_end() {
          local start="$1"
          local end
          end=$(date +%s)
          echo "$(( end - start ))"
      }

      log() { echo -e "''${CYAN}::''${NC} $*"; }
      log_success() { echo -e "''${GREEN}::''${NC} $*"; }
      log_warn() { echo -e "''${YELLOW}::''${NC} $*"; }
      log_error() { echo -e "''${RED}!!''${NC} $*" >&2; }
      log_time() { echo -e "''${MAGENTA}::''${NC} ''${DIM}$*''${NC}"; }
      # nh-style stage header: building, comparing, activating, done. The blank line before
      # it is the only separation between stages, so callers print none of their own.
      step() { echo ""; echo -e "''${GREEN}''${BOLD}>''${NC} ''${BOLD}$*''${NC}"; }
      # Supply start/stop bookkeeping: shown when the supply VM is run by hand, a detail
      # inside a supply VM workflow (with_supply_lock), where the build is the point.
      log_supply() { if [[ -n "''${_HYDRIX_SUPPLY_LOCK:-}" ]]; then log_detail "$@"; else log "$@"; fi; }
      log_detail() { [[ "$SHARD_VERBOSE" == 1 ]] && log "$@"; return 0; }

      # Return 0 when the host has no internet egress (microvm-gate stopped
      # and not booted into standalone break-glass recovery).
      host_is_isolated() {
          if [[ -f /etc/HYDRIX_MODE ]] && grep -q '^MODE=breakglass$' /etc/HYDRIX_MODE 2>/dev/null; then
              return 1
          fi
          ! systemctl is-active --quiet microvm@microvm-gate.service 2>/dev/null
      }

      # Registry file: generated at activation from infra/*/meta.nix and profiles/*/meta.nix
      # All VMs declared in hydrix-config appear here, no hardcoded CID tables needed.
      VM_REGISTRY="/etc/hydrix/vm-registry.json"

      # Host helpers that are not on PATH (waypipe-connect, vm-push-display-mode, ...): the
      # host's modules link them here, so shard needs no config of its own.
      LIBEXEC=/etc/hydrix/libexec

      # Resolve a registry key (e.g. "surf", "pentest-task1") to its real
      # per-machine vmName from vm-registry.json. Falls back to "microvm-<key>"
      # for pre-activation/fresh-install cases where the registry doesn't exist yet.
      registry_vm_name() {
          local key="$1"
          local name=""
          [[ -f "$VM_REGISTRY" ]] && name=$(jq -r --arg k "$key" '.[$k].vmName // empty' "$VM_REGISTRY" 2>/dev/null)
          echo "''${name:-microvm-$key}"
      }

      # Get vsock CID for a VM.
      # Priority: registry file → nix eval fallback (for VMs not yet activated)
      get_cid() {
          local vm_name="$1"

          # Registry lookup, covers all VMs declared in infra/*/meta.nix or profiles/*/meta.nix.
          # The registry is a static file on disk, readable even when nix-daemon is stopped.
          if [[ -f "$VM_REGISTRY" ]]; then
              local cid
              # Try vmName field match first (e.g. "microvm-router-user")
              cid=$(jq -r --arg v "$vm_name" \
                  'to_entries[] | select(.value.vmName == $v) | .value.cid' \
                  "$VM_REGISTRY" 2>/dev/null | head -1)
              if [[ -z "$cid" ]]; then
                  # Fallback: profile key match (strip "microvm-" prefix)
                  local profile="''${vm_name#microvm-}"
                  cid=$(jq -r --arg p "$profile" '.[$p].cid // empty' "$VM_REGISTRY" 2>/dev/null || echo "")
              fi
              if [[ -n "$cid" ]]; then
                  echo "$cid"
                  return
              fi
          fi

          # Nix eval fallback: for VMs not yet in the registry (e.g. task VMs, pre-activation)
          local cid
          cid=$(nix eval --json "$FLAKE_DIR#nixosConfigurations.''${vm_name}.config.hydrix.microvm.vsockCid" 2>/dev/null || echo "")
          if [[ -z "$cid" || "$cid" == "null" ]]; then
              cid=$(nix eval --json "$FLAKE_DIR#nixosConfigurations.''${vm_name}.config.microvm.vsock.cid" 2>/dev/null || echo "")
          fi
          echo "$cid"
      }

      # Infra VM CIDs, resolved from registry (infra/*/meta.nix in hydrix-config).
      # Fallback to reserved defaults for pre-activation / fresh installs.
      SUPPLY_CID=$(get_cid "$SUPPLY_NAME" 2>/dev/null || true); SUPPLY_CID="''${SUPPLY_CID:-210}"
      # Host toplevel the supply VM reported (cmd_supply_build), switched to by cmd_supply_switch.
      HOST_TOPLEVEL=""
      GIT_CID=$(get_cid "$GIT_NAME" 2>/dev/null || true); GIT_CID="''${GIT_CID:-211}"

      # Get static IP for a VM (subnet.<own CID>, matches hydrix.microvm.staticIp's
      # default derivation in microvm-profile-base.nix). Using the VM's own CID as the
      # last octet keeps VMs that share a subnet (pentest + its task slots) from
      # colliding on the same address.
      # Derived from vm-registry.json (e.g. subnet "192.168.102" + cid 116 → "192.168.102.116")
      get_vm_ip() {
          local vm_name="$1"

          if [[ -f "$VM_REGISTRY" ]]; then
              local key
              # Try vmName field match first (handles per-machine suffixed names, e.g.
              # "microvm-surf-<serial>"); falls back to treating the stripped name
              # as the registry key directly (unsuffixed infra VMs, pre-registry VMs).
              key=$(jq -r --arg v "$vm_name" \
                  'to_entries[] | select(.value.vmName == $v) | .key' \
                  "$VM_REGISTRY" 2>/dev/null | head -1)
              [[ -z "$key" ]] && key="''${vm_name#microvm-}"

              local subnet cid
              subnet=$(jq -r --arg k "$key" '.[$k].subnet // empty' "$VM_REGISTRY" 2>/dev/null || echo "")
              cid=$(jq -r --arg k "$key" '.[$k].cid // empty' "$VM_REGISTRY" 2>/dev/null || echo "")
              if [[ -n "$subnet" && -n "$cid" ]]; then
                  echo "''${subnet}.''${cid}"
                  return
              fi
          fi

          echo ""
      }

      # Check if VM is running
      is_running() {
          local vm_name="$1"
          systemctl is-active --quiet "microvm@''${vm_name}.service" 2>/dev/null
      }

      # Check if VM is headless (no display-mode service).
      # Reads hasDisplay from the registry. VMs not in the registry default to
      # graphical (false), task VMs and pre-activation VMs are display VMs.
      is_headless() {
          local vm_name="$1"
          if [[ -f "$VM_REGISTRY" ]]; then
              local has_display
              has_display=$(jq -r --arg v "$vm_name" \
                  'to_entries[] | .value.vmName as $name | select($name == $v or ($v | startswith($name + "-"))) | .value.hasDisplay' \
                  "$VM_REGISTRY" 2>/dev/null | head -1)
              if [[ -n "$has_display" ]]; then
                  [[ "$has_display" != "true" ]]
                  return
              fi
          fi
          # Not in registry: assume graphical
          return 1
      }

      # Check if VM is the supply VM
      is_supply() {
          local vm_name="$1"
          [[ "$vm_name" == "$SUPPLY_NAME" || "$vm_name" == "microbuild" ]]
      }

      # Check if host nix-daemon is running
      host_daemon_running() {
          systemctl is-active --quiet nix-daemon.service 2>/dev/null
      }

      # Set while this run holds the host store for the host supply VM (its nix-daemon stopped,
      # the store read-write). A run that ends on an error or a signal (Ctrl+C) with it set
      # stops the supply VM from the EXIT trap, which puts both back. A successful
      # `shard supply start` leaves the supply VM running.
      HOST_SUPPLY_OWNED=0
      supply_restore_host() {
          local rc="$1"
          [[ $HOST_SUPPLY_OWNED -eq 1 && $rc -ne 0 ]] || return 0
          trap "" INT TERM HUP
          log_warn "Ended early: stopping ''${SUPPLY_NAME} and restoring the host nix-daemon"
          cmd_stop "$SUPPLY_NAME" || true
      }

      # Wait for git vsock to be ready
      # Pings the git port (14512) directly - the same port the real command runs
      # on. Polling the separate status port (14513) instead used to let the host
      # proceed the instant that unrelated service came up, sometimes racing ahead
      # of git-vsock itself and hitting "connection reset by peer".
      wait_for_git() {
          local timeout="''${1:-60}"
          local elapsed=0

          while ! echo "PING" | timeout 2 vsock-cmd "''${GIT_CID}" "''${GIT_PORT}" 2>/dev/null | grep -q "PONG"; do
              sleep 1
              elapsed=$((elapsed + 1))
              if [[ $elapsed -ge $timeout ]]; then
                  return 1
              fi
          done
          return 0
      }

      # Wait for supply vsock to be ready (default: the host supply VM; a tier supply VM by CID)
      wait_for_supply() {
          local timeout="''${1:-60}"
          local cid="''${2:-$SUPPLY_CID}"
          local elapsed=0

          while ! echo "PING" | timeout 2 vsock-cmd "$cid" "''${SUPPLY_STATUS_PORT}" 2>/dev/null | grep -q "PONG"; do
              sleep 1
              elapsed=$((elapsed + 1))
              if [[ $elapsed -ge $timeout ]]; then
                  return 1
              fi
          done
          return 0
      }

      # Store tiers (hydrix.supply.storeTier): a VM whose registry entry has storeTier runs
      # from /var/lib/hydrix/stores/<tier>, written only by the VM whose buildsTier matches.
      # The host never reads a tier store; it only checks that a built path exists there.
      readonly TIER_STORES="/var/lib/hydrix/stores"
      readonly TIER_VIEWS="/var/lib/hydrix/stores/views"
      readonly HOST_CACHE="/var/lib/hydrix/caches/host"

      # Registry field of the entry whose vmName matches (empty if unset)
      registry_field() {
          local vm_name="$1" field="$2"
          [[ -f "$VM_REGISTRY" ]] || return 0
          jq -r --arg v "$vm_name" --arg f "$field" \
              'to_entries[] | select(.value.vmName == $v) | .value[$f] // empty' \
              "$VM_REGISTRY" 2>/dev/null | head -1
      }

      vm_store_tier() { registry_field "$1" storeTier; }

      # Wrapped in with_supply_lock: the sessions that use or need the host store.
      cmd_supply_build() { with_supply_lock _cmd_supply_build "$@"; }
      cmd_supply_fetch() { with_supply_lock _cmd_supply_fetch "$@"; }
      cmd_supply_update() { with_supply_lock _cmd_supply_update "$@"; }
      cmd_tier_build() { with_supply_lock _cmd_tier_build "$@"; }
      cmd_supply_inputs() { with_supply_lock _cmd_supply_inputs; }

      # An isolated host evaluates only from sources in its store (a fresh install has no
      # fetch cache): any locked input that is missing is fetched through the host supply VM
      # first, so evaluation never waits on downloads that cannot succeed.
      _cmd_supply_inputs() {
          local refs=() started=0 rc=0
          mapfile -t refs < <(python3 ${./lib/flake-input-roots.py} --list-fetch \
              "${pkgs.nix}/bin" "''${FLAKE_DIR}/flake.lock" 2>/dev/null)
          [[ ''${#refs[@]} -eq 0 ]] && return 0
          log "Host is offline and ''${BOLD}''${#refs[@]}''${NC} flake source(s) are not in its store: fetching them through ''${SUPPLY_NAME}"
          if ! is_running "$SUPPLY_NAME"; then
              cmd_start "$SUPPLY_NAME" || return 1
              started=1
          fi
          if ! wait_for_supply 120; then
              log_error "Timeout waiting for ''${SUPPLY_NAME}"
              rc=1
          else
              supply_send_build "$SUPPLY_CID" "FETCH ''${refs[*]}" || rc=1
          fi
          [[ $started -eq 1 ]] && { cmd_stop "$SUPPLY_NAME" || rc=1; }
          [[ $rc -eq 0 ]] || { log_error "Fetching the missing flake sources failed"; return 1; }
          log_success "Flake sources fetched"
      }

      # What the host builds for a VM: its runner, or for a tier VM the runner plus the
      # kernel outputs (system.build.tierHost, microvm-profile-base.nix).
      vm_build_attr() {
          if [[ -n "$(vm_store_tier "$1")" ]]; then
              echo "config.system.build.tierHost"
          else
              echo "config.microvm.declaredRunner"
          fi
      }

      tier_supply() {
          [[ -f "$VM_REGISTRY" ]] || return 0
          jq -r --arg t "$1" 'to_entries[] | select(.value.buildsTier == $t) | .value.vmName' \
              "$VM_REGISTRY" 2>/dev/null | head -1
      }

      # One supply session at a time. While microvm-supply runs the host nix-daemon is
      # stopped, so a second build, fetch or update, or a tier build (it evaluates on the
      # host), must not share it or stop it under the first: it waits here and says for
      # what. Held while the outermost locked command runs; nested calls and child shards
      # reuse it. Released with flock -u, so background processes started meanwhile (which
      # inherit the descriptor) never keep it.
      SUPPLY_LOCK_FILE="''${XDG_RUNTIME_DIR:-/tmp}/hydrix-supply.lock"
      supply_lock_owner() {
          LC_ALL=C tr -d '\000-\037\177' < "''${SUPPLY_LOCK_FILE}.owner" 2>/dev/null || true
      }
      supply_lock() {
          local owner t0
          exec {SUPPLY_LOCK_FD}>>"$SUPPLY_LOCK_FILE"
          if ! flock -n "$SUPPLY_LOCK_FD"; then
              owner=$(supply_lock_owner)
              log_warn "Waiting for the supply VM: ''${BOLD}''${owner:-another shard command}''${NC} is using it (Ctrl+C cancels)"
              t0=$(timer_start)
              flock "$SUPPLY_LOCK_FD" || { log_error "Could not wait for the supply VM"; return 1; }
              log "Supply free after $(timer_end "$t0")s, continuing"
          fi
          printf "'%s' (pid %s, since %s)\n" "''${SHARD_CMDLINE:-shard}" "$$" "$(date +%H:%M)" \
              > "''${SUPPLY_LOCK_FILE}.owner"
          export _HYDRIX_SUPPLY_LOCK=$$
      }
      supply_unlock() {
          [[ "''${_HYDRIX_SUPPLY_LOCK:-}" == "$$" && -n "''${SUPPLY_LOCK_FD:-}" ]] || return 0
          flock -u "$SUPPLY_LOCK_FD" 2>/dev/null || true
          exec {SUPPLY_LOCK_FD}>&-
          unset _HYDRIX_SUPPLY_LOCK SUPPLY_LOCK_FD
      }
      with_supply_lock() {
          if [[ -n "''${_HYDRIX_SUPPLY_LOCK:-}" ]]; then
              "$@"
              return
          fi
          supply_lock || return 1
          local rc=0
          "$@" || rc=$?
          supply_unlock
          return $rc
      }
      # True while another shard holds the supply VM (never waits).
      supply_lock_busy() {
          [[ -n "''${_HYDRIX_SUPPLY_LOCK:-}" ]] && return 1
          local fd rc=1
          exec {fd}>>"$SUPPLY_LOCK_FILE"
          flock -n "$fd" || rc=0
          exec {fd}>&-
          return $rc
      }

      # Why a build failed, from its internal-json log: the derivations whose builder failed
      # (nix log <drv> shows each), and shard supply fetch <target> only when the log shows a
      # download the offline host could not make. Usage: build_failure_hint <log> <target>
      build_failure_hint() {
          local log="$1" target="$2" msgs drv n=0
          msgs=$(sed -n 's/^@nix //p' "$log" 2>/dev/null \
              | jq -r 'select(.action == "msg" and .level == 0) | .msg | gsub("\u001b\\[[0-9;]*m"; "")' 2>/dev/null \
              || true)
          if printf '%s\n' "$msgs" | grep -qE 'unable to download|Could not resolve host|no substituter'; then
              log "A download failed (the host is offline): shard supply fetch ''${target}, then build again"
          else
              while IFS= read -r drv; do
                  [[ -n "$drv" ]] || continue
                  n=$((n + 1))
                  if [[ $n -le 3 ]]; then
                      log "Failed: ''${BOLD}$(basename "$drv" .drv | cut -d- -f2-)''${NC} (nix log ''${drv})"
                  fi
              done < <(printf '%s\n' "$msgs" | grep -A1 "Cannot build '" | grep -B1 'Reason: builder failed' \
                  | grep -oE "/nix/store/[0-9a-z]{32}-[^' ]+\.drv" | sort -u)
              if [[ $n -gt 3 ]]; then log "...and $((n - 3)) more"; fi
          fi
          return 0
      }

      # Send a build request ("BUILD <flake attr>", or "BUILDDRV <name> <drv>" to a tier
      # supply) to a supply VM and render its progress with nom, as nh does;
      # fails unless the supply VM ends with DONE. The supply VM streams Nix internal-json, which
      # is untrusted: nix-log-sanitize strips control characters from it before nom or the
      # log see it. nom reads each .drv from the host store: the host supply VM writes them
      # there, and for a tier build cache_export_tier has instantiated the same graph on the
      # host. Every request gets its own log (the newest 10 are kept), last-build.log links
      # the newest, and SUPPLY_LAST_LOG names this one for the caller. Replay: nom --json < <log>
      supply_send_build() {
          local cid="$1" request="$2" rc=0 sp sock_rc=0 interrupted=0 outer_int
          local state="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix"
          local build_log raw err
          mkdir -p "$state/builds"
          build_log=$(mktemp --suffix=.log "$state/builds/build-$(date +%Y%m%d-%H%M%S)-XXXXXX")
          raw="''${build_log%.log}.raw"
          err="''${build_log%.log}.socat"
          : > "$raw"
          ln -sfn "$build_log" "$state/last-build.log"
          SUPPLY_LAST_LOG="$build_log"
          find "$state/builds" -name 'build-*.log' -printf '%T@ %p\n' | sort -rn | tail -n +11 \
              | cut -d' ' -f2- | xargs -r rm -f
          # The connection drains into a file at full speed, never straight into the display.
          # In internal-json mode Nix sends bursts of small progress events once builds start;
          # piped into the display, back-pressure dropped the vsock connection (host socat
          # exit 1, the supply VM's write: Broken pipe). The display follows the file instead.
          # shut-none: the end of our input must not reach the supply VM. Its listener runs
          # with -t600, which would kill the build 600s after it saw that EOF. -T: an hour
          # without output still ends a hung build.
          { echo "$request"; sleep 1; } \
              | socat -t86400 -T3600 - "VSOCK-CONNECT:''${cid}:''${SUPPLY_BUILD_PORT},shut-none" \
                  > "$raw" 2> "$err" &
          sp=$!
          # Ctrl+C ends the display; this also ends the connection, so the build fails cleanly
          # and the caller still stops its supply.
          outer_int=$(trap -p INT)
          trap 'kill "$sp" 2>/dev/null; interrupted=1' INT
          # tee -p keeps writing the log if nom exits, so the display cannot end the build.
          # The OK and DONE protocol lines stay in the log only: the step header says as much.
          tail -n +1 -f --pid="$sp" "$raw" \
              | python3 -u ${./lib/nix-log-sanitize.py} \
              | tee -p "$build_log" \
              | { grep --line-buffered -vE '^(OK|DONE) ' || true; } \
              | nom --json
          wait "$sp" || sock_rc=$?
          eval "''${outer_int:-trap - INT}"
          rm -f "$raw"
          if [[ $interrupted -eq 1 ]]; then
              log_error "Interrupted"
              rc=130
          elif grep -q "^ERROR" "$build_log"; then
              rc=1
          elif ! grep -q "^DONE" "$build_log"; then
              rc=1
              if [[ "$cid" == "$SUPPLY_CID" ]] && ! is_running "$SUPPLY_NAME"; then
                  log_error "''${SUPPLY_NAME} stopped before it answered (stopped by another command, or it crashed)"
              else
                  log_error "The supply VM closed the connection without a result (socat exit ''${sock_rc})"
              fi
              # Its last plain lines (not Nix progress events) usually say why.
              grep -v '^@nix ' "$build_log" | tail -n 5 | LC_ALL=C tr -d '\000-\010\013-\037\177' | sed 's/^/  /'
              [[ -s "$err" ]] && head -n 5 "$err" | LC_ALL=C tr -d '\000-\010\013-\037\177' | sed 's/^/  /'
          fi
          rm -f "$err"
          if [[ $rc -ne 0 ]]; then
              log "Full build output: ''${build_log} (replay: nom --json < ''${build_log})"
          fi
          return "$rc"
      }

      # Build a tier VM. The host builds what it owns first (runner and kernel, tierHost),
      # exports what the tier system shares with the host store to the host cache, then the
      # tier supply VM builds the system from that cache. current moves only at the end, so a
      # failed step leaves the VM on its previous build.
      _cmd_tier_build() {
          local vm_name="$1" tier="$2"
          local supply
          supply=$(tier_supply "$tier")
          if [[ -z "$supply" ]]; then
              log_error "No supply owns store tier ''${tier} (buildsTier in an infra meta.nix)"
              return 1
          fi
          if [[ ! -e "/var/lib/microvms/''${supply}/current" ]]; then
              log_error "''${supply} is not built yet: shard -b ''${supply}"
              return 1
          fi

          # The host evaluates: impossible while the host supply VM holds the store (its
          # nix-daemon is stopped then). A supply VM session in progress is waited for
          # (with_supply_lock).
          if is_running "$SUPPLY_NAME"; then
              log_error "''${SUPPLY_NAME} is running and holds the host store: shard supply stop, then build again"
              return 1
          fi

          local start
          start=$(timer_start)

          # One host evaluation gives all three paths: the host part (tierHost: runner and
          # kernel), the tier system and its recipe. tierSystem links the system and its
          # closure registration (microvm-profile-base.nix); it is built (never substituted)
          # after its whole closure is in the tier store. The host evaluates: the tier supply VM
          # never sees the flake, only the exported recipes.
          local attr="nixosConfigurations.''${vm_name}.config.system.build.tierSystem"
          local host_part tier_system drv paths
          log_detail "Evaluating ''${BOLD}''${vm_name}''${NC}..."
          local eval_err eval_rc=0
          eval_err=$(mktemp)
          paths=$(nix eval --raw "''${FLAKE_DIR}#nixosConfigurations.''${vm_name}.config.system.build" \
                  --apply 'b: b.tierHost.outPath + " " + b.tierSystem.outPath + " " + b.tierSystem.drvPath' \
                  2> "$eval_err") || eval_rc=$?
          cat "$eval_err" >&2
          if [[ $eval_rc -ne 0 ]]; then
              # flake.nix names an input flake.lock does not lock as it says (a changed url):
              # fetching sources cannot fix that, a new lock can.
              local stale_input
              stale_input=$(grep -m1 -oE "while updating the flake input '[A-Za-z0-9_-]+'" "$eval_err" \
                  | grep -oE "'[A-Za-z0-9_-]+'" | tr -d "'" || true)
              if [[ -n "$stale_input" ]]; then
                  rm -f "$eval_err"
                  log_error "flake.lock no longer matches flake.nix for input ''${BOLD}''${stale_input}''${NC}"
                  if host_is_isolated; then
                      log "Lock it through the supply VM, then build again: shard supply update ''${stale_input}"
                  else
                      log "Lock it, then build again: nix flake update ''${stale_input}"
                  fi
                  return 1
              fi
              # Locked inputs were fetched up front (cmd_supply_inputs). A .narinfo query means
              # evaluation reads a file out of a package that is not in the store yet (import
              # from derivation); any other download is a source fetched inside the config.
              if host_is_isolated && grep -qE 'unable to download|Could not resolve host' "$eval_err"; then
                  if grep -q '\.narinfo' "$eval_err"; then
                      rm -f "$eval_err"
                      log_error "Evaluating ''${vm_name} needs a package built first, and the host is offline"
                      log "Something reads a file out of a package while evaluating; the trace above names the option"
                      log "Set the value it reads in the config, or build ''${vm_name} once with the host online"
                      return 1
                  fi
                  rm -f "$eval_err"
                  log_error "Evaluating ''${vm_name} downloads a source while the host is offline"
                  log "A fetchTree or getFlake inside the config cannot evaluate offline: make it a flake input"
                  return 1
              fi
              rm -f "$eval_err"
              log_error "Evaluation failed"
              return 1
          fi
          rm -f "$eval_err"
          read -r host_part tier_system drv <<< "$paths"

          # The runner changes only with the kernel, initrd or QEMU settings: when this exact
          # host part is already in the host store, the host supply VM is not started at all.
          log_detail "''${BOLD}[1/4]''${NC} Host part of ''${vm_name}: runner and kernel"
          if nix path-info "$host_part" &>/dev/null; then
              log_detail "Unchanged, already built: ''${host_part}"
              vm_link "$vm_name" tier-host "$host_part"
          else
              _HYDRIX_TIER_FLOW=1 cmd_build "$vm_name" || return 1
          fi
          local runner
          runner=$(readlink -f "/var/lib/microvms/''${vm_name}/tier-host/runner")
          if [[ ! -x "$runner/bin/microvm-run" ]]; then
              log_error "Host part has no runner: /var/lib/microvms/''${vm_name}/tier-host"
              return 1
          fi

          local tier_path="''${TIER_STORES}/''${tier}''${tier_system}"

          if [[ -d "$tier_path" && ! -L "$tier_path" ]]; then
              log_detail "''${BOLD}[2/4]''${NC} Skipped: the system is already in the ''${tier} store"
              log_detail "''${BOLD}[3/4]''${NC} Skipped"
          else
              log_detail "''${BOLD}[2/4]''${NC} Exporting what the host already has to the host cache"
              cache_export_tier "$vm_name" "$drv" || return 1

              log_detail "''${BOLD}[3/4]''${NC} Building the system in the ''${tier} store (''${supply})"
              local cid started=0 rc=0 step
              step=$(timer_start)
              cid=$(get_cid "$supply")
              if ! is_running "$supply"; then
                  cmd_start "$supply" || return 1
                  started=1
              fi
              log_detail "Waiting for ''${supply}..."
              if ! wait_for_supply 90 "$cid"; then
                  log_error "Timeout waiting for ''${supply}"
                  rc=1
              else
                  supply_send_build "$cid" "BUILDDRV ''${vm_name} ''${drv}" || rc=1
              fi
              [[ $started -eq 1 ]] && { cmd_stop "$supply" || true; }
              if [[ $rc -ne 0 ]]; then
                  log_error "Tier build failed; ''${vm_name} keeps its previous build"
                  # A tier supply VM is offline: what the host store lacks (often the build
                  # toolchain after a host GC) has to come through the host supply VM first.
                  build_failure_hint "$SUPPLY_LAST_LOG" "$drv"
                  return 1
              fi
              if [[ ! -d "$tier_path" || -L "$tier_path" ]]; then
                  log_error "Built system is missing from the ''${tier} store: ''${tier_path}"
                  return 1
              fi
              log_detail "System built in $(timer_end "$step")s"
          fi

          if is_headless "$vm_name"; then
              log_detail "''${BOLD}[4/4]''${NC} Store view and runner"
          else
              log_detail "''${BOLD}[4/4]''${NC} Store view, runner and app list"
          fi
          # The view gets the new closure before current and tier-system move, so the recorded
          # build always has a complete view (start's exact sync reads tier-system).
          tier_view_sync "$vm_name" add "$tier_system" || return 1
          local old_system
          old_system=$(cat "/var/lib/microvms/''${vm_name}/tier-system" 2>/dev/null || true)
          vm_link "$vm_name" current "$runner"
          # cmd_switch finds the system and its registration through this (tier store path).
          printf '%s\n' "$tier_system" | sudo install -m 644 /dev/stdin "/var/lib/microvms/''${vm_name}/tier-system"
          if is_headless "$vm_name"; then
              sudo rm -f "/var/lib/microvms/''${vm_name}/apps.tsv"
          else
              tier_write_apps "$vm_name" "$tier" "$tier_system"
          fi
          gen_record "$vm_name" "$host_part" "$tier_system"
          root_flake_inputs
          log_detail "Runner: $runner"
          show_diff "$old_system" "$tier_system" "$tier"
          build_summary "$vm_name" "$(timer_end "''${build_t0:-$start}")"
          build_apply_hint "$vm_name"
      }

      # A fresh install puts a tier VM's build in place without running it (the installer): the
      # host part in the host store, the system in its tier store, both paths in
      # /var/lib/microvms/<vm>/tier-prebuilt. This does the last step of a tier build for it
      # (store view, links, generation), with no evaluation or network, so the VM boots its
      # own build on first boot (hydrix-firstboot-vms runs it before any autostart).
      cmd_tier_adopt() {
          local vm_name="$1" marker host_part tier_system tier runner
          marker="/var/lib/microvms/''${vm_name}/tier-prebuilt"
          if [[ ! -f "$marker" ]]; then
              log_error "No prebuilt tier build for ''${vm_name}: shard -b ''${vm_name}"
              return 1
          fi
          read -r host_part tier_system < "$marker"
          tier=$(vm_store_tier "$vm_name")
          if [[ -z "$tier" ]]; then
              log_error "''${vm_name} is not on a store tier"
              return 1
          fi
          if [[ ! "$host_part" =~ ^/nix/store/[a-z0-9]{32}- || ! -d "$host_part" ]]; then
              log_error "Prebuilt host part of ''${vm_name} is missing: ''${host_part}"
              return 1
          fi
          if [[ ! -d "''${TIER_STORES}/''${tier}''${tier_system}" || -L "''${TIER_STORES}/''${tier}''${tier_system}" ]]; then
              log_error "Prebuilt system of ''${vm_name} is missing from the ''${tier} store: ''${tier_system}"
              return 1
          fi
          vm_link "$vm_name" tier-host "$host_part"
          runner=$(readlink -f "/var/lib/microvms/''${vm_name}/tier-host/runner")
          if [[ ! -x "$runner/bin/microvm-run" ]]; then
              log_error "Host part has no runner: /var/lib/microvms/''${vm_name}/tier-host"
              return 1
          fi
          tier_view_sync "$vm_name" add "$tier_system" || return 1
          vm_link "$vm_name" current "$runner"
          printf '%s\n' "$tier_system" | sudo install -m 644 /dev/stdin "/var/lib/microvms/''${vm_name}/tier-system"
          gen_record "$vm_name" "$host_part" "$tier_system"
          sudo rm -f "$marker"
          log_success "''${vm_name}: prebuilt build in place"
      }

      # Copy store paths and their closures into the host cache. Unsigned: tier supply VMs read
      # it read-only and trusted (?trusted=1, microvm-supply.nix); only host root writes it.
      # --derivation first: copy .drv files with their recipe closures instead of outputs.
      host_cache_copy() {
          local copy_mode=()
          [[ "''${1:-}" == --derivation ]] && { copy_mode=(--derivation); shift; }
          if is_running "$SUPPLY_NAME"; then
              log_error "Stop ''${SUPPLY_NAME} first (it holds the host store)"
              return 1
          fi
          # A reader's Nix creates these when it opens the cache and drops the cache when it
          # can't: the tier supply VMs mount it read-only.
          sudo install -d -m 755 "''${HOST_CACHE}"/{nar,realisations,log}
          printf '%s\n' "$@" \
              | sudo xargs -r nix copy "''${copy_mode[@]}" --to "file://''${HOST_CACHE}?compression=zstd"
      }

      # Export to the host cache what a tier VM's system can take from the host store instead
      # of building. Walks the derivation graph from the top, as substitution does: where the
      # host has every output a derivation is needed for, those outputs (with their closures)
      # are exported and the walk stops there; otherwise it continues into that derivation's
      # inputs. Nothing outside the VM's own graph reaches the cache.
      # The recipes go too (the .drv closure, with the sources they reference): the tier supply VM
      # builds from them and never evaluates the flake (BUILDDRV).
      cache_export_tier() {
          local vm_name="$1" drv="''${2:-}" paths=()
          local attr="nixosConfigurations.''${vm_name}.config.system.build.tierSystem"
          if [[ -z "$drv" ]]; then
              drv=$(nix eval --raw "''${FLAKE_DIR}#''${attr}.drvPath") || return 1
          fi
          log_detail "Exporting the build recipes of ''${vm_name}..."
          host_cache_copy --derivation "$drv" || { log_error "Recipe export failed"; return 1; }
          mapfile -t paths < <(nix derivation show -r "''${drv}^*" 2>/dev/null \
              | python3 ${./lib/tier-export-walk.py} "$drv")
          if [[ ''${#paths[@]} -eq 0 ]]; then
              log_detail "Nothing to export: the host has none of it"
              return 0
          fi
          local before after step
          step=$(timer_start)
          before=$(sudo find "$HOST_CACHE" -maxdepth 1 -name '*.narinfo' | wc -l)
          log_detail "''${#paths[@]} paths shared with the host store, copying them with their closures..."
          host_cache_copy "''${paths[@]}" || { log_error "Host cache export failed"; return 1; }
          after=$(sudo find "$HOST_CACHE" -maxdepth 1 -name '*.narinfo' | wc -l)
          log_detail "Exported $((after - before)) new paths in $(timer_end "$step")s (cache: $(sudo du -sh "$HOST_CACHE" | cut -f1))"
      }

      # Host binary cache, exported for tier supply VMs (unsigned, read trusted and read-only).
      # Only the host writes it; caches flow down, the host never substitutes from a tier.
      cmd_cache() {
          local sub="''${1:-help}"
          [[ $# -gt 0 ]] && shift
          case "$sub" in
              export)
                  local paths=() arg vm sys
                  [[ $# -eq 0 ]] && set -- system
                  for arg in "$@"; do
                      case "$arg" in
                          system)
                              paths+=("$(readlink -f /run/current-system)")
                              ;;
                          /nix/store/*)
                              paths+=("$arg")
                              ;;
                          *)
                              vm=$(resolve_vm_name "$arg")
                              if [[ -n "$(vm_store_tier "$vm")" ]]; then
                                  cache_export_tier "$vm" || return 1
                                  continue
                              fi
                              sys=$(readlink -f "/var/lib/microvms/''${vm}/current/share/microvm/system" 2>/dev/null || true)
                              if [[ -z "$sys" ]]; then
                                  log_error "''${vm} has no system in the host store (a tier VM, or not built)"
                                  return 1
                              fi
                              paths+=("$sys")
                              ;;
                      esac
                  done
                  [[ ''${#paths[@]} -eq 0 ]] && return 0
                  log "Exporting ''${#paths[@]} closure(s) to ''${HOST_CACHE}..."
                  local start
                  start=$(timer_start)
                  host_cache_copy "''${paths[@]}" || return 1
                  log_time "Exported in ''${BOLD}$(timer_end "$start")s''${NC}, cache: $(sudo du -sh "$HOST_CACHE" | cut -f1)"
                  ;;
              clear)
                  sudo find "$HOST_CACHE" -mindepth 1 ! -name nix-cache-info -delete
                  sudo install -d -m 755 "''${HOST_CACHE}"/{nar,realisations,log}
                  log_success "Host cache cleared"
                  ;;
              status)
                  echo "  Host cache: $(sudo du -sh "$HOST_CACHE" 2>/dev/null | cut -f1)"
                  local d
                  for d in "$TIER_STORES"/*/; do
                      [[ -d "$d" ]] || continue
                      echo "  Tier $(basename "$d"): $(sudo du -sh "$d" 2>/dev/null | cut -f1)"
                  done
                  ;;
              *)
                  echo "Usage: shard cache <export [system|<vm>|<store path>...]|clear|status>"
                  echo "  export with no argument exports the host system closure."
                  ;;
          esac
      }

      # A microvm.nix runner (has bin/microvm-run), not some other build output.
      is_microvm_runner() { [[ -x "$1/bin/microvm-run" ]]; }

      # Point /var/lib/microvms/<vm>/<name> at a store path, recreating the directory
      # structure tmpfiles would (needed after a purge).
      vm_link() {
          local vm_name="$1" name="$2" path="$3"
          sudo mkdir -p "/var/lib/microvms/''${vm_name}/config"
          sudo chown microvm:kvm "/var/lib/microvms/''${vm_name}"
          sudo chown root:root "/var/lib/microvms/''${vm_name}/config"
          sudo chmod 755 "/var/lib/microvms/''${vm_name}" "/var/lib/microvms/''${vm_name}/config"
          sudo ln -sfn "$path" "/var/lib/microvms/''${vm_name}/''${name}"
      }

      # Build microVM
      cmd_build() {
          local vm_name="$1"
          # The outermost call's start (dynamic scope: the supply VM flow calls back in)
          local build_t0="''${build_t0:-$(timer_start)}"
          engagement_prompt "$vm_name" || return 1
          # A VM built before generations existed keeps its current build as generation 1
          gen_adopt "$vm_name"

          # Offline host: missing flake sources come through the supply VM before anything
          # evaluates (once per run; the supply VM's own flow already holds the lock).
          if [[ -z "''${_HYDRIX_SUPPLY_LOCK:-}" && -z "''${_HYDRIX_INPUTS_CHECKED:-}" ]] && host_is_isolated; then
              cmd_supply_inputs || return 1
              export _HYDRIX_INPUTS_CHECKED=1
          fi

          # Auto-provision the LUKS-encrypted home volume before building, if this VM
          # declares hydrix.microvm.encryption.enable and doesn't have one yet. Runs
          # first, before the isolated-host reroute below, since it's a pure host-side
          # operation unrelated to what's built inside the supply VM. This also means
          # it's already a no-op by the time cmd_supply_build's own
          # _HYDRIX_SUPPLY_FLOW=1 host-registration call reaches this same function
          # (the file will already exist from this first pass).
          # The `|| echo "false"` fallback makes this a no-op for VM types that don't
          # declare hydrix.microvm.encryption at all (router/supply/infra VMs built
          # via mkMicrovmRouter/mkMicrovmSupply/mkInfraVm don't import
          # microvm-profile-options.nix).
          local luks_path="/var/lib/microvms/''${vm_name}/home.luks"
          if [[ ! -f "$luks_path" ]]; then
              local enc_enabled
              enc_enabled=$(nix eval --json "''${FLAKE_DIR}#nixosConfigurations.''${vm_name}.config.hydrix.microvm.encryption.enable" 2>/dev/null || echo "false")
              if [[ "$enc_enabled" == "true" ]]; then
                  log "Encryption enabled for ''${vm_name}, no encrypted volume found, setting one up..."
                  if ! _HYDRIX_AUTO_ENCRYPT=1 cmd_encrypt_setup "$vm_name"; then
                      log_error "Encrypted volume setup failed"
                      return 1
                  fi
              fi
          fi

          # Tier VM: the system is built in its tier store first (cmd_tier_build), then
          # the runner continues below.
          local tier
          tier=$(vm_store_tier "$vm_name")
          if [[ -n "$tier" && "''${_HYDRIX_TIER_FLOW:-}" != "1" ]]; then
              cmd_tier_build "$vm_name" "$tier"
              return
          fi

          # Host isolated: route through supply VM (skip if already inside supply flow).
          # The supply VM too: its existing build runs and builds the new one, since the host
          # cannot fetch whatever a garbage collection took (sources, build tools). Only its
          # very first build (no current yet) builds on the host.
          if [[ "''${_HYDRIX_SUPPLY_FLOW:-}" != "1" ]] && \
             host_is_isolated && \
             { ! is_supply "$vm_name" || [[ -e "/var/lib/microvms/''${vm_name}/current" ]]; }; then
              log_detail "Host isolated, routing build through supply VM"
              cmd_supply_build "$vm_name"
              return
          fi

          # Supply VM: need host nix-daemon running to build the VM image
          # (different from when supply is RUNNING, when we need it stopped)
          if is_supply "$vm_name" && ! host_daemon_running; then
              log "Starting host nix-daemon (needed to build VM image)..."
              # Remount store read-only first if it's still rw
              restore_store_ro || true
              sudo systemctl start nix-daemon.socket
          fi

          log_detail "Building ''${BOLD}''${vm_name}''${NC} on the host..."
          local start
          start=$(timer_start)

          # Isolated host has no network, so never ask a substituter (an unreachable
          # one fails the build). Everything comes from the store or builds locally.
          local offline=()
          host_is_isolated && offline=(--offline)

          local out_link="/tmp/''${vm_name}"
          if ! nom build "''${offline[@]}" "''${FLAKE_DIR}#nixosConfigurations.''${vm_name}.$(vm_build_attr "$vm_name")" -o "$out_link"; then
              log_error "Build failed"
              return 1
          fi

          log_detail "Host build: $(timer_end "$start")s"

          # Resolve to the store path (systemd has PrivateTmp, can't see /tmp). The out-link is
          # only a GC root until current or tier-host points at the build: dropped below, so
          # /tmp keeps no roots that outlive the VM's own links (or its name).
          local store_path
          store_path=$(readlink -f "$out_link")

          # Tier VM: its system is not built yet, so current stays; cmd_tier_build links it
          # once the system is in the tier store. tier-host is a GC root for the kernel
          # outputs (host/microvm/default.nix).
          if [[ -n "$(vm_store_tier "$vm_name")" ]]; then
              vm_link "$vm_name" tier-host "$store_path"
              rm -f "$out_link" 2>/dev/null || true
              log_detail "Host part built: $store_path"
              return 0
          fi

          # A host-store runner links its system (share/microvm/system) OR packs a
          # self-contained store disk (microvm-store-disk.* for storeOnDisk = true).
          # A tier runner has neither: hitting that here means the flake moved this VM
          # onto a store tier before the host registry was rebuilt.
          if is_microvm_runner "$store_path" && [[ ! -e "$store_path/share/microvm/system" ]] \
             && ! grep -q 'microvm-store-disk\.' "$store_path/bin/microvm-run" 2>/dev/null; then
              log_error "''${vm_name} now runs from a store tier, but the host registry does not list it yet"
              log "Run rebuild first (the registry comes from the host config), then: shard -b ''${vm_name}"
              log "Nothing was linked; ''${vm_name} keeps its previous build."
              return 1
          fi

          local old_system
          old_system=$(readlink -f "/var/lib/microvms/''${vm_name}/current/share/microvm/system" 2>/dev/null || true)
          vm_link "$vm_name" current "$store_path"
          rm -f "$out_link" 2>/dev/null || true
          gen_record "$vm_name" "$store_path"
          root_flake_inputs
          # Only tier VMs have one (cmd_tier_build); a VM moved off a tier reads its system again.
          sudo rm -f "/var/lib/microvms/''${vm_name}/apps.tsv"

          log_detail "Runner: $store_path"
          show_diff "$old_system" "$(readlink -f "$store_path/share/microvm/system" 2>/dev/null || true)"
          build_summary "$vm_name" "$(timer_end "$build_t0")"
          build_apply_hint "$vm_name"
      }

      # Start microVM
      # Return /nix/store to read-only after the supply VM had it read-write.
      # Retries while virtiofsd releases it, then checks the result: a store
      # left writable must never pass silently.
      restore_store_ro() {
          local i
          for i in 1 2 3 4 5; do
              if findmnt -no OPTIONS /nix/store | grep -qE '(^|,)ro(,|$)'; then
                  return 0
              fi
              sudo mount -o remount,ro,bind /nix/store 2>/dev/null || sleep 1
          done
          if findmnt -no OPTIONS /nix/store | grep -qE '(^|,)ro(,|$)'; then
              return 0
          fi
          log_error "/nix/store is still read-write on the host (remount busy)"
          log "Restore it with: sudo mount -o remount,ro,bind /nix/store"
          log "A reboot also restores it."
          return 1
      }

      # Unlock the VM's encrypted home volume if it has one and it is closed.
      # Every path that starts the service goes through here (start, restart).
      ensure_unlocked() {
          local vm_name="$1"
          local luks_path="/var/lib/microvms/''${vm_name}/home.luks"
          local mapper_name="vm-''${vm_name}-home"

          # The built runner's qemu -drive args hardcode /dev/mapper/vm-<name>-home
          # when encryption.enable is set at build time (microvm-profile-base.nix,
          # autoCreate = false, the host must have already luksOpen'd it). Detect
          # that expectation directly from the runner so a missing LUKS container
          # (e.g. after `shard purge`, which deletes *.luks) fails fast with a
          # clear message instead of crash-looping to a display-service timeout.
          if grep -q "/dev/mapper/''${mapper_name}" \
              "/var/lib/microvms/''${vm_name}/current/bin/microvm-run" 2>/dev/null \
              && [[ ! -f "$luks_path" ]]; then
              log_error "''${vm_name} expects an encrypted home volume (/dev/mapper/''${mapper_name}) but no LUKS container exists at ''${luks_path}"
              log "This usually happens after 'shard purge ''${vm_name}'. Run: shard encrypt-setup ''${vm_name}"
              return 1
          fi

          if [[ -f "$luks_path" ]]; then
              if [[ -b "/dev/mapper/''${mapper_name}" ]]; then
                  log "Encrypted volume already unlocked"
              else
                  log "Unlocking encrypted volume for ''${BOLD}''${vm_name}''${NC}..."
                  if ! sudo ${pkgs.cryptsetup}/bin/cryptsetup luksOpen "$luks_path" "$mapper_name"; then
                      log_error "Failed to unlock encrypted volume"
                      return 1
                  fi
                  log_success "Volume unlocked"
              fi
          fi
          return 0
      }

      # A tier supply VM writes its tier store through a virtiofsd running as host root; the
      # stores must be mounted nosuid,nodev first (hydrix-tier-stores-nosuid.service), or a
      # supply could leave a working setuid file or device node on the host.
      check_tier_stores() {
          local vm_name="$1" opts
          [[ -n "$(registry_field "$vm_name" buildsTier)" ]] || return 0
          opts=",$(findmnt -no OPTIONS --target "$TIER_STORES" 2>/dev/null),"
          if [[ "$opts" != *,nosuid,* || "$opts" != *,nodev,* ]]; then
              log_error "''${TIER_STORES} is not mounted nosuid,nodev: not starting ''${vm_name}"
              # restart: the unit stays active (RemainAfterExit), so start would do nothing.
              log "Mount it with: sudo systemctl restart hydrix-tier-stores-nosuid"
              return 1
          fi
      }

      # A tier VM's store share is its own view, /var/lib/hydrix/stores/views/<vm>/nix/store:
      # only its closure, hard-linked from the tier store (scripts/lib/tier-view.py), so it
      # never sees another tier VM's packages, systems or recipes. "add" may run while the VM
      # runs (nothing it booted with goes away); "exact" also drops what the closure no longer
      # needs and runs only while the VM is stopped. The tier system defaults to the recorded
      # last build; cmd_tier_build passes the new one before recording it.
      tier_view_sync() {
          local vm_name="$1" mode="$2" ts="''${3:-}" tier root reg out
          if [[ -n "$(registry_field "$vm_name" buildsTier)" ]]; then
              supply_view_sync "$vm_name" "$mode"
              return
          fi
          tier=$(vm_store_tier "$vm_name")
          [[ -n "$tier" ]] || return 0
          root="''${TIER_STORES}/''${tier}"
          if [[ -z "$ts" && ! -e "/var/lib/microvms/''${vm_name}/tier-system" ]] \
              && [[ -e "/var/lib/microvms/''${vm_name}/current/share/microvm/system" ]]; then
              # Moved to a tier, not rebuilt yet: its host-store build still boots as before.
              log "''${vm_name} runs its host-store build until shard -b ''${vm_name} moves it to the ''${tier} store"
              return 0
          fi
          [[ -n "$ts" ]] || ts=$(cat "/var/lib/microvms/''${vm_name}/tier-system" 2>/dev/null || true)
          if [[ ! "$ts" =~ ^/nix/store/[a-z0-9]{32}-hydrix-tier-system$ ]]; then
              log_error "''${vm_name} has no tier build yet: shard -b ''${vm_name}"
              return 1
          fi
          reg=$(readlink "''${root}''${ts}/registration" 2>/dev/null || true)
          if [[ -L "''${root}''${ts}" || ! "$reg" =~ ^/nix/store/[a-z0-9]{32}-closure-info$ ]]; then
              log_error "No usable tier build for ''${vm_name} in the ''${tier} store: shard -b ''${vm_name}"
              return 1
          fi
          if ! out=$(sudo ${pkgs.python3}/bin/python3 ${./lib/tier-view.py} \
                  "$root" "''${TIER_VIEWS}/''${vm_name}/nix/store" "$reg" "$mode" 2>&1); then
              log_error "Store view of ''${vm_name} failed:"
              printf '%s\n' "$out" | tail -n 5 | LC_ALL=C tr -d '\000-\010\013-\037\177'
              return 1
          fi
          log "Store view: $(printf '%s' "$out" | LC_ALL=C tr -d '\000-\010\013-\037\177')"
      }

      # A tier supply VM's own store share (microvm-supply.nix): a copy of its runner's closure
      # from the host store, so it never sees the rest of the host store. Copied, not linked:
      # hard links cannot leave the /nix/store mount (on btrfs the copies are reflinks).
      # Root reads the closure: the host nix-daemon may be stopped for the host supply VM.
      supply_view_sync() {
          local vm_name="$1" mode="$2" runner closure list out rc=0
          runner=$(readlink -f "/var/lib/microvms/''${vm_name}/current" 2>/dev/null || true)
          if [[ ! "$runner" =~ ^/nix/store/[a-z0-9]{32}- ]]; then
              log_error "''${vm_name} is not built yet: shard -b ''${vm_name}"
              return 1
          fi
          if ! closure=$(sudo nix-store -qR "$runner"); then
              log_error "Could not read the closure of ''${vm_name}: ''${runner}"
              return 1
          fi
          list=$(mktemp)
          printf '%s\n' "$closure" > "$list"
          out=$(sudo ${pkgs.python3}/bin/python3 ${./lib/tier-view.py} \
              --copy "$list" "''${TIER_VIEWS}/''${vm_name}/nix/store" "$mode" 2>&1) || rc=$?
          rm -f "$list"
          if [[ $rc -ne 0 ]]; then
              log_error "Store view of ''${vm_name} failed:"
              printf '%s\n' "$out" | tail -n 5 | LC_ALL=C tr -d '\000-\010\013-\037\177'
              return 1
          fi
          log "Store view: $(printf '%s' "$out" | LC_ALL=C tr -d '\000-\010\013-\037\177')"
      }

      # The launcher reads a VM's .desktop entries from its system, which is not in the host
      # store for a tier VM; tier-apps reads them from the tier store, which a tier supply VM
      # writes, so it resolves every link inside it and checks each name and command.
      tier_write_apps() {
          local vm_name="$1" tier="$2" tier_system="$3" apps
          if apps=$(python3 ${./lib/tier-apps.py} "''${TIER_STORES}/''${tier}" "$tier_system" "''${SUDO_USER:-$USER}"); then
              printf '%s\n' "$apps" | sudo install -m 644 /dev/stdin "/var/lib/microvms/''${vm_name}/apps.tsv"
              log "$(printf '%s\n' "$apps" | grep -c .) apps for the launcher"
          else
              log_warn "Could not list ''${vm_name}'s apps; the launcher will not show them"
          fi
      }

      # GC roots for the flake inputs this host has fetched (lib/flake-input-roots.py): a
      # isolated host evaluates offline, so no garbage collection may take a source it
      # cannot download again. Only fetched inputs: rooting all of flake.lock would fetch
      # inputs evaluation never touches.
      root_flake_inputs() {
          [[ -f "''${FLAKE_DIR}/flake.lock" ]] || return 0
          local out
          if out=$(sudo ${pkgs.python3}/bin/python3 ${./lib/flake-input-roots.py} "${pkgs.nix}/bin" \
                  "''${FLAKE_DIR}/flake.lock" /nix/var/nix/gcroots/hydrix-inputs 2>&1); then
              log "$out"
          else
              log_warn "Could not root the flake inputs: $(printf '%s\n' "$out" | tail -n 1)"
          fi
      }

      # After a build: a running VM keeps its system until it switches or restarts
      build_apply_hint() {
          local short
          # shard -r applies it right after
          [[ "''${_HYDRIX_APPLYING:-}" == 1 ]] && return 0
          short=$(vm_short_name "$1")
          if is_running "$1"; then
              echo -e "  ''${DIM}''${short} still runs its previous system. Apply:''${NC} shard -w ''${short} (live) or shard -R ''${short} (restart)"
          else
              echo -e "  ''${DIM}To start:''${NC} shard -s ''${short}"
          fi
      }

      # nh-style package diff between a VM's previous and new system: versions from
      # nix store diff-closures, laid out by lib/closure-diff.awk. A tier VM's systems
      # are in its tier's chroot store, read read-only. Sets BUILD_CLOSURE_SIZE (bytes)
      # for build_summary.
      show_diff() {
          local old="$1" new="$2" tier="''${3:-}" store=() as=() old_size
          if [[ -n "$tier" ]]; then
              store=(--extra-experimental-features read-only-local-store
                  --store "local?root=''${TIER_STORES}/''${tier}&read-only=true")
              as=(sudo)
          fi
          BUILD_CLOSURE_SIZE=$("''${as[@]}" nix path-info -S "''${store[@]}" "$new" 2>/dev/null | awk '{print $NF}' || true)
          [[ -n "$old" ]] || return 0
          if [[ "$old" == "$new" ]]; then
              log "No changes: same system as the previous build"
              return 0
          fi
          old_size=$("''${as[@]}" nix path-info -S "''${store[@]}" "$old" 2>/dev/null | awk '{print $NF}' || true)
          [[ -n "$old_size" && -n "$BUILD_CLOSURE_SIZE" ]] || return 0
          step "Comparing changes"
          echo -e "''${RED}<<<''${NC} $old"
          echo -e "''${GREEN}>>>''${NC} $new"
          "''${as[@]}" nix store diff-closures "''${store[@]}" "$old" "$new" 2>/dev/null \
              | awk -v color="$COLOR" -v old_size="$old_size" -v new_size="$BUILD_CLOSURE_SIZE" \
                  -f ${./lib/closure-diff.awk} || true
      }

      # The line closing a VM build: its generation, time and closure size.
      build_summary() {
          local vm_name="$1" secs="$2" gen line
          gen=$(gen_numbers "$vm_name" | tail -n 1)
          line="$(vm_short_name "$vm_name"): generation ''${gen:-?}, built in ''${secs}s"
          if [[ -n "''${BUILD_CLOSURE_SIZE:-}" ]]; then
              line+=", closure $(awk -v b="$BUILD_CLOSURE_SIZE" 'BEGIN { split("B KiB MiB GiB TiB", u, " ")
                  for (i = 1; b >= 1024 && i < 5; i++) b /= 1024; printf "%.1f %s", b, u[i] }')"
          fi
          step "$line"
      }

      # ===== Generations =====
      # Every build that moves current is a generation: /var/lib/microvms/<vm>/generations/<N>/
      # with host (the runner, or tier-host for a tier VM), system (tier VMs: the system's
      # tier store path) and created. Each one is a GC root in the host store
      # (/nix/var/nix/gcroots/microvm/gen-<vm>-<N>) and, for a tier VM, in its tier store
      # (gcroots/hydrix/<vm>-gen<N>), so switching back needs no rebuild until it is purged.
      # A running VM keeps its runner through booted and its system through its view
      # (hardlinks), so only the generation current points at is never purged.
      gen_dir() { echo "/var/lib/microvms/$1/generations"; }

      gen_numbers() {
          local d
          d=$(gen_dir "$1")
          [[ -d "$d" ]] || return 0
          find "$d" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2>/dev/null \
              | grep -E '^[0-9]+$' | sort -n || true
      }

      # The runner a generation boots: tier-host/runner for a tier build, else host itself
      gen_runner() {
          local g
          g="$(gen_dir "$1")/$2"
          if [[ -f "$g/system" ]]; then
              readlink -f "$g/host/runner" 2>/dev/null || true
          else
              readlink -f "$g/host" 2>/dev/null || true
          fi
      }

      gen_record() {
          local vm_name="$1" host="$2" system="''${3:-}" created="''${4:-}" d last n tier
          d=$(gen_dir "$vm_name")
          last=$(gen_numbers "$vm_name" | tail -n 1)
          if [[ -n "$last" && "$(readlink "$d/$last/host" 2>/dev/null || true)" == "$host" \
                && "$(cat "$d/$last/system" 2>/dev/null || true)" == "$system" ]]; then
              return 0
          fi
          n=$(( ''${last:-0} + 1 ))
          sudo install -d -m 755 "$d/$n"
          sudo ln -sfn "$host" "$d/$n/host"
          if [[ -n "$system" ]]; then
              printf '%s\n' "$system" | sudo install -m 644 /dev/stdin "$d/$n/system"
          fi
          [[ -n "$created" ]] || created=$(date '+%Y-%m-%d %H:%M')
          printf '%s\n' "$created" | sudo install -m 644 /dev/stdin "$d/$n/created"
          sudo ln -sfn "$d/$n/host" "/nix/var/nix/gcroots/microvm/gen-''${vm_name}-''${n}"
          if [[ -n "$system" ]]; then
              tier=$(vm_store_tier "$vm_name")
              sudo install -d -m 755 "''${TIER_STORES}/''${tier}/nix/var/nix/gcroots/hydrix"
              sudo ln -sfn "$system" "''${TIER_STORES}/''${tier}/nix/var/nix/gcroots/hydrix/''${vm_name}-gen''${n}"
          fi
          log_detail "Recorded as generation ''${BOLD}''${n}''${NC} (shard -g list ''${vm_name})"
          gen_prune "$vm_name"
      }

      # Remove one generation: its record and its GC roots (host store and, for a tier VM,
      # its tier store). The space comes back at the next collection.
      gen_drop() {
          local vm_name="$1" n="$2" tier
          if [[ "$(gen_protected "$vm_name")" == "$n" ]]; then
              log_warn "Generation ''${n} of ''${vm_name} is protected, kept (shard -g unprotect)"
              return 0
          fi
          tier=$(vm_store_tier "$vm_name")
          sudo rm -f "/nix/var/nix/gcroots/microvm/gen-''${vm_name}-''${n}"
          if [[ -n "$tier" ]]; then
              sudo rm -f "''${TIER_STORES}/''${tier}/nix/var/nix/gcroots/hydrix/''${vm_name}-gen''${n}"
          fi
          sudo rm -rf -- "$(gen_dir "$vm_name")/''${n:?}"
      }

      # Drop the oldest generations beyond KEEP_GENERATIONS (current always stays): their
      # records and GC roots only. The space comes back at the next collection.
      gen_prune() {
          local vm_name="$1" d current others drop=() a
          [[ "$KEEP_GENERATIONS" -gt 0 ]] || return 0
          d=$(gen_dir "$vm_name")
          current=" $(gen_current "$vm_name" | tr '\n' ' ') $(gen_running "$vm_name") $(gen_protected "$vm_name") "
          others=$(for a in $(gen_numbers "$vm_name"); do [[ "$current" == *" $a "* ]] || echo "$a"; done)
          # current takes one of the kept places
          local keep_others=$(( KEEP_GENERATIONS - 1 ))
          # shellcheck disable=SC2207
          drop=($(printf '%s\n' "$others" | grep . | head -n -"$keep_others" || true))
          [[ ''${#drop[@]} -gt 0 ]] || return 0
          for a in "''${drop[@]}"; do
              gen_drop "$vm_name" "$a"
          done
          log_detail "Dropped generation(s) ''${drop[*]} (keeping ''${KEEP_GENERATIONS}; space frees at the next shard -g gc)"
      }

      # A VM built before generations existed: its current build becomes generation 1.
      gen_adopt() {
          local vm_name="$1" dir="/var/lib/microvms/$1" host system=""
          [[ -z "$(gen_numbers "$vm_name")" ]] || return 0
          if [[ -n "$(vm_store_tier "$vm_name")" ]]; then
              [[ -L "$dir/tier-host" && -f "$dir/tier-system" && -L "$dir/current" ]] || return 0
              host=$(readlink "$dir/tier-host")
              system=$(cat "$dir/tier-system")
              # A VM just moved to a tier still has its host-store runner as current
              [[ "$(readlink -f "$dir/current")" == "$(readlink -f "$host/runner")" ]] || return 0
          else
              [[ -L "$dir/current" ]] || return 0
              host=$(readlink "$dir/current")
          fi
          [[ -e "$host" ]] || return 0
          # Dated by when current was linked, not now
          gen_record "$vm_name" "$host" "$system" \
              "$(date -d "@$(stat -c %Y "$dir/current")" '+%Y-%m-%d %H:%M')"
      }

      # Generation numbers current points at (runner and, for a tier VM, system)
      gen_current() {
          local vm_name="$1" dir="/var/lib/microvms/$1" cur sys n
          cur=$(readlink -f "$dir/current" 2>/dev/null || true)
          sys=$(cat "$dir/tier-system" 2>/dev/null || true)
          [[ -n "$(vm_store_tier "$vm_name")" ]] || sys=""
          for n in $(gen_numbers "$vm_name"); do
              [[ "$(gen_runner "$vm_name" "$n")" == "$cur" \
                 && "$(cat "$(gen_dir "$vm_name")/$n/system" 2>/dev/null || true)" == "$sys" ]] && echo "$n"
          done
          return 0
      }

      # Infra VMs (headless, supply VMs) keep their last good generation, the newest one that
      # booted and answered (vm-switch STATUS), immutable: chattr +i on its record and on a
      # directory holding its GC root in the host store and, for a tier VM, in its tier
      # store (chattr does not apply to symlinks). Neither shard nor rm -rf removes it until
      # shard -g unprotect <vm>. The number is kept in generations/protected.
      gen_protected() { cat "$(gen_dir "$1")/protected" 2>/dev/null || true; }

      gen_protect_dirs() {
          local vm_name="$1" tier
          echo "/nix/var/nix/gcroots/microvm/protected-''${vm_name}"
          tier=$(vm_store_tier "$vm_name")
          [[ -z "$tier" ]] || echo "''${TIER_STORES}/''${tier}/nix/var/nix/gcroots/hydrix/protected-''${vm_name}"
      }

      gen_unprotect() {
          local vm_name="$1" n pd
          n=$(gen_protected "$vm_name")
          [[ -n "$n" ]] || return 0
          sudo ${pkgs.e2fsprogs}/bin/chattr -i "$(gen_dir "$vm_name")/$n" 2>/dev/null || true
          # Every tier store, not only the registry's: a VM gone from the flake has no tier
          for pd in "/nix/var/nix/gcroots/microvm/protected-''${vm_name}" \
                    "''${TIER_STORES}"/*/nix/var/nix/gcroots/hydrix/"protected-''${vm_name}"; do
              [[ -d "$pd" ]] || continue
              sudo ${pkgs.e2fsprogs}/bin/chattr -i "$pd" 2>/dev/null || true
              sudo rm -rf -- "$pd"
          done
          sudo rm -f "$(gen_dir "$vm_name")/protected"
      }

      gen_protect() {
          local vm_name="$1" n="$2" d host system pd tier
          d=$(gen_dir "$vm_name")
          [[ -d "$d/$n" ]] || return 0
          [[ "$(gen_protected "$vm_name")" == "$n" ]] && return 0
          gen_unprotect "$vm_name"
          host=$(readlink -f "$d/$n/host" 2>/dev/null || true)
          system=$(cat "$d/$n/system" 2>/dev/null || true)
          tier=$(vm_store_tier "$vm_name")
          while IFS= read -r pd; do
              sudo install -d -m 755 "$pd"
              if [[ "$pd" == /nix/var/* ]]; then
                  [[ -n "$host" ]] && sudo ln -sfn "$host" "$pd/host"
              else
                  [[ -n "$system" ]] && sudo ln -sfn "$system" "$pd/system"
              fi
          done < <(gen_protect_dirs "$vm_name")
          printf '%s\n' "$n" | sudo install -m 644 /dev/stdin "$d/protected"
          local dirs=()
          mapfile -t dirs < <(gen_protect_dirs "$vm_name")
          local chattr_err
          if chattr_err=$(sudo ${pkgs.e2fsprogs}/bin/chattr +i "$d/$n" "''${dirs[@]}" 2>&1); then
              log "Generation ''${BOLD}''${n}''${NC} booted fine: protected (shard -g unprotect $(vm_short_name "$vm_name"))"
          else
              log_warn "Could not set the immutable flag on generation ''${n}; shard still keeps it: ''${chattr_err}"
          fi
      }

      # After an infra VM started: protect the generation it runs once it answers.
      gen_mark_good() {
          local vm_name="$1" n _
          is_headless "$vm_name" || is_supply "$vm_name" || return 0
          gen_adopt "$vm_name"
          for _ in $(seq 1 30); do
              [[ -n "$(vm_live_system "$vm_name")" ]] && break
              sleep 1
          done
          [[ -n "$(vm_live_system "$vm_name")" ]] || return 0
          n=$(gen_running "$vm_name")
          [[ -n "$n" ]] && gen_protect "$vm_name" "$n"
          return 0
      }

      # The registry key (surf, pentest-task1, supply...) for a VM name, for examples
      vm_short_name() {
          local k
          k=$(jq -r --arg v "$1" 'to_entries[] | select(.value.vmName == $v) | .key' "$VM_REGISTRY" 2>/dev/null | head -1)
          echo "''${k:-$1}"
      }

      # A generation's NixOS system: from its tier store entry, or the runner's own link
      gen_system() {
          local vm_name="$1" n="$2" sys tier
          sys=$(cat "$(gen_dir "$vm_name")/$n/system" 2>/dev/null || true)
          if [[ -n "$sys" ]]; then
              tier=$(vm_store_tier "$vm_name")
              [[ -n "$tier" ]] && readlink "''${TIER_STORES}/''${tier}''${sys}/system" 2>/dev/null || true
          else
              readlink -f "$(gen_runner "$vm_name" "$n")/share/microvm/system" 2>/dev/null || true
          fi
      }

      # The system the running VM has live (its /run/current-system, from the switch
      # service). Untrusted reply: only a NixOS system store path is accepted.
      vm_live_system() {
          local cid reply live
          is_running "$1" || return 0
          cid=$(get_cid "$1")
          [[ -n "$cid" ]] || return 0
          reply=$(vsock_query "$cid" "$SWITCH_PORT" "STATUS" 3 5 2>/dev/null || true)
          live=$(printf '%s\n' "$reply" | sed -n 's/^CURRENT //p' | head -n 1)
          [[ "$live" =~ ^/nix/store/[a-z0-9]{32}-nixos-system-[A-Za-z0-9._-]+$ ]] && echo "$live"
          return 0
      }

      # The generation the VM runs now: the one whose system the VM has live (the default
      # wins when several share it). Without an answer from the VM, the one whose runner
      # starts the running initrd. (booted is the runner the VM started from, so it lags
      # behind a live switch.)
      gen_running() {
          local vm_name="$1" pid initrd n found="" current live
          is_running "$vm_name" || return 0
          current=" $(gen_current "$vm_name" | tr '\n' ' ')"
          live=$(vm_live_system "$vm_name")
          if [[ -n "$live" ]]; then
              for n in $(gen_numbers "$vm_name" | sort -rn); do
                  [[ "$(gen_system "$vm_name" "$n")" == "$live" ]] || continue
                  if [[ "$current" == *" $n "* ]]; then
                      echo "$n"
                      return 0
                  fi
                  [[ -n "$found" ]] || found="$n"
              done
              if [[ -n "$found" ]]; then
                  echo "$found"
                  return 0
              fi
          fi
          pid=$(systemctl show -p MainPID --value "microvm@''${vm_name}.service" 2>/dev/null || true)
          [[ -n "$pid" && "$pid" != 0 && -r "/proc/$pid/cmdline" ]] || return 0
          initrd=$(tr '\0' '\n' < "/proc/$pid/cmdline" | grep -A1 -x -- '-initrd' | tail -n 1 || true)
          [[ "$initrd" =~ ^/nix/store/ ]] || return 0
          for n in $(gen_numbers "$vm_name" | sort -rn); do
              grep -qF -- "$initrd" "$(gen_runner "$vm_name" "$n")/bin/microvm-run" 2>/dev/null || continue
              if [[ "$current" == *" $n "* ]]; then
                  echo "$n"
                  return 0
              fi
              [[ -n "$found" ]] || found="$n"
          done
          [[ -z "$found" ]] || echo "$found"
      }

      gen_list_one() {
          local vm_name="$1" d nums n run sys running protected marks tier current
          gen_adopt "$vm_name"
          d=$(gen_dir "$vm_name")
          nums=$(gen_numbers "$vm_name")
          echo -e "''${BOLD}''${vm_name}''${NC}"
          if [[ -z "$nums" ]]; then
              echo "  no generations yet (recorded from the next shard -b)"
              return 0
          fi
          tier=$(vm_store_tier "$vm_name")
          current=" $(gen_current "$vm_name" | tr '\n' ' ')"
          running=$(gen_running "$vm_name")
          protected=$(gen_protected "$vm_name")
          for n in $nums; do
              run=$(gen_runner "$vm_name" "$n")
              sys=$(cat "$d/$n/system" 2>/dev/null || true)
              marks=""
              [[ "$current" == *" $n "* ]] && marks+=" ''${GREEN}default''${NC}"
              [[ "$n" == "$running" ]] && marks+=" ''${CYAN}running''${NC}"
              [[ "$n" == "$protected" ]] && marks+=" ''${YELLOW}protected''${NC}"
              [[ -e "$run" ]] || marks+=" ''${RED}runner collected''${NC}"
              if [[ -n "$sys" && -n "$tier" && ! -d "''${TIER_STORES}/''${tier}''${sys}" ]]; then
                  marks+=" ''${RED}system collected''${NC}"
              fi
              printf '  %4s  %s  runner %s' "$n" "$(cat "$d/$n/created" 2>/dev/null || echo '?')" \
                  "$(basename "$run" | cut -c1-8)"
              [[ -n "$sys" ]] && printf '  system %s' "$(basename "$sys" | cut -c1-8)"
              echo -e "$marks"
          done
          if [[ $(printf '%s\n' "$nums" | grep -c .) -gt 1 ]]; then
              echo -e "  ''${DIM}Switch: shard -g switch $(vm_short_name "$vm_name") <N|prev|latest>''${NC}"
          fi
      }

      gen_list() {
          if [[ -n "''${1:-}" ]]; then
              gen_list_one "$1"
              return
          fi
          local c vm any=0
          for c in /var/lib/microvms/*/current; do
              [[ -L "$c" ]] || continue
              vm=$(basename "$(dirname "$c")")
              gen_list_one "$vm"
              any=1
          done
          [[ $any -eq 1 ]] || echo "No VM is built yet."
      }

      # Run a generation now, like booting an older entry on the host: current keeps the
      # newest build, so every start that does not ask for one (autostart, shard -s, -R)
      # boots the newest again. A reboot inside the VM only stops it (microvm@ restarts on
      # failure only). With the running kernel and initrd the system switches live;
      # otherwise (or when the VM is stopped) the generation boots once.
      gen_switch() {
          local vm_name="$1" n="''${2:-}" d nums short ref run sys tier latest
          d=$(gen_dir "$vm_name")
          gen_adopt "$vm_name"
          nums=$(gen_numbers "$vm_name")
          short=$(vm_short_name "$vm_name")
          latest=$(gen_current "$vm_name" | tail -n 1)
          case "$n" in
              prev|previous)
                  # The newest generation older than the one running (or the default)
                  ref=$(gen_running "$vm_name")
                  [[ -n "$ref" ]] || ref="$latest"
                  n=$(for a in $nums; do
                          if [[ -n "$ref" && "$a" -lt "$ref" ]]; then echo "$a"; fi
                      done | tail -n 1)
                  [[ -n "$n" ]] || { log_error "''${short} has no older generation"; return 1; }
                  ;;
              latest) n="$latest" ;;
          esac
          if [[ ! "$n" =~ ^[0-9]+$ || ! -d "$d/$n" ]]; then
              [[ -n "$n" ]] && log_error "No generation ''${n} for ''${short}"
              gen_list_one "$vm_name"
              echo ""
              echo "  shard -g switch ''${short} <N>       e.g. shard -g switch ''${short} $(printf '%s\n' "$nums" | head -n 1)"
              echo "  shard -g switch ''${short} prev      the one before the running generation"
              echo "  shard -g switch ''${short} latest    back to the newest (also: shard -R ''${short})"
              return 1
          fi
          run=$(gen_runner "$vm_name" "$n")
          if [[ ! -x "$run/bin/microvm-run" ]]; then
              log_error "Generation ''${n}'s runner is no longer in the host store"
              return 1
          fi
          sys=$(cat "$d/$n/system" 2>/dev/null || true)
          tier=$(vm_store_tier "$vm_name")
          if [[ -n "$tier" && -z "$sys" ]]; then
              log_error "Generation ''${n} is from before ''${short} moved to the ''${tier} tier"
              return 1
          elif [[ -z "$tier" && -n "$sys" ]]; then
              log_error "Generation ''${n} is a tier build; ''${short} is not on a store tier now"
              return 1
          fi

          if is_running "$vm_name" && [[ -n "$(vm_live_system "$vm_name")" ]] \
             && [[ "$(vm_live_system "$vm_name")" == "$(gen_system "$vm_name" "$n")" ]]; then
              log "''${short} already runs generation ''${n}'s system: nothing to switch"
              [[ "$n" == "$latest" ]] || log "Its next boot starts generation ''${latest}"
              return 0
          fi
          if is_running "$vm_name" && gen_same_boot "$vm_name" "$run"; then
              log "Same kernel and initrd as the running VM: switching live to generation ''${n}"
              if [[ -n "$tier" ]]; then
                  _HYDRIX_SWITCH_TIER_SYSTEM="$sys" cmd_switch "$vm_name" || return 1
              else
                  cmd_switch "$vm_name" "$(readlink -f "$run/share/microvm/system")" || return 1
              fi
          elif [[ "$n" == "$latest" ]]; then
              log "Booting the newest generation (''${n})"
              if is_running "$vm_name"; then cmd_restart "$vm_name"; else cmd_start "$vm_name"; fi
              return
          else
              gen_boot_once "$vm_name" "$n" || return 1
          fi
          if [[ "$n" != "$latest" ]]; then
              log_success "''${short} runs generation ''${n} until its next boot, which starts ''${latest} again"
              echo -e "  ''${DIM}Back now: shard -g switch ''${short} latest''${NC}"
          fi
      }

      # Boot a generation once: current and tier-system point at it while the VM starts,
      # then back at the newest, so the next start boots the newest. The view gets the
      # newest system back too (a later live switch to it needs no new view sync).
      gen_boot_once() {
          local vm_name="$1" n="$2" dir rc=0 latest_run latest_sys sys tier
          dir="/var/lib/microvms/''${vm_name}"
          tier=$(vm_store_tier "$vm_name")
          latest_run=$(readlink "$dir/current")
          latest_sys=$(cat "$dir/tier-system" 2>/dev/null || true)
          sys=$(cat "$(gen_dir "$vm_name")/$n/system" 2>/dev/null || true)
          log "Kernel or initrd differ (or the VM is stopped): booting generation ''${n} once"
          if is_running "$vm_name"; then cmd_stop "$vm_name" || return 1; fi
          vm_link "$vm_name" current "$(gen_runner "$vm_name" "$n")"
          [[ -n "$tier" ]] && printf '%s\n' "$sys" | sudo install -m 644 /dev/stdin "$dir/tier-system"
          # A subshell: whatever cmd_start does on failure, current goes back below
          ( cmd_start "$vm_name" ) || rc=$?
          vm_link "$vm_name" current "$latest_run"
          if [[ -n "$tier" && -n "$latest_sys" ]]; then
              printf '%s\n' "$latest_sys" | sudo install -m 644 /dev/stdin "$dir/tier-system"
              tier_view_sync "$vm_name" add "$latest_sys" || true
          fi
          return $rc
      }

      # True when a runner starts the kernel and initrd the running VM was booted with
      gen_same_boot() {
          local vm_name="$1" runner="$2" pid args kernel initrd
          pid=$(systemctl show -p MainPID --value "microvm@''${vm_name}.service" 2>/dev/null || true)
          [[ -n "$pid" && "$pid" != 0 && -r "/proc/$pid/cmdline" ]] || return 1
          args=$(tr '\0' '\n' < "/proc/$pid/cmdline")
          kernel=$(printf '%s\n' "$args" | grep -A1 -x -- '-kernel' | tail -n 1 || true)
          initrd=$(printf '%s\n' "$args" | grep -A1 -x -- '-initrd' | tail -n 1 || true)
          [[ "$kernel" =~ ^/nix/store/ && "$initrd" =~ ^/nix/store/ ]] || return 1
          grep -qF -- "$kernel" "$runner/bin/microvm-run" 2>/dev/null \
              && grep -qF -- "$initrd" "$runner/bin/microvm-run" 2>/dev/null
      }

      # Free what purged generations held: the host store, then the tier store through its
      # supply (the host never collects a tier store itself).
      gen_collect() {
          local tier="''${1:-}" out
          if is_running "$SUPPLY_NAME"; then
              log_warn "''${SUPPLY_NAME} holds the host store: host garbage collection skipped"
          else
              root_flake_inputs
              log "Collecting garbage in the host store..."
              if out=$(sudo nix-store --gc 2>&1); then
                  log "$(printf '%s\n' "$out" | tail -n 1)"
              else
                  log_warn "Host garbage collection failed: $(printf '%s\n' "$out" | tail -n 1)"
              fi
          fi
          [[ -n "$tier" ]] || return 0
          gen_collect_tier "$tier"
      }

      gen_collect_tier() {
          local tier="$1" supply cid started=0 rc=0
          supply=$(tier_supply "$tier")
          if [[ -z "$supply" || ! -e "/var/lib/microvms/''${supply}/current" ]]; then
              log_warn "No built supply for the ''${tier} tier: its store was not collected"
              return 0
          fi
          log "Collecting garbage in the ''${tier} store (''${supply})..."
          cid=$(get_cid "$supply")
          if ! is_running "$supply"; then
              cmd_start "$supply" || return 1
              started=1
          fi
          if ! wait_for_supply 90 "$cid"; then
              log_error "Timeout waiting for ''${supply}"
              rc=1
          else
              supply_send_build "$cid" "GC" || rc=1
          fi
          [[ $started -eq 1 ]] && { cmd_stop "$supply" || true; }
          return $rc
      }

      # purge <vm> <N...|old> [--keep K] [--no-gc] [-f]
      gen_purge() {
          local vm_name="$1"
          shift
          local nogc=0 force=0 keep="" all=0 want=() a
          while [[ $# -gt 0 ]]; do
              case "$1" in
                  --no-gc) nogc=1 ;;
                  -f|--force) force=1 ;;
                  --keep)
                      keep="''${2:-}"
                      [[ "$keep" =~ ^[0-9]+$ ]] || { log_error "--keep needs a number"; return 1; }
                      shift
                      ;;
                  old) all=1 ;;
                  *)
                      [[ "$1" =~ ^[0-9]+$ ]] || { log_error "Not a generation number: $1"; return 1; }
                      want+=("$1")
                      ;;
              esac
              shift
          done
          gen_adopt "$vm_name"
          local nums current d
          nums=$(gen_numbers "$vm_name")
          # The default (newest), the one running and the protected one stay
          current=" $(gen_current "$vm_name" | tr '\n' ' ') $(gen_running "$vm_name") $(gen_protected "$vm_name") "
          d=$(gen_dir "$vm_name")
          if [[ $all -eq 0 && -z "$keep" && ''${#want[@]} -eq 0 ]]; then
              log_error "Usage: shard -g purge <vm> <N...|old> [--keep K] [--no-gc] [-f]"
              return 1
          fi
          # old or --keep K: every generation but current (and the K newest others)
          local candidates=()
          if [[ $all -eq 1 || -n "$keep" ]]; then
              local others
              others=$(for a in $nums; do [[ "$current" == *" $a "* ]] || echo "$a"; done)
              [[ -n "$keep" && "$keep" -gt 0 ]] && others=$(printf '%s\n' "$others" | head -n -"$keep")
              # shellcheck disable=SC2206
              candidates=($others)
          fi
          for a in "''${want[@]}"; do
              [[ -d "$d/$a" ]] || { log_error "No generation $a for ''${vm_name}"; return 1; }
              if [[ "$current" == *" $a "* ]]; then
                  log_error "Generation $a is the default, running or protected one"
                  return 1
              fi
              candidates+=("$a")
          done
          if [[ ''${#candidates[@]} -eq 0 ]]; then
              log "Nothing to purge for ''${vm_name}"
              return 0
          fi
          echo -e "Purge generations of ''${BOLD}''${vm_name}''${NC}: ''${candidates[*]}"
          if [[ $force -eq 0 ]]; then
              local confirm
              read -rp "Type 'yes' to confirm: " confirm
              [[ "$confirm" != "yes" ]] && { log "Aborted"; return 1; }
          fi
          local tier
          tier=$(vm_store_tier "$vm_name")
          for a in "''${candidates[@]}"; do
              gen_drop "$vm_name" "$a"
          done
          log_success "Purged ''${#candidates[@]} generation(s) of ''${vm_name}"
          [[ $nogc -eq 1 ]] && return 0
          gen_collect "$tier"
      }

      # gc [vm ...] [-f]: every generation but the current one goes, for the named VMs or
      # every built VM; then leftover roots in both stores, stopped tier VMs' views trimmed to
      # their current system, and garbage collection in the host store and the tier stores.
      gen_gc() {
          local force=0 vms=() a v c t cur old plan=() tiers=() total=0
          for a in "$@"; do
              case "$a" in
                  -f|--force) force=1 ;;
                  *) vms+=("$(resolve_vm_name "$a")") ;;
              esac
          done
          if [[ ''${#vms[@]} -eq 0 ]]; then
              for c in /var/lib/microvms/*/current; do
                  [[ -L "$c" ]] && vms+=("$(basename "$(dirname "$c")")")
              done
          fi
          for v in "''${vms[@]}"; do
              gen_adopt "$v"
              cur=" $(gen_current "$v" | tr '\n' ' ')"
              if [[ "$cur" == " " ]]; then
                  [[ -n "$(gen_numbers "$v")" ]] && log_warn "$(vm_short_name "$v"): current is no recorded generation, its generations stay"
                  continue
              fi
              # The one running and the protected one stay too
              cur="$cur$(gen_running "$v") $(gen_protected "$v") "
              old=$(for a in $(gen_numbers "$v"); do [[ "$cur" == *" $a "* ]] || echo "$a"; done | tr '\n' ' ')
              old="''${old% }"
              if [[ -n "$old" ]]; then
                  plan+=("$v|$old")
                  total=$(( total + $(wc -w <<< "$old") ))
              fi
              t=$(vm_store_tier "$v")
              [[ -n "$t" && " ''${tiers[*]} " != *" $t "* ]] && tiers+=("$t")
          done

          if [[ $total -gt 0 ]]; then
              echo -e "''${BOLD}Generations to drop''${NC} (all but the default, running and protected one):"
              for a in "''${plan[@]}"; do
                  echo "  $(vm_short_name "''${a%%|*}"): ''${a#*|}"
              done
              if [[ $force -eq 0 ]]; then
                  local confirm
                  read -rp "Type 'yes' to confirm: " confirm
                  [[ "$confirm" != "yes" ]] && { log "Aborted"; return 1; }
              fi
              for a in "''${plan[@]}"; do
                  for c in ''${a#*|}; do
                      gen_drop "''${a%%|*}" "$c"
                  done
              done
              log_success "Dropped $total generation(s)"
          else
              log "No old generations"
          fi

          # Leftover roots: generation roots whose generation is gone (also of deleted VMs),
          # and a tier supply VM's own out-link per VM, which can hold a build no generation
          # keeps (after a switch back). The current generation's root keeps the current build.
          for c in /nix/var/nix/gcroots/microvm/gen-*; do
              [[ -L "$c" ]] || continue
              [[ -d "$(dirname "$(readlink "$c")")" ]] || sudo rm -f "$c"
          done
          local all_tiers
          all_tiers=$(jq -r '[.[] | .buildsTier // empty] | unique | .[]' "$VM_REGISTRY" 2>/dev/null || true)
          for t in $all_tiers; do
              local roots="''${TIER_STORES}/''${t}/nix/var/nix/gcroots/hydrix" name
              while IFS= read -r name; do
                  [[ -n "$name" ]] || continue
                  if [[ "$name" =~ ^(.+)-gen([0-9]+)$ ]]; then
                      [[ -d "/var/lib/microvms/''${BASH_REMATCH[1]}/generations/''${BASH_REMATCH[2]}" ]] \
                          || sudo rm -f "$roots/$name"
                  elif [[ -n "$(gen_current "$name")" ]]; then
                      sudo rm -f "$roots/$name"
                  fi
              done < <(sudo find "$roots" -mindepth 1 -maxdepth 1 -type l -printf '%f\n' 2>/dev/null || true)
              [[ " ''${tiers[*]} " == *" $t "* ]] || tiers+=("$t")
          done

          # A stopped tier VM's view keeps only its current system (a running one is trimmed
          # at its next start)
          for v in "''${vms[@]}"; do
              [[ -n "$(vm_store_tier "$v")" ]] || continue
              is_running "$v" && continue
              [[ -f "/var/lib/microvms/$v/tier-system" ]] || continue
              tier_view_sync "$v" exact || true
          done

          gen_collect ""
          for t in "''${tiers[@]}"; do
              gen_collect_tier "$t" || true
          done
      }

      cmd_generations() {
          local action="''${1:-help}"
          case "$action" in
              list)
                  if [[ -n "''${2:-}" ]]; then gen_list "$(resolve_vm_name "$2")"; else gen_list; fi
                  ;;
              switch)
                  [[ -n "''${2:-}" ]] || { log_error "Usage: shard -g switch <vm> <N|prev|latest>"; return 1; }
                  gen_switch "$(resolve_vm_name "$2")" "''${3:-}"
                  ;;
              gc)
                  gen_gc "''${@:2}"
                  ;;
              purge)
                  [[ -n "''${2:-}" ]] || { log_error "Usage: shard -g purge <vm> <N...|old> [--keep K] [--no-gc] [-f]"; return 1; }
                  gen_purge "$(resolve_vm_name "$2")" "''${@:3}"
                  ;;
              unprotect)
                  [[ -n "''${2:-}" ]] || { log_error "Usage: shard -g unprotect <vm>"; return 1; }
                  local uvm un
                  uvm=$(resolve_vm_name "$2")
                  un=$(gen_protected "$uvm")
                  [[ -n "$un" ]] || { log "''${uvm} has no protected generation"; return 0; }
                  gen_unprotect "$uvm"
                  log_success "Generation ''${un} of ''${uvm} is no longer protected (its next good boot protects one again)"
                  ;;
              *)
                  cat <<EOF | ${help}
      Usage: shard -g <command>
             shard generations <command>

      A VM's builds. Every shard -b that moves current records a generation in
      /var/lib/microvms/<vm>/generations/. Each is a GC root until purged, in the host store and,
      for a tier VM, in its tier store, so a switch back needs no rebuild. Each VM keeps the newest
      ''${KEEP_GENERATIONS} (hydrix.microvmHost.keepGenerations, 0: all); a build drops older ones,
      and their space frees at the next gc.

      Commands:
        list [vm]                    generations of one VM, or of every VM
        switch <vm> <N|prev|latest>  run generation N now: live when kernel and initrd match the
                                     running VM, else booted once. The next boot starts the
                                     default (newest) again; without N: the list and examples
        purge <vm> <N...|old> [-f] [--keep K] [--no-gc]
                                     delete generations (never the current one), then collect
                                     garbage in the host store and the VM's tier store. old:
                                     every generation but current; --keep K: also keep the K
                                     newest others
        gc [vm ...] [-f]             drop every generation but the current one (named VMs, or
                                     all), leftover roots in both stores, stale views; then
                                     collect the host and tier stores
        unprotect <vm>               release an infra VM's protected generation

      Terms:
        default      what every start boots (the newest build)
        running      what runs now
        protected    an infra VM's newest generation that booted and answered, immutable
                     (chattr +i, its roots too); every command above keeps it, and rm -rf fails
                     on it
      EOF
                  ;;
          esac
      }

      # Push waypipe mode, connect the host tunnel and report waypipe-connect's verdict: it
      # confirms the tunnel twice, the second time a few seconds after it goes live.
      connect_waypipe_tunnel() {
          local vm_name="$1" cid="$2"
          local logf="/tmp/waypipe-connect-''${vm_name}.log"
          local label
          label=$(vm_label "$vm_name")
          log "Starting VM waypipe service..."
          console_note "WAYPIPE: STARTING THE VM SERVICE"
          vsock_query "$cid" "$DISPLAY_MODE_PORT" "waypipe" 3 5 >/dev/null 2>&1 || true
          log "Waiting for VM to settle..."
          local _s
          for _s in 10 8 6 4 2; do
              console_note "WAYPIPE: VM SETTLING, ''${_s}S"
              sleep 2
          done
          pkill -f "waypipe-connect ''${vm_name}$" 2>/dev/null || true
          sleep 0.5
          log "Connecting host waypipe tunnel..."
          console_note "WAYPIPE: CONNECTING THE HOST TUNNEL"
          # waypipe-connect retries a cycle that fails (did not confirm, lost right after going
          # live); shard watches all of them for watch_s. While it does, the stages say how it
          # ends, so waypipe-connect keeps its own "connected" notification in the history only.
          local watch_s=90 quiet_until=0
          if status_active; then quiet_until=$(( $(date +%s) + watch_s + 5 )); fi
          HYDRIX_NOTIFY_QUIET_UNTIL=$quiet_until console_exec_detached setsid "$LIBEXEC/waypipe-connect" "$vm_name" </dev/null >"$logf" 2>&1 &
          disown
          console_follow_log "$logf" "WAYPIPE:"
          local _i _retrying=0
          for _i in $(seq 1 $((watch_s * 2))); do
              sleep 0.5
              if grep -q '^Tunnel live' "$logf" 2>/dev/null; then
                  console_note "WAYPIPE: TUNNEL LIVE"
                  vm_status "''${label} WAYPIPE ACTIVE" "$vm_name"
                  log_success "waypipe tunnel live"
                  return 0
              fi
              if [[ "$_retrying" -eq 0 ]] && grep -qE '^Tunnel (did not confirm|lost)' "$logf" 2>/dev/null; then
                  _retrying=1
                  console_note "WAYPIPE: NOT READY YET, RETRYING"
                  vm_status "''${label} WAYPIPE RETRYING" "$vm_name"
                  log_warn "waypipe tunnel not ready yet, waypipe-connect retries (watching up to ''${watch_s}s):"
                  grep -E '^Tunnel |^  VM: ' "$logf" | tail -n 11 | sed 's/^/     /'
              fi
          done
          console_note "WAYPIPE: NOT LIVE AFTER ''${watch_s}S, A NOTIFICATION FOLLOWS WHEN IT CONNECTS"
          vm_status "''${label} WAYPIPE NOT CONFIRMED" "$vm_name"
          log_warn "waypipe tunnel not live after ''${watch_s}s (waypipe-connect keeps retrying), see ''${logf}"
      }

      # shard display: the host end of each VM's display (waypipe tunnel).
      cmd_display() {
          case "''${1:-}" in
              help|-h|--help)
                  cat <<EOF | ${help}
      Usage: shard display [<vm>...]
             shard display stop

      The waypipe tunnels that bring VM windows to the desktop (Hyprland only).

        display                  connect every running VM that has no tunnel (Hyprland
                                 does this when it starts)
        display <vm>...          reconnect these VMs' tunnels, watching until each is live
        display stop             stop the display services in every VM
      EOF
                  return 0
                  ;;
          esac
          if [[ ! -x "$LIBEXEC/waypipe-connect" ]]; then
              log_error "shard display needs Hyprland (hydrix.hyprland.enable)"
              return 1
          fi
          case "''${1:-}" in
              "") "$LIBEXEC/waypipe-connect-all"; return ;;
              stop) "$LIBEXEC/vm-push-display-mode" stop; return ;;
          esac
          local vm cid
          for vm in "$@"; do
              vm=$(resolve_vm_name "$vm")
              if ! is_running "$vm"; then
                  log_warn "$(vm_short_name "$vm") is not running"
                  continue
              fi
              if [[ "$(jq -r --arg v "$vm" 'first(to_entries[] | select(.value.vmName == $v) | .value.hasDisplay) // false' "$VM_REGISTRY" 2>/dev/null)" != true ]]; then
                  log_warn "$(vm_short_name "$vm") has no display"
                  continue
              fi
              cid=$(get_cid "$vm")
              connect_waypipe_tunnel "$vm" "$cid"
          done
      }

      cmd_start() {
          local vm_name="$1"
          engagement_prompt "$vm_name" || return 1
          check_tier_stores "$vm_name" || return 1

          if is_running "$vm_name"; then
              log_error "''${vm_name} is already running"
              return 1
          fi

          local cid
          cid=$(get_cid "$vm_name")
          if [[ -z "$cid" ]]; then
              log_error "Cannot get vsock CID for ''${vm_name}. Is it defined in the flake?"
              return 1
          fi

          # Supply VM: stop host nix-daemon and remount store as read-write
          if is_supply "$vm_name"; then
              HOST_SUPPLY_OWNED=1
              if host_daemon_running; then
                  log_supply "Stopping host nix-daemon (required for supply)..."
                  sudo systemctl stop nix-daemon.service nix-daemon.socket
              fi
              # Remount /nix/store as read-write for supply to write to
              log_supply "Remounting /nix/store as read-write..."
              sudo mount -o remount,rw,bind /nix/store
          fi

          ensure_unlocked "$vm_name" || return 1
          tier_view_sync "$vm_name" exact || return 1

          log "Starting ''${BOLD}''${vm_name}''${NC} (CID: ''${cid})..."
          local start
          start=$(timer_start)
          local label
          label=$(vm_label "$vm_name")
          vm_status "BOOTING ''${label} VM" "$vm_name"
          is_headless "$vm_name" || console_follow_start "$vm_name"

          sudo systemctl start "microvm@''${vm_name}.service"

          local boot_time
          boot_time=$(timer_end "$start")
          log_time "Service started in ''${BOLD}''${boot_time}s''${NC}"
          if is_headless "$vm_name"; then vm_status "''${label} VM STARTED" "$vm_name"; fi

          # Headless VMs (router, supply) - different ready check
          if is_headless "$vm_name"; then
              if is_supply "$vm_name"; then
                  log_supply "Waiting for supply vsock..."
                  if ! wait_for_supply 60; then
                      log_error "Timeout waiting for supply"
                      log "Check logs with: shard logs ''${vm_name}"
                      return 1
                  fi
                  local total_time
                  total_time=$(timer_end "$start")
                  log_success "Supply ready in ''${BOLD}''${total_time}s''${NC}"
                  if [[ -z "''${_HYDRIX_SUPPLY_LOCK:-}" ]]; then
                      echo ""
                      echo -e "  ''${DIM}Build:''${NC} shard supply build <flake>"
                      echo -e "  ''${DIM}Status:''${NC} shard supply status"
                      echo -e "  ''${DIM}Shell:''${NC} shard console ''${vm_name}"
                  fi
                  gen_mark_good "$vm_name"
              else
                  # Router - just report started
                  local total_time
                  total_time=$(timer_end "$start")
                  log_success "Started in ''${BOLD}''${total_time}s''${NC}"
                  echo ""
                  echo -e "  ''${DIM}Console:''${NC} shard console ''${vm_name}"
                  gen_mark_good "$vm_name"
              fi
              return 0
          fi

          # Graphical VMs - wait for display-mode service (vsock:14509)
          log "Waiting for VM display service..."
          local dm_start
          dm_start=$(timer_start)
          local dm_timeout=45
          local dm_elapsed=0
          local dm_ready=0
          while [[ $dm_elapsed -lt $((dm_timeout * 2)) ]]; do
              if vsock_query "$cid" "$DISPLAY_MODE_PORT" "PING" 2 3 2>/dev/null | grep -q "OK"; then
                  dm_ready=1
                  break
              fi
              sleep 0.5
              dm_elapsed=$((dm_elapsed + 1))
          done

          if [[ $dm_ready -eq 0 ]]; then
              console_follow_stop
              vm_status "''${label} VM NOT RESPONDING" "$vm_name"
              log_error "Timeout waiting for VM display service"
              log "Check logs with: shard logs ''${vm_name}"
              return 1
          fi

          local dm_time
          dm_time=$(timer_end "$dm_start")
          log_time "VM ready in ''${BOLD}''${dm_time}s''${NC}"

          local total_time
          total_time=$(timer_end "$start")
          log_success "Ready! Total boot time: ''${BOLD}''${total_time}s''${NC}"

          local profile
          profile=$(jq -r --arg v "$vm_name" 'to_entries[] | select(.value.vmName == $v) | .key' \
              "$VM_REGISTRY" 2>/dev/null | head -1)
          [[ -z "$profile" ]] && profile="''${vm_name#microvm-}"

          # In waypipe mode (Wayland): push waypipe mode to VM, wait 10s for it to
          # fully settle, then connect the host-side tunnel.
          local _waypipe_started=0
          if [[ -n "''${WAYLAND_DISPLAY:-}" ]] && [[ -x "$LIBEXEC/waypipe-connect" ]]; then
              local vm_ws
              vm_ws=$(jq -r --arg p "$profile" '.[$p].workspace // empty' \
                  /etc/hydrix/vm-registry.json 2>/dev/null)
              if [[ -n "$vm_ws" ]]; then
                  vm_status "''${label} VM BOOTED, INIT WAYPIPE" "$vm_name"
                  connect_waypipe_tunnel "$vm_name" "$cid"
                  _waypipe_started=1
              fi
          fi

          console_follow_stop
          if [[ "$_waypipe_started" -eq 0 ]]; then vm_status "''${label} VM BOOTED" "$vm_name"; fi

          # Fallback display-mode push (waypipe path above already handles the common case)
          if [[ "$_waypipe_started" -eq 0 ]] && [[ -x "$LIBEXEC/vm-push-display-mode" ]]; then
              "$LIBEXEC/vm-push-display-mode" "$profile" >/dev/null 2>&1 &
              disown
          fi

          # Push current host colors to the new VM via vsock
          if [[ -x "$LIBEXEC/push-colors-to-vms" ]]; then
              "$LIBEXEC/push-colors-to-vms" >/dev/null 2>&1 &
              disown
          fi

          # Desktop notification, waypipe mode includes workspace hint
          if [[ "$_waypipe_started" -eq 1 ]]; then
              notify-send -a shard -u normal "$(ready_category)" "''${label} VM ready" \
                  "''${vm_name} started, WS''${vm_ws} apps available (Mod+Return)" 2>/dev/null || true
          else
              notify-send -a shard "$(ready_category)" "''${label} VM ready" "''${vm_name} started" 2>/dev/null || true
          fi

          # Register task slots as the active VM of their base profile's workspace
          # for the bar/vm-select
          local slot_profile
          slot_profile=$(task_slot_profile "$vm_name")
          if [[ -n "$slot_profile" ]]; then
              local active_vms_file="$HOME/.cache/hydrix/active-vms.json"
              mkdir -p "$(dirname "$active_vms_file")"
              [[ ! -f "$active_vms_file" ]] && echo '{}' > "$active_vms_file"
              local tmp
              tmp=$(mktemp)
              jq --arg p "$slot_profile" --arg vm "$vm_name" '.[$p] = $vm' "$active_vms_file" > "$tmp" && mv "$tmp" "$active_vms_file"
          fi

          echo ""
          echo -e "  ''${DIM}Launch app:''${NC} shard app ''${vm_name} firefox"
      }

      # Wait for service to fully stop
      wait_for_stop() {
          local vm_name="$1"
          local timeout="''${2:-10}"
          local elapsed=0

          while systemctl is-active --quiet "microvm@''${vm_name}.service" 2>/dev/null; do
              sleep 0.5
              elapsed=$((elapsed + 1))
              if [[ $elapsed -ge $((timeout * 2)) ]]; then
                  return 1
              fi
          done
          return 0
      }

      # Stop microVM
      # Ask a VM's windows to close before the VM goes down. Cutting a client off with live
      # surfaces (Firefox) has crashed Hyprland 0.55 during its teardown (a use-after-free in
      # wl_client_destroy); closed windows tear down in order. Best effort: a window that
      # stays open (a close-tabs prompt) does not hold up the stop.
      vm_windows() {
          hyprctl clients -j 2>/dev/null | jq -r --arg t "vm-$1" --arg p "[$1] " \
              '.[] | select(((.tags // []) | map(rtrimstr("*")) | index($t)) or (.title | startswith($p))) | .address'
      }
      close_vm_windows() {
          local vm_name="$1" key addrs addr i
          [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && command -v hyprctl >/dev/null 2>&1 || return 0
          key=$(jq -r --arg v "$vm_name" 'to_entries[] | select(.value.vmName == $v) | .key' "$VM_REGISTRY" 2>/dev/null | head -1)
          [[ -n "$key" ]] || return 0
          addrs=$(vm_windows "$key")
          [[ -n "$addrs" ]] || return 0
          log "Closing ''${key} windows..."
          while IFS= read -r addr; do
              hyprctl dispatch "hl.dsp.window.close({ window = 'address:$addr' })" >/dev/null 2>&1 || true
          done <<< "$addrs"
          for i in $(seq 1 20); do
              [[ -z "$(vm_windows "$key")" ]] && return 0
              sleep 0.25
          done
          log_warn "Some ''${key} windows did not close (after ''${i} checks); stopping anyway"
      }

      cmd_stop() {
          local vm_name="$1"

          if ! is_running "$vm_name"; then
              # Supply special case: restore store and restart nix-daemon if needed
              if is_supply "$vm_name" && ! host_daemon_running; then
                  log "Supply not running, but restoring host state..."
                  # Check if store is still rw and remount ro
                  log "Remounting /nix/store as read-only..."
                  restore_store_ro || true
                  log "Restarting host nix-daemon..."
                  sudo systemctl start nix-daemon.socket
                  HOST_SUPPLY_OWNED=0
                  log_success "Host state restored"
              else
                  log_error "''${vm_name} is not running"
              fi
              return 1
          fi

          log "Stopping ''${BOLD}''${vm_name}''${NC}..."
          local start
          start=$(timer_start)

          is_headless "$vm_name" || close_vm_windows "$vm_name"
          sudo systemctl stop "microvm@''${vm_name}.service"

          # Wait for service to fully stop
          if ! wait_for_stop "$vm_name" 10; then
              log_error "Timeout waiting for service to stop cleanly"
              log "Attempting force kill..."
              sudo systemctl kill --signal=SIGKILL "microvm@''${vm_name}.service" 2>/dev/null || true
              sleep 1
          fi

          local stop_time
          stop_time=$(timer_end "$start")
          log_success "Stopped in ''${BOLD}''${stop_time}s''${NC}"

          # Kill host-side waypipe tunnel for this VM (graphical VMs only).
          if ! is_headless "$vm_name"; then
              local _cid
              _cid=$(get_cid "$vm_name" 2>/dev/null || true)
              if [[ -n "$_cid" ]]; then
                  local _port=$(( 14600 + _cid - 100 ))
                  pkill -f "waypipe-connect ''${vm_name}$" 2>/dev/null || true
                  pkill -f "waypipe.*socket.*''${_port}" 2>/dev/null || true
                  sleep 0.3  # let processes die before caller starts a fresh tunnel
                  log "waypipe tunnel closed"
              fi
          fi

          # Lock encrypted home volume if open
          local mapper_name="vm-''${vm_name}-home"
          if [[ -b "/dev/mapper/''${mapper_name}" ]]; then
              log "Locking encrypted volume..."
              sudo ${pkgs.cryptsetup}/bin/cryptsetup luksClose "$mapper_name" || log "''${YELLOW}Warning: Could not lock encrypted volume''${NC}"
          fi

          # Deregister task slots from active-vms.json (only if still the active one)
          local slot_profile
          slot_profile=$(task_slot_profile "$vm_name")
          if [[ -n "$slot_profile" ]]; then
              local active_vms_file="$HOME/.cache/hydrix/active-vms.json"
              if [[ -f "$active_vms_file" ]]; then
                  local tmp
                  tmp=$(mktemp)
                  jq --arg p "$slot_profile" --arg vm "$vm_name" 'if .[$p] == $vm then del(.[$p]) else . end' \
                      "$active_vms_file" > "$tmp" && mv "$tmp" "$active_vms_file"
              fi
          fi

          # Supply VM: remount store read-only and restart host nix-daemon
          if is_supply "$vm_name"; then
              log_supply "Remounting /nix/store as read-only..."
              # Wait a moment for virtiofsd to release the mount
              sleep 1
              restore_store_ro || true
              log_supply "Restarting host nix-daemon..."
              sudo systemctl start nix-daemon.socket
              HOST_SUPPLY_OWNED=0
              log_success "Host nix-daemon restarted"
          fi
      }

      # Restart microVM
      cmd_restart() {
          local vm_name="$1"
          engagement_prompt "$vm_name" || return 1

          # The host supply VM needs cmd_start/cmd_stop: they stop the host nix-daemon and
          # remount the store read-write around it. A plain service restart skipped both.
          if is_supply "$vm_name"; then
              if is_running "$vm_name"; then
                  cmd_stop "$vm_name" || return 1
              fi
              cmd_start "$vm_name"
              return
          fi

          check_tier_stores "$vm_name" || return 1
          log "Restarting ''${BOLD}''${vm_name}''${NC}..."
          local start
          start=$(timer_start)
          local label
          label=$(vm_label "$vm_name")
          vm_status "RESTARTING ''${label} VM" "$vm_name"

          local cid
          cid=$(get_cid "$vm_name")
          if [[ -z "$cid" ]]; then
              log_error "Cannot get vsock CID for ''${vm_name}. Is it defined in the flake?"
              return 1
          fi

          if is_running "$vm_name"; then
              is_headless "$vm_name" || close_vm_windows "$vm_name"
              log "Stopping service..."
              sudo systemctl stop "microvm@''${vm_name}.service"

              # Wait for service to fully stop before starting again
              if ! wait_for_stop "$vm_name" 10; then
                  log_error "Timeout waiting for service to stop"
                  log "Attempting force kill..."
                  sudo systemctl kill --signal=SIGKILL "microvm@''${vm_name}.service" 2>/dev/null || true
                  sleep 1
              fi

              # Kill stale waypipe tunnel (wrapper + actual waypipe client by port)
              # so cmd_start opens a completely fresh tunnel after restart.
              local _port=$(( 14600 + cid - 100 ))
              pkill -f "waypipe-connect ''${vm_name}$" 2>/dev/null || true
              pkill -f "waypipe.*socket.*''${_port}" 2>/dev/null || true
              sleep 0.3
          fi

          ensure_unlocked "$vm_name" || return 1
          tier_view_sync "$vm_name" exact || return 1

          log "Starting service..."
          is_headless "$vm_name" || console_follow_start "$vm_name"
          sudo systemctl start "microvm@''${vm_name}.service"

          # Headless VMs (router, supply) - no display forwarding
          if is_headless "$vm_name"; then
              vm_status "''${label} VM STARTED" "$vm_name"
              local total_time
              total_time=$(timer_end "$start")
              log_success "Restarted in ''${BOLD}''${total_time}s''${NC}"
              echo ""
              echo -e "  ''${DIM}Console:''${NC} shard console ''${vm_name}"
              gen_mark_good "$vm_name"
              return 0
          fi

          # Graphical VMs - wait for display-mode service (vsock:14509)
          log "Waiting for VM display service..."
          local dm_elapsed=0
          local dm_ready=0
          while [[ $dm_elapsed -lt 60 ]]; do
              if vsock_query "$cid" "$DISPLAY_MODE_PORT" "PING" 2 3 2>/dev/null | grep -q "OK"; then
                  dm_ready=1
                  break
              fi
              sleep 0.5
              dm_elapsed=$((dm_elapsed + 1))
          done

          if [[ $dm_ready -eq 0 ]]; then
              console_follow_stop
              vm_status "''${label} VM NOT RESPONDING" "$vm_name"
              log_error "Timeout waiting for VM display service"
              log "Check logs with: shard logs ''${vm_name}"
              return 1
          fi

          local total_time
          total_time=$(timer_end "$start")
          log_success "Restarted in ''${BOLD}''${total_time}s''${NC}"

          local profile
          profile=$(jq -r --arg v "$vm_name" 'to_entries[] | select(.value.vmName == $v) | .key' \
              "$VM_REGISTRY" 2>/dev/null | head -1)
          [[ -z "$profile" ]] && profile="''${vm_name#microvm-}"

          # In waypipe mode (Wayland): push waypipe mode to VM, wait for it to settle,
          # then connect the host-side tunnel.
          local _waypipe_started=0
          if [[ -n "''${WAYLAND_DISPLAY:-}" ]] && [[ -x "$LIBEXEC/waypipe-connect" ]]; then
              local vm_ws
              vm_ws=$(jq -r --arg p "$profile" '.[$p].workspace // empty' \
                  /etc/hydrix/vm-registry.json 2>/dev/null)
              if [[ -n "$vm_ws" ]]; then
                  vm_status "''${label} VM BOOTED, INIT WAYPIPE" "$vm_name"
                  connect_waypipe_tunnel "$vm_name" "$cid"
                  _waypipe_started=1
              fi
          fi

          console_follow_stop
          if [[ "$_waypipe_started" -eq 0 ]]; then vm_status "''${label} VM BOOTED" "$vm_name"; fi

          # Fallback display-mode push (waypipe path above already handles the common case)
          if [[ "$_waypipe_started" -eq 0 ]] && [[ -x "$LIBEXEC/vm-push-display-mode" ]]; then
              "$LIBEXEC/vm-push-display-mode" "$profile" >/dev/null 2>&1 &
              disown
          fi

          # Desktop notification
          if [[ "$_waypipe_started" -eq 1 ]]; then
              notify-send -a shard -u normal "$(ready_category)" "''${label} VM ready" \
                  "''${vm_name} restarted, WS''${vm_ws} apps available (Mod+Return)" 2>/dev/null || true
          else
              notify-send -a shard "$(ready_category)" "''${label} VM ready" "''${vm_name} restarted" 2>/dev/null || true
          fi
      }

      # Launch app
      cmd_app() {
          local vm_name="$1"
          shift
          local app_cmd="$*"

          if ! is_running "$vm_name"; then
              log_error "''${vm_name} is not running. Start it first: shard start ''${vm_name}"
              return 1
          fi

          log "Launching ''${BOLD}''${app_cmd}''${NC} on ''${vm_name}..."
          local start
          start=$(timer_start)

          local VM_REGISTRY="/etc/hydrix/vm-registry.json"

          if [[ -n "''${WAYLAND_DISPLAY:-}" ]] && [[ -x "$LIBEXEC/waypipe-connect" ]]; then
              # Wayland: route via waypipe
              local cid
              cid=$(jq -r --arg v "$vm_name" \
                  'to_entries[] | select(.value.vmName == $v) | .value.cid' \
                  "$VM_REGISTRY" 2>/dev/null | head -1)
              if [[ -z "$cid" ]]; then
                  log_error "Cannot resolve CID for $vm_name"
                  return 1
              fi
              local ready=0
              for _i in $(seq 1 20); do
                  local st
                  st=$(vsock_query "$cid" "$DISPLAY_MODE_PORT" "STATUS" 3 5 2>/dev/null || true)
                  [[ "$st" == "waypipe" ]] && { ready=1; break; }
                  sleep 0.5
              done
              if [[ "$ready" -eq 0 ]]; then
                  log_error "waypipe not ready in $vm_name, is waypipe-connect running?"
                  return 1
              fi
              vsock_query "$cid" "$WAYPIPE_LAUNCH_PORT" "$app_cmd" 10 15
          else
              log_error "waypipe-connect not available, cannot launch app in $vm_name"
              return 1
          fi

          local launch_time
          launch_time=$(timer_end "$start")
          log_time "App launched in ''${BOLD}''${launch_time}s''${NC}"
      }

      # Show status
      cmd_status() {
          local vm_name="''${1:-}"

          if [[ -n "$vm_name" ]]; then
              local eng
              eng=$(engagement_of_slot "$vm_name")
              if [[ -n "$eng" ]]; then
                  echo -e "''${BOLD}Engagement:''${NC} $eng, windows show [$(vm_label "$vm_name")]"
                  echo ""
              fi
              # Exits 3 for a stopped VM, which is a status, not a failure
              systemctl status "microvm@''${vm_name}.service" --no-pager || true

              # If running, also show switch status
              if is_running "$vm_name" && ! is_headless "$vm_name"; then
                  local cid
                  cid=$(get_cid "$vm_name" 2>/dev/null || echo "")
                  if [[ -n "$cid" ]]; then
                      local switch_status
                      switch_status=$(vsock_query "$cid" "$SWITCH_PORT" "STATUS" 5 10 2>/dev/null || true)
                      if [[ -n "$switch_status" ]]; then
                          echo ""
                          echo -e "''${BOLD}Live Switch Status''${NC}"
                          while IFS= read -r line; do
                              case "$line" in
                                  CURRENT\ *) echo -e "  Current: ''${CYAN}''${line#CURRENT }''${NC}" ;;
                                  BOOTED\ *)  echo -e "  Booted:  ''${DIM}''${line#BOOTED }''${NC}" ;;
                                  PROFILE\ *) echo -e "  Profile: ''${DIM}''${line#PROFILE }''${NC}" ;;
                              esac
                          done <<< "$switch_status"

                          # Show host-side built path
                          local host_path
                          host_path=$(get_current_system_path "$vm_name" 2>/dev/null || echo "")
                          if [[ -n "$host_path" ]]; then
                              echo -e "  Built:   ''${GREEN}''${host_path}''${NC}"
                          fi
                      fi
                  fi
              fi
          else
              echo -e "''${BOLD}MicroVM Status''${NC}"
              echo ""

              if [[ ! -f "$VM_REGISTRY" ]]; then
                  echo "VM registry not found, run 'rebuild' first"
                  return
              fi

              # vm-registry.json is already host-scoped (written by 'rebuild' for
              # this machine only), so no per-machine router filtering is needed
              # here, unlike a flake eval, which would return every machine's
              # nixosConfigurations.
              local declared
              declared=$(jq -r '.[] | "\(.vmName) \(.cid) \(.taskSlot // "-")"' "$VM_REGISTRY" 2>/dev/null | sort -u)

              if [[ -z "$declared" ]]; then
                  echo "No microVMs declared"
                  return
              fi

              # Pad plain text before colouring it: printf counts escape bytes as width
              local w
              w=$(awk '{ if (length($1) > m) m = length($1) } END { print m }' <<< "$declared")
              printf "  ''${DIM}%-*s %-8s %-4s %s''${NC}\n" "$w" "NAME" "STATUS" "CID" "ENGAGEMENT"

              while IFS=' ' read -r vm cid slot; do
                  local status eng_str=""
                  # Bound task slots: the engagement and the label their windows show
                  if [[ "$slot" != "-" ]]; then
                      local eng
                      eng=$(engagement_of_slot "$vm")
                      [[ -n "$eng" ]] && eng_str="$eng [$(vm_label "$vm")]"
                  fi
                  if is_running "$vm"; then
                      status="''${GREEN}running ''${NC}"
                  else
                      status="''${DIM}stopped ''${NC}"
                  fi
                  printf "  %-*s %s %-4s %s\n" "$w" "$vm" "$status" "$cid" "$eng_str"
              done <<< "$declared"

              local orphans_raw orphan_count=0
              if orphans_raw=$(_gc_find_orphans 2>/dev/null); then
                  orphan_count=$(echo "$orphans_raw" | grep -c . || true)
              fi
              if [[ "$orphan_count" -gt 0 ]]; then
                  echo ""
                  echo -e "  ''${YELLOW}''${orphan_count} orphaned VM director$([[ "$orphan_count" -eq 1 ]] && echo y || echo ies) with no matching flake VM''${NC} - run ''${BOLD}shard gc''${NC} to review"
              fi
          fi
      }

      # List declared microVMs
      cmd_list() {
          if [[ ! -f "$VM_REGISTRY" ]]; then
              echo "VM registry not found, run 'rebuild' first"
              return
          fi
          jq -r '.[].vmName' "$VM_REGISTRY" 2>/dev/null | sort -u
      }

      # View logs
      cmd_logs() {
          local vm_name="$1"
          sudo journalctl -u "microvm@''${vm_name}.service" -f --no-pager
      }

      # Attach to console (for headless VMs like router, supply)
      cmd_console() {
          local vm_name="$1"

          if ! is_running "$vm_name"; then
              log_error "''${vm_name} is not running"
              return 1
          fi

          local console_sock="/var/lib/microvms/''${vm_name}/console.sock"
          if [[ ! -S "$console_sock" ]]; then
              log_error "Console socket not found: $console_sock"
              return 1
          fi

          # Reattaching over the serial socket lands on the getty session that's
          # been logged in (autologin) since boot - login's own MOTD print already
          # fired once and won't fire again. Re-fetch it straight from the flake
          # instead (users.motd is just a string in the VM's config) so it still
          # shows on every attach; empty/missing for VMs with no motd set.
          local motd
          motd=$(nix eval --raw "$FLAKE_DIR#nixosConfigurations.''${vm_name}.config.users.motd" 2>/dev/null || true)
          [[ -n "$motd" ]] && printf '%s\n' "$motd"

          # screen can't attach to console.sock directly - it's a UNIX socket, not
          # a character device, so screen's serial-line detection never fires and
          # it tries (and fails) to exec the socket path as a command instead.
          log "Attaching to ''${BOLD}''${vm_name}''${NC} console (Ctrl+] to detach)..."
          TERM=linux sudo ${pkgs.socat}/bin/socat -,rawer,escape=0x1d "UNIX-CONNECT:''${console_sock}"
      }

      # Supply: check status
      cmd_supply_status() {
          echo -e "''${BOLD}Supply Status''${NC}"
          echo ""

          if is_running "$SUPPLY_NAME"; then
              echo -e "VM Status: ''${GREEN}running''${NC}"

              # Query supply status
              local status
              status=$(vsock_query "$SUPPLY_CID" "$SUPPLY_STATUS_PORT" "STATUS" 5 8 2>/dev/null || echo "unreachable")
              echo "Supply: $status"
          else
              echo -e "VM Status: ''${DIM}stopped''${NC}"
          fi

          echo ""
          if host_daemon_running; then
              echo -e "Host nix-daemon: ''${GREEN}running''${NC}"
          else
              echo -e "Host nix-daemon: ''${YELLOW}stopped''${NC} (normal when supply is active)"
          fi

          if host_is_isolated; then
              echo ""
              echo -e "Host: ''${YELLOW}isolated''${NC} (gate down) - the supply VM fetches through the router VM"
          fi
      }

      # Backups: stopped-VM copies of every persistent volume, LUKS containers included
      # (copied still encrypted). cp --reflink=auto clones extents on btrfs (the @microvms
      # subvolume, nodatacow on both sides so the clone is allowed), making create and restore
      # instant; elsewhere it is a full, hole-preserving copy. On btrfs a backup shares
      # blocks with the live volume: a rollback point, not protection against disk loss.
      readonly BACKUP_ROOT="/var/lib/microvms/.backups"

      # Persistent volumes in a VM directory; nix-overlay is rebuilt from the store, so skipped
      backup_volumes() {
          local f
          for f in "$1"/*.qcow2 "$1"/*.luks "$1"/*.img; do
              [[ -f "$f" && ! -L "$f" && "$(basename "$f")" != "nix-overlay.qcow2" ]] && echo "$f"
          done
          return 0
      }

      backup_is_btrfs() {
          [[ "$(stat -f -c %T /var/lib/microvms 2>/dev/null)" == "btrfs" ]]
      }

      # backup_space_ok <file>...: room for a full copy, always true on btrfs (reflinks)
      backup_space_ok() {
          backup_is_btrfs && return 0
          local need avail
          need=$(sudo du -cB1 "$@" | tail -1 | cut -f1)
          avail=$(df -B1 --output=avail /var/lib/microvms | tail -1 | tr -d ' ')
          if (( need >= avail )); then
              log_error "Not enough space: need $(numfmt --to=iec "$need"), $(numfmt --to=iec "$avail") free"
              return 1
          fi
      }

      # Volumes are only consistent with the VM stopped and its LUKS mapping closed
      backup_vm_idle() {
          local vm_name="$1"
          if is_running "$vm_name"; then
              log_error "''${vm_name} is running. Stop it first: shard -S ''${vm_name}"
              return 1
          fi
          if [[ -b "/dev/mapper/vm-''${vm_name}-home" ]]; then
              log_error "Encrypted volume of ''${vm_name} is still unlocked (/dev/mapper/vm-''${vm_name}-home)"
              log "Lock it with: sudo ${pkgs.cryptsetup}/bin/cryptsetup luksClose vm-''${vm_name}-home"
              return 1
          fi
      }

      backup_meta() {
          sudo cat "$1/meta" 2>/dev/null | sed -n "s/^$2=//p" || true
      }

      backup_create() {
          local vm_name="$1" name="''${2:-}"
          [[ -z "$name" ]] && name=$(date +%F-%H%M%S)
          local vm_dir="/var/lib/microvms/''${vm_name}"
          local dest="''${BACKUP_ROOT}/''${vm_name}/''${name}"

          if [[ ! "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ || "$name" == *.partial ]]; then
              log_error "Invalid backup name: $name (letters, digits, '.', '_', '-')"
              return 1
          fi
          local vols
          vols=$(backup_volumes "$vm_dir")
          if [[ -z "$vols" ]]; then
              log_error "No persistent volumes found for ''${vm_name} in $vm_dir"
              return 1
          fi
          backup_vm_idle "$vm_name" || return 1
          if sudo test -e "$dest"; then
              log_error "Backup $name of ''${vm_name} already exists"
              return 1
          fi
          local -a files
          mapfile -t files <<< "$vols"
          backup_space_ok "''${files[@]}" || return 1

          local mode="full copy"
          backup_is_btrfs && mode="btrfs reflink"
          log "Backing up ''${BOLD}''${vm_name}''${NC} as ''${BOLD}''${name}''${NC} (''${mode})..."

          # Copied into <name>.partial and renamed at the end, so an interrupted
          # copy never lists as a backup; leftovers are cleared on the next create
          # Listable without sudo (backup_notices), each backup itself root-only
          sudo install -d -m 755 "$BACKUP_ROOT" "''${BACKUP_ROOT}/''${vm_name}"
          sudo find "''${BACKUP_ROOT}/''${vm_name}" -mindepth 1 -maxdepth 1 -name '*.partial' -exec rm -rf -- {} +
          sudo install -d -m 700 "''${dest}.partial"
          local f
          for f in "''${files[@]}"; do
              echo -e "  ''${DIM}$(basename "$f")''${NC}"
              if ! sudo cp --reflink=auto --preserve=mode,ownership,timestamps -- "$f" "''${dest}.partial/"; then
                  sudo rm -rf -- "''${dest}.partial"
                  log_error "Copy of $f failed, backup discarded"
                  return 1
              fi
          done
          printf 'created=%s\nengagement=%s\n' "$(date '+%F %T')" "$(engagement_of_slot "$vm_name")" \
              | sudo tee "''${dest}.partial/meta" >/dev/null
          sudo mv -T -- "''${dest}.partial" "$dest"
          log_success "Backup created: $dest"
      }

      backup_list() {
          local vm_filter="''${1:-}" vm_dir backup any=0
          printf "''${BOLD}%-40s %-24s %-20s %8s''${NC}\n" "VM" "BACKUP" "CREATED" "SIZE"
          while IFS= read -r vm_dir; do
              [[ -n "$vm_filter" && "$(basename "$vm_dir")" != "$vm_filter" ]] && continue
              while IFS= read -r backup; do
                  any=1
                  printf "%-40s %-24s %-20s %8s\n" "$(basename "$vm_dir")" "$(basename "$backup")" \
                      "$(backup_meta "$backup" created)" "$(sudo du -sh "$backup" | cut -f1)"
              done < <(sudo find "$vm_dir" -mindepth 1 -maxdepth 1 -type d ! -name '*.partial' | sort)
          done < <(sudo find "$BACKUP_ROOT" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort)
          [[ $any -eq 0 ]] && echo -e "  ''${DIM}(no backups)''${NC}"
          backup_is_btrfs && echo -e "\n  ''${DIM}Sizes on btrfs include blocks shared with the live volumes.''${NC}"
          return 0
      }

      backup_restore() {
          local vm_name="$1" name="$2" force="''${3:-}"
          local vm_dir="/var/lib/microvms/''${vm_name}"
          local src="''${BACKUP_ROOT}/''${vm_name}/''${name}"

          if ! sudo test -d "$src" || [[ "$name" == *.partial || "$name" == */* ]]; then
              log_error "No backup $name for ''${vm_name} (see: shard backup list ''${vm_name})"
              return 1
          fi
          if [[ ! -d "$vm_dir" ]]; then
              log_error "$vm_dir does not exist. Build the VM first: shard -b ''${vm_name}"
              return 1
          fi
          backup_vm_idle "$vm_name" || return 1

          # A task slot's data belongs to one engagement; never restore it into another's slot
          local saved current
          saved=$(backup_meta "$src" engagement)
          current=$(engagement_of_slot "$vm_name")
          if [[ "$saved" != "$current" ]]; then
              log_error "Backup belongs to engagement ''${saved:-none}, ''${vm_name} is bound to ''${current:-none}"
              [[ -n "$saved" ]] && log "Bind it first: shard pentest ''${saved}"
              return 1
          fi

          local -a files
          mapfile -t files < <(sudo find "$src" -mindepth 1 -maxdepth 1 -type f ! -name meta -printf '%f\n' | sort)
          if [[ ''${#files[@]} -eq 0 ]]; then
              log_error "Backup $name contains no volumes"
              return 1
          fi

          echo -e "''${YELLOW}Restoring ''${BOLD}''${name}''${NC}''${YELLOW} over the current volumes of ''${BOLD}''${vm_name}''${NC}''${YELLOW}:''${NC}"
          local f
          for f in "''${files[@]}"; do
              if [[ -f "$vm_dir/$f" ]]; then echo "  $f (replaces current)"; else echo "  $f (new)"; fi
          done
          while IFS= read -r f; do
              [[ -z "$f" ]] && continue
              [[ " ''${files[*]} " == *" $(basename "$f") "* ]] || log_warn "$(basename "$f") is not in the backup, left as is"
          done <<< "$(backup_volumes "$vm_dir")"
          if grep -q "/dev/mapper/vm-''${vm_name}-home" "$vm_dir/current/bin/microvm-run" 2>/dev/null; then
              [[ " ''${files[*]} " == *" home.luks "* ]] || log_warn "The built VM expects an encrypted home, this backup has no home.luks"
          elif [[ " ''${files[*]} " == *" home.luks "* ]]; then
              log_warn "This backup has an encrypted home, the built VM does not use encryption"
          fi
          echo ""

          if [[ "$force" != "--force" && "$force" != "-f" ]]; then
              echo -e "''${RED}Current data in these volumes will be lost.''${NC}"
              read -rp "Type 'yes' to confirm: " confirm
              [[ "$confirm" != "yes" ]] && { log "Aborted"; return 1; }
          fi

          local -a paths=()
          for f in "''${files[@]}"; do paths+=("$src/$f"); done
          backup_space_ok "''${paths[@]}" || return 1

          # Each volume is copied next to the live one, then renamed over it
          for f in "''${files[@]}"; do
              if ! sudo cp --reflink=auto --preserve=mode,ownership,timestamps -- "$src/$f" "$vm_dir/$f.restore-tmp"; then
                  sudo rm -f -- "$vm_dir/$f.restore-tmp"
                  log_error "Copy of $f failed; volumes already restored stay restored"
                  return 1
              fi
              sudo mv -f -T -- "$vm_dir/$f.restore-tmp" "$vm_dir/$f"
          done
          log_success "Restored ''${vm_name} from ''${name}"
          echo -e "  ''${DIM}Start with:''${NC} shard -s ''${vm_name}"
      }

      backup_delete() {
          local vm_name="$1" name="$2" force="''${3:-}"
          local target="''${BACKUP_ROOT}/''${vm_name}/''${name}"
          if [[ -z "$name" || "$name" == */* || "$name" == .* ]] || ! sudo test -d "$target"; then
              log_error "No backup $name for ''${vm_name} (see: shard backup list ''${vm_name})"
              return 1
          fi
          if [[ "$force" != "--force" && "$force" != "-f" ]]; then
              echo -e "''${YELLOW}Delete backup ''${BOLD}''${name}''${NC}''${YELLOW} of ''${vm_name}?''${NC}"
              read -rp "Type 'yes' to confirm: " confirm
              [[ "$confirm" != "yes" ]] && { log "Aborted"; return 1; }
          fi
          sudo rm -rf -- "$target"
          sudo rmdir -- "''${BACKUP_ROOT}/''${vm_name}" 2>/dev/null || true
          log_success "Deleted backup $name of ''${vm_name}"
      }

      # EXIT trap: one warning per VM this run touched that has backups, so they are
      # not left to pile up unnoticed
      backup_notices() {
          local file="''${BACKUP_NOTICE_FILE:-}" vm dir b count oldest
          [[ -n "$file" && -s "$file" ]] || { [[ -n "$file" ]] && rm -f "$file"; return 0; }
          while IFS= read -r vm; do
              dir="''${BACKUP_ROOT}/''${vm}"
              [[ -d "$dir" ]] || continue
              count=0 oldest=""
              while IFS= read -r b; do
                  count=$((count + 1))
                  [[ -z "$oldest" ]] && oldest=$(stat -c %y "$b" | cut -d' ' -f1)
              done < <(find "$dir" -mindepth 1 -maxdepth 1 -type d ! -name '*.partial' -printf '%T@ %p\n' 2>/dev/null | sort -n | cut -d' ' -f2-)
              (( count > 0 )) || continue
              log_warn "''${vm} has ''${count} backup$( (( count > 1 )) && echo s) (oldest ''${oldest}): shard backup list ''${vm}" >&2
          done < <(sort -u "$file")
          rm -f "$file"
          return 0
      }

      cmd_backup() {
          local action="''${1:-help}"
          case "$action" in
              create)
                  [[ -z "''${2:-}" ]] && { log_error "Usage: shard backup create <vm> [name]"; return 1; }
                  backup_create "$2" "''${3:-}"
                  ;;
              list) backup_list "''${2:-}" ;;
              restore)
                  [[ -z "''${3:-}" ]] && { log_error "Usage: shard backup restore <vm> <name> [-f]"; return 1; }
                  backup_restore "$2" "$3" "''${4:-}"
                  ;;
              delete)
                  [[ -z "''${3:-}" ]] && { log_error "Usage: shard backup delete <vm> <name> [-f]"; return 1; }
                  backup_delete "$2" "$3" "''${4:-}"
                  ;;
              *)
                  echo -e "''${BOLD}shard backup''${NC} - Back up and restore a VM's persistent volumes"
                  echo ""
                  echo "  create <vm> [name]          Back up every volume (VM stopped; name defaults to a timestamp)"
                  echo "  list [vm]                   List backups"
                  echo "  restore <vm> <name> [-f]    Replace the VM's volumes with a backup (VM stopped)"
                  echo "  delete <vm> <name> [-f]     Delete a backup"
                  echo ""
                  echo "Stored in $BACKUP_ROOT/<vm>/<name>/. nix-overlay.qcow2 is skipped (rebuilt"
                  echo "from the store); LUKS containers stay encrypted. On btrfs, create and restore"
                  echo "are instant reflinks sharing blocks with the live volumes; elsewhere they"
                  echo "are full copies. Every shard command on a VM with backups lists them on exit."
                  ;;
          esac
      }

      # Full workflow test with timing
      cmd_test() {
          local vm_name="$1"

          echo -e "''${BOLD}''${CYAN}═══════════════════════════════════════════════════''${NC}"
          echo -e "''${BOLD}''${CYAN}  MicroVM Full Workflow Test: ''${vm_name}''${NC}"
          echo -e "''${BOLD}''${CYAN}═══════════════════════════════════════════════════''${NC}"
          echo ""

          local total_start
          total_start=$(timer_start)

          # Build
          echo -e "''${BOLD}[1/4] BUILD''${NC}"
          cmd_build "$vm_name"
          echo ""

          # Start
          echo -e "''${BOLD}[2/4] START''${NC}"
          cmd_start "$vm_name"
          echo ""

          # Launch test app
          echo -e "''${BOLD}[3/4] APP LAUNCH''${NC}"
          cmd_app "$vm_name" alacritty
          echo ""

          # Summary
          local total_time
          total_time=$(timer_end "$total_start")

          echo -e "''${BOLD}[4/4] SUMMARY''${NC}"
          echo -e "''${GREEN}═══════════════════════════════════════════════════''${NC}"
          echo -e "  Total workflow time: ''${BOLD}''${total_time}s''${NC}"
          echo -e "''${GREEN}═══════════════════════════════════════════════════''${NC}"
          echo ""
          echo -e "  ''${DIM}Stop with:''${NC} shard stop ''${vm_name}"
      }

      # Purge microVM (delete all persistent data)
      cmd_purge() {
          local vm_name="$1"
          local force="''${2:-}"
          local vm_dir="/var/lib/microvms/''${vm_name}"

          if [[ ! -d "$vm_dir" ]]; then
              log_error "No data found for ''${vm_name}"
              log_error "Path: $vm_dir"
              return 1
          fi

          # Stop if running
          if is_running "$vm_name"; then
              log "Stopping ''${vm_name} first..."
              cmd_stop "$vm_name"
          fi

          # Show what will be deleted
          echo -e "''${YELLOW}This will delete all persistent data for ''${BOLD}''${vm_name}''${NC}''${YELLOW}:''${NC}"
          echo ""
          ls -lh "$vm_dir"/*.qcow2 "$vm_dir"/*.luks 2>/dev/null || echo "  (no data files found)"
          echo ""

          # Calculate total size
          local total_size
          total_size=$(du -sh "$vm_dir" 2>/dev/null | cut -f1)
          echo -e "  Total size: ''${BOLD}''${total_size}''${NC}"
          echo ""

          # Confirm unless --force
          if [[ "$force" != "--force" && "$force" != "-f" ]]; then
              echo -e "''${RED}Are you sure? This cannot be undone.''${NC}"
              read -rp "Type 'yes' to confirm: " confirm
              if [[ "$confirm" != "yes" ]]; then
                  log "Aborted"
                  return 1
              fi
          fi

          log "Purging ''${BOLD}''${vm_name}''${NC}..."

          # Delete qcow2 files and encrypted volumes
          sudo rm -f "$vm_dir"/*.qcow2 "$vm_dir"/*.luks

          # Delete socket files and other runtime state
          sudo rm -f "$vm_dir"/console.sock 2>/dev/null || true

          log_success "Purged ''${vm_name}"
          echo ""
          echo -e "  ''${DIM}Rebuild with:''${NC} shard build ''${vm_name}"
          echo -e "  ''${DIM}The VM will start fresh with a new home volume.''${NC}"
      }

      # Prints orphaned VM directory names (one per line): dirs under /var/lib/microvms/
      # with no matching nixosConfiguration in the current flake. Shared by cmd_gc
      # (interactive) and cmd_gc_check (cache-writing, for the bar/dashboard). Returns 1 if
      # the flake couldn't be evaluated at all (caller decides how to handle that).
      _gc_find_orphans() {
          local declared
          declared=$(nix eval --json "''${FLAKE_DIR}#nixosConfigurations" --apply builtins.attrNames 2>/dev/null) || return 1

          local dir name
          for dir in /var/lib/microvms/*/; do
              [[ -d "$dir" ]] || continue
              name=$(basename "$dir")
              echo "$declared" | jq -e --arg n "$name" 'index($n) != null' >/dev/null 2>&1 || echo "$name"
          done
      }

      # Writes orphan count + names to a cache file for the bar/dashboard to read cheaply
      # (they poll far more often than a fresh `nix eval` is worth doing). Called
      # periodically by the hydrix-gc-check user timer; never deletes anything.
      cmd_gc_check() {
          local cache="/tmp/hydrix-gc-status"
          local orphans_json
          orphans_json=$(_gc_find_orphans 2>/dev/null | jq -R . | jq -cs '{"count": length, "names": .}')
          echo "$orphans_json" > "''${cache}.tmp" && mv "''${cache}.tmp" "$cache"
      }

      # List (and optionally remove) /var/lib/microvms/<name>/ directories with no
      # corresponding nixosConfiguration in the current flake - leftovers from renamed,
      # removed, or one-off test VMs. Dry-run by default; deletes only with confirmation.
      cmd_gc() {
          local force="''${1:-}"

          log "Checking declared VMs against ''${FLAKE_DIR}#nixosConfigurations..."
          local orphans_raw
          if ! orphans_raw=$(_gc_find_orphans); then
              log_error "Could not evaluate nixosConfigurations from ''${FLAKE_DIR}"
              return 1
          fi

          local orphans=()
          local name
          while IFS= read -r name; do
              [[ -n "$name" ]] && orphans+=("$name")
          done <<< "$orphans_raw"

          if [[ ''${#orphans[@]} -eq 0 ]]; then
              log_success "No orphaned VM directories found."
              return 0
          fi

          echo -e "''${YELLOW}Found ''${#orphans[@]} director$([[ ''${#orphans[@]} -eq 1 ]] && echo y || echo ies) with no matching VM in the current flake:''${NC}"
          echo ""
          for name in "''${orphans[@]}"; do
              local size mtime
              size=$(du -sh "/var/lib/microvms/''${name}" 2>/dev/null | cut -f1)
              mtime=$(stat -c '%y' "/var/lib/microvms/''${name}" 2>/dev/null | cut -d' ' -f1)
              printf "  %-40s %8s   %s\n" "$name" "$size" "$mtime"
          done
          echo ""

          if [[ "$force" != "--force" && "$force" != "-f" ]]; then
              echo -e "''${RED}This cannot be undone.''${NC}"
              read -rp "Delete all of the above? Type 'yes' to confirm: " confirm
              if [[ "$confirm" != "yes" ]]; then
                  log "Aborted"
                  return 1
              fi
          fi

          for name in "''${orphans[@]}"; do
              if is_running "$name"; then
                  log "Stopping ''${name} first..."
                  cmd_stop "$name"
              fi
              if [[ -n "$(gen_protected "$name")" ]]; then
                  log_warn "''${name} has a protected generation, kept: shard -g unprotect ''${name}, then shard gc again"
                  continue
              fi
              sudo rm -rf -- "/var/lib/microvms/''${name}"
              log_success "Removed ''${name}"
          done
      }

      # Set up LUKS-encrypted home volume for a microVM (Option C encryption)
      # Creates a raw LUKS container at /var/lib/microvms/<name>/home.luks. The file is sparse:
      # it takes disk space as the VM writes, up to the declared size. An fallocated file
      # records the same written/unwritten map in the host filesystem, so this reveals no more.
      # shard start/stop will open/close it automatically around the VM lifecycle
      cmd_encrypt_setup() {
          local vm_name="$1"
          local size_mb="''${2:-}"

          if [[ -z "$vm_name" ]]; then
              log_error "Usage: shard encrypt-setup <name> [size_mb]"
              return 1
          fi

          local vm_dir="/var/lib/microvms/''${vm_name}"
          local luks_path="''${vm_dir}/home.luks"
          local mapper_name="vm-''${vm_name}-home"

          if [[ -f "$luks_path" ]]; then
              log_error "Encrypted volume already exists at ''${luks_path}"
              log_error "Run 'shard start ''${vm_name}', it will prompt for the passphrase"
              return 1
          fi

          if is_running "$vm_name"; then
              log_error "Stop ''${vm_name} before setting up encryption"
              return 1
          fi

          # encrypt-setup only makes sense once the VM's config actually declares
          # encryption.enable = true, otherwise the LUKS container gets built and
          # the next 'shard build' just ignores it (home volume stays plain qcow2).
          local enc_enabled
          enc_enabled=$(nix eval --json "''${FLAKE_DIR}#nixosConfigurations.''${vm_name}.config.hydrix.microvm.encryption.enable" 2>/dev/null || echo "false")
          if [[ "$enc_enabled" != "true" ]]; then
              log_error "''${vm_name} does not have hydrix.microvm.encryption.enable = true in its config"
              log_error "Set it first (in the VM's profile/task default.nix), then run this again"
              return 1
          fi

          # Non-blocking: encryption is opt-in per-VM, so reaching this point means
          # it's already been decided (declared in config, or cmd_build auto-invoked
          # us), no need to gate on an extra confirmation for an existing qcow2.
          if [[ -f "''${vm_dir}/home.qcow2" ]]; then
              log_warn "Existing home.qcow2 found at ''${vm_dir}/home.qcow2, it will NOT be migrated, data inside will be inaccessible after this"
          fi

          # Determine size: prefer explicit arg, else derive from the VM's own declared
          # persistence.homeSize. Never guess a flat default here, that's exactly what
          # let a comms LUKS container balloon to 100GB when its real declared size is
          # 10GB (nobody passed a size, so it silently fell back to a 100GB constant).
          if [[ -z "$size_mb" ]]; then
              size_mb=$(nix eval --json "''${FLAKE_DIR}#nixosConfigurations.''${vm_name}.config.hydrix.microvm.persistence.homeSize" 2>/dev/null || echo "")
              if [[ -z "$size_mb" ]]; then
                  log_error "Could not determine ''${vm_name}'s declared homeSize from the flake"
                  log_error "Pass it explicitly: shard encrypt-setup ''${vm_name} <size_mb>"
                  return 1
              fi
              log "Using ''${vm_name}'s declared home volume size: ''${BOLD}''${size_mb} MB''${NC}"
          fi

          # Capture the passphrase once, twice for confirmation, then feed the same
          # confirmed bytes to both luksFormat and the immediately-following luksOpen
          # via stdin (--key-file=-), so cryptsetup never prompts on its own and
          # there's no repeated/third entry.
          log "Setting up encryption passphrase..."
          local pass1 pass2
          read -rs -p "Enter encryption passphrase: " pass1; echo >&2
          read -rs -p "Confirm encryption passphrase: " pass2; echo >&2
          if [[ "$pass1" != "$pass2" ]]; then
              log_error "Passphrases do not match"
              return 1
          fi
          if [[ -z "$pass1" ]]; then
              log_error "Passphrase cannot be empty"
              return 1
          fi

          log "Creating ''${size_mb} MB LUKS container at ''${luks_path} (sparse)..."
          sudo mkdir -p "$vm_dir"
          if ! sudo ${pkgs.coreutils}/bin/truncate -s "''${size_mb}M" "$luks_path"; then
              sudo rm -f "$luks_path"
              log_error "Failed to create ''${luks_path}"
              return 1
          fi
          local free_mb
          free_mb=$(df -BM --output=avail "$vm_dir" | tail -1 | tr -dc '0-9')
          if [[ -n "$free_mb" ]] && (( free_mb < size_mb )); then
              log_warn "''${vm_name} may grow to ''${size_mb} MB, only ''${free_mb} MB is free on the host"
          fi

          log "Formatting LUKS container..."
          if ! printf '%s' "$pass1" | sudo ${pkgs.cryptsetup}/bin/cryptsetup luksFormat --type luks2 --batch-mode --key-file=- "$luks_path"; then
              sudo rm -f "$luks_path"
              log_error "LUKS format failed"
              return 1
          fi

          log "Opening container to initialise filesystem..."
          if ! printf '%s' "$pass1" | sudo ${pkgs.cryptsetup}/bin/cryptsetup luksOpen --key-file=- "$luks_path" "$mapper_name"; then
              sudo rm -f "$luks_path"
              log_error "Could not open freshly formatted container"
              return 1
          fi
          unset pass1 pass2

          log "Creating ext4 filesystem..."
          if ! sudo ${pkgs.e2fsprogs}/bin/mkfs.ext4 -E lazy_itable_init=1,lazy_journal_init=1,nodiscard -L "vm-''${vm_name}" "/dev/mapper/''${mapper_name}"; then
              sudo ${pkgs.cryptsetup}/bin/cryptsetup luksClose "$mapper_name" || true
              sudo rm -f "$luks_path"
              log_error "Creating the filesystem failed; the container was removed"
              return 1
          fi

          log "Closing container..."
          if ! sudo ${pkgs.cryptsetup}/bin/cryptsetup luksClose "$mapper_name"; then
              log_error "Could not close ''${mapper_name}: sudo ${pkgs.cryptsetup}/bin/cryptsetup luksClose ''${mapper_name}"
              return 1
          fi

          log_success "Encrypted volume ready at ''${luks_path}"
          if [[ "''${_HYDRIX_AUTO_ENCRYPT:-}" != "1" ]]; then
              echo ""
              echo -e "  ''${DIM}Next steps:''${NC}"
              echo -e "  1. Run ''${BOLD}shard build ''${vm_name}''${NC} to rebuild with the encrypted volume"
              echo -e "  2. Run ''${BOLD}shard start ''${vm_name}''${NC}, it will prompt for your passphrase"
          fi
      }

      # Get system toplevel path from current symlink
      get_current_system_path() {
          local vm_name="$1"
          local current="/var/lib/microvms/''${vm_name}/current"

          if [[ -L "$current" ]]; then
              # The current symlink points to the declaredRunner
              # We need share/microvm/system for the NixOS toplevel
              local runner_path
              runner_path=$(readlink -f "$current")
              local system_path="''${runner_path}/share/microvm/system"
              if [[ -d "$system_path" ]]; then
                  echo "$system_path"
                  return 0
              fi
          fi
          return 1
      }

      # Wait for switch service to be ready
      wait_for_switch_service() {
          local cid="$1"
          local timeout="''${2:-10}"
          local elapsed=0

          while ! vsock_query "$cid" "$SWITCH_PORT" "PING" 2 5 2>/dev/null | grep -q "PONG"; do
              sleep 0.5
              elapsed=$((elapsed + 1))
              if [[ $elapsed -ge $((timeout * 2)) ]]; then
                  return 1
              fi
          done
          return 0
      }

      # Live switch microVM to new configuration (without restart)
      cmd_switch() {
          local vm_name="$1"
          local path="''${2:-}"
          local explicit_path=1
          [[ -z "$path" ]] && explicit_path=0

          [[ -z "$vm_name" ]] && { log_error "Usage: shard switch <name> [path]"; return 1; }

          if ! is_running "$vm_name"; then
              log_error "''${vm_name} is not running. Use 'shard start' instead."
              return 1
          fi

          # Tier VM: its system and closure registration are in the tier store, which the VM
          # already sees through its store share (tierSystem links both, microvm-profile-base.nix).
          # The registration is copied as is, never parsed here: it was written by the tier's
          # supply and goes only to that tier's VM. The link targets are checked, and no
          # directory on the way may be a symlink: root copies the file, so a link could point
          # it at a host file.
          local tier reg_src=""
          tier=$(vm_store_tier "$vm_name")
          if [[ -n "$tier" ]]; then
              if [[ $explicit_path -eq 1 ]]; then
                  log_error "''${vm_name} runs from a store tier: it switches to its last build (no path)"
                  return 1
              fi
              local tier_root="''${TIER_STORES}/''${tier}" ts reg
              # shard -g switch passes a generation's system; otherwise the latest build's
              ts="''${_HYDRIX_SWITCH_TIER_SYSTEM:-}"
              [[ -n "$ts" ]] || ts=$(cat "/var/lib/microvms/''${vm_name}/tier-system" 2>/dev/null || true)
              path=$(readlink "''${tier_root}''${ts}/system" 2>/dev/null || true)
              reg=$(readlink "''${tier_root}''${ts}/registration" 2>/dev/null || true)
              reg_src="''${tier_root}''${reg}/registration"
              if [[ ! "$ts" =~ ^/nix/store/[a-z0-9]{32}-hydrix-tier-system$ \
                    || ! "$path" =~ ^/nix/store/[a-z0-9]{32}-nixos-system-[A-Za-z0-9._-]+$ \
                    || ! "$reg" =~ ^/nix/store/[a-z0-9]{32}-closure-info$ \
                    || -L "''${tier_root}''${ts}" || -L "''${tier_root}''${reg}" \
                    || ! -f "$reg_src" || -L "$reg_src" ]]; then
                  log_error "No usable tier build recorded for ''${vm_name}: shard -b ''${vm_name}"
                  return 1
              fi
              # The running VM sees only its view: the new system goes in before the switch.
              tier_view_sync "$vm_name" add "$ts" || return 1
          fi

          local cid
          cid=$(get_cid "$vm_name")
          if [[ -z "$cid" ]]; then
              log_error "Cannot get vsock CID for ''${vm_name}"
              return 1
          fi

          # If no path provided, get from current symlink (this is what used to be
          # called "update": switch with no explicit path always means "apply the
          # config I already built").
          if [[ -z "$path" ]]; then
              path=$(get_current_system_path "$vm_name")
              if [[ -z "$path" ]]; then
                  log_error "No current symlink found. Run 'shard build $vm_name' first."
                  return 1
              fi
          fi

          step "Activating $(vm_short_name "$vm_name")"
          log_detail "Switching to: ''${path}"
          local start
          start=$(timer_start)

          # Check if switch service is ready
          if ! wait_for_switch_service "$cid" 5; then
              log_error "Switch service not responding. Is the VM running a configuration with vm-switch?"
              return 1
          fi

          # A VM on its view of the host store (hydrix-store-view@) sees the new system only
          # once it is in the view: added, nothing it booted with removed.
          local view_src="/var/lib/microvms/''${vm_name}/current/share/microvm/virtiofs/nix-store/source"
          if [[ -z "$tier" && -f "$view_src" && "$(cat "$view_src")" == "''${TIER_VIEWS}/''${vm_name}/nix/store" ]]; then
              local closure list out rc=0
              if ! closure=$(sudo nix-store -qR "$path"); then
                  log_error "Could not read the closure of ''${path}"
                  return 1
              fi
              list=$(mktemp)
              printf '%s\n' "$closure" > "$list"
              out=$(sudo ${pkgs.python3}/bin/python3 ${./lib/tier-view.py} \
                  --copy "$list" "''${TIER_VIEWS}/''${vm_name}/nix/store" add 2>&1) || rc=$?
              rm -f "$list"
              if [[ $rc -ne 0 ]]; then
                  log_error "Store view of ''${vm_name} failed:"
                  printf '%s\n' "$out" | tail -n 5 | LC_ALL=C tr -d '\000-\010\013-\037\177'
                  return 1
              fi
              log_detail "Store view: $(printf '%s' "$out" | LC_ALL=C tr -d '\000-\010\013-\037\177')"
          fi

          # Dump nix DB registration for new closure paths so VM can register them.
          # Without this, the VM's nix DB doesn't know about host-built store paths
          # and home-manager activation fails during switch-to-configuration.
          local reg_file="/var/lib/microvms/''${vm_name}/config/.switch-reg"
          log_detail "Registering store paths for VM..."
          local reg_start
          reg_start=$(timer_start)
          local reg_output
          if [[ -n "$reg_src" ]]; then
              if ! reg_output=$(sudo install -m 644 "$reg_src" "$reg_file" 2>&1); then
                  log_error "Failed to copy the tier registration for the VM"
                  [[ -n "$reg_output" ]] && echo -e "''${DIM}''${reg_output}''${NC}"
                  return 1
              fi
          elif ! reg_output=$(nix-store -qR "$path" | xargs nix-store --dump-db | sudo tee "$reg_file" 2>&1 >/dev/null); then
              log_error "Failed to register store paths for VM, home-manager activation may fail during switch"
              [[ -n "$reg_output" ]] && echo -e "''${DIM}''${reg_output}''${NC}"
              return 1
          fi
          local reg_time
          reg_time=$(timer_end "$reg_start")
          log_detail "Registration dump in ''${reg_time}s"

          # Send switch command
          local result
          result=$(vsock_query "$cid" "$SWITCH_PORT" "SWITCH $path" 60 120 2>&1)
          # The VM only reads the dump (its share is read-only); remove it here.
          sudo rm -f "$reg_file"

          local switch_time
          switch_time=$(timer_end "$start")

          if [[ -z "$result" ]]; then
              log_error "No response from VM (timeout or connection closed)"
              log "Check VM logs: journalctl -u vm-switch --no-pager -n 20"
              return 1
          elif [[ "$result" == OK:* ]]; then
              # Extract first line (status) and rest (details)
              local first_line="''${result%%$'\n'*}"
              local details="''${result#*$'\n'}"
              local suffix=""
              [[ "$explicit_path" == 0 ]] && suffix=" (no restart required)"

              # Format switch-to-configuration unit changes like nh / rebuild
              if [[ "$first_line" == *"some units failed"* ]]; then
                  log_warn "$first_line"
                  if [[ -n "$details" && "$details" != "$first_line" ]]; then
                      printf '%s\n' "$details" | filter_activation
                  fi
                  log_time "Switched in ''${BOLD}''${switch_time}s''${NC} (with warnings)"
              else
                  if [[ -n "$details" && "$details" != "$first_line" ]]; then
                      printf '%s\n' "$details" | filter_activation
                  fi
                  log_success "$first_line"
                  log_time "Switched in ''${BOLD}''${switch_time}s''${NC}''${suffix}"
              fi
          else
              local first_line="''${result%%$'\n'*}"
              local details="''${result#*$'\n'}"
              log_error "$first_line"
              if [[ -n "$details" && "$details" != "$first_line" ]]; then
                  printf '%s\n' "$details" | filter_activation >&2
              fi
              return 1
          fi
      }

      # Query switch status from VM
      cmd_switch_status() {
          local vm_name="$1"
          [[ -z "$vm_name" ]] && { log_error "Usage: shard switch-status <name>"; return 1; }

          if ! is_running "$vm_name"; then
              log_error "''${vm_name} is not running"
              return 1
          fi

          local cid
          cid=$(get_cid "$vm_name")
          if [[ -z "$cid" ]]; then
              log_error "Cannot get vsock CID for ''${vm_name}"
              return 1
          fi

          log "Querying switch status for ''${BOLD}''${vm_name}''${NC}..."

          local result
          result=$(vsock_query "$cid" "$SWITCH_PORT" "STATUS" 10 15 2>&1)

          if [[ -z "$result" ]]; then
              log_error "No response from switch service"
              return 1
          fi

          echo ""
          echo -e "''${BOLD}Live System Status''${NC}"
          echo ""

          # Parse and display status
          while IFS= read -r line; do
              case "$line" in
                  CURRENT\ *)
                      echo -e "  Current: ''${CYAN}''${line#CURRENT }''${NC}"
                      ;;
                  BOOTED\ *)
                      echo -e "  Booted:  ''${DIM}''${line#BOOTED }''${NC}"
                      ;;
                  PROFILE\ *)
                      echo -e "  Profile: ''${DIM}''${line#PROFILE }''${NC}"
                      ;;
                  *)
                      echo "  $line"
                      ;;
              esac
          done <<< "$result"

          # Also show what's built on host
          local host_path
          host_path=$(get_current_system_path "$vm_name" 2>/dev/null || echo "")
          if [[ -n "$host_path" ]]; then
              echo ""
              echo -e "  Host:    ''${GREEN}''${host_path}''${NC}"
          fi
      }

      # Detect host machine config name (mirrors detect_machine_config in rebuild)
      detect_host_config() {
          local flake_dir="$FLAKE_DIR"
          local serial=""

          # 1) Serial number (primary, setup-hydrix names configs by serial)
          for path in /sys/class/dmi/id/product_serial \
                      /sys/class/dmi/id/board_serial \
                      /sys/class/dmi/id/chassis_serial; do
              serial=$(cat "$path" 2>/dev/null | xargs || echo "")
              local lower
              lower=$(echo "$serial" | tr '[:upper:]' '[:lower:]')
              case "$lower" in
                  ""|\
                  "to be filled by o.e.m."|\
                  "to be filled by o.e.m"|\
                  "default string"|\
                  "system serial number"|\
                  "not specified"|\
                  "none"|"n/a"|"na"|"unknown"|"undefined"|\
                  "chassis serial number"|\
                  "type2 - board serial number")
                      serial=""; continue ;;
              esac
              [[ "$lower" =~ ^0+$ ]] && { serial=""; continue; }
              [[ -n "$serial" ]] && break
          done

          if [[ -n "$serial" ]]; then
              serial=$(echo "$serial" | tr '[:upper:]' '[:lower:]' | tr ' _' '-')
              serial=$(echo "$serial" | sed 's/[^a-z0-9-]//g; s/-\+/-/g; s/^-//; s/-$//')
              [[ ! "$serial" =~ ^[a-z0-9] ]] && serial="h-$serial"
              serial="''${serial:0:63}"
              if [[ -f "$flake_dir/machines/''${serial}.nix" ]]; then
                  echo "$serial"; return
              fi
          fi

          # 2) board_name -> mb-<name>
          local board_name board_id
          board_name=$(cat /sys/class/dmi/id/board_name 2>/dev/null | xargs || echo "")
          board_id=$(echo "$board_name" | tr '[:upper:]' '[:lower:]' | tr ' _' '-' | sed 's/[^a-z0-9-]//g; s/-\+/-/g; s/^-//; s/-$//')
          if [[ -n "$board_id" ]] && [[ "$board_id" != "default-string" ]] && [[ "$board_id" != "not-applicable" ]]; then
              if [[ -f "$flake_dir/machines/mb-''${board_id}.nix" ]]; then
                  echo "mb-''${board_id}"; return
              fi
          fi

          # 3) product_name -> prod-<name>, bare, mb-<name>
          local product_name sanitized
          product_name=$(cat /sys/class/dmi/id/product_name 2>/dev/null | xargs || echo "")
          if [[ -n "$product_name" ]]; then
              sanitized=$(echo "$product_name" | tr '[:upper:]' '[:lower:]' | tr ' _' '-')
              sanitized=$(echo "$sanitized" | sed 's/[^a-z0-9-]//g; s/-\+/-/g; s/^-//; s/-$//')
              for candidate in "prod-''${sanitized}" "''${sanitized}" "mb-''${sanitized}"; do
                  if [[ -f "$flake_dir/machines/''${candidate}.nix" ]]; then
                      echo "$candidate"; return
                  fi
              done
          fi

          # 4) Single non-hardware config
          local configs=()
          for f in "$flake_dir"/machines/*.nix; do
              [[ ! -f "$f" ]] && continue
              local base
              base=$(basename "$f" .nix)
              [[ "$base" == *-hardware ]] && continue
              [[ "$base" == *-grub-entries ]] && continue
              configs+=("$base")
          done
          if [[ ''${#configs[@]} -eq 1 ]]; then
              echo "''${configs[0]}"; return
          fi

          # No match, fail loudly rather than silently using hostname
          log_error "Could not detect machine config in $flake_dir/machines/"
          log_error "Tried: serial, board_name, product_name, single-config fallback"
          return 1
      }

      # Resolve supply target to flake path
      # Uses fixed mount point for supply VM
      # Resolve a short target name (VM registry key, engagement name, infra
      # alias, or an already-full microvm-* name) to its real per-machine VM name.
      # Used by every host-side command, word or flag form alike.
      # Every VM name a command touches passes through here, so this is where VMs get
      # noted for the exit-time backup notice (backup_notices)
      resolve_vm_name() {
          local vm
          vm=$(_resolve_vm_name "$1")
          if [[ -n "$vm" && -n "''${BACKUP_NOTICE_FILE:-}" ]]; then
              echo "$vm" >> "$BACKUP_NOTICE_FILE"
          fi
          echo "$vm"
      }

      _resolve_vm_name() {
          local target="$1"
          case "$target" in
              router)
                  echo "$ROUTER_NAME"
                  ;;
              router-stable|stable-router|stable)
                  echo "$STABLE_ROUTER_NAME"
                  ;;
              supply)
                  echo "microvm-supply"
                  ;;
              gate)
                  echo "microvm-gate"
                  ;;
              git)
                  echo "microvm-git"
                  ;;
              transfer)
                  echo "microvm-transfer"
                  ;;
              vault)
                  echo "microvm-vault"
                  ;;
              task[0-9]*)
                  task_slot_vm "$target"
                  ;;
              micro*)
                  # Direct microVM name
                  echo "$target"
                  ;;
              host|.#*|*#*)
                  # Not a VM
                  echo ""
                  ;;
              *)
                  # Any key declared in vm-registry.json (any profile, current or future)
                  # resolves via the registry rather than needing to be listed here.
                  if [[ -f "$VM_REGISTRY" ]] && jq -e --arg k "$target" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
                      registry_vm_name "$target"
                      return
                  fi
                  # Try engagement-name lookup (see ENGAGEMENTS_FILE) before
                  # falling back to prepending microvm-. Lets "shard -s google"
                  # resolve straight to the task slot the engagement is bound to.
                  local slot
                  slot=$(engagement_slot "$target" 2>/dev/null)
                  if [[ -n "$slot" ]]; then
                      echo "$slot"
                  elif [[ "$target" == microvm-* ]]; then
                      echo "$target"
                  else
                      echo "microvm-$target"
                  fi
                  ;;
          esac
      }

      # Resolve a target to a full supply-VM flake attribute path (declaredRunner
      # for VMs, system.build.toplevel for the host). Delegates VM-name resolution
      # to resolve_vm_name, so pentest engagement names and every registry key
      # work here too, not just the handful of infra names once hardcoded in this
      # function separately.
      resolve_supply_flake_attr() {
          local target="$1"
          # Inside supply VM, hydrix-config is mounted read-only at /mnt/hydrix
          local supply_flake="/mnt/hydrix"

          case "$target" in
              host)
                  local host_config
                  host_config=$(detect_host_config) || return 1
                  echo "''${supply_flake}#nixosConfigurations.''${host_config}.config.system.build.toplevel"
                  ;;
              .#*|*#*)
                  # Flake path - pass through as-is
                  echo "$target"
                  ;;
              *)
                  local vm_name
                  vm_name=$(resolve_vm_name "$target")
                  echo "''${supply_flake}#nixosConfigurations.''${vm_name}.$(vm_build_attr "$vm_name")"
                  ;;
          esac
      }

      # Return 0 if building host_drv offline would require fetching any FOD or
      # substitutable upstream package (meaning microvm-supply must wake up).
      # Return 1 when every missing derivation is pure local NixOS/HM assembly
      # (no FODs, no upstream packages), so the host can build directly offline
      # without stopping nix-daemon or booting microvm-supply (~20-30s saved).
      host_drv_needs_supply() {
          local drv="$1"
          local dry_out
          dry_out=$(nix build "''${drv}^*" --offline --dry-run 2>&1) || return 0
          local missing_drvs
          missing_drvs=$(printf '%s\n' "$dry_out" | grep -oE '/nix/store/[0-9a-z]{32}-[^[:space:]]+\.drv' | sort -u || true)
          [[ -z "$missing_drvs" ]] && return 1

          ${pkgs.python3}/bin/python3 - "$missing_drvs" <<'PYEOF'
      import json, re, subprocess, sys
      drvs = [d for d in sys.argv[1].splitlines() if d.strip()]
      if not drvs:
          sys.exit(1)
      local_re = re.compile(
          r'^(nixos-system-|system-path|system-units|user-units|etc|activate|dry-activate|'
          r'pre-switch-checks|boot\.json|install-grub|initrd-|stage-1-|stage-2-|'
          r'home-manager-|hm_|user-environment|dbus-1|X-Restart-Triggers|unit-|'
          r'udev-rules|tmpfiles|hydrix-|manifest|closure-info|extra-utils|host-config|'
          r'vm-registry|grub|plymouth|hyprland|quickshell|fish|alacritty|sddm)'
      )
      p = subprocess.run(["nix", "derivation", "show"] + drvs, capture_output=True, text=True)
      if p.returncode != 0:
          sys.exit(0)
      data = json.loads(p.stdout)
      entries = data.get("derivations", data)
      for k, v in entries.items():
          env = v.get("env", {})
          if env.get("outputHash"):
              sys.exit(0)
          if env.get("allowSubstitutes") == "" or env.get("preferLocalBuild") == "1":
              continue
          name = k.split("-", 1)[1] if "-" in k else k
          if local_re.match(name):
              continue
          sys.exit(0)
      sys.exit(1)
      PYEOF
      }

      # After a host build on its own; shard supply switch applies it right away.
      host_apply_hint() {
          [[ -n "''${_switch_step:-}" ]] && return 0
          echo ""
          log "To apply:"
          echo "  rebuild"
      }

      # Supply: full workflow (start -> build all targets in VM -> stop -> host builds)
      # Accepts multiple targets - eval cache stays warm across builds in one session:
      #   shard supply build surf pentest dev
      _cmd_supply_build() {
          [[ $# -eq 0 ]] && { log_error "Usage: shard supply build <target> [target...]"; return 1; }
          local targets=("$@")

          local total_start
          total_start=$(timer_start)

          # Step 0: evaluate the host here, while host nix-daemon still runs.
          # Pure eval unless HYDRIX_BUILD_TAG is set so Nix's eval cache works.
          local host_drv=""
          if [[ " ''${targets[*]} " == *" host "* ]] && ! is_running "$SUPPLY_NAME"; then
              local eval_offline=() eval_impure=() eval_start
              host_is_isolated && eval_offline=(--offline)
              [[ -n "''${HYDRIX_BUILD_TAG:-}" ]] && eval_impure=(--impure)
              log "Evaluating host..."
              eval_start=$(timer_start)
              if host_drv=$(nix eval --raw "''${eval_impure[@]}" "''${eval_offline[@]}" \
                      "''${FLAKE_DIR}#nixosConfigurations.$(detect_host_config).config.system.build.toplevel.drvPath") \
                  && [[ "$host_drv" =~ ^/nix/store/[0-9a-z]{32}-nixos-system-[A-Za-z0-9._+-]+\.drv$ ]]; then
                  log_time "Host evaluated in ''${BOLD}$(timer_end "$eval_start")s''${NC}"
              else
                  host_drv=""
                  log_warn "Host evaluation failed, the supply VM evaluates the flake instead"
              fi
          fi

          # Fast path: single host target with all upstream packages already cached locally.
          # Build offline directly on the host without stopping nix-daemon or booting supply.
          if [[ ''${#targets[@]} -eq 1 && "''${targets[0]}" == "host" && -n "$host_drv" ]] \
             && ! is_running "$SUPPLY_NAME" \
             && ! host_drv_needs_supply "$host_drv"; then
              log "All upstream inputs cached locally - skipping supply VM"
              local host_start out_file
              host_start=$(timer_start)
              out_file=$(mktemp)
              nix build "''${host_drv}^*" --offline --no-link --print-out-paths \
                  --log-format internal-json -v 2>&1 > "$out_file" | nom --json
              if [[ ''${PIPESTATUS[0]} -eq 0 ]]; then
                  HOST_TOPLEVEL=$(head -n 1 "$out_file")
                  rm -f "$out_file"
                  log_time "Host build (offline local): ''${BOLD}$(timer_end "$host_start")s''${NC}"
                  if [[ -n "$HOST_TOPLEVEL" ]] && nix-store --check-validity "$HOST_TOPLEVEL" 2>/dev/null; then
                      log_success "Host toplevel: ''${HOST_TOPLEVEL}"
                      return 0
                  fi
              else
                  rm -f "$out_file"
                  log_warn "Local offline build needed remote inputs - falling back to supply VM"
              fi
          fi

          # Step 1: Start supply if not running
          if ! is_running "$SUPPLY_NAME"; then
              log_detail "Starting supply..."
              cmd_start "$SUPPLY_NAME" || return 1
          else
              # Running can still mean booting (started elsewhere, or restarted by systemd)
              log_detail "Supply already running"
              if ! wait_for_supply 120; then
                  log_error "Timeout waiting for supply"
                  log "Check logs with: shard logs ''${SUPPLY_NAME}"
                  return 1
              fi
          fi

          # Step 2: Build all targets in one supply session
          # Eval cache is warm after the first build - subsequent targets skip the 2+ min eval
          local failed_targets=() host_local=false
          HOST_TOPLEVEL=""
          for target in "''${targets[@]}"; do
              local flake_target request
              flake_target=$(resolve_supply_flake_attr "$target")
              request="BUILD $flake_target"
              # Within shard -b the VM's header is already out (build_t0 is cmd_build's)
              if [[ -n "''${build_t0:-}" || -n "''${_switch_step:-}" ]]; then
                  log_detail "Building ''${target} in ''${SUPPLY_NAME}..."
              else
                  step "Building ''${target}"
              fi

              # The host toplevel carries rebuild's build time and tag (GRUB entries): when the
              # supply evaluates it, it gets them on the ENV line (microvm-supply.nix), so its
              # toplevel is final either way. Every request carries the line, empty when there
              # is nothing to pass, so the supply VM never waits for it.
              local env_line="ENV"
              if [[ "$target" == "host" && -n "$host_drv" ]]; then
                  # Evaluated above, with the time and tag already in it. The supply VM only
                  # fetches what the build needs (FETCHDRV); the host builds it in step 4, after
                  # the supply VM stops: its sandbox setup is several times faster than the
                  # supply's over virtiofs (hydrix-config investigations/builder-drv-overhead).
                  if supply_send_build "$SUPPLY_CID" "FETCHDRV ''${host_drv}"; then
                      host_local=true
                      continue
                  fi
                  # A supply VM without FETCHDRV, or a failed fetch: it builds everything instead.
                  log_warn "Fetching for the host failed, the supply VM builds the host instead"
                  request="BUILD ''${host_drv}^*"
              elif [[ "$target" == "host" ]]; then
                  [[ -n "''${HYDRIX_BUILD_TAG:-}" ]] && env_line+=" tag=''${HYDRIX_BUILD_TAG}"
              fi
              request+=$'\n'"$env_line"

              if ! supply_send_build "$SUPPLY_CID" "$request"; then
                  log_error "Build failed: ''${BOLD}''${target}''${NC}"
                  failed_targets+=("$target")
              elif [[ "$target" == "host" ]]; then
                  # Supply output is untrusted: take only a plain toplevel path from it.
                  HOST_TOPLEVEL=$(grep -m 1 -oE '^DONE /nix/store/[0-9a-z]{32}-nixos-system-[A-Za-z0-9._+-]+$' \
                      "$SUPPLY_LAST_LOG" | cut -d' ' -f2)
              fi
          done

          # Step 3: Stop supply (restores host nix-daemon and read-only store)
          log_detail "Stopping supply..."
          cmd_stop "$SUPPLY_NAME" || return 1

          # Step 4: Host-side registration for each successful target
          # Store is already populated - these complete in seconds
          log_detail "Registering builds on host..."
          local host_failed=false
          for target in "''${targets[@]}"; do
              # Skip targets that failed in supply
              local skip=false
              for f in "''${failed_targets[@]}"; do [[ "$f" == "$target" ]] && skip=true && break; done
              $skip && continue

              if [[ "$target" == "host" ]]; then
                  log "Host config..."
                  local host_start
                  host_start=$(timer_start)
                  if $host_local; then
                      # The supply VM fetched everything this needs: build it here, offline when
                      # isolated so a path it missed fails immediately.
                      log "Building host..."
                      local out_file offline=() build_log
                      local state="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix"
                      out_file=$(mktemp)
                      mkdir -p "$state/builds"
                      build_log=$(mktemp --suffix=.log "$state/builds/build-$(date +%Y%m%d-%H%M%S)-XXXXXX")
                      host_is_isolated && offline=(--offline)
                      nix build "''${host_drv}^*" "''${offline[@]}" --no-link --print-out-paths \
                          --log-format internal-json -v 2>&1 > "$out_file" | tee -p "$build_log" | nom --json
                      if [[ ''${PIPESTATUS[0]} -ne 0 ]]; then
                          rm -f "$out_file"
                          log_error "Host build failed"
                          build_failure_hint "$build_log" host
                          log "Full build output: ''${build_log} (replay: nom --json < ''${build_log})"
                          host_failed=true
                          continue
                      fi
                      rm -f "$build_log"
                      HOST_TOPLEVEL=$(head -n 1 "$out_file")
                      rm -f "$out_file"
                      log_time "Host build: ''${BOLD}$(timer_end "$host_start")s''${NC}"
                  fi
                  if [[ -n "$HOST_TOPLEVEL" ]] && nix-store --check-validity "$HOST_TOPLEVEL" 2>/dev/null; then
                      log_success "Host toplevel: ''${HOST_TOPLEVEL}"
                      host_apply_hint
                      continue
                  fi
                  HOST_TOPLEVEL=""
                  local offline=() impure=()
                  host_is_isolated && offline=(--offline)
                  [[ -n "''${HYDRIX_BUILD_TAG:-}" ]] && impure=(--impure)
                  if sudo --preserve-env=HYDRIX_BUILD_TAG nixos-rebuild build --flake "''${FLAKE_DIR}#$(detect_host_config)" "''${impure[@]}" "''${offline[@]}"; then
                      log_time "Host build: ''${BOLD}$(timer_end "$host_start")s''${NC}"
                  else
                      log_error "Host build failed"
                      host_failed=true
                      continue
                  fi
                  host_apply_hint
              else
                  local vm_name
                  vm_name=$(resolve_vm_name "$target")
                  if [[ -n "$vm_name" ]]; then
                      _HYDRIX_SUPPLY_FLOW=1 build_t0="''${build_t0:-$total_start}" cmd_build "$vm_name" || { log_error "Host registration failed: ''${target}"; host_failed=true; }
                  else
                      local flake_target_check
                      flake_target_check=$(resolve_supply_flake_attr "$target")
                      if nix path-info "$flake_target_check" &>/dev/null; then
                          log_success "Path verified: ''${target}"
                      else
                          log_error "Built path not found on host: ''${target}"
                          host_failed=true
                      fi
                  fi
              fi
          done

          local total_time
          total_time=$(timer_end "$total_start")

          if [[ ''${#failed_targets[@]} -gt 0 ]] || $host_failed; then
              echo ""
              log_error "Completed with errors in ''${BOLD}''${total_time}s''${NC}"
              [[ ''${#failed_targets[@]} -gt 0 ]] && log_error "Supply failures: ''${failed_targets[*]}"
              return 1
          fi

          # Within shard -b, cmd_build closes with its own summary
          [[ -n "''${build_t0:-}" ]] && return 0
          local count=''${#targets[@]}
          local label
          [[ $count -gt 1 ]] && label="''${count} targets: ''${targets[*]}" || label="''${targets[0]}"
          echo ""
          log_success "Build complete: ''${BOLD}''${label}''${NC} in ''${BOLD}''${total_time}s''${NC}"
      }

      # Supply: fetch a target's sources and dependencies into the host store (the supply VM
      # builds it, the host does not). Stops the supply VM again if this started it: while it
      # runs the host nix-daemon is down, so nothing on the host can evaluate. For several
      # fetches in a row, shard supply start first; a supply VM already running stays up.
      _cmd_supply_fetch() {
          local target="$1" started=0 rc=0
          [[ -z "$target" ]] && { log_error "Usage: shard supply fetch <target|/nix/store/...drv>"; return 1; }

          # A derivation the host evaluated (hydrix font try): the supply VM fetches its
          # substitutes and sources only (FETCHDRV), the host builds the rest.
          local flake_target request
          if [[ "$target" =~ ^/nix/store/[0-9a-z]{32}-[A-Za-z0-9+._?=-]+\.drv$ ]]; then
              request="FETCHDRV $target"
              log "Target: ''${BOLD}''${target}''${NC}"
          else
              flake_target=$(resolve_supply_flake_attr "$target")
              request="BUILD $flake_target"
              log "Target: ''${BOLD}''${target}''${NC} → ''${flake_target}"
          fi

          if ! is_running "$SUPPLY_NAME"; then
              log "Starting supply..."
              cmd_start "$SUPPLY_NAME" || return 1
              started=1
          else
              log "Supply already running"
          fi

          log "Fetching in supply VM..."
          supply_send_build "$SUPPLY_CID" "$request" || rc=1

          echo ""
          if [[ $started -eq 1 ]]; then
              cmd_stop "$SUPPLY_NAME" || true
          else
              log "Supply still running (it was before this fetch): shard supply stop when done"
          fi
          if [[ $rc -ne 0 ]]; then
              log_error "Fetch failed"
              return 1
          fi
          log_success "Fetch complete: ''${target}"
      }

      # Supply: update flake inputs without host network (isolated host). The supply VM locks the
      # flake anew, puts the lock file in the store it shares with the host and sends its
      # path; the host checks it and writes flake.lock. The fetched sources are already in the
      # host store, so the next evaluation works offline. Usage: supply update
      # [--output-lock-file <file>] [input ...]; with --output-lock-file the lock goes to <file>
      # and flake.lock stays as it is (`hydrix update` previews it).
      _cmd_supply_update() {
          local started=0 rc=0 lock n changes out=""
          if [[ "''${1:-}" == --output-lock-file ]]; then
              out="''${2:?--output-lock-file needs a path}"
              shift 2
          fi
          for n in "$@"; do
              [[ "$n" =~ ^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$ ]] || { log_error "Not an input name: $n"; return 1; }
          done
          local unchanged=0
          if is_running "$SUPPLY_NAME"; then
              log "Supply already running"
          else
              cmd_start "$SUPPLY_NAME" || return 1
              started=1
          fi
          if ! wait_for_supply 90 "$SUPPLY_CID"; then
              log_error "Timeout waiting for ''${SUPPLY_NAME}"
              rc=1
          else
              log "Updating ''${BOLD}''${*:-every input}''${NC} in ''${SUPPLY_NAME}..."
              supply_send_build "$SUPPLY_CID" "UPDATE $*" || rc=1
              lock=$(grep -m1 '^LOCK ' "$SUPPLY_LAST_LOG" | cut -d' ' -f2 || true)
              grep -q '^UNCHANGED' "$SUPPLY_LAST_LOG" && unchanged=1
          fi
          [[ $started -eq 1 ]] && { cmd_stop "$SUPPLY_NAME" || rc=1; }
          [[ $rc -eq 0 ]] || { log_error "Flake update failed; flake.lock unchanged"; return 1; }

          if [[ -z "$lock" ]]; then
              if [[ $unchanged -eq 1 ]]; then
                  log "flake.lock is already up to date"
                  [[ -n "$out" ]] && { install -m 644 "''${FLAKE_DIR}/flake.lock" "$out"; return 0; }
                  root_flake_inputs
                  return 0
              fi
              log_error "The supply VM sent no lock file"
              return 1
          fi
          # Untrusted reply: a store path of the expected name, holding a flake lock
          if [[ ! "$lock" =~ ^/nix/store/[0-9a-z]{32}-flake\.lock$ || ! -f "$lock" || -L "$lock" ]]; then
              log_error "The supply VM sent no usable lock file path"
              return 1
          fi
          if ! jq -e '(.version == 7) and (.root | type == "string") and (.nodes | type == "object")
                      and (.nodes[.root] | type == "object")' "$lock" >/dev/null 2>&1; then
              log_error "The supply VM's lock file is not a flake lock; flake.lock unchanged"
              return 1
          fi
          if [[ -n "$out" ]]; then
              install -m 644 "$lock" "$out"
              return 0
          fi
          if cmp -s "$lock" "''${FLAKE_DIR}/flake.lock"; then
              log "flake.lock is already up to date"
              # Pinned sources may have been fetched all the same: root them now.
              root_flake_inputs
              return 0
          fi
          changes=$(jq -r --slurpfile prev "''${FLAKE_DIR}/flake.lock" '
              ($prev[0].nodes // {}) as $o
              | .nodes | to_entries[] | select(.value.locked != null)
              | select(($o[.key].locked // null) != .value.locked)
              | "  \(.key): \(($o[.key].locked.rev // $o[.key].locked.narHash // "new")[0:12])"
                + " -> \((.value.locked.rev // .value.locked.narHash // "?")[0:12])"' "$lock" 2>/dev/null \
              | LC_ALL=C tr -d '\000-\010\013-\037\177' || true)
          install -m 644 "$lock" "''${FLAKE_DIR}/flake.lock"
          log_success "flake.lock updated"
          root_flake_inputs
          [[ -n "$changes" ]] && printf '%s\n' "$changes"
          return 0
      }

      # Supply: start alias
      cmd_supply_start() {
          cmd_start "$SUPPLY_NAME"
      }

      # Supply: stop alias
      cmd_supply_stop() {
          if supply_lock_busy; then
              log_error "''${SUPPLY_NAME} is in use by ''${BOLD}$(supply_lock_owner)''${NC}; it stops itself when that ends"
              return 1
          fi
          cmd_stop "$SUPPLY_NAME"
      }

      # Supply: switch (build + apply host configuration)
      # Usage: shard supply switch [custom-specialisation]
      cmd_supply_switch() {
          local target_spec="''${1:-}"

          local total_start
          total_start=$(timer_start)

          # Step 1: Build via supply workflow (or local cache fast path)
          step "Building host configuration"
          local _switch_step=1
          if ! cmd_supply_build host; then
              log_error "Build failed, not switching"
              return 1
          fi

          # Step 2: Switch to the built host configuration
          step "Activating configuration"
          local host_config
          host_config=$(detect_host_config)
          local impure_flag=""
          [[ -n "''${HYDRIX_BUILD_TAG:-}" ]] && impure_flag=" --impure"
          local switch_cmd="sudo --preserve-env=HYDRIX_BUILD_TAG nixos-rebuild switch --flake ''${FLAKE_DIR}#''${host_config}''${impure_flag}"
          [[ -n "$HOST_TOPLEVEL" ]] && switch_cmd="sudo nixos-rebuild switch --no-reexec --store-path ''${HOST_TOPLEVEL}"
          if [[ -n "$target_spec" ]]; then
              switch_cmd="$switch_cmd --specialisation ''${target_spec}"
          fi

          log "Running: ''${DIM}''${switch_cmd}''${NC}"
          local switch_rc=0
          eval "$switch_cmd" 2>&1 | filter_activation || switch_rc=$?
          if [[ $switch_rc -eq 0 ]]; then
              restore_network
              local total_time
              total_time=$(timer_end "$total_start")
              log_success "Switch complete in ''${BOLD}''${total_time}s''${NC}"
          else
              log_error "Switch failed"
              log "System is unchanged - previous configuration still active"
              return 1
          fi
      }

      # Supply: shell (console) alias
      cmd_supply_shell() {
          cmd_console "$SUPPLY_NAME"
      }

      # Supply: help
      cmd_supply_help() {
          cat <<EOF | ${help}
      Usage: shard supply <command> [target]

      Streamlined builds for an isolated host: the supply VM fetches and builds, the host store
      gets the results.

      Commands:
        build <target>...    full workflow: start, build in the VM, stop, build on the host
        switch [spec]        build and apply the host config (optional specialisation)
        fetch <target>       prefetch deps in the supply VM (no stop, no host build); a
                             /nix/store/...drv: its substitutes and sources only
        update [input...]    update flake inputs through the supply VM (no host network
                             needed); writes flake.lock after checking it
            --output-lock-file <file>  write <file> instead
        start                start the supply VM (stops the host nix-daemon)
        stop                 stop the supply VM (restarts the host nix-daemon)
        status               supply and nix-daemon status
        shell                attach to the supply VM console

      Targets:
        surf, pentest, dev, comms, tor, router, gate, supply
                             microvm-<name>
        host                 the host system (nixos-rebuild)
        micro*               a microVM name as is
        .#path               a raw flake path, passed through

      Examples:
        shard supply build surf pentest dev
                             several VMs in one session (eval cache warm after the first)
        shard supply build host
                             the host config
        shard supply switch
                             build and apply the host config (skips the supply VM when
                             everything is cached)
        shard supply fetch pentest
                             prefetch only; then shard supply stop
      EOF
      }

      # Supply: dispatcher
      cmd_supply() {
          local subcmd="''${1:-help}"
          shift 2>/dev/null || true

          case "$subcmd" in
              build)   cmd_supply_build "$@" ;;
              switch)  cmd_supply_switch "$@" ;;
              fetch)   cmd_supply_fetch "$@" ;;
              update)  cmd_supply_update "$@" ;;
              start)   cmd_supply_start ;;
              stop)    cmd_supply_stop ;;
              status)  cmd_supply_status ;;
              shell)   cmd_supply_shell ;;
              help|-h|--help)  cmd_supply_help ;;
              *)
                  log_error "Unknown supply command: $subcmd"
                  cmd_supply_help
                  return 1
                  ;;
          esac
      }

      # ===== Task Slot Engagements =====
      # Task slots are generic VMs generated from hydrix-config's tasks/default.nix
      # (vm-registry entries carrying a taskSlot), each on its own isolated bridge.
      # An engagement is a name bound to a slot at runtime: no rebuild per
      # engagement, and the binding lives outside the flake so engagement names
      # never reach git or the nix store. Ending an engagement moves its home
      # volume out of the slot into the archive, so the slot is empty for the next
      # engagement and the data can later be resumed into any free slot.

      ENGAGEMENTS_FILE="/home/''${SUDO_USER:-$USER}/.local/share/hydrix/engagements.json"
      readonly ENGAGEMENTS_FILE
      # Same filesystem as the slot volumes, so end/resume is a rename, not a copy.
      # Dot-prefixed so VM directory globs (shard gc) never see it.
      readonly ENGAGEMENT_ARCHIVE="/var/lib/microvms/.engagements"

      # One "task1<TAB>vmName" line per slot, in CID order
      task_slots() {
          [[ -f "$VM_REGISTRY" ]] || return 0
          jq -r '[.[] | select(.taskSlot != null)] | sort_by(.cid)[] | "\(.taskSlot)\t\(.vmName)"' "$VM_REGISTRY" 2>/dev/null
      }

      # Slot name (task1) -> vmName, empty if there is no such slot
      task_slot_vm() {
          [[ -f "$VM_REGISTRY" ]] || return 0
          jq -r --arg s "$1" '[.[] | select(.taskSlot == $s) | .vmName][0] // empty' "$VM_REGISTRY" 2>/dev/null
      }

      # vmName -> the slot's base profile registry key (e.g. "pentest"), empty for non-slot VMs
      task_slot_profile() {
          [[ -f "$VM_REGISTRY" ]] || return 0
          jq -r --arg v "$1" \
              'to_entries[] | . as $e | select(.value.vmName == $v and .value.taskSlot != null) | .key | rtrimstr("-" + $e.value.taskSlot)' \
              "$VM_REGISTRY" 2>/dev/null | head -1
      }

      engagements_read() {
          if [[ -f "$ENGAGEMENTS_FILE" ]]; then
              cat "$ENGAGEMENTS_FILE"
          else
              echo '{"slots": {}, "archived": {}}'
          fi
      }

      # Replace the engagements file with stdin, written 0600 and atomically
      engagements_write() {
          local new
          new=$(cat)
          [[ -n "$new" ]] || return 1
          mkdir -p "$(dirname "$ENGAGEMENTS_FILE")"
          (umask 077 && printf '%s\n' "$new" > "$ENGAGEMENTS_FILE.tmp") && mv "$ENGAGEMENTS_FILE.tmp" "$ENGAGEMENTS_FILE"
      }

      engagement_of_slot() {
          engagements_read | jq -r --arg v "$1" '.slots[$v] // empty'
      }

      engagement_slot() {
          engagements_read | jq -r --arg n "$1" '(.slots // {}) | to_entries[] | select(.value == $n) | .key' | head -1
      }

      engagement_archived() {
          engagements_read | jq -e --arg n "$1" '(.archived // {}) | has($n)' >/dev/null
      }

      engagement_name_valid() {
          [[ "$1" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]
      }

      # The label a VM's windows get (window title, clipboard group, notifications):
      # <profile>-<engagement> for a bound task slot, else its registry key. Same rule as
      # hydrix-vm-label, which waypipe-connect uses.
      vm_label() {
          local vm="$1" key="" slot="" eng cand
          [[ -f "$VM_REGISTRY" ]] || { echo "$vm"; return; }
          IFS=$'\t' read -r key slot < <(jq -r --arg v "$vm" \
              '[to_entries[] | select(.value.vmName == $v)][0] // empty | "\(.key)\t\(.value.taskSlot // "")"' \
              "$VM_REGISTRY" 2>/dev/null) || true
          [[ -n "$key" ]] || { echo "$vm"; return; }
          if [[ -n "$slot" ]]; then
              eng=$(engagement_of_slot "$vm")
              if engagement_name_valid "$eng"; then
                  cand="''${key%-"$slot"}-$eng"
                  if ! jq -e --arg k "$cand" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
                      key="$cand"
                  fi
              fi
          fi
          echo "$key"
      }

      # shard -b/-s/-R on a stopped, unbound task slot at a terminal: ask for an engagement
      # name and bind it as shard pentest taskN <name> would. Empty leaves the slot unbound.
      # A slot that already holds an unbound volume (built or started while unbound) gives
      # that volume to the name, as --adopt would. Asks once per slot and run, never without
      # a terminal. Fails when binding is refused, so the command stops there.
      ENGAGEMENT_ASKED=" "
      engagement_prompt() {
          local vm="$1" slot name what adopt_flag=()
          [[ -t 0 && -t 2 && -f "$VM_REGISTRY" ]] || return 0
          [[ "$ENGAGEMENT_ASKED" == *" $vm "* ]] && return 0
          slot=$(jq -r --arg v "$vm" '[.[] | select(.vmName == $v) | .taskSlot // empty][0] // empty' "$VM_REGISTRY" 2>/dev/null)
          [[ -n "$slot" ]] || return 0
          [[ -z "$(engagement_of_slot "$vm")" ]] || return 0
          is_running "$vm" && return 0
          ENGAGEMENT_ASKED+="$vm "
          what="Engagement name for $slot"
          if [[ -n "$(slot_volumes "/var/lib/microvms/$vm")" ]]; then
              adopt_flag=(--adopt)
              what="$what, keeps its unbound home volume"
          fi
          while true; do
              read -r -p "$what (empty: leave unbound): " name || return 0
              [[ -n "$name" ]] || return 0
              if engagement_name_valid "$name"; then break; fi
              log_error "Engagement names use lowercase letters, digits, - and _ (max 32 chars)"
          done
          ENGAGEMENT_BIND_QUIET=1 cmd_pentest_start "$slot" "$name" "''${adopt_flag[@]}"
      }

      # Home volume files present in a slot directory
      slot_volumes() {
          local f
          for f in "$1/home.qcow2" "$1/home.luks"; do
              if [[ -f "$f" ]]; then echo "$f"; fi
          done
      }

      pentest_print_table() {
          printf "''${BOLD}%-7s %-20s %-28s %-8s %-10s''${NC}\n" "SLOT" "ENGAGEMENT" "LABEL" "RUNNING" "VOLUME"
          local key vm
          while IFS=$'\t' read -r key vm; do
              local eng label="-" running_str="-" vol_size="-" f
              eng=$(engagement_of_slot "$vm")
              [[ -n "$eng" ]] && label=$(vm_label "$vm")
              is_running "$vm" && running_str="yes"
              running_str=$(printf '%-8s' "$running_str")
              [[ "$running_str" == yes* ]] && running_str="''${GREEN}$running_str''${NC}"
              f=$(slot_volumes "/var/lib/microvms/$vm" | head -1)
              if [[ -n "$f" ]]; then
                  vol_size=$(du -sh "$f" 2>/dev/null | cut -f1)
                  [[ -z "$eng" ]] && vol_size="$vol_size (unbound)"
              fi
              printf "%-7s %-20s %-28s %s %-10s\n" "$key" "''${eng:--}" "$label" "$running_str" "$vol_size"
          done < <(task_slots)

          local archived
          archived=$(engagements_read | jq -r '(.archived // {}) | to_entries[] | "\(.key)\t\(.value)"')
          if [[ -n "$archived" ]]; then
              echo ""
              echo -e "''${BOLD}ARCHIVED''${NC}"
              local name ended
              while IFS=$'\t' read -r name ended; do
                  printf "  %-20s ''${DIM}ended %s''${NC}\n" "$name" "$ended"
              done <<< "$archived"
          fi
      }

      # shard pentest [taskN] <name> [--adopt]
      # shard pentest start <name> [--slot N] [--adopt]
      cmd_pentest_start() {
          local slot_key="" name="" adopt=0
          while [[ $# -gt 0 ]]; do
              case "$1" in
                  --slot)
                      [[ $# -lt 2 ]] && { log_error "--slot needs a slot number"; return 1; }
                      slot_key="task$2"
                      shift 2
                      ;;
                  --adopt) adopt=1; shift ;;
                  task[0-9]*) slot_key="$1"; shift ;;
                  -*) log_error "Unknown option: $1"; return 1 ;;
                  *)
                      [[ -n "$name" ]] && { log_error "Unexpected argument: $1"; return 1; }
                      name="$1"
                      shift
                      ;;
              esac
          done

          if [[ -z "$name" ]]; then
              log_error "Usage: shard pentest [taskN] <name>"
              return 1
          fi
          if ! engagement_name_valid "$name"; then
              log_error "Engagement names use lowercase letters, digits, - and _ (max 32 chars)"
              return 1
          fi
          case "$name" in
              list|ls|start|end|purge|help|task[0-9]*|micro*|router*|supply|git|transfer|vault|host)
                  log_error "$name is a reserved word, pick another engagement name"
                  return 1
                  ;;
          esac
          if [[ -f "$VM_REGISTRY" ]] && jq -e --arg k "$name" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
              log_error "$name is already a VM name, pick another engagement name"
              return 1
          fi

          local existing
          existing=$(engagement_slot "$name")
          if [[ -n "$existing" ]]; then
              log_error "Engagement $name is already active in $existing"
              return 1
          fi

          local slot=""
          if [[ -n "$slot_key" ]]; then
              slot=$(task_slot_vm "$slot_key")
              if [[ -z "$slot" ]]; then
                  log_error "No task slot named $slot_key"
                  pentest_print_table
                  return 1
              fi
              local occupant
              occupant=$(engagement_of_slot "$slot")
              if [[ -n "$occupant" ]]; then
                  log_error "$slot_key is in use by $occupant (free it with: shard pentest end $occupant)"
                  return 1
              fi
          else
              local key vm
              while IFS=$'\t' read -r key vm; do
                  if [[ -z "$(engagement_of_slot "$vm")" ]]; then
                      slot="$vm"
                      slot_key="$key"
                      break
                  fi
              done < <(task_slots)
              if [[ -z "$slot" ]]; then
                  log_error "No free task slot"
                  pentest_print_table
                  return 1
              fi
          fi

          if is_running "$slot"; then
              log_error "$slot_key is running without an engagement, stop it first: shard -S $slot_key"
              return 1
          fi

          local vm_dir="/var/lib/microvms/$slot" leftover
          leftover=$(slot_volumes "$vm_dir")
          if [[ -n "$leftover" ]]; then
              if engagement_archived "$name"; then
                  log_error "Can't resume $name into $slot_key: the slot still holds an unbound volume"
                  log "Pick another slot, or delete it first: shard -p $slot_key"
                  return 1
              fi
              if [[ "$adopt" -eq 0 ]]; then
                  log_error "$slot_key holds a home volume that isn't bound to any engagement:"
                  local f
                  while IFS= read -r f; do echo "     $f" >&2; done <<< "$leftover"
                  log "Keep it as $name: shard pentest $slot_key $name --adopt"
                  log "Delete it:        shard -p $slot_key"
                  return 1
              fi
              log_warn "Adopting the existing volume in $slot_key as $name"
          fi

          if engagement_archived "$name"; then
              log "Resuming archived engagement ''${BOLD}$name''${NC} into $slot_key..."
              sudo mkdir -p "$vm_dir"
              sudo find "$ENGAGEMENT_ARCHIVE/$name" -maxdepth 1 -name 'home.*' -exec mv -t "$vm_dir" {} +
              sudo rmdir "$ENGAGEMENT_ARCHIVE/$name"
              engagements_read | jq --arg n "$name" 'del(.archived[$n])' | engagements_write
          fi

          engagements_read | jq --arg v "$slot" --arg n "$name" '.slots[$v] = $n' | engagements_write
          log_success "Engagement ''${BOLD}$name''${NC} bound to $slot_key (windows show [$(vm_label "$slot")])"
          [[ -n "''${ENGAGEMENT_BIND_QUIET:-}" ]] && return 0
          echo ""
          echo -e "  ''${DIM}Build:''${NC}  shard -b $name"
          echo -e "  ''${DIM}Start:''${NC}  shard -s $name"
          echo -e "  ''${DIM}Finish:''${NC} shard pentest end $name"
      }

      cmd_pentest_list() {
          pentest_print_table
      }

      # shard pentest end <name>: free the slot, archive the engagement's volume
      cmd_pentest_end() {
          local name="''${1:-}"
          [[ -z "$name" ]] && { log_error "Usage: shard pentest end <name>"; return 1; }

          local slot
          slot=$(engagement_slot "$name")
          if [[ -z "$slot" ]]; then
              log_error "No active engagement named $name"
              echo ""
              pentest_print_table
              return 1
          fi

          if is_running "$slot"; then
              log "Stopping $slot..."
              cmd_stop "$slot"
          fi

          local vols
          vols=$(slot_volumes "/var/lib/microvms/$slot")
          if [[ -n "$vols" ]]; then
              local dest="$ENGAGEMENT_ARCHIVE/$name"
              if sudo test -e "$dest"; then
                  log_error "$dest already exists, refusing to overwrite it"
                  return 1
              fi
              sudo install -d -m 700 "$ENGAGEMENT_ARCHIVE" "$dest"
              xargs sudo mv -t "$dest" <<< "$vols"
              engagements_read | jq --arg n "$name" --arg d "$(date +%F)" '.archived[$n] = $d' | engagements_write
              log "Home volume archived at $dest"
          fi

          engagements_read | jq --arg v "$slot" 'del(.slots[$v])' | engagements_write
          log_success "Engagement ''${BOLD}$name''${NC} ended, its slot is free"
          if [[ -n "$vols" ]]; then
              echo ""
              echo -e "  ''${DIM}Resume later:''${NC} shard pentest $name"
              echo -e "  ''${DIM}Delete data:''${NC}  shard pentest purge $name"
          fi
      }

      # shard pentest purge <name> [-f]: delete an engagement's data, active or archived
      cmd_pentest_purge() {
          local name="" force=0 arg
          for arg in "$@"; do
              case "$arg" in
                  -f|--force) force=1 ;;
                  *) name="$arg" ;;
              esac
          done
          if [[ -z "$name" ]] || ! engagement_name_valid "$name"; then
              log_error "Usage: shard pentest purge <name> [-f|--force]"
              return 1
          fi

          local slot purge_paths=""
          slot=$(engagement_slot "$name")
          if [[ -n "$slot" ]]; then
              if is_running "$slot"; then
                  log "Stopping $slot..."
                  cmd_stop "$slot"
              fi
              purge_paths=$(slot_volumes "/var/lib/microvms/$slot")
          elif engagement_archived "$name"; then
              purge_paths="$ENGAGEMENT_ARCHIVE/$name"
          else
              log_error "No engagement named $name"
              echo ""
              pentest_print_table
              return 1
          fi

          echo -e "''${YELLOW}This deletes all data for engagement ''${BOLD}$name''${NC}''${YELLOW}:''${NC}"
          if [[ -n "$purge_paths" ]]; then
              xargs sudo du -sh <<< "$purge_paths" 2>/dev/null | sed 's/^/  /' || true
          else
              echo "  (no volume, only the binding)"
          fi
          echo ""
          if [[ "$force" -eq 0 ]]; then
              echo -e "''${RED}This cannot be undone.''${NC}"
              read -rp "Type 'yes' to confirm: " confirm
              [[ "$confirm" != "yes" ]] && { log "Aborted"; return 1; }
          fi

          if [[ -n "$slot" ]]; then
              [[ -n "$purge_paths" ]] && xargs sudo rm -f -- <<< "$purge_paths"
              engagements_read | jq --arg v "$slot" 'del(.slots[$v])' | engagements_write
          else
              sudo rm -rf -- "$ENGAGEMENT_ARCHIVE/$name"
              engagements_read | jq --arg n "$name" 'del(.archived[$n])' | engagements_write
          fi
          log_success "Engagement ''${BOLD}$name''${NC} purged"
      }

      cmd_pentest_help() {
          cat <<EOF | ${help}
      Usage: shard pentest <command>

      Binds engagements to task slots. Once bound, the engagement name works everywhere a VM
      name does: shard -b google, shard -s google, shard -a google firefox.

      Commands:
        task<N> <name>          bind <name> to slot N
        <name>                  bind <name> to the first free slot
        start <name> [--slot N]
                                the same, long form
            --adopt             bind a slot's existing unbound volume to the new engagement
                                instead of refusing (volumes from before bindings existed)
        end <name>              free the slot, archive the engagement's volume
        purge <name> [-f]       delete an engagement's data (active or archived)
        list                    slots, bindings, archived engagements
        lan [status]            each VM network's access to the router uplink's LAN
        lan enable|disable <vm>
                                give or take that access
        lan forward add|remove <port> <vm>
                                forward an uplink TCP port to a VM

      Workflow:
        shard pentest task1 google  bind
        shard -b google             build (sets up the encrypted volume the first time)
        shard -s google             start
        shard pentest end google    stop, archive the data, free task1
        shard pentest task2 google  resume the archived data in any free slot
        shard pentest purge google  delete it for good

      Notes:
        - Slots come from tasks/default.nix in hydrix-config; each has its own bridge and
          subnet, isolated from every other VM network by the router
        - Binding and ending never rebuild; bindings are stored in $ENGAGEMENTS_FILE,
          archived volumes in $ENGAGEMENT_ARCHIVE
        - Backups: shard backup create/restore <engagement> <name>, restorable only while
          the same engagement is bound to the slot
      EOF
      }

      # shard pentest dispatcher: anything that isn't a subcommand is a bind
      cmd_pentest() {
          case "''${1:-help}" in
              list|ls) cmd_pentest_list ;;
              lan) shift; cmd_pentest_lan "$@" ;;
              end) shift; cmd_pentest_end "$@" ;;
              purge) shift; cmd_pentest_purge "$@" ;;
              start) shift; cmd_pentest_start "$@" ;;
              help|-h|--help) cmd_pentest_help ;;
              *) cmd_pentest_start "$@" ;;
          esac
      }

      # ===== Router (shard router) and pentest LAN access (shard pentest lan) =====
      # The router VM's router-stats-server (vsock routerStats) routes each network through its
      # VPN tunnel or straight out (VPN, VPNSET) and manages its WiFi connections (POLL, ADD,
      # REMOVE); router-lan-control (vsock lanControl) grants networks the uplink's LAN. Every
      # reply is untrusted: control characters are dropped before anything prints it. Saving
      # networks into hydrix-config is hydrix wifi.
      ROUTER_STATS_PORT=$(load_port routerStats 14506)
      LAN_CONTROL_PORT=$(load_port lanControl 14516)
      router_cid() {
          local c
          c=$(get_cid "$ROUTER_NAME" 2>/dev/null || true)
          echo "''${c:-200}"
      }
      # router_ask PORT TIMEOUT LINE...: one request, the cleaned reply on stdout.
      router_ask() {
          local port="$1" t="$2"
          shift 2
          printf '%s\n' "$@" | socat -t"$t" -T"$t" - "VSOCK-CONNECT:$(router_cid):''${port}" 2>/dev/null \
              | LC_ALL=C tr -d '\000-\010\013-\037\177' || true
      }
      router_unreachable() {
          log_error "No answer from ''${ROUTER_NAME} (shard -s router)"
          return 1
      }

      cmd_router_status() {
          echo -e "''${BOLD}Router''${NC}"
          echo "  ''${ROUTER_NAME}: $(systemctl is-active "microvm@''${ROUTER_NAME}" 2>/dev/null || true)"
          echo "  ''${STABLE_ROUTER_NAME}: $(systemctl is-active "microvm@''${STABLE_ROUTER_NAME}" 2>/dev/null || true)"
          echo "  microvm-gate: $(systemctl is-active microvm@microvm-gate 2>/dev/null || true)"
          echo ""
          echo -e "''${BOLD}Bridges''${NC}"
          ip -br link show type bridge 2>/dev/null | awk '{printf "  %-14s %s\n", $1, $2}'
          echo ""
          echo -e "''${BOLD}Host gateway''${NC}"
          if host_is_isolated; then
              echo "  none: the host is isolated (hydrix isolate off)"
          else
              ip route show default 2>/dev/null | sed 's/^/  /'
          fi
      }

      router_vpn_nodes() {
          local nodes
          nodes=$(router_ask "$ROUTER_STATS_PORT" 5 NODES)
          jq -e 'type == "array"' <<<"$nodes" >/dev/null 2>&1 || return 0
          echo ""
          if [[ "$(jq length <<<"$nodes")" -eq 0 ]]; then
              echo -e "''${BOLD}Exit nodes''${NC}: none (add them with hydrix vpn import)"
              return 0
          fi
          echo -e "''${BOLD}Exit nodes''${NC} (up only while a network uses them)"
          jq -r '.[] | [
                  "  \(.node)",
                  (if .server == "" then "-" else .server end),
                  .endpoint,
                  (if .up then (if .handshake >= 0 then "up, handshake \(.handshake)s ago" else "up, no handshake" end) else "down" end),
                  (.networks | join(" "))
              ] | @tsv' <<<"$nodes" | column -t -s $'\t'
      }

      cmd_router_vpn_test() {
          local node="''${1:-}" resp i
          node="''${node#wg-}"
          if [[ ! "$node" =~ ^[a-z0-9][a-z0-9-]{0,11}$ ]]; then
              log_error "Usage: shard router vpn test <node>"
              return 1
          fi
          resp=$(router_ask "$ROUTER_STATS_PORT" 5 VPNTEST "start $node")
          jq -e '.ok' <<<"$resp" >/dev/null 2>&1 || { [[ -n "$resp" ]] || { router_unreachable; return 1; }; log_error "$(jq -r '.error // "the router refused"' <<<"$resp" 2>/dev/null)"; return 1; }
          log "Testing ''${BOLD}$node''${NC} on the router (nothing is routed through it)..."
          for i in $(seq 1 30); do
              sleep 1
              resp=$(router_ask "$ROUTER_STATS_PORT" 5 VPNTEST "result $node")
              jq -e '.done' <<<"$resp" >/dev/null 2>&1 && break
          done
          if ! jq -e '.done' <<<"$resp" >/dev/null 2>&1; then
              log_error "No result from the router after 30s"
              return 1
          fi
          if jq -e '.ok' <<<"$resp" >/dev/null 2>&1; then
              log_success "$node works"
          else
              log_error "$node: $(jq -r '.error' <<<"$resp")"
          fi
          jq -r '.exit // empty | "  exit address  \(.ip // "?")\n  location      \(.city // "?"), \(.country // "?")\n  Mullvad exit  \(if .mullvad_exit_ip then "yes" else "no" end)"' <<<"$resp" 2>/dev/null || true
          jq -e '.ok' <<<"$resp" >/dev/null 2>&1
      }

      cmd_router_vpn() {
          local net="''${1:-status}" action="''${2:-}" resp
          case "$net" in
              status)
                  resp=$(router_ask "$ROUTER_STATS_PORT" 5 VPN)
                  jq -e 'type == "object"' <<<"$resp" >/dev/null 2>&1 || { router_unreachable; return 1; }
                  echo -e "''${BOLD}Network routing''${NC} (wg-<node>: through an exit node; direct: the uplink; blocked)"
                  jq -r 'to_entries | sort_by(.key)[] | "  \(.key)\t\(.value)"' <<<"$resp" | column -t -s $'\t'
                  router_vpn_nodes
                  return 0
                  ;;
              test) cmd_router_vpn_test "$action"; return ;;
          esac
          if [[ ! "$net" =~ ^[a-z0-9][a-z0-9-]*$ || ! "$action" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
              log_error "Usage: shard router vpn [status | <network> <node>|on|off|direct|blocked | test <node>]"
              return 1
          fi
          resp=$(router_ask "$ROUTER_STATS_PORT" 30 VPNSET "$net $action")
          if jq -e '.ok' <<<"$resp" >/dev/null 2>&1; then
              log_success "''${net}: $(jq -r --arg n "$net" '.vpn[$n] // "?"' <<<"$resp")"
          else
              [[ -n "$resp" ]] || { router_unreachable; return 1; }
              log_error "$(jq -r '.error // "the router refused"' <<<"$resp" 2>/dev/null || echo "the router refused")"
              return 1
          fi
      }

      cmd_router_wifi() {
          local sub="''${1:-status}" resp ssid psk
          case "$sub" in
              status)
                  resp=$(router_ask "$ROUTER_STATS_PORT" 5 POLL)
                  jq -e 'type == "object"' <<<"$resp" >/dev/null 2>&1 || { router_unreachable; return 1; }
                  echo "Connected: $(jq -r '.current // "" | if . == "" then "(none)" else . end' <<<"$resp")"
                  echo "Networks the router knows:"
                  jq -r '.connections // [] | .[] | "  \(.ssid)\(if .connected == false then "  (never connected)" else "" end)"' <<<"$resp"
                  echo "Save them in hydrix-config: hydrix wifi pull"
                  ;;
              connect)
                  ssid="''${2:-}"
                  [[ -n "$ssid" ]] || { log_error "Usage: shard router wifi connect <ssid>"; return 1; }
                  if [[ -t 0 ]]; then
                      read -rsp "Password for ''${ssid} (empty for an open network): " psk
                      echo
                  else
                      IFS= read -r psk || psk=""
                  fi
                  [[ "$ssid$psk" != *$'\n'* ]] || { log_error "No newlines in an SSID or password"; return 1; }
                  log "Connecting the router to ''${BOLD}''${ssid}''${NC}..."
                  resp=$(router_ask "$ROUTER_STATS_PORT" 30 ADD "$ssid" "$psk")
                  if ! jq -e '.ok' <<<"$resp" >/dev/null 2>&1; then
                      log_error "$(jq -r '.error // "no answer from the router"' <<<"''${resp:-null}" 2>/dev/null || echo "no answer from the router")"
                      return 1
                  fi
                  if [[ "$(jq -r '.connected // true' <<<"$resp")" == true ]]; then
                      log_success "Connected to ''${ssid}"
                  else
                      log_warn "Added, not connected (out of range?)"
                  fi
                  log "Until the router restarts; to keep it: hydrix wifi pull"
                  ;;
              forget)
                  ssid="''${2:-}"
                  [[ -n "$ssid" ]] || { log_error "Usage: shard router wifi forget <ssid>"; return 1; }
                  resp=$(router_ask "$ROUTER_STATS_PORT" 10 REMOVE "$ssid")
                  jq -e '.ok' <<<"$resp" >/dev/null 2>&1 || { log_error "$(jq -r '.error // "no answer from the router"' <<<"''${resp:-null}" 2>/dev/null || echo "no answer from the router")"; return 1; }
                  log_success "The router forgot ''${ssid} (hydrix wifi remove drops it from hydrix-config too)"
                  ;;
              *) log_error "Usage: shard router wifi [status | connect <ssid> | forget <ssid>]"; return 1 ;;
          esac
      }

      cmd_router_help() {
          cat <<EOF | ${help}
      Usage: shard router <command>

      Commands:
        status                   router, gate and bridges
        vpn [status]             each network's route and the exit nodes the router has
        vpn <network> <node>     route a network through an exit node, live, fail closed
        vpn <network> on|off     back to its boot route (hydrix.router.vpn.mullvad.assign),
                                 or direct; also direct, blocked
        vpn test <node>          handshake and exit address of a node, nothing routed
                                 through it
        wifi [status]            the network the router is on, and the ones it knows
        wifi connect <ssid>      connect (asks for the password), until it restarts
        wifi forget <ssid>       drop a network from the router
        lan ...                  the same as shard pentest lan (uplink LAN access)

      Saving networks into hydrix-config (secrets/wifi.yaml) is hydrix wifi; adding exit nodes
      (secrets/exit-nodes.yaml) is hydrix vpn.
      EOF
      }

      cmd_router() {
          case "''${1:-help}" in
              status) cmd_router_status ;;
              vpn) shift; cmd_router_vpn "$@" ;;
              wifi) shift; cmd_router_wifi "$@" ;;
              lan) shift; cmd_pentest_lan "$@" ;;
              help|-h|--help) cmd_router_help ;;
              *) log_error "Unknown router command: $1"; cmd_router_help; return 1 ;;
          esac
      }

      # shard pentest lan: a VM network's access to the router uplink's LAN, and uplink port
      # forwards to a VM (the router forwards to the VM's <subnet>.<CID>).
      cmd_pentest_lan() {
          local sub="''${1:-status}" cid
          lan_cid() {
              cid=$(jq -r --arg k "$1" '.[$k].cid // empty' "$VM_REGISTRY" 2>/dev/null)
              [[ "$cid" =~ ^[0-9]+$ ]] || { log_error "No VM ''${1} in the registry"; return 1; }
          }
          lan_send() {
              local resp
              resp=$(router_ask "$LAN_CONTROL_PORT" 10 "$1")
              [[ -n "$resp" ]] || { router_unreachable; return 1; }
              printf '%s\n' "$resp"
          }
          case "$sub" in
              status) lan_send LAN_STATUS ;;
              enable|disable)
                  [[ -n "''${2:-}" ]] || { log_error "Usage: shard pentest lan $sub <vm>"; return 1; }
                  lan_cid "$2" || return 1
                  if [[ "$sub" == enable ]]; then lan_send "ENABLE_LAN $cid"; else lan_send "DISABLE_LAN $cid"; fi
                  ;;
              forward)
                  local act="''${2:-}" port="''${3:-}" vm="''${4:-}"
                  if [[ ( "$act" != add && "$act" != remove ) || ! "$port" =~ ^[0-9]+$ || -z "$vm" ]]; then
                      log_error "Usage: shard pentest lan forward add|remove <port> <vm>"
                      return 1
                  fi
                  lan_cid "$vm" || return 1
                  if [[ "$act" == add ]]; then lan_send "PORT_ADD $cid $port"; else lan_send "PORT_REMOVE $cid $port"; fi
                  ;;
              *)
                  log_error "Usage: shard pentest lan [status | enable <vm> | disable <vm> | forward add|remove <port> <vm>]"
                  return 1
                  ;;
          esac
      }

      # ===== Network Restoration =====
      # Re-attach TAPs to bridges after switch-to-configuration.
      # Never adds an IP to br-mgmt (gate owns br-mgmt egress).
      restore_network() {
          log "Restoring network..."

          for br in $(ip -o link show type bridge 2>/dev/null | awk -F'[ :]+' '{print $2}'); do
              sudo ip link set "$br" up 2>/dev/null || true
          done

          for tap in $(ip -o link show 2>/dev/null | grep -oP 'mv-[a-z0-9-]+(?=[@:])' | sort -u); do
              local bridge
              bridge=$("$LIBEXEC/microvm-tap-lookup" "$tap" 2>/dev/null || true)
              if [[ -n "''${bridge:-}" ]] && ip link show "$bridge" &>/dev/null; then
                  sudo ip link set "$tap" master "$bridge" 2>/dev/null || true
                  sudo ip link set "$tap" up 2>/dev/null || true
              fi
          done

          local host_br="br-host" host_ip="192.168.99.1" host_prefix="24"
          if [[ -f /etc/hydrix/host-config.json ]]; then
              host_br=$(jq -r '.hostBridge // "br-host"' /etc/hydrix/host-config.json 2>/dev/null)
              host_ip=$(jq -r '.hostBridgeIp // "192.168.99.1"' /etc/hydrix/host-config.json 2>/dev/null)
              host_prefix=$(jq -r '.hostPrefix // 24' /etc/hydrix/host-config.json 2>/dev/null)
          fi
          if ip link show "$host_br" &>/dev/null; then
              sudo ip addr add "''${host_ip}/''${host_prefix}" dev "$host_br" 2>/dev/null || true
          fi
      }

      # ===== Git VM Commands =====

      # Git VM: send command via vsock and display output
      git_vsock_cmd() {
          local cmd="$1"

          # Track if we started the VM so we can stop it when done
          local we_started=false
          if ! is_running "$GIT_NAME"; then
              log "Starting git VM..."
              cmd_start "$GIT_NAME" || return 1
              we_started=true
          fi

          if ! wait_for_git 60; then
              log_error "Timeout waiting for git VM to be ready"
              [[ "$we_started" == "true" ]] && cmd_stop "$GIT_NAME" 2>/dev/null || true
              return 1
          fi

          # A ready vsock port only proves the guest's own network is up - it says
          # nothing about the router this VM depends on for DNS/internet, which can
          # still be reconnecting to WiFi after a cold host boot. Retry network
          # commands instead of failing on the first attempt; CLONE/PUSH/PULL/FETCH
          # are all safe to retry. REPOS/STATUS/PING don't touch the network, so a
          # real failure there won't fix itself with time.
          local output rc=0
          # A clone of a large repo can take minutes; everything else answers in seconds.
          local total_timeout=120
          [[ "$cmd" == CLONE* ]] && total_timeout=900
          case "$cmd" in
              CLONE*|PUSH*|PULL*|FETCH*)
                  local attempt max_attempts=5 retry_delay=15
                  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
                      rc=0
                      output=$(vsock_query "$GIT_CID" "$GIT_PORT" "$cmd" 60 "$total_timeout" 2>&1) || rc=$?
                      echo "$output" | grep -q "^ERROR" && rc=1
                      [[ $rc -eq 0 ]] && break
                      # Refusals (undeclared, not empty, not shared) will not fix themselves.
                      echo "$output" | grep -q "^ERROR .*\(not found\|not empty\|not shared\|no URL\|invalid\|usage\)" && break
                      if [[ $attempt -lt $max_attempts ]]; then
                          log "Attempt $attempt/$max_attempts failed (network likely still settling) - retrying in ''${retry_delay}s..."
                          sleep "$retry_delay"
                      fi
                  done
                  ;;
              *)
                  output=$(vsock_query "$GIT_CID" "$GIT_PORT" "$cmd" 60 120 2>&1) || rc=$?
                  echo "$output" | grep -q "^ERROR" && rc=1
                  ;;
          esac

          while IFS= read -r line; do
              case "$line" in
                  OK*)
                      log "$line"
                      ;;
                  DONE*)
                      log_success "$line"
                      ;;
                  ERROR*)
                      log_error "$line"
                      ;;
                  *)
                      [[ -n "$line" ]] && echo "  $line"
                      ;;
              esac
          done <<< "$output"

          if [[ "$we_started" == "true" ]]; then
              log "Stopping git VM..."
              cmd_stop "$GIT_NAME" 2>/dev/null || true
          fi

          return $rc
      }

      cmd_git_clone() {
          local repo="''${1:-}"
          [[ -z "$repo" ]] && { log_error "Usage: shard git clone <repo>"; return 1; }
          git_vsock_cmd "CLONE $repo"
      }

      cmd_git_push() {
          if [[ "''${1:-}" == "--force" || "''${1:-}" == "-f" ]]; then
              shift
              cmd_git_push_force "$@"
              return
          fi
          local repo="''${1:-}"
          local branch="''${2:-}"
          [[ -z "$repo" || $# -gt 2 ]] && { log_error "Usage: shard git push [--force] <repo> [branch]"; return 1; }
          git_vsock_cmd "PUSH $repo''${branch:+ $branch}"
      }

      # Force push, for history rewrites only. The git VM fetches and reports what the push
      # would replace; nothing is pushed until the repo name is typed back, and then only
      # with a lease on that exact remote head, so commits that reach the remote meanwhile
      # are never overwritten.
      cmd_git_push_force() {
          local repo="''${1:-}" branch="''${2:-}"
          [[ -z "$repo" || $# -gt 2 ]] && { log_error "Usage: shard git push --force <repo> [branch]"; return 1; }
          [[ -t 0 ]] || { log_error "A force push asks for confirmation: run it from a terminal"; return 1; }

          local we_started=false rc=0
          if ! is_running "$GIT_NAME"; then
              log "Starting git VM..."
              cmd_start "$GIT_NAME" || return 1
              we_started=true
          fi
          _git_force() {
              local out remote local_sha drop answer
              wait_for_git 60 || { log_error "Timeout waiting for git VM to be ready"; return 1; }
              out=$(vsock_query "$GIT_CID" "$GIT_PORT" \
                  "FORCECHECK $repo''${branch:+ $branch}" 60 300 2>&1) || true
              if ! grep -q '^DONE' <<<"$out"; then
                  grep -v '^OK' <<<"$out" | sed 's/^/  /' >&2
                  log_error "Check failed: nothing was pushed"
                  return 1
              fi
              branch=$(sed -n 's/^BRANCH \([A-Za-z0-9._/-]*\)$/\1/p' <<<"$out" | head -1)
              remote=$(sed -n 's/^REMOTE \([0-9a-f]\{40\}\|none\)$/\1/p' <<<"$out" | head -1)
              local_sha=$(sed -n 's/^LOCAL \([0-9a-f]\{40\}\)$/\1/p' <<<"$out" | head -1)
              drop=$(sed -n 's/^DROP \([0-9]*\)$/\1/p' <<<"$out" | head -1)
              [[ -n "$branch" && -n "$remote" && -n "$local_sha" && -n "$drop" ]] \
                  || { log_error "Unexpected answer from ''${GIT_NAME}: nothing was pushed"; return 1; }

              if [[ "$remote" == "$local_sha" ]]; then
                  log_success "origin/''${branch} already is ''${local_sha:0:12}: nothing to push"
                  return 0
              fi
              echo ""
              log_warn "Force push ''${BOLD}''${repo}''${NC} ''${branch}"
              echo "  local   ''${local_sha:0:12}"
              if [[ "$remote" == none ]]; then
                  echo "  remote  (no such branch yet)"
              else
                  echo "  remote  ''${remote:0:12}, replaced"
                  echo "  ''${drop} commit(s) on the remote are not in the local branch and will be gone from it:"
                  sed -n 's/^DROPPED /    /p' <<<"$out"
                  [[ "$drop" -gt 10 ]] && echo "    ... and $((drop - 10)) more"
              fi
              echo ""
              echo "  Clones and forks keep the old history; GitHub may keep old commits"
              echo "  reachable by hash until its support removes them."
              echo ""
              read -r -p "Type ''${repo} to force-push, anything else cancels: " answer || answer=""
              [[ "$answer" == "$repo" ]] || { log "Cancelled: nothing was pushed"; return 1; }
              git_vsock_cmd "FORCEPUSH $repo $branch $remote"
          }
          _git_force || rc=$?
          if [[ "$we_started" == "true" ]] && is_running "$GIT_NAME"; then
              log "Stopping git VM..."
              cmd_stop "$GIT_NAME" 2>/dev/null || true
          fi
          return $rc
      }

      cmd_git_pull() {
          local repo="''${1:-}"
          [[ -z "$repo" ]] && { log_error "Usage: shard git pull <repo>"; return 1; }
          git_vsock_cmd "PULL $repo"
      }

      cmd_git_fetch() {
          local repo="''${1:-}"
          [[ -z "$repo" ]] && { log_error "Usage: shard git fetch <repo>"; return 1; }
          git_vsock_cmd "FETCH $repo"
      }

      cmd_git_status() {
          local repo="''${1:-}"
          [[ -z "$repo" ]] && { log_error "Usage: shard git status <repo>"; return 1; }
          git_vsock_cmd "STATUS $repo"
      }

      cmd_git_repos() {
          git_vsock_cmd "REPOS"
      }

      cmd_git_auth() {
          # Open console for interactive gh auth login
          if ! is_running "$GIT_NAME"; then
              log "Starting git VM..."
              cmd_start "$GIT_NAME" || return 1
          fi
          log "Attaching to git VM console for gh auth login..."
          log "Run: ''${BOLD}gh auth login''${NC}"
          log "Press Ctrl+] to detach from console"
          cmd_console "$GIT_NAME"
      }

      cmd_git_help() {
          cat <<EOF | ${help}
      Usage: shard git <command> [repo]

      Git through the git VM, which works on an isolated host. The host makes every commit;
      the git VM pushes with the SSH key from secrets/github.yaml (hydrix.secrets.githubSecretsFile).

      Commands:
        clone <repo>          clone a declared repo into its empty host directory
        push <repo> [branch]  push the checked-out branch, or the named local branch to the
                              same name on the remote (never forced)
        push --force <repo> [branch]
                              replace the remote branch after a history rewrite: shows the
                              commits it would drop, asks for the repo name, and pushes with
                              a lease on the remote head it showed
        pull <repo>           pull changes from the remote
        fetch <repo>          fetch from all remotes
        status <repo>         git status and recent commits
        repos                 the available repos
        ensure                clone every declared repo whose host directory is empty
        auth                  console for gh auth login (only with hydrix.git.gh.enable)

      Examples:
        shard git status hydrix-config
                              status of a repo
        shard git push hydrix-config
                              push commits (commit on the host first)
        shard git push Hydrix stable
                              push a release branch moved without a checkout
                              (git -C ~/Hydrix branch -f stable master)
        shard git pull Hydrix
                              pull the latest changes
      EOF
      }

      # Git: dispatcher
      cmd_git() {
          local subcmd="''${1:-help}"
          shift 2>/dev/null || true

          case "$subcmd" in
              clone)   cmd_git_clone "$@" ;;
              push)    cmd_git_push "$@" ;;
              pull)    cmd_git_pull "$@" ;;
              fetch)   cmd_git_fetch "$@" ;;
              status)  cmd_git_status "$@" ;;
              repos)   cmd_git_repos ;;
              ensure)
                  if [[ ! -x /etc/hydrix/ensure-repos ]]; then
                      log_error "No declared repos to clone (hydrix.repos is off)"
                      return 1
                  fi
                  /etc/hydrix/ensure-repos "$@"
                  ;;
              auth)    cmd_git_auth ;;
              help|-h|--help)  cmd_git_help ;;
              *)
                  log_error "Unknown git command: $subcmd"
                  cmd_git_help
                  return 1
                  ;;
          esac
      }

      # ============================================================================
      # Transfer: encrypted inter-VM file transfer via microvm-transfer
      # ============================================================================
      #
      # Data streams source VM :8888 -> transfer VM (relay) -> destination VM :8888
      # as age(zstd(tar)), with nothing written to disk on the way. Per transfer
      # the host makes an age identity (post-quantum ML-KEM-768 + X25519 when its age
      # has them, else X25519): the source only gets the public
      # recipient, the destination gets the identity over vsock, the transfer VM
      # gets no key at all. The destination extracts into staging and only moves
      # the result into place after the host has compared the ciphertext SHA-256
      # reported by the source, the transfer VM and the destination.
      # Protocol and checks: Hydrix vm/dev/xfer.py.

      TRANSFER_VM_NAME="microvm-transfer"
      TRANSFER_VM_CID=$(get_cid "$TRANSFER_VM_NAME" 2>/dev/null || true); TRANSFER_VM_CID="''${TRANSFER_VM_CID:-212}"
      TRANSFER_VSOCK_PORT=14505
      VM_AGENT_PORT=14506

      # Send a command to a VM via vsock, return the response.
      # vsock-cmd blocks until the handler exits and closes its end, with no total
      # read timeout of its own - `timeout` provides the outer bound here
      # (total_timeout 0 = no bound).
      vsock_query() {
          local cid="$1"
          local port="$2"
          local msg="$3"
          local connect_timeout="''${4:-10}"
          local total_timeout="''${5:-15}"
          # VM replies are untrusted text: drop control characters (except tab
          # and newline) so nothing a VM sends can drive the host terminal.
          printf '%s\n' "$msg" | timeout "$total_timeout" vsock-cmd "$cid" "$port" "$connect_timeout" \
              | LC_ALL=C tr -d '\000-\010\013-\037\177'
      }

      # Send a command to transfer VM via vsock 14505: <msg> [connect_timeout] [total_timeout]
      transfer_vm_send() {
          local msg="$1"
          shift
          vsock_query "$TRANSFER_VM_CID" "$TRANSFER_VSOCK_PORT" "$msg" "$@"
      }

      # Look up vsock CID for a given VM name.
      # Delegates to get_cid (registry → nix eval). All VMs are declared in
      # hydrix-config infra/*/meta.nix or profiles/*/meta.nix and appear in the registry.
      get_vm_cid() {
          local vm="$1"
          local cid
          cid=$(get_cid "$vm")
          if [[ -z "$cid" ]]; then
              log_error "Unknown VM: $vm (not in registry, nix eval failed)"
              return 1
          fi
          echo "$cid"
      }

      TRANSFER_TMP=""
      TRANSFER_STOP_VM=false
      TRANSFER_BG_PIDS=()
      TRANSFER_ABORT=()
      TRANSFER_LAST_PID=""

      # One `shard transfer` operation at a time: every VM listens on the same port.
      transfer_lock() {
          local lock="''${XDG_RUNTIME_DIR:-/tmp}/hydrix-transfer.lock"
          exec {TRANSFER_LOCK_FD}>"$lock"
          flock -n "$TRANSFER_LOCK_FD" || { log_error "Another shard transfer is running"; exit 1; }
      }

      # EXIT trap: stop local helpers, ABORT every VM side (kills its helper and
      # removes staged data; a no-op after a commit), stop a transfer VM we started.
      transfer_cleanup() {
          local pid ep
          for pid in "''${TRANSFER_BG_PIDS[@]}"; do
              kill "$pid" 2>/dev/null || true
          done
          for ep in "''${TRANSFER_ABORT[@]}"; do
              vsock_query "''${ep% *}" "''${ep#* }" "ABORT" 3 10 >/dev/null 2>&1 || true
          done
          [[ -n "$TRANSFER_TMP" ]] && rm -rf "$TRANSFER_TMP"
          if $TRANSFER_STOP_VM; then
              log "Stopping ''${TRANSFER_VM_NAME}..."
              systemctl stop "microvm@''${TRANSFER_VM_NAME}.service" 2>/dev/null || true
          fi
          backup_notices
      }

      transfer_begin() {
          transfer_lock
          TRANSFER_TMP=$(mktemp -d -t shard-transfer.XXXXXX)
          trap transfer_cleanup EXIT
          trap 'exit 130' INT TERM
      }

      # The transfer VM only runs for a transfer: start it if needed, stop it on
      # exit either way (it has no volumes, so a stop also wipes it).
      transfer_vm_up() {
          TRANSFER_STOP_VM=true
          if ! systemctl is-active --quiet "microvm@''${TRANSFER_VM_NAME}.service" 2>/dev/null; then
              log "Starting ''${TRANSFER_VM_NAME}..."
              systemctl start "microvm@''${TRANSFER_VM_NAME}.service" || {
                  log_error "Failed to start ''${TRANSFER_VM_NAME}"
                  exit 1
              }
          fi
          local deadline=$(( $(date +%s) + 30 ))
          until transfer_vm_send "PING" 3 5 2>/dev/null | grep -q "PONG"; do
              if (( $(date +%s) >= deadline )); then
                  log_error "Timeout waiting for ''${TRANSFER_VM_NAME} vsock agent"
                  exit 1
              fi
              sleep 1
          done
      }

      transfer_b64() { printf '%s' "$1" | base64 -w0; }
      transfer_human() { numfmt --to=iec --suffix=B "''${1:-0}"; }

      # Run a vsock command in the background, raw reply into <out>. Sets TRANSFER_LAST_PID.
      transfer_bg() {
          local out="$1" cid="$2" port="$3" msg="$4"
          printf '%s\n' "$msg" | vsock-cmd "$cid" "$port" 10 >"$out" 2>/dev/null &
          TRANSFER_LAST_PID=$!
          TRANSFER_BG_PIDS+=("$TRANSFER_LAST_PID")
      }

      # Reply lines are untrusted: control characters are stripped before use.
      transfer_reply() { LC_ALL=C tr -d '\000-\010\013-\037\177' <"$1" 2>/dev/null || true; }
      transfer_result() { transfer_reply "$1" | grep -E '^(OK|ERROR)' | tail -1 || true; }
      transfer_field() { grep -o "$2=[^ ]*" <<<"$1" | head -1 | cut -d= -f2 || true; }
      transfer_warnings() {
          local line
          transfer_reply "$2" | grep '^WARN: ' | while IFS= read -r line; do
              log_warn "$1: ''${line#WARN: }"
          done || true
      }

      # Wait until a background command reports LISTENING; prints that line.
      transfer_wait_listening() {
          local out="$1" pid="$2" vm="$3" role="$4" line
          local deadline=$(( $(date +%s) + 30 ))
          while (( $(date +%s) < deadline )); do
              line=$(transfer_reply "$out" | grep -E '^(LISTENING|ERROR)' | head -1 || true)
              if [[ "$line" == LISTENING* ]]; then
                  echo "$line"
                  return 0
              fi
              if [[ "$line" == ERROR* ]]; then
                  transfer_report "$vm" "$role" "$line" "$out"
                  return 1
              fi
              if ! kill -0 "$pid" 2>/dev/null; then
                  transfer_report "$vm" "$role" "no reply from its transfer agent (vsock ''${VM_AGENT_PORT})" "$out"
                  return 1
              fi
              sleep 0.2
          done
          transfer_report "$vm" "$role" "transfer agent did not report LISTENING within 30s" "$out"
          return 1
      }

      # Wait for a background command; on a terminal, show the PROGRESS it reports.
      transfer_wait_progress() {
          local out="$1" pid="$2" bytes elapsed start=$SECONDS
          while kill -0 "$pid" 2>/dev/null; do
              if [[ -t 2 ]]; then
                  bytes=$(transfer_reply "$out" | grep '^PROGRESS ' | tail -1 | cut -d' ' -f2 || true)
                  elapsed=$(( SECONDS - start ))
                  if [[ -n "$bytes" ]] && (( elapsed > 0 )); then
                      printf '\r   %s streamed, %s/s ' "$(transfer_human "$bytes")" "$(transfer_human $(( bytes / elapsed )))" >&2
                  fi
              fi
              sleep 1
          done
          [[ -t 2 ]] && printf '\r\033[K' >&2
          wait "$pid" 2>/dev/null || true
      }

      # Split "<vm>/<path>" into TRANSFER_VM and TRANSFER_PATH (no trailing slashes).
      transfer_split() {
          TRANSFER_VM="''${1%%/*}"
          TRANSFER_PATH=""
          [[ "$1" == */* ]] && TRANSFER_PATH="''${1#*/}"
          while [[ "$TRANSFER_PATH" == */ ]]; do TRANSFER_PATH="''${TRANSFER_PATH%/}"; done
          TRANSFER_VM="$(resolve_vm_name "$TRANSFER_VM")"
      }

      # Fresh age identity for one operation, held only in this shell. age-keygen makes a
      # post-quantum hybrid (ML-KEM-768 + X25519) from age 1.4 on; -pq asks for one on 1.3.
      # An older age has no -pq and makes X25519. The VM agents accept both.
      transfer_keypair() {
          TRANSFER_SECRET=$({ age-keygen -pq 2>/dev/null || age-keygen 2>/dev/null; } \
              | grep '^AGE-SECRET-KEY-' || true)
          [[ -n "$TRANSFER_SECRET" ]] || { log_error "age-keygen failed (host age: $(age --version 2>&1 | head -1))"; exit 1; }
          TRANSFER_RECIPIENT=$(printf '%s\n' "$TRANSFER_SECRET" | age-keygen -y)
          if [[ "$TRANSFER_SECRET" == AGE-SECRET-KEY-PQ-* ]]; then
              TRANSFER_KEY_KIND="post-quantum ML-KEM-768 + X25519"
          else
              TRANSFER_KEY_KIND="X25519, not post-quantum (host age $(age --version 2>&1 | head -1))"
          fi
          TRANSFER_ID=$(openssl rand -hex 8)
      }

      # One failed side of a transfer: which VM, its role and request, the agent's last
      # lines, and what to do about the errors that have a known cause.
      transfer_report() {
          local vm="$1" role="$2" res="$3" out="''${4:-}" short
          short=$(vm_short_name "$vm")
          log_error "''${vm} (''${role}): ''${res:-no reply}"
          if [[ -n "$out" ]]; then
              transfer_reply "$out" | grep -vE '^(PROGRESS|LISTENING)' | grep -vxF -- "$res" \
                  | tail -n 5 | sed 's/^/   /' >&2 || true
          fi
          # stderr: callers run this inside $(...), which keeps only their stdout. Agents
          # before post-quantum keys answer "missing or invalid identity" or "invalid recipient".
          case "$res" in
              *"transfer key not accepted"*|*"invalid identity"*|*"invalid recipient"*)
                  log "  ''${short}'s transfer agent does not take this host's transfer keys (''${TRANSFER_KEY_KIND:-unknown}): rebuild it, shard -bR ''${short}" ;;
              *"destination exists"*)
                  log "  Nothing is overwritten: pick another destination directory, or move the existing one away inside ''${short}" ;;
              *"source not found"*|*"source is a symlink"*)
                  log "  Source paths are relative to the home of ''${short}'s user" ;;
              ""|*"no reply"*|*"did not report"*)
                  log "  Is ''${short} running (shard -i ''${short})? Its log: shard -l ''${short}" ;;
          esac >&2
      }

      # Compare the free space a receiver reported with the source size.
      transfer_check_space() {
          local size="$1" free="$2" vm="$3"
          if [[ -n "$size" && -n "$free" ]] && (( size > free )); then
              log_error "Not enough space on ''${vm}: $(transfer_human "$size") to receive, $(transfer_human "$free") free"
              exit 1
          fi
      }

      # All ciphertext hashes must agree; prints the source hash.
      transfer_verify() {
          local src_hash="$1" h
          [[ "$src_hash" =~ ^[0-9a-f]{64}$ ]] || { log_error "Source reported no checksum"; exit 1; }
          shift
          for h in "$@"; do
              if [[ "$h" != "$src_hash" ]]; then
                  log_error "Checksum mismatch: source ''${src_hash:0:16}..., got ''${h:0:16}... (nothing was written)"
                  exit 1
              fi
          done
          echo "$src_hash"
      }

      # Transfer: transfer <src-vm>/<path> <dest-vm>/<dest-path>
      cmd_transfer_run() {
          local src_vm src_path dst_vm dst_path name
          transfer_split "$1"; src_vm="$TRANSFER_VM"; src_path="$TRANSFER_PATH"
          transfer_split "$2"; dst_vm="$TRANSFER_VM"; dst_path="$TRANSFER_PATH"
          name="''${src_path##*/}"
          [[ -n "$src_path" ]] || { log_error "Name a path inside the source VM: <vm>/<path>"; exit 1; }
          [[ "$src_vm" != "$dst_vm" ]] || { log_error "Source and destination are the same VM"; exit 1; }

          local src_cid dst_cid src_ip dst_ip
          src_cid=$(get_vm_cid "$src_vm") || exit 1
          dst_cid=$(get_vm_cid "$dst_vm") || exit 1
          src_ip=$(get_vm_ip "$src_vm")
          dst_ip=$(get_vm_ip "$dst_vm")
          [[ -n "$src_ip" ]] || { log_error "Unknown IP for $src_vm (not in registry)"; exit 1; }
          [[ -n "$dst_ip" ]] || { log_error "Unknown IP for $dst_vm (not in registry)"; exit 1; }

          log "Origin:      ''${BOLD}''${src_vm}/''${src_path}''${NC}"
          log "Destination: ''${BOLD}''${dst_vm}/''${dst_path}''${dst_path:+/}''${name}''${NC}"

          local missing_vms=""
          is_running "$src_vm" || missing_vms+="source VM ($src_vm) "
          is_running "$dst_vm" || missing_vms+="destination VM ($dst_vm) "
          if [[ -n "$missing_vms" ]]; then
              log_error "Required VM(s) not running: ''${missing_vms% }"
              log_error "Start the missing VM(s) before transferring files."
              exit 1
          fi

          transfer_begin
          transfer_vm_up
          TRANSFER_ABORT=("$dst_cid $VM_AGENT_PORT" "$src_cid $VM_AGENT_PORT" "$TRANSFER_VM_CID $TRANSFER_VSOCK_PORT")
          transfer_keypair

          local dst_out="$TRANSFER_TMP/dst" src_out="$TRANSFER_TMP/src" relay_out="$TRANSFER_TMP/relay"
          local dst_pid src_pid relay_pid dst_ready src_ready size

          # The destination gets the identity on a second line, never in a command field.
          transfer_bg "$dst_out" "$dst_cid" "$VM_AGENT_PORT" \
              "RECV $TRANSFER_ID $(transfer_b64 "$name") $(transfer_b64 "$dst_path")"$'\n'"$TRANSFER_SECRET"
          dst_pid=$TRANSFER_LAST_PID
          TRANSFER_SECRET=""
          dst_ready=$(transfer_wait_listening "$dst_out" "$dst_pid" "$dst_vm" "destination, RECV into ''${dst_path:-home}") || exit 1

          transfer_bg "$src_out" "$src_cid" "$VM_AGENT_PORT" "SEND $TRANSFER_RECIPIENT $(transfer_b64 "$src_path")"
          src_pid=$TRANSFER_LAST_PID
          src_ready=$(transfer_wait_listening "$src_out" "$src_pid" "$src_vm" "source, SEND ''${src_path}") || exit 1
          size=$(transfer_field "$src_ready" SIZE)
          transfer_check_space "$size" "$(transfer_field "$dst_ready" FREE)" "$dst_vm"

          log "Streaming $(transfer_human "$size") through ''${TRANSFER_VM_NAME} (age, ''${TRANSFER_KEY_KIND})..."
          transfer_bg "$relay_out" "$TRANSFER_VM_CID" "$TRANSFER_VSOCK_PORT" "RELAY $src_ip $dst_ip"
          relay_pid=$TRANSFER_LAST_PID
          transfer_wait_progress "$relay_out" "$relay_pid"

          local relay_res src_res dst_res hash
          relay_res=$(transfer_result "$relay_out")
          [[ "$relay_res" == OK* ]] || { transfer_report "''${TRANSFER_VM_NAME}" "relay" "$relay_res" "$relay_out"; exit 1; }
          wait "$src_pid" 2>/dev/null || true
          src_res=$(transfer_result "$src_out")
          [[ "$src_res" == OK* ]] || { transfer_report "$src_vm" "source, SEND ''${src_path}" "$src_res" "$src_out"; exit 1; }
          wait "$dst_pid" 2>/dev/null || true
          dst_res=$(transfer_result "$dst_out")
          transfer_warnings "$dst_vm" "$dst_out"
          [[ "$dst_res" == OK* ]] || { transfer_report "$dst_vm" "destination, RECV into ''${dst_path:-home}" "$dst_res" "$dst_out"; exit 1; }

          hash=$(transfer_verify "$(transfer_field "$src_res" SHA256)" \
              "$(transfer_field "$relay_res" SHA256)" "$(transfer_field "$dst_res" SHA256)") || exit 1
          log "Checksum verified on all three VMs: ''${hash:0:16}... ($(transfer_human "$(transfer_field "$dst_res" BYTES)") ciphertext)"

          local commit
          commit=$(vsock_query "$dst_cid" "$VM_AGENT_PORT" "COMMIT $TRANSFER_ID $hash" 10 120)
          [[ "$commit" == OK ]] || { log_error "''${dst_vm}: commit failed: ''${commit:-no reply}"; exit 1; }

          local skipped
          skipped=$(transfer_field "$dst_res" SKIPPED)
          [[ "''${skipped:-0}" == 0 ]] || log_warn "''${skipped} link(s) or special file(s) were not transferred"
          log_success "Transfer complete: ''${dst_vm}:''${dst_path}''${dst_path:+/}''${name}"
      }

      # Transfer: help
      cmd_transfer_help() {
          cat <<EOF | ${help}
      Usage: shard transfer <src-vm>/<path> <dest-vm>/<dest-dir>

      Encrypted file transfer between VMs: copies a file or directory into <dest-dir>
      (relative to the destination's home; empty = home). The source stays untouched, and an
      existing <dest-dir>/<name> is never overwritten. The transfer VM runs only for the
      transfer and is stopped (and so wiped) when it ends, even if it was already running.

      Security:
        - Streamed as age(zstd(tar)): post-quantum ML-KEM-768 + X25519 key exchange (X25519
          alone with an age before 1.3), ChaCha20-Poly1305, every 64 KiB chunk and the end
          of the stream authenticated
        - Fresh age identity per operation, made on the host: the source gets only the public
          recipient, the receiver gets the identity over vsock, the transfer VM never holds a key
        - Ciphertext only on bridge networks; nothing stored in transit, the transfer VM keeps no
          data and has no disk
        - The receiver extracts into staging (regular files and dirs only) and moves it into
          place only after the source, transfer VM and receiver report the same ciphertext SHA-256
        - Any failure or Ctrl-C aborts every side and drops staged data

      Examples:
        shard transfer pentest/projects/google/artifacts comms/pentest/google
        shard transfer surf/Downloads/report.pdf inbox/
      EOF
      }

      # Transfer: dispatcher
      cmd_transfer() {
          case "''${1:-help}" in
              help|-h|--help) cmd_transfer_help ;;
              *)
                  [[ $# -lt 2 ]] && { log_error "Usage: shard transfer <src-vm>/<path> <dest-vm>/<dest-dir>"; exit 1; }
                  cmd_transfer_run "$@"
                  ;;
          esac
      }


      # Usage
      usage() {
          cat <<EOF | ${help}
      Usage: shard <command> [args...]
             shard -<flags> <name>...

      Everything that talks to a VM. Every command works as a word or a same-letter flag; flags
      combine and run in the order given, flag-major across all named VMs.

      Options:
        -v, --verbose            show every step of builds and switches (also SHARD_VERBOSE=1)

      Lifecycle:
        -b, build <name>         build a microVM image
        -s, start <name>         start a microVM (waits until ready)
        -S, stop <name>          stop a microVM
        -R, restart <name>       restart a microVM (boots what is built: build first, -bR)
        -r, rebuild <name>       build and live switch (no restart)
        -w, switch <name> [path]
                                 live switch to the built (or given) config
        -W, switch-status <name>
                                 live against built configuration paths

      Apps and status:
        -a, app <name> <cmd>     launch an app in a microVM (alone, not combined)
        run <cmd> [args]         run a command in the current workspace's VM (on the host
                                 on a host workspace); binds use it too
        display [<vm>...|stop]   connect, reconnect or stop VM display tunnels (shard
                                 display help)
        -c, console <name>       attach to the serial console (headless VMs)
        -i, status [name]        status of microVMs
        -l, logs <name>          the microVM's logs (follow)
        list                     every declared microVM

      Subsystems:
        supply <cmd>            builds for an isolated host (shard supply help)
        git <cmd>                git through the git VM (shard git help)
        transfer <src> <dst>     encrypted file transfer between VMs (shard transfer help)
        pentest <cmd>            engagements in task slots, and LAN access (shard pentest help)
        router <cmd>             VPN routing per network, WiFi connections, status
                                 (shard router help)
        cache <cmd>              host cache for tier supply VMs: export, clear, status

      Storage:
        encrypt-setup <name>     set up a LUKS-encrypted home volume (once, VM stopped); shard
                                 build does this itself when hydrix.microvm.encryption.enable
                                 is set
        -p, purge <name> [-f]    delete all persistent data (fresh start)
        gc [-f]                  list (and, confirmed, delete) /var/lib/microvms/ directories
                                 with no matching VM in the current flake
        backup <action>          back up or restore a stopped VM's volumes: create, list,
                                 restore, delete
        -g, generations <act>    a VM's builds: list [vm], switch <vm> <N>, purge <vm> <N...|old>
                                 (shard -g help)
        -t, test <name>          full workflow test with timing

      VMs:
        surf, pentest, dev, comms, tor, ...
                                 profile VMs, by their short name (resolves to
                                 microvm-<name>-<machine>; never use the full name)
        task1 .. taskN           task slots, or the engagement bound to one (shard pentest)
        router, router-stable, gate, supply, git, transfer, ...
                                 infra VMs (gate: hydrix isolate on stops it)

      Examples:
        shard -bs surf       build, then start
        shard -bs surf tor
                                 build both, then start both (flag-major)
        shard -sb surf tor
                                 start both, then build both
        shard app surf firefox
                                 an app from a running VM
        shard -r surf        build and live switch, no restart
        shard -bR surf       build and restart (kernel or initrd changes)
        shard switch-status surf
                                 what is running against what is built
        shard backup create surf before-update
                                 a backup of a stopped VM (restore: shard backup restore)
        shard -p dev             purge, then shard -b dev starts fresh
        shard start pentest      an encrypted VM: asks for the passphrase (stop locks it)

      -a and -w take an extra argument and can't be combined with other flags or several VMs; -g
      takes an action and stands alone too. Lab environments (Windows, AD): libvirt
      (hydrix.libvirt.enable, hydrix libvirt windows).
      EOF
      }

      # Flags: single ASCII letters mapped to per-VM lifecycle/status ops. Both
      # this flag form and the word form in main() below always work and dispatch
      # to the exact same cmd_* functions.
      readonly VALID_FLAG_LETTERS="bsSrRwWaciplt"

      flag_to_word() {
          case "$1" in
              b) echo build ;;
              s) echo start ;;
              S) echo stop ;;
              r) echo rebuild ;;
              R) echo restart ;;
              w) echo switch ;;
              W) echo switch-status ;;
              a) echo app ;;
              c) echo console ;;
              i) echo status ;;
              l) echo logs ;;
              p) echo purge ;;
              t) echo test ;;
          esac
      }

      # Parse a flag-form invocation (e.g. "-bs surf tor") into a
      # flag-major, mixed-token-order-preserving dispatch: each flag runs across
      # every listed VM before moving to the next flag. Flags may be one combined
      # token (-bs) or several separate tokens (-b -s); order is preserved across
      # both. VM names may appear anywhere relative to the flag tokens. A bare
      # -f/--force token is captured separately and passed through to purge.
      dispatch_flags() {
          # -a (app) and -w (switch) take extra passthrough arguments that may
          # themselves start with '-' (an app command, an explicit store path), so
          # they get a dedicated fast path before any generic tokenizing runs on
          # the rest of argv - this must check "$1" literally, before flags/vms
          # are split out below.
          # -g (generations) takes an action first: shard -g list|switch|purge ...
          if [[ "$1" == "-g" ]]; then
              shift
              cmd_generations "$@"
              return
          fi
          if [[ "$1" == "-a" || "$1" == "-w" ]]; then
              local which="$1"
              shift
              local vm_arg="''${1:-}"
              [[ -z "$vm_arg" ]] && {
                  log_error "Usage: shard $which <vm> $( [[ "$which" == "-a" ]] && echo "<command>" || echo "[path]" )"
                  exit 1
              }
              shift
              local vm
              vm="$(resolve_vm_name "$vm_arg")"
              if [[ "$which" == "-a" ]]; then
                  cmd_app "$vm" "$@"
              else
                  cmd_switch "$vm" "$@"
              fi
              return
          fi

          local flags=() vms=() force=""
          local tok
          for tok in "$@"; do
              case "$tok" in
                  -f|--force)
                      force="-f"
                      ;;
                  --verbose)
                      SHARD_VERBOSE=1
                      ;;
                  -*)
                      local letters="''${tok#-}"
                      local i ch
                      for ((i = 0; i < ''${#letters}; i++)); do
                          ch="''${letters:$i:1}"
                          [[ "$ch" == v ]] && { SHARD_VERBOSE=1; continue; }
                          [[ "$VALID_FLAG_LETTERS" == *"$ch"* ]] || {
                              log_error "Unknown flag: -$ch"
                              usage
                              exit 1
                          }
                          flags+=("$ch")
                      done
                      ;;
                  *)
                      vms+=("$tok")
                      ;;
              esac
          done

          local f
          for f in "''${flags[@]}"; do
              if [[ "$f" == "a" || "$f" == "w" ]]; then
                  log_error "Flag -$f ($(flag_to_word "$f")) must be used alone: shard -$f <vm> ..."
                  exit 1
              fi
          done

          [[ ''${#flags[@]} -eq 0 ]] && { log_error "No flags given"; usage; exit 1; }

          if [[ ''${#vms[@]} -eq 0 ]]; then
              # status is the only op with an optional VM name in word form too.
              if [[ ''${#flags[@]} -eq 1 && "''${flags[0]}" == "i" ]]; then
                  cmd_status ""
                  return
              fi
              log_error "No VM name given"
              usage
              exit 1
          fi

          local v vm
          for f in "''${flags[@]}"; do
              for v in "''${vms[@]}"; do
                  vm="$(resolve_vm_name "$v")"
                  case "$f" in
                      b) step "Building $(vm_short_name "$vm")"; cmd_build "$vm" ;;
                      s) cmd_start "$vm"; echo "" ;;
                      S) cmd_stop "$vm"; echo "" ;;
                      r)
                          step "Rebuilding $(vm_short_name "$vm") (build + live switch)"
                          _HYDRIX_APPLYING=1 cmd_build "$vm" || continue
                          if is_running "$vm"; then
                              cmd_switch "$vm" || continue
                          else
                              log "VM not running. Use 'shard start' to launch it."
                          fi
                          ;;
                      R) cmd_restart "$vm"; echo "" ;;
                      W) cmd_switch_status "$vm" ;;
                      c) cmd_console "$vm" ;;
                      i) cmd_status "$vm" ;;
                      l) cmd_logs "$vm" ;;
                      p) cmd_purge "$vm" "$force"; echo "" ;;
                      t) cmd_test "$vm" ;;
                  esac
              done
          done
      }

      # Main
      main() {
          SHARD_CMDLINE="shard $*"
          BACKUP_NOTICE_FILE=$(mktemp -t shard-backup-notice.XXXXXX)
          trap 'supply_restore_host $?; supply_unlock; backup_notices' EXIT
          # A signal exits, so the EXIT trap runs (bash skips it when a signal kills it)
          trap 'exit 130' INT TERM HUP

          if [[ $# -lt 1 ]]; then
              usage
              exit 0
          fi

          if [[ "$1" == "-h" || "$1" == "--help" || "$1" == "help" ]]; then
              usage
              return
          fi

          if [[ "$1" == -* ]]; then
              dispatch_flags "$@"
              return
          fi

          local cmd="$1"
          shift

          case "$cmd" in
              build)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard build <name1> [name2] ..."; exit 1; }
                  for vm in "$@"; do
                      vm="$(resolve_vm_name "$vm")"
                      step "Building $(vm_short_name "$vm")"
                      cmd_build "$vm"
                  done
                  ;;
              rebuild)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard rebuild <name1> [name2] ..."; exit 1; }
                  for vm in "$@"; do
                      vm="$(resolve_vm_name "$vm")"
                      step "Rebuilding $(vm_short_name "$vm") (build + live switch)"
                      _HYDRIX_APPLYING=1 cmd_build "$vm" || continue
                      if is_running "$vm"; then
                          cmd_switch "$vm" || continue
                      else
                          log "VM not running. Use 'shard start' to launch it."
                      fi
                  done
                  ;;
              start)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard start <name1> [name2] ..."; exit 1; }
                  for vm in "$@"; do
                      vm="$(resolve_vm_name "$vm")"
                      log "Starting ''${BOLD}''${vm}''${NC}..."
                      cmd_start "$vm"
                      echo ""
                  done
                  ;;
              stop)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard stop <name1> [name2] ..."; exit 1; }
                  for vm in "$@"; do
                      vm="$(resolve_vm_name "$vm")"
                      log "Stopping ''${BOLD}''${vm}''${NC}..."
                      cmd_stop "$vm"
                      echo ""
                  done
                  ;;
              restart)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard restart <name1> [name2] ..."; exit 1; }
                  for vm in "$@"; do
                      vm="$(resolve_vm_name "$vm")"
                      cmd_restart "$vm"
                      echo ""
                  done
                  ;;
              switch)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard switch <name> [path]"; exit 1; }
                  set -- "$(resolve_vm_name "$1")" "''${@:2}"
                  cmd_switch "$@"
                  ;;
              switch-status)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard switch-status <name>"; exit 1; }
                  cmd_switch_status "$(resolve_vm_name "$1")"
                  ;;
              app)
                  [[ $# -lt 2 ]] && { log_error "Usage: shard app <name> <command>"; exit 1; }
                  set -- "$(resolve_vm_name "$1")" "''${@:2}"
                  cmd_app "$@"
                  ;;
              display)
                  cmd_display "$@"
                  ;;
              run)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard run <command> [args...]"; exit 1; }
                  if [[ ! -x "$LIBEXEC/hypr-ws-app" ]]; then
                      log_error "shard run needs Hyprland (hydrix.hyprland.enable)"
                      exit 1
                  fi
                  "$LIBEXEC/hypr-ws-app" "$@"
                  ;;
              status)
                  cmd_status "$([[ -n "''${1:-}" ]] && resolve_vm_name "$1")"
                  ;;
              list)
                  cmd_list
                  ;;
              logs)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard logs <name>"; exit 1; }
                  cmd_logs "$(resolve_vm_name "$1")"
                  ;;
              console)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard console <name>"; exit 1; }
                  local vm
                  vm="$(resolve_vm_name "$1")"
                  cmd_console "$vm"
                  ;;
              supply)
                  cmd_supply "$@"
                  ;;
              pentest|task)
                  cmd_pentest "$@"
                  ;;
              router)
                  cmd_router "$@"
                  ;;
              git)
                  cmd_git "$@"
                  ;;
              transfer)
                  cmd_transfer "$@"
                  ;;
              cache)
                  cmd_cache "$@"
                  ;;
              test)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard test <name>"; exit 1; }
                  cmd_test "$(resolve_vm_name "$1")"
                  ;;
              purge)
                  [[ $# -lt 1 ]] && { log_error "Usage: shard purge <name1> [name2] ... [-f|--force]"; exit 1; }
                  local force=""
                  [[ "''${!#}" == "-f" || "''${!#}" == "--force" ]] && { force="''${!#}"; set -- "''${@:1:$(($#-1))}"; }
                  for vm in "$@"; do
                      vm="$(resolve_vm_name "$vm")"
                      log "Purging ''${BOLD}''${vm}''${NC}..."
                      cmd_purge "$vm" "$force"
                      echo ""
                  done
                  ;;
              gc)
                  if [[ "''${1:-}" == -h || "''${1:-}" == --help || "''${1:-}" == help ]]; then
                      echo "Usage: shard gc [-f]   list /var/lib/microvms/ dirs no declared VM uses, delete them after confirming (-f: no prompt)"
                      exit 0
                  fi
                  cmd_gc "''${1:-}"
                  ;;
              gc-check)
                  # Internal: cache-writing mode for the hydrix-gc-check timer, not
                  # meant for interactive use (no output, never prompts).
                  cmd_gc_check
                  ;;
              tier-adopt)
                  # Internal: hydrix-firstboot-vms, for a tier VM the installer prebuilt.
                  [[ $# -eq 1 ]] || { log_error "Usage: shard tier-adopt <name>"; exit 1; }
                  cmd_tier_adopt "$(resolve_vm_name "$1")"
                  ;;
              encrypt-setup)
                  if [[ $# -lt 1 || "$1" == -h || "$1" == --help || "$1" == help ]]; then
                      echo "Usage: shard encrypt-setup <name> [size_mb]   LUKS home volume, VM stopped (size defaults to its homeSize)"
                      [[ $# -ge 1 ]] && exit 0
                      exit 1
                  fi
                  set -- "$(resolve_vm_name "$1")" "''${@:2}"
                  cmd_encrypt_setup "$@"
                  ;;
              generations|gen)
                  cmd_generations "$@"
                  ;;
              root-inputs)
                  # Internal (rebuild): GC roots for the fetched flake inputs
                  root_flake_inputs
                  ;;
              backup)
                  [[ $# -lt 1 ]] && { cmd_backup help; exit 0; }
                  # The backup commands that already show or change backups skip the notice
                  [[ "$1" == "create" ]] || { rm -f "$BACKUP_NOTICE_FILE"; BACKUP_NOTICE_FILE=""; }
                  [[ $# -ge 2 ]] && set -- "$1" "$(resolve_vm_name "$2")" "''${@:3}"
                  cmd_backup "$@"
                  ;;
              *)
                  log_error "Unknown command: $cmd"
                  usage
                  exit 1
                  ;;
          esac
      }

      main "$@"
    '';
  };

  # Fish tab-completion: ships alongside the binary via symlinkJoin below so
  # both land in the same package output with no separate module wiring.
  # Reads VM names live from /etc/hydrix/vm-registry.json at completion
  # time, so new VMs show up without a rebuild.
  shardFishCompletion = pkgs.writeTextDir "share/fish/vendor_completions.d/shard.fish" ''
    function __shard_vm_names
        jq -r 'keys[]' /etc/hydrix/vm-registry.json 2>/dev/null
    end

    # Word subcommands only right after "shard" (fish's own check also fires after a flag)
    function __shard_use_subcommand
        test (count (commandline -opc)) -eq 1
    end

    function __shard_first_is_flag
        set -l toks (commandline -opc)
        test (count $toks) -ge 2
        and string match -q -- '-*' $toks[2]
        and not contains -- $toks[2] -g
    end

    # Generations (shard -g / generations / gen): action, then VM, then a generation
    function __shard_gen_at
        set -l toks (commandline -opc)
        test (count $toks) -ge 2; and contains -- $toks[2] -g generations gen; or return 1
        test (count $toks) -eq $argv[1]; or return 1
        test (count $argv) -lt 2; or contains -- $toks[3] $argv[2..]
    end

    # __shard_word_at N WORD...: completing the Nth word after `shard`, the first ones WORD...
    function __shard_word_at
        set -l toks (commandline -opc)
        set -e toks[1]
        test (count $toks) -eq (math $argv[1] - 1); or return 1
        set -l i 1
        for w in $argv[2..]
            test "$toks[$i]" = "$w"; or return 1
            set i (math $i + 1)
        end
    end

    function __shard_gen_numbers
        set -l toks (commandline -opc)
        set -l vm (jq -r --arg k $toks[4] '.[$k].vmName // $k' /etc/hydrix/vm-registry.json 2>/dev/null)
        set -l d /var/lib/microvms/$vm/generations
        for n in (path basename $d/* 2>/dev/null | sort -n)
            printf '%s\t%s\n' $n (cat $d/$n/created 2>/dev/null)
        end
        if test "$toks[3]" = switch
            printf 'prev\tthe one before current\nlatest\tthe newest\n'
        else
            printf 'old\tevery generation but current\n'
        end
    end

    # Short flags: combinable natively via fish's short-option completion engine.
    complete -c shard -s b -d Build
    complete -c shard -s s -d Start
    complete -c shard -s S -d Stop
    complete -c shard -s R -d Restart
    complete -c shard -s r -d 'Rebuild (build + switch)'
    complete -c shard -s w -d Switch
    complete -c shard -s W -d 'Switch status'
    complete -c shard -s a -d 'Launch app'
    complete -c shard -s c -d Console
    complete -c shard -s i -d Status
    complete -c shard -s l -d Logs
    complete -c shard -s p -d Purge
    complete -c shard -s t -d Test
    complete -c shard -s g -d 'Generations (list, switch, purge, gc)'

    # Word subcommands, first position only.
    complete -c shard -n __shard_use_subcommand -a build -d 'Build microVM image'
    complete -c shard -n __shard_use_subcommand -a start -d 'Start microVM'
    complete -c shard -n __shard_use_subcommand -a stop -d 'Stop microVM'
    complete -c shard -n __shard_use_subcommand -a restart -d 'Restart microVM'
    complete -c shard -n __shard_use_subcommand -a rebuild -d 'Build + live switch'
    complete -c shard -n __shard_use_subcommand -a switch -d 'Live switch to built config'
    complete -c shard -n __shard_use_subcommand -a switch-status -d 'Show live vs built config'
    complete -c shard -n __shard_use_subcommand -a app -d 'Launch app in microVM'
    complete -c shard -n __shard_use_subcommand -a run -d "Run a command in the workspace's VM"
    complete -c shard -n __shard_use_subcommand -a display -d 'Connect, reconnect or stop VM display tunnels'
    complete -c shard -n "__shard_word_at 2 display" -f -a "stop help (__shard_vm_names)"
    complete -c shard -n __shard_use_subcommand -a console -d 'Attach serial console'
    complete -c shard -n __shard_use_subcommand -a status -d 'Show VM status'
    complete -c shard -n __shard_use_subcommand -a list -d 'List all declared microVMs'
    complete -c shard -n __shard_use_subcommand -a logs -d 'Follow VM logs'
    complete -c shard -n __shard_use_subcommand -a supply -d 'Isolated-host build workflow'
    complete -c shard -n __shard_use_subcommand -a git -d 'Git ops via git VM'
    complete -c shard -n __shard_use_subcommand -a transfer -d 'Encrypted inter-VM file transfer'
    complete -c shard -n __shard_use_subcommand -a pentest -d 'Bind engagements to task slots'
    complete -c shard -n __shard_use_subcommand -a task -d 'Alias for pentest'
    complete -c shard -n __shard_use_subcommand -a router -d 'Router VM: VPN, WiFi, status'
    complete -c shard -n __shard_use_subcommand -f
    complete -c shard -n "__shard_word_at 2 router" -f -a "status vpn wifi lan help"
    complete -c shard -n "__shard_word_at 3 router vpn" -f -a "status test (jq -r 'keys[]' /etc/hydrix/vm-registry.json 2>/dev/null)"
    complete -c shard -n "__shard_word_at 4 router vpn" -f -a "on off direct blocked"
    complete -c shard -n "__shard_word_at 3 router wifi" -f -a "status connect forget"
    for p in pentest task router
        complete -c shard -n "__shard_word_at 3 $p lan" -f -a "status enable disable forward"
        complete -c shard -n "__shard_word_at 4 $p lan enable; or __shard_word_at 4 $p lan disable" -f -a "(__shard_vm_names)"
        complete -c shard -n "__shard_word_at 4 $p lan forward" -f -a "add remove"
        complete -c shard -n "__shard_word_at 6 $p lan forward" -f -a "(__shard_vm_names)"
    end
    for p in pentest task
        complete -c shard -n "__shard_word_at 2 $p" -f -a "list lan end purge start help"
        complete -c shard -n "__shard_word_at 2 $p" -f -a "(jq -r 'keys[] | capture(\"(?<t>task[0-9]+)\$\").t' /etc/hydrix/vm-registry.json 2>/dev/null | sort -u)" -d 'Task slot'
    end
    complete -c shard -n "__shard_word_at 2 supply" -f -a "build switch fetch update start stop status shell help"
    complete -c shard -n "__shard_word_at 2 git" -f -a "clone push pull fetch status repos ensure auth help"
    complete -c shard -n "__shard_word_at 2 transfer" -f -a "help"
    complete -c shard -n __shard_use_subcommand -a test -d 'Full workflow smoke test'
    complete -c shard -n __shard_use_subcommand -a purge -d 'Delete all persistent data'
    complete -c shard -n __shard_use_subcommand -a gc -d 'Clean up orphaned VM directories'
    complete -c shard -n __shard_use_subcommand -a backup -d 'Back up/restore VM volumes'
    complete -c shard -n "__fish_seen_subcommand_from backup; and not __fish_seen_subcommand_from create list restore delete" -a "create list restore delete"
    complete -c shard -n __shard_use_subcommand -a encrypt-setup -d 'Set up LUKS-encrypted home volume'
    complete -c shard -n __shard_use_subcommand -a help -d 'Show usage'
    complete -c shard -n __shard_use_subcommand -a generations -d "A VM's builds: list, switch, purge"
    complete -c shard -n "__shard_gen_at 2" -f -a "list switch purge gc unprotect help"
    complete -c shard -n "__shard_gen_at 3 list switch purge unprotect" -f -a "(__shard_vm_names)"
    complete -c shard -n "__shard_gen_at 4 switch purge" -f -a "(__shard_gen_numbers)"

    # VM-name completion: dynamic, read live from the registry every time (no
    # rebuild/session-restart needed when VMs are added). Fires after a
    # flag-prefixed first token, or after any still-word-based subcommand that
    # takes a VM name.
    complete -c shard -n __shard_first_is_flag -a "(__shard_vm_names)"
    complete -c shard -n "__fish_seen_subcommand_from status logs console app purge encrypt-setup backup test switch switch-status" -a "(__shard_vm_names)"
  '';
in
  pkgs.symlinkJoin {
    name = "shard";
    paths = [shardApp shardFishCompletion];
  }
