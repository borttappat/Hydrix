# waypipe host-side module
#
# Provides:
#   waypipe-connect   - host listener for a VM's waypipe server (run once per VM)
#   hypr-ws-app       - workspace-aware app launcher
#   vm-push-display-mode - push waypipe mode to VMs
#
# Usage:
#   waypipe-connect microvm-browsing     # start forwarding (keep running)
#   hypr-ws-app alacritty               # launch in VM assigned to current workspace
#   hypr-ws-app firefox https://foo.com # same with args
#
# Architecture:
#   Per-VM port: 14600 + CID - 100 (CID 106 -> 14606).
#   HOST: waypipe --vsock --socket PORT client  (listens on vsock:PORT, forwards to Hyprland)
#   VM:   waypipe --vsock --socket PORT server  (connects out to host CID 2 on PORT)
#   The host starts listening first, then sends waypipe-reconnect on vsock:14509
#   so the VM dials in. The listener accepts only that VM's CID (waypipeHost patch).
#   The client reaches Hyprland only through a security context (hydrix-secctx, app id
#   hydrix-<registry key>), so Hyprland offers it only its unprivileged protocol whitelist,
#   and it sets the "[<label>] " window title prefix itself (the registry key, or
#   <profile>-<engagement> for a bound task slot, see VM labels below).
#   No socat needed - waypipe speaks vsock natively.
#
{
  config,
  pkgs,
  lib,
  ...
}: let
  VM_REGISTRY = "/etc/hydrix/vm-registry.json";
  username = config.hydrix.username;
  borderColors = import ./border-colors.nix {inherit config lib pkgs;};

  # Host-side waypipe: client mode accepts a vsock connection only from the CID given in
  # --socket CID:port (stock waypipe ignores the CID there and accepts any VM).
  waypipeHost = pkgs.waypipe.overrideAttrs (old: {
    patches = (old.patches or []) ++ [./waypipe-vsock-peer-cid.patch];
  });

  # Nix-computed defaults for vm-select theming (mirrors vault-pick / wofi-launcher)
  vmSelectFontFamily = config.hydrix.graphical.font.family;
  vmSelectWofiSize = let
    base = config.hydrix.graphical.font.size;
    relation = config.hydrix.graphical.font.relations.wofi or 1.0;
    raw = builtins.floor (base * relation);
  in
    toString (
      if raw < 11
      then 11
      else raw
    );
  vmSelectCornerRadius = let
    ui = config.hydrix.graphical.ui;
  in
    toString (
      if (ui.pillRadius or null) != null
      then ui.pillRadius
      else builtins.floor ((ui.cornerRadius or 2) * (ui.pillRadiusScale or 2.0))
    );
  vmSelectWidth = toString config.hydrix.graphical.ui.rofiWidth;

  # Creates the Wayland security context outside the sandbox (secctx/, Rust): the sandboxed
  # waypipe client gets only that context's socket, so no connection it makes, an exploited one
  # included, ever reaches Hyprland's privileged protocols.
  secctxHelper = pkgs.rustPlatform.buildRustPackage {
    pname = "hydrix-secctx";
    version = "0.1.0";
    src = ./secctx;
    cargoLock.lockFile = ./secctx/Cargo.lock;
    meta.description = "Create a Wayland security context and hold it open";
  };

  # The host waypipe client parses everything a VM sends (Wayland messages, compressed buffers,
  # an h264 stream decoded by libavcodec), so it runs as a transient user service with no view
  # of $HOME or /run/user except the compositor socket, a private /tmp (its security-context
  # socket lives there), a read-only system, no network (only Unix and vsock sockets) and a
  # syscall filter. /dev/dri stays visible for dmabuf.
  waypipeSandbox = lib.concatMapStringsSep " " (p: "-p ${lib.escapeShellArg p}") [
    "ProtectSystem=strict"
    "ProtectHome=tmpfs"
    "PrivateTmp=yes"
    "NoNewPrivileges=yes"
    "RestrictAddressFamilies=AF_UNIX AF_VSOCK"
    "RestrictNamespaces=yes"
    "RestrictRealtime=yes"
    "RestrictSUIDSGID=yes"
    "LockPersonality=yes"
    "MemoryDenyWriteExecute=yes"
    "SystemCallArchitectures=native"
    "SystemCallFilter=@system-service"
    "ProtectKernelTunables=yes"
    "ProtectKernelModules=yes"
    "ProtectControlGroups=yes"
    "ProtectClock=yes"
  ];

  # Ends waypipe-connect (pid $2) once microvm@$1 stops. systemd keeps the invocation
  # symlink exactly while the unit runs; read -t on an idle pipe is a fork-free sleep.
  waypipeConnectWatch = pkgs.writeShellScript "waypipe-connect-watch" ''
    exec {tick}<> <(:)
    while [[ -L "/run/systemd/units/invocation:microvm@$1.service" ]] && kill -0 "$2" 2>/dev/null; do
      read -rt 5 -u "$tick" || true
    done
    if kill -0 "$2" 2>/dev/null; then
      echo "$1 stopped; closing its waypipe listener"
      kill -TERM "$2"
    fi
  '';

  # ── VM labels ──────────────────────────────────────────────────────────────
  # A VM's label is the name its windows carry ("[<label>] "): its registry key, or for a task
  # slot bound to an engagement, <profile>-<engagement> (pentest-google for pentest-task1). The
  # key stays the identity of units, sockets and build-time rules; the label is decided at
  # runtime from engagements.json, so binding never needs a rebuild and engagement names never
  # reach the nix store. waypipe-connect records each live label in
  # $XDG_RUNTIME_DIR/hydrix-vm-labels/<label> (content: the key) for consumers that map back.
  vmLabel = pkgs.writeShellScriptBin "hydrix-vm-label" ''
    # hydrix-vm-label <registry key>: print the VM's label
    set -euo pipefail
    key="''${1:?usage: hydrix-vm-label <registry key>}"
    reg="${VM_REGISTRY}"
    eng="''${HOME}/.local/share/hydrix/engagements.json"
    label="$key"
    read -r vm slot < <(${pkgs.jq}/bin/jq -r --arg k "$key" \
      '.[$k] // {} | "\(.vmName // "") \(.taskSlot // "")"' "$reg" 2>/dev/null) || true
    if [[ -n "''${slot:-}" && -f "$eng" ]]; then
      name=$(${pkgs.jq}/bin/jq -r --arg v "$vm" '.slots[$v] // empty' "$eng" 2>/dev/null || true)
      # Same rule shard applies when binding; anything else (or a label that is another VM's
      # key) keeps the key.
      if [[ "$name" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
        cand="''${key%-"$slot"}-$name"
        if ! ${pkgs.jq}/bin/jq -e --arg k "$cand" 'has($k)' "$reg" >/dev/null 2>&1; then
          label="$cand"
        fi
      fi
    fi
    printf '%s\n' "$label"
  '';

  # ~/.config/hypr/vm-labels.conf (sourced by hydrix-generated.conf): window rules for live
  # labels that differ from their key, which the build-time rules (matching "[<key>]") miss:
  # workspace, the same restrictions as vmGuardRules, and the key's border while hypr-vm-borders
  # is on. Rewritten from the label map on every connect and disconnect, and by
  # hypr-apply-colors on every colour change (the border rules carry wal's baseColor); new rules
  # are also applied at once with hyprctl keyword.
  vmLabelRules = pkgs.writeShellScriptBin "hydrix-vm-label-rules" ''
    set -euo pipefail
    # shellcheck source=/dev/null
    source ${borderColors}
    map="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hydrix-vm-labels"
    conf="$HOME/.config/hypr/vm-labels.conf"
    mkdir -p "$map" "$(dirname "$conf")"
    exec {lock}>"$map/.lock"
    ${pkgs.util-linux}/bin/flock "$lock"
    tmp=$(mktemp "$conf.XXXXXX")
    echo "# Generated by waypipe-connect from live VM labels; rewritten on every (dis)connect." > "$tmp"
    for f in "$map"/*; do
      [[ -f "$f" ]] || continue
      label=$(basename "$f"); key=$(cat "$f")
      [[ "$label" != "$key" && "$label" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || continue
      ws=$(${pkgs.jq}/bin/jq -r --arg k "$key" '.[$k].workspace // empty' "${VM_REGISTRY}")
      # Hyprland matches the whole title (RE2 FullMatch): .* makes these prefix matches.
      [[ -n "$ws" ]] && echo "windowrule = workspace $ws, match:title ^\[$label\].*"
      echo "windowrule = suppress_event fullscreen maximize activate activatefocus fullscreenoutput, match:title ^\[$label\].*"
      echo "windowrule = no_shortcuts_inhibit 1, match:title ^\[$label\].*"
      color=$(${pkgs.jq}/bin/jq -r --arg k "$key" '.[$k].focusBorder // empty' "${VM_REGISTRY}")
      if [[ -n "$color" && -f "$HOME/.config/hypr/vm-borders-enabled" ]]; then
        echo "windowrule = border_color rgba($(_rgba "$color")) rgba($(_border_base)) $BORDER_ANGLE, match:tag vm-$label"
      fi
    done >> "$tmp"
    mv "$tmp" "$conf"
    # Apply the rules of the label just connected ($1) without a reload.
    if [[ -n "''${1:-}" ]]; then
      while IFS= read -r rule; do
        case "$rule" in
          *"match:title ^\\[$1\\].*" | *"match:tag vm-$1")
            ${pkgs.hyprland}/bin/hyprctl keyword windowrule "''${rule#windowrule = }" >/dev/null 2>&1 || true ;;
        esac
      done < "$conf"
    fi
  '';

  # ── waypipe-connect ────────────────────────────────────────────────────────
  waypipeConnect = pkgs.writeShellScriptBin "waypipe-connect" ''
    set -euo pipefail
    VM="''${1:-}"

    if [[ -z "$VM" ]]; then
      echo "Usage: waypipe-connect <vm-name>" >&2
      echo "Example: waypipe-connect microvm-browsing" >&2
      exit 1
    fi

    CID=""
    if [[ -f "${VM_REGISTRY}" ]]; then
      CID=$(${pkgs.jq}/bin/jq -r \
        --arg v "$VM" \
        'to_entries[] | select(.value.vmName == $v) | .value.cid' \
        "${VM_REGISTRY}" 2>/dev/null | head -1)
    fi

    if [[ -z "$CID" ]]; then
      echo "Cannot resolve CID for $VM - is it in ${VM_REGISTRY}?" >&2
      exit 1
    fi

    # Registry key (browsing, pentest-task1, ...): the VM's identity towards Hyprland.
    KEY=$(${pkgs.jq}/bin/jq -r --arg v "$VM" \
      'to_entries[] | select(.value.vmName == $v) | .key' "${VM_REGISTRY}" | head -1)

    # Without hypr-clip-guard (fallback session, plugin failed to load) the VM would share one
    # clipboard with the host and every other VM.
    if ! ${pkgs.hyprland}/bin/hyprctl plugin list 2>/dev/null | grep -q '^Plugin hypr-clip-guard '; then
      echo "hypr-clip-guard is not loaded: not connecting $VM" >&2
      ${pkgs.libnotify}/bin/notify-send -u critical "$KEY windows blocked" \
        "hypr-clip-guard is not loaded, so $KEY gets no waypipe connection (no clipboard isolation)" 2>/dev/null || true
      exit 1
    fi

    # The name its windows carry: the key, or pentest-<engagement> for a bound task slot.
    LABEL=$(${vmLabel}/bin/hydrix-vm-label "$KEY" 2>/dev/null || echo "$KEY")
    LABEL_MAP="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hydrix-vm-labels"

    # Per-VM port: CID 106 → 14606, CID 103 → 14603, etc.
    PORT=$((14600 + CID - 100))

    # Mutual exclusion: kill any other waypipe-connect for this VM.
    # Multiple instances fight via pkill - each kills the other's waypipe.
    OTHER=$(pgrep -f "waypipe-connect ''${VM}$" 2>/dev/null \
      | grep -v "^$$\$" || true)
    if [[ -n "$OTHER" ]]; then
      echo "Stopping existing waypipe-connect for $VM (PID $OTHER)..."
      echo "$OTHER" | xargs kill 2>/dev/null || true
      sleep 1
    fi

    # Kill any stale waypipe process on this port (orphan from previous session).
    pkill -f "waypipe.*''${PORT}" 2>/dev/null || true
    sleep 0.3

    echo "Connecting waypipe for $VM (CID $CID, port $PORT)..."

    # The host waypipe client runs sandboxed as this transient user unit (waypipeSandbox),
    # and reaches Hyprland only through a security-context socket that hydrix-secctx creates
    # and holds open here, outside the unit. Every connection through it is sandboxed: VM apps
    # and the waypipe process itself get only Hyprland's unprivileged protocols.
    UNIT="waypipe-client-$KEY"
    SECCTX_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hydrix-secctx"
    SECCTX_SOCK="$SECCTX_DIR/$KEY.sock"
    mkdir -p "$SECCTX_DIR"
    chmod 0700 "$SECCTX_DIR"

    WAYPIPE_PID=""
    SECCTX_PID=""
    cleanup() {
      [[ -n "''${WAYPIPE_PID:-}" ]] && kill "''${WAYPIPE_PID}" 2>/dev/null || true
      systemctl --user stop "$UNIT" 2>/dev/null || true
      [[ -n "''${SECCTX_PID:-}" ]] && kill "''${SECCTX_PID}" 2>/dev/null || true
      rm -f "$LABEL_MAP/$LABEL"
      ${vmLabelRules}/bin/hydrix-vm-label-rules || true
      exit 0
    }
    trap cleanup INT TERM

    echo "VM apps will appear as Hyprland windows. Ctrl+C to disconnect."

    # Workspace number for notifications - static for the lifetime of this script.
    VM_WS=$(${pkgs.jq}/bin/jq -r \
      --arg v "$VM" \
      'to_entries[] | select(.value.vmName == $v) | .value.workspace' \
      "${VM_REGISTRY}" 2>/dev/null | head -1)

    # Loop: maintain the host-side waypipe listener.
    # Correct ordering: start listening FIRST, then tell VM to connect.
    _cycle=0
    # The listener lives only while its VM runs: however the VM stops (shard -S, a shutdown
    # inside the VM, a crash), the watcher ends this script and, through the trap, waypipe.
    # systemd keeps the invocation symlink exactly while the unit runs (no D-Bus call).
    exec {secctx_out}< <(exec ${secctxHelper}/bin/hydrix-secctx --app-id "hydrix-$KEY" --socket "$SECCTX_SOCK" --instance "$VM")
    SECCTX_PID=$!
    if ! read -r -t 5 -u "$secctx_out" _ready || [[ "$_ready" != ready ]]; then
      echo "hydrix-secctx did not create the security context for $VM" >&2
      cleanup
    fi

    # Record the label (and drop any older label of this VM, e.g. after a rebind), then give
    # it its window rules before any window can open.
    mkdir -p "$LABEL_MAP"
    for f in "$LABEL_MAP"/*; do
      [[ -f "$f" && "$(cat "$f")" == "$KEY" ]] && rm -f "$f"
    done
    printf '%s\n' "$KEY" > "$LABEL_MAP/$LABEL"
    ${vmLabelRules}/bin/hydrix-vm-label-rules "$LABEL" || true

    # A separate script, so it never shows up as a second "waypipe-connect <vm>".
    ${waypipeConnectWatch} "$VM" "$$" &

    vm_cmd() {
      printf '%s\n' "$1" | ${pkgs.socat}/bin/socat -T3 - VSOCK-CONNECT:"$CID":14509 2>/dev/null || true
    }
    # The VM's own account of its waypipe state. Untrusted: printable text only, a few lines.
    log_vm_diag() {
      vm_cmd DIAG | tr -cd '[:print:]\n' | head -n 10 | cut -c1-200 | sed 's/^/  VM: /' >&2
    }

    while true; do
      _cycle=$((_cycle + 1))
      _t_cycle_start=$(date +%s.%N)
      echo "[timing] cycle $_cycle start: $(date +%H:%M:%S.%N)"

      # 1. Start host waypipe listener in the background. Through the hydrix-secctx socket,
      #    Hyprland treats everything from this client as sandboxed: no screencopy, data-control,
      #    virtual keyboard, input-method, layer-shell or foreign-toplevel, only ordinary window
      #    protocols and the regular clipboard (filtered by hypr-clip-guard). --title-prefix is applied
      #    here, not in the VM: window rules, borders and clipboard groups key on "[<label>] ",
      #    so the VM cannot drop it or claim another VM's.
      #    --socket CID:PORT: only this VM may connect (patched waypipe, waypipeHost).
      #    Sandboxed unit; its output still reaches this script's log (--pipe).
      systemctl --user stop "$UNIT" 2>/dev/null || true
      systemctl --user reset-failed "$UNIT" 2>/dev/null || true
      systemd-run --user --quiet --collect --pipe --unit="$UNIT" \
        --setenv=WAYLAND_DISPLAY="$SECCTX_SOCK" --setenv=XDG_RUNTIME_DIR=/tmp \
        -p "BindPaths=$SECCTX_SOCK" ${waypipeSandbox} \
        ${waypipeHost}/bin/waypipe --vsock --socket "$CID:$PORT" --compress none --threads 4 --video h264,sw \
        --title-prefix "[$LABEL] " client </dev/null &
      WAYPIPE_PID=$!

      # 2. Poll until host vsock socket is actually open - no blind sleep.
      _host_ready=0
      for _j in $(seq 1 50); do
        if ${pkgs.iproute2}/bin/ss -H -A vsock --listening 2>/dev/null \
             | grep -qw "$PORT"; then
          _host_ready=1
          break
        fi
        sleep 0.1
      done
      _t_host_ready=$(date +%s.%N)
      echo "[timing] cycle $_cycle: host listener ready after $(echo "$_t_host_ready - $_t_cycle_start" | ${pkgs.bc}/bin/bc)s"
      if [[ "$_host_ready" -eq 0 ]]; then
        echo "Host vsock listener on port $PORT did not open (5s); retrying..." >&2
        kill "$WAYPIPE_PID" 2>/dev/null || true
        systemctl --user stop "$UNIT" 2>/dev/null || true
        WAYPIPE_PID=""
        sleep 1
        continue
      fi

      # 3. Force VM to reconnect to this now-confirmed listener (unconditional restart).
      for _i in $(seq 1 30); do
        RESP=$(printf 'waypipe-reconnect\n' \
          | ${pkgs.socat}/bin/socat -T3 - VSOCK-CONNECT:"$CID":14509 2>/dev/null || true)
        [[ "$RESP" == "waypipe" ]] && break
        sleep 2
      done
      _t_reconnect=$(date +%s.%N)
      echo "[timing] cycle $_cycle: waypipe-reconnect ack after $(echo "$_t_reconnect - $_t_host_ready" | ${pkgs.bc}/bin/bc)s ($_i/30 attempts, resp=$RESP)"

      # 4. Poll STATUS until tunnel is confirmed live (VM reports stable connection).
      _tunnel_ok=0
      for _k in $(seq 1 15); do
        ST=$(printf 'STATUS\n' \
          | ${pkgs.socat}/bin/socat -T3 - VSOCK-CONNECT:"$CID":14509 2>/dev/null || true)
        if [[ "$ST" == "waypipe" ]]; then
          _tunnel_ok=1
          break
        fi
        sleep 1
      done
      _t_status=$(date +%s.%N)
      echo "[timing] cycle $_cycle: STATUS confirm after $(echo "$_t_status - $_t_reconnect" | ${pkgs.bc}/bin/bc)s ($_k/15 attempts, ok=$_tunnel_ok)"
      echo "[timing] cycle $_cycle: TOTAL $(echo "$_t_status - $_t_cycle_start" | ${pkgs.bc}/bin/bc)s"

      if [[ "$_tunnel_ok" -eq 1 ]]; then
        # The socket can still vanish just after the first STATUS (something in the VM
        # remounting its runtime dir), so check again once the VM's boot has settled.
        _lost=0
        for _d in 2 3; do
          sleep "$_d"
          if ! kill -0 "$WAYPIPE_PID" 2>/dev/null; then
            _lost=2
            break
          fi
          if [[ "$(vm_cmd STATUS)" != "waypipe" ]]; then
            _lost=1
            break
          fi
        done
        if [[ "$_lost" -eq 1 ]]; then
          echo "Tunnel lost in the VM after going live: $VM (STATUS no longer waypipe), reconnecting" >&2
          log_vm_diag
          kill "$WAYPIPE_PID" 2>/dev/null || true
        elif [[ "$_lost" -eq 2 ]]; then
          echo "Tunnel lost right after going live: $VM (waypipe exited), reconnecting" >&2
          log_vm_diag
        else
          echo "Tunnel live: $VM (CID $CID, port $PORT)"
          # hydrix-log (history only) when shard already showed the start stages.
          _category=hydrix-host
          [[ "''${HYDRIX_NOTIFY_LOG_ONLY:-0}" == 1 ]] && _category=hydrix-log
          ${pkgs.libnotify}/bin/notify-send -u normal --category="$_category" "$LABEL connected" \
            "waypipe tunnel live, WS''${VM_WS:-?} ready (CID $CID, port $PORT)" 2>/dev/null || true
        fi
      else
        echo "Tunnel did not confirm within 15s: $VM (last STATUS: ''${ST:-no reply})" >&2
        log_vm_diag
      fi

      # 5. Wait for waypipe to exit (VM disconnected or error).
      wait "$WAYPIPE_PID" 2>/dev/null || true
      WAYPIPE_PID=""

      echo "[timing] cycle $_cycle: waypipe process exited after $(echo "$(date +%s.%N) - $_t_status" | ${pkgs.bc}/bin/bc)s of being live - reconnecting..."
      sleep 1
    done
  '';

  # ── hypr-ws-app ────────────────────────────────────────────────────────────
  hyprWsApp = pkgs.writeShellScriptBin "hypr-ws-app" ''
    set -euo pipefail

    log()    { echo "[hypr-ws-app] $*" >&2; }
    # Short summary (what the overlay shows), details in the body (the panel).
    notify() { ${pkgs.libnotify}/bin/notify-send -u normal "$1" "''${2:-}"; }
    err()    { ${pkgs.libnotify}/bin/notify-send -u critical "$1" "''${2:-}"; exit 1; }

    [[ $# -lt 1 ]] && err "hypr-ws-app: no command" "Usage: hypr-ws-app <command> [args...]"

    # Current Hyprland workspace number
    WS=$(${pkgs.hyprland}/bin/hyprctl activeworkspace -j \
      | ${pkgs.jq}/bin/jq '.id')

    # WS1 = host, unless a VM declared for workspace 1 runs (it shares WS1 with the host; the
    # host terminal stays on $mod SHIFT Return). WS10 = router console.
    if [[ "$WS" -eq 1 ]]; then
      _ws1_vm=$(${pkgs.jq}/bin/jq -r 'first(.[] | select(.workspace == 1) | .vmName) // empty' \
        "${VM_REGISTRY}" 2>/dev/null || true)
      if [[ -z "$_ws1_vm" ]] || ! systemctl is-active --quiet "microvm@$_ws1_vm.service" 2>/dev/null; then
        log "WS1 (host) → running locally"
        exec "$@"
      fi
      log "WS1 → $_ws1_vm (running, declared for WS1)"
    fi

    if [[ "$WS" -eq 10 ]]; then
      log "WS10 (router) → opening console"
      _router_vm=$(${pkgs.jq}/bin/jq -r '.routerVmName // "microvm-router"' /etc/hydrix/host-config.json 2>/dev/null || echo "microvm-router")
      _stable_vm=$(${pkgs.jq}/bin/jq -r '.stableRouterVmName // "microvm-router-stable"' /etc/hydrix/host-config.json 2>/dev/null || echo "microvm-router-stable")
      _console_vm=""
      if systemctl is-active --quiet "microvm@$_router_vm.service" 2>/dev/null; then
        _console_vm="$_router_vm"
      elif systemctl is-active --quiet "microvm@$_stable_vm.service" 2>/dev/null; then
        log "$_router_vm not running, falling back to $_stable_vm"
        _console_vm="$_stable_vm"
      fi
      if [[ -n "$_console_vm" ]]; then
        exec alacritty -e sudo socat -,rawer \
          unix-connect:/var/lib/microvms/$_console_vm/console.sock
      else
        notify "No router VM running"
        exec "$@"
      fi
    fi

    # Look up VM for this workspace from registry
    if [[ ! -f "${VM_REGISTRY}" ]]; then
      log "No vm-registry - running locally"
      exec "$@"
    fi

    # Focus mode: if set, route to the focused VM type regardless of workspace
    VM_INFO=""
    FOCUS_TYPE=""
    FOCUS_FILE="$HOME/.cache/hydrix/focus-mode"
    if [[ -f "$FOCUS_FILE" ]]; then
      FOCUS_TYPE=$(cat "$FOCUS_FILE")
      VM_INFO=$(${pkgs.jq}/bin/jq -rc \
        --arg t "$FOCUS_TYPE" \
        'to_entries[] | select(.key == $t) | {cid: .value.cid, name: .value.vmName}' \
        "${VM_REGISTRY}" 2>/dev/null | head -1)
      [[ -n "$VM_INFO" ]] && log "Focus mode ($FOCUS_TYPE) overrides WS$WS"
    fi

    if [[ -z "$VM_INFO" ]]; then
      # Check active-vms.json - if a task or alternate VM was marked active for
      # this workspace (e.g. microvm-pentest-task1 started after microvm-pentest),
      # prefer it over the first registry entry.
      ACTIVE_VMS_FILE="$HOME/.cache/hydrix/active-vms.json"
      if [[ -f "$ACTIVE_VMS_FILE" ]]; then
        WS_VMS=$(${pkgs.jq}/bin/jq -rc --argjson w "$WS" \
          '[to_entries[] | select(.value.workspace == $w) | .value.vmName]' \
          "${VM_REGISTRY}" 2>/dev/null || echo '[]')
        ACTIVE_VM=$(${pkgs.jq}/bin/jq -r --argjson vms "$WS_VMS" \
          'to_entries[] | select((.value | type == "string") and (.value as $v | $vms | index($v) != null)) | .value' \
          "$ACTIVE_VMS_FILE" 2>/dev/null | head -1 || true)
        if [[ -n "$ACTIVE_VM" ]] \
            && systemctl is-active --quiet "microvm@''${ACTIVE_VM}.service" 2>/dev/null; then
          VM_INFO=$(${pkgs.jq}/bin/jq -rc --arg v "$ACTIVE_VM" \
            'to_entries[] | select(.value.vmName == $v) | {cid: .value.cid, name: .value.vmName}' \
            "${VM_REGISTRY}" 2>/dev/null | head -1)
          [[ -n "$VM_INFO" ]] && log "active-vms: routing WS$WS to $ACTIVE_VM"
        fi
      fi
      # Fall back to first registry entry for this workspace
      if [[ -z "$VM_INFO" ]]; then
        VM_INFO=$(${pkgs.jq}/bin/jq -rc \
          --argjson w "$WS" \
          'to_entries[] | select(.value.workspace == $w) | {cid: .value.cid, name: .value.vmName}' \
          "${VM_REGISTRY}" 2>/dev/null | head -1)
      fi
    fi

    if [[ -z "$VM_INFO" ]]; then
      log "No VM mapped to WS$WS - running locally"
      exec "$@"
    fi

    CID=$(echo "$VM_INFO" | ${pkgs.jq}/bin/jq -r '.cid')
    VM_NAME=$(echo "$VM_INFO" | ${pkgs.jq}/bin/jq -r '.name')

    # Guard: if the VM is not running, notify only - do not launch locally
    if ! systemctl is-active --quiet "microvm@''${VM_NAME}.service" 2>/dev/null; then
      VM_LABEL=$(${pkgs.jq}/bin/jq -r --arg v "$VM_NAME" \
        'first(.[] | select(.vmName == $v) | .label) // $v' "${VM_REGISTRY}" 2>/dev/null || true)
      notify "''${VM_LABEL:-$VM_NAME} VM not running" "Start it with: shard -s $VM_NAME"
      exit 0
    fi

    # Poll STATUS - waypipe-connect is expected to be running (started by shard start).
    # Do not auto-start it here; that is shard start's responsibility.
    log "Waiting for waypipe to become ready in $VM_NAME..."
    vm_cmd() {
      printf '%s\n' "$1" | ${pkgs.socat}/bin/socat -T3 - VSOCK-CONNECT:"$CID":14509 2>/dev/null || true
    }
    READY=0
    for i in $(seq 1 26); do
      if [[ "$(vm_cmd STATUS)" == "waypipe" ]]; then
        READY=1
        break
      fi
      # Still not ready after 3s: "waypipe" restarts the VM's waypipe server when its socket
      # is missing; waypipe-connect then reconnects on its own.
      if [[ "$i" -eq 6 ]]; then
        log "waypipe not ready in $VM_NAME after 3s, asking the VM to repair it"
        vm_cmd waypipe >/dev/null
      fi
      sleep 0.5
    done
    if [[ "$READY" -eq 0 ]]; then
      DIAG=$(vm_cmd DIAG | tr -cd '[:print:]\n' | head -n 3 | cut -c1-120)
      log "VM diagnosis: $DIAG"
      err "$VM_NAME: waypipe not ready" "VM: ''${DIAG:-no reply}. Try: shard -R $VM_NAME"
    fi

    log "WS$WS → $VM_NAME (CID $CID): $*"

    # Check if focus mode is routing to a different VM than this workspace's native VM.
    # If so, the windowrulev2 rule will send the new window to the VM's home workspace;
    # poll clients for the new window and move it back to the current workspace.
    NATIVE_VM=$(${pkgs.jq}/bin/jq -rc \
      --argjson w "$WS" \
      'to_entries[] | select(.value.workspace == $w) | .value.vmName' \
      "${VM_REGISTRY}" 2>/dev/null | head -1)

    if [[ -n "''${FOCUS_TYPE:-}" ]] && [[ "$VM_NAME" != "''${NATIVE_VM:-}" ]]; then
      TARGET_WS=$WS
      TITLE_PREFIX="[''${FOCUS_TYPE}]"
      log "Focus mode: will relocate $TITLE_PREFIX window to WS$TARGET_WS"
      # Snapshot existing windows with this prefix so we only act on the new one
      EXISTING=$(${pkgs.hyprland}/bin/hyprctl clients -j 2>/dev/null \
        | ${pkgs.jq}/bin/jq -c --arg p "$TITLE_PREFIX" \
          '[.[] | select(.title | startswith($p)) | .address]' \
          2>/dev/null || echo '[]')
      (
        for i in $(seq 1 40); do
          sleep 0.25
          ADDR=$(${pkgs.hyprland}/bin/hyprctl clients -j 2>/dev/null \
            | ${pkgs.jq}/bin/jq -r \
              --arg p "$TITLE_PREFIX" \
              --argjson ex "$EXISTING" \
              '[.[] | select(.title | startswith($p)) | select(.address as $a | ($ex | index($a) | not))] | first | .address // empty' \
              2>/dev/null | head -1)
          if [[ -n "$ADDR" ]]; then
            ${pkgs.hyprland}/bin/hyprctl dispatch movetoworkspacesilent "$TARGET_WS,address:$ADDR" >/dev/null 2>&1 || true
            ${pkgs.hyprland}/bin/hyprctl dispatch focuswindow "address:$ADDR" >/dev/null 2>&1 || true
            break
          fi
        done
      ) &
    fi

    # Send command to VM's waypipe-launch service (vsock:14508).
    printf '%s\n' "$*" \
      | ${pkgs.socat}/bin/socat -T 10 - VSOCK-CONNECT:"$CID":14508
  '';

  # ── vm-select ────────────────────────────────────────────────────────────
  # Wofi picker to switch the active VM on the current workspace.
  # Works on any workspace with multiple VMs (pentest+tasks, or any future
  # workspace that declares more than one VM in the registry).
  # Updates ~/.cache/hydrix/active-vms.json so hypr-ws-app routes to the
  # chosen VM. Also ensures waypipe-connect is running for the selected VM.
  #
  # Usage: vm-select
  #   Bind to e.g. $mod+shift+p in hyprland.nix
  #
  vmSelect = pkgs.writeShellScriptBin "vm-select" ''
        set -euo pipefail

        readonly VM_REGISTRY="${VM_REGISTRY}"
        readonly ACTIVE_VMS_FILE="$HOME/.cache/hydrix/active-vms.json"

        notify() { ${pkgs.libnotify}/bin/notify-send -u normal "$1" "''${2:-}"; }

        # ── Theming (mirrors wofi-launcher / vault-pick) ──────────────────────
        get_wal_color() {
          local key="$1" fallback="$2" color=""
          local wal_json="$HOME/.cache/wal/colors.json"
          if [[ -f "$wal_json" ]]; then
            color=$(${pkgs.jq}/bin/jq -r "$key // empty" "$wal_json" 2>/dev/null)
          fi
          echo "''${color:-$fallback}"
        }

        build_theme() {
          local corner_radius='${vmSelectCornerRadius}'
          local font_size='${vmSelectWofiSize}'
          local font_name='${vmSelectFontFamily}'
          local bg fg accent
          bg=$(get_wal_color '.colors.color0' '#0e0f17')
          fg=$(get_wal_color '.colors.color7' '#e4d1ef')
          accent=$(get_wal_color '.colors.color4' '#f09ea2')
          cat <<EOF
    * {
        font-family: ''${font_name};
        font-size: ''${font_size}px;
        color: ''${fg};
    }

    #window {
        background-color: ''${bg};
        border-radius: ''${corner_radius}px;
        border: 0px solid transparent;
    }

    #outer-box {
        padding: 8px;
    }

    #input {
        background-color: transparent;
        border: none;
        border-bottom: 1px solid ''${accent};
        border-radius: 0;
        padding: 4px 8px;
        margin-bottom: 4px;
        color: ''${fg};
    }

    #scroll { }

    #inner-box {
        padding: 4px;
    }

    #entry {
        padding: 6px 8px;
        border-radius: ''${corner_radius}px;
    }

    #entry:selected {
        background-color: ''${accent};
    }

    #text {
        color: ''${fg};
    }

    #text:selected {
        color: ''${bg};
    }

    #img {
        margin-right: 6px;
    }
    EOF
        }

        # ── Get current workspace ──────────────────────────────────────────────
        WS=$(${pkgs.hyprland}/bin/hyprctl activeworkspace -j 2>/dev/null \
          | ${pkgs.jq}/bin/jq -r '.id' || echo "1")

        if [[ ! -f "$VM_REGISTRY" ]]; then
          notify "No VM registry" "/etc/hydrix/vm-registry.json is missing"
          exit 0
        fi

        # ── All VM names declared for this workspace ───────────────────────────
        WS_VMS=$(${pkgs.jq}/bin/jq -r --argjson w "$WS" \
          'to_entries[] | select(.value.workspace == $w) | .value.vmName' \
          "$VM_REGISTRY" 2>/dev/null)

        if [[ -z "$WS_VMS" ]]; then
          notify "No VMs declared for workspace $WS"
          exit 0
        fi

        # ── Filter to running ones ─────────────────────────────────────────────
        RUNNING=""
        while IFS= read -r vm; do
          [[ -z "$vm" ]] && continue
          systemctl is-active --quiet "microvm@''${vm}.service" 2>/dev/null \
            && RUNNING+="$vm"$'\n' || true
        done <<< "$WS_VMS"
        RUNNING=$(echo "$RUNNING" | ${pkgs.gnugrep}/bin/grep -v '^$' || true)

        if [[ -z "$RUNNING" ]]; then
          notify "No VMs running on workspace $WS"
          exit 0
        fi

        # ── Get the base type key for active-vms.json ──────────────────────────
        # The base type is the shortest registry key for this workspace
        # (e.g. "pentest" rather than "pentest-task1").
        WS_TYPE=$(${pkgs.jq}/bin/jq -r --argjson w "$WS" \
          '[to_entries[] | select(.value.workspace == $w) | .key] | sort_by(length) | first // empty' \
          "$VM_REGISTRY" 2>/dev/null || true)

        # ── Get current active VM ──────────────────────────────────────────────
        mkdir -p "$(dirname "$ACTIVE_VMS_FILE")"
        [[ ! -f "$ACTIVE_VMS_FILE" ]] && echo '{}' > "$ACTIVE_VMS_FILE"
        CURRENT=$(${pkgs.jq}/bin/jq -r \
          --argjson vms "$(echo "$RUNNING" | ${pkgs.jq}/bin/jq -Rn '[inputs]')" \
          'to_entries[] | select((.value | type == "string") and (.value as $v | $vms | index($v) != null)) | .value' \
          "$ACTIVE_VMS_FILE" 2>/dev/null | head -1 || true)

        # ── Build display list (★ for active) ─────────────────────────────────
        DISPLAY_LIST=""
        while IFS= read -r vm; do
          [[ -z "$vm" ]] && continue
          if [[ "$vm" == "$CURRENT" ]]; then
            DISPLAY_LIST+="★ $vm"$'\n'
          else
            DISPLAY_LIST+="  $vm"$'\n'
          fi
        done <<< "$RUNNING"

        # ── Show wofi picker ───────────────────────────────────────────────────
        THEME=$(${pkgs.coreutils}/bin/mktemp /tmp/vm-select-XXXXXX.css)
        build_theme > "$THEME"
        VM_COUNT=$(echo "$RUNNING" | ${pkgs.gnugrep}/bin/grep -c '.' || echo 1)
        SELECTED=$(echo -n "$DISPLAY_LIST" \
          | ${pkgs.wofi}/bin/wofi --show dmenu \
              --style="$THEME" \
              --prompt="WS$WS vm" \
              --lines="$VM_COUNT" \
              --width=${vmSelectWidth} \
              --no-actions \
              2>/dev/null || true)
        ${pkgs.coreutils}/bin/rm -f "$THEME"

        [[ -z "$SELECTED" ]] && exit 0

        # Strip marker prefix
        SELECTED=$(echo "$SELECTED" | ${pkgs.gnused}/bin/sed 's/^★ //; s/^  //')

        # ── Update active-vms.json ─────────────────────────────────────────────
        TMP=$(${pkgs.coreutils}/bin/mktemp)
        ${pkgs.jq}/bin/jq --arg type "$WS_TYPE" --arg vm "$SELECTED" \
          '.[$type] = $vm' "$ACTIVE_VMS_FILE" > "$TMP" \
          && mv "$TMP" "$ACTIVE_VMS_FILE"

        # ── Ensure waypipe-connect is running for the selected VM ─────────────
        if ! pgrep -f "waypipe-connect ''${SELECTED}$" >/dev/null 2>&1; then
          setsid ${waypipeConnect}/bin/waypipe-connect "$SELECTED" \
            </dev/null >"/tmp/waypipe-connect-''${SELECTED}.log" 2>&1 &
          notify "Switched to $SELECTED" "Connecting waypipe"
        else
          notify "Switched to $SELECTED"
        fi
  '';

  # ── vm-push-display-mode ──────────────────────────────────────────────────
  # Pushes a display mode to all running profile VMs, or a specific VM.
  #
  # Usage:
  #   vm-push-display-mode              # push waypipe mode
  #   vm-push-display-mode stop         # stop all display services in VMs
  #   vm-push-display-mode waypipe      # force waypipe mode
  #   vm-push-display-mode browsing     # push mode to one VM
  #
  vmPushDisplayMode = pkgs.writeShellScriptBin "vm-push-display-mode" ''
    set -euo pipefail

    # If first arg is an explicit mode, use it; otherwise default to waypipe.
    if [[ "''${1:-}" =~ ^(stop|waypipe)$ ]]; then
      MODE="$1"
      shift
    else
      MODE="waypipe"
    fi

    push_to_vm() {
      local cid="$1" name="$2"
      local result
      if result=$(printf '%s\n' "$MODE" \
          | ${pkgs.socat}/bin/socat -T5 - VSOCK-CONNECT:"$cid":14509 2>/dev/null); then
        echo "[$name] display-mode → $MODE ($result)"
      else
        echo "[$name] not reachable (not running?)" >&2
      fi
    }

    if [[ $# -ge 1 ]]; then
      # Specific profile name given
      PROFILE="$1"
      CID=$(${pkgs.jq}/bin/jq -r \
        --arg p "$PROFILE" '.[$p].cid // empty' "${VM_REGISTRY}" 2>/dev/null)
      if [[ -z "$CID" ]]; then
        echo "Unknown profile: $PROFILE" >&2
        exit 1
      fi
      push_to_vm "$CID" "$PROFILE"
    else
      # All profile VMs (workspace != null)
      while IFS= read -r entry; do
        CID=$(echo "$entry" | ${pkgs.jq}/bin/jq -r '.cid')
        NAME=$(echo "$entry" | ${pkgs.jq}/bin/jq -r '.name')
        push_to_vm "$CID" "$NAME"
      done < <(${pkgs.jq}/bin/jq -rc \
        'to_entries[] | select(.value.workspace != null) | {cid: .value.cid, name: .key}' \
        "${VM_REGISTRY}" 2>/dev/null)
    fi
  '';

  # ── waypipe-connect-all ───────────────────────────────────────────────────
  # Auto-start waypipe-connect for all currently-running profile VMs.
  # Called at Hyprland startup. Spawns one background poller per running
  # VM; each poller sends PING until it gets OK, then immediately starts
  # waypipe-connect. No timeouts - VM readiness is the only gate.
  waypipeConnectAll = pkgs.writeShellScriptBin "waypipe-connect-all" ''
    set -euo pipefail

    if [[ ! -f "${VM_REGISTRY}" ]]; then
      exit 0
    fi

    # A unit runs exactly while systemd keeps this symlink (no D-Bus call).
    running() { [[ -L "/run/systemd/units/invocation:microvm@$1.service" ]]; }

    wait_and_connect() {
      local vm_name="$1" cid="$2" tries=0 tick
      # read -t on a pipe nobody writes to: a fork-free sleep.
      exec {tick}<> <(:)

      # Poll until the VM answers PING with OK. Stops if the VM stops; after
      # a minute without an answer (stuck or slow boot) polls every 5s.
      while running "$vm_name"; do
        resp=$(printf 'PING\n' \
          | ${pkgs.socat}/bin/socat -T2 - VSOCK-CONNECT:"$cid":14509 2>/dev/null || true)
        [[ "$resp" == "OK" ]] && break
        tries=$((tries + 1))
        if ((tries < 120)); then read -rt 0.5 -u "$tick" || true; else read -rt 5 -u "$tick" || true; fi
      done
      running "$vm_name" || return 0

      # Spawn waypipe-connect if not already running.
      if ! pgrep -f "waypipe-connect ''${vm_name}$" >/dev/null 2>&1; then
        setsid ${waypipeConnect}/bin/waypipe-connect "$vm_name" \
          </dev/null >"/tmp/waypipe-connect-''${vm_name}.log" 2>&1 &
      fi
    }

    # Only VMs with a display: infra VMs such as the router have a workspace
    # for their console but no display-mode service to answer PING.
    while IFS= read -r entry; do
      VM_NAME=$(echo "$entry" | ${pkgs.jq}/bin/jq -r '.name')
      CID=$(echo "$entry" | ${pkgs.jq}/bin/jq -r '.cid')

      if running "$VM_NAME"; then
        wait_and_connect "$VM_NAME" "$CID" &
      fi
    done < <(${pkgs.jq}/bin/jq -rc \
      'to_entries[] | select(.value.workspace != null and .value.hasDisplay == true) | {cid: .value.cid, name: .value.vmName}' \
      "${VM_REGISTRY}" 2>/dev/null)
  '';

  # ── exit-wayland ──────────────────────────────────────────────────────────
  # Gracefully exit Hyprland from any terminal.
  # Kills all host-side waypipe-connect sessions, unsets WAYLAND_DISPLAY from
  # the systemd user environment, then exits the compositor.
  #
  exitWayland = pkgs.writeShellScriptBin "exit-wayland" ''
    echo "Killing host waypipe sessions..."
    pkill -f "waypipe-connect" 2>/dev/null || true
    pkill -f "waypipe.*--vsock.*client" 2>/dev/null || true

    # Signal VMs to stop their display services in the background - waypipe is
    # already dead so VMs notice the disconnect regardless. No need to block exit.
    vm-push-display-mode stop >/dev/null 2>&1 &

    systemctl --user unset-environment WAYLAND_DISPLAY DISPLAY 2>/dev/null || true

    if hyprctl instances 2>/dev/null | grep -q .; then
      hyprctl dispatch exit 2>/dev/null || true
    else
      echo "No Wayland session running" >&2
    fi
  '';

  # Everything a VM sends is untrusted. The VM name is resolved from the vsock
  # peer CID (set by socat), never from the payload, and only registry entries
  # with notifyForward = true are accepted. Fields are length-capped and
  # markup-escaped (swaync renders Pango markup), URL prefixes are broken
  # with a zero-width space so the host never offers VM-supplied links (or
  # file:// paths) to its browser, urgency is capped at
  # normal so a VM cannot pin sticky critical popups, and a per-VM lock drops
  # anything beyond one notification per second.
  #
  # The summary is tagged "[vm] ", matching waypipe's window-title prefix, and
  # the category is set to hydrix-vm-<vm> so swaync draws that VM's border
  # gradient (theming/programs/swaync.nix). Both come from the CID-resolved
  # name, never from the VM, which cannot set a category through this relay.
  notifyForwardScript = pkgs.writeShellScript "vm-notify-forward" ''
    set -u
    jq=${pkgs.jq}/bin/jq
    cid=''${SOCAT_PEERADDR:-}
    vm=$($jq -r --arg cid "$cid" \
      'to_entries[] | select((.value.cid | tostring) == $cid and .value.notifyForward == true) | .key' \
      ${VM_REGISTRY} 2>/dev/null | head -n1)
    if [ -z "$vm" ]; then
      echo "rejected notification from CID ''${cid:-unknown}" >&2
      exit 0
    fi

    exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/vm-notify-$vm.lock"
    ${pkgs.util-linux}/bin/flock -n 9 || exit 0

    line=$(${pkgs.coreutils}/bin/timeout 1 head -c 8192 | head -n1)
    {
      IFS= read -r -d "" app
      IFS= read -r -d "" summary
      IFS= read -r -d "" body
      IFS= read -r -d "" urgency
    } < <(printf '%s' "$line" | $jq --raw-output0 '
      def clean(n): (. // "" | tostring | .[0:n]
        | gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;")
        | gsub("(?<p>://|mailto:|www\\.)"; "\(.p[0:1])​\(.p[1:])"; "i"));
      (.app_name | clean(64)), (.summary | clean(200)), (.body | clean(1000)),
      (if .urgency == "low" then "low" else "normal" end)
    ' 2>/dev/null) || exit 0

    # The category stays the registry key (swaync's border CSS is per key); the text shows the
    # label (pentest-google for an engagement-named task slot).
    label=$(${vmLabel}/bin/hydrix-vm-label "$vm" 2>/dev/null || echo "$vm")
    ${pkgs.libnotify}/bin/notify-send -u "$urgency" --app-name="$app" --category="hydrix-vm-$vm" -- "[$label] $summary" "$body"
    sleep 1
  '';

  # Audio connections reach the desktop's PipeWire session, so only VMs that
  # opted in (meta.nix audio = true, mirrored in the registry) get through.
  # The VM is resolved from the vsock peer CID, never from anything it sends.
  pulseGateScript = pkgs.writeShellScript "vm-pulse-gate" ''
    set -u
    cid=''${SOCAT_PEERADDR:-}
    vm=$(${pkgs.jq}/bin/jq -r --arg cid "$cid" \
      'to_entries[] | select((.value.cid | tostring) == $cid and .value.audio == true) | .key' \
      ${VM_REGISTRY} 2>/dev/null | ${pkgs.coreutils}/bin/head -n1)
    if [ -z "$vm" ]; then
      echo "rejected audio connection from CID ''${cid:-unknown}" >&2
      exit 0
    fi
    exec ${pkgs.socat}/bin/socat STDIO "UNIX-CONNECT:''${XDG_RUNTIME_DIR}/pulse/native"
  '';
in
  lib.mkIf config.hydrix.hyprland.enable {
    environment.systemPackages = [
      waypipeConnect
      vmLabel
      vmLabelRules
      waypipeConnectAll
      hyprWsApp
      vmSelect
      vmPushDisplayMode
      exitWayland
      waypipeHost
      pkgs.socat
      pkgs.cliphist
      pkgs.wl-clipboard
    ];

    # ── Audio forwarding for waypipe VMs ─────────────────────────────────────
    # waypipe carries Wayland display only; audio travels over a parallel vsock
    # channel (port 14505). VMs connect to host CID 2 on vsock:14505 and get
    # proxied directly to the PipeWire PulseAudio Unix socket.
    #
    # Anonymous auth on the Unix socket: VM clients won't have the host PA cookie,
    # and without auth.anonymous PipeWire silently degrades them to an isolated
    # null-sink session. Which VMs may connect at all is decided by
    # pulseGateScript (meta.nix audio = true), not by the socket.

    # PipeWire: accept anonymous connections on the PA Unix socket
    services.pipewire.extraConfig.pipewire-pulse."10-vm-audio" = {
      "pulse.properties" = {
        "server.address" = [
          {
            "address" = "unix:native";
            "auth.anonymous" = true;
          }
        ];
      };
    };

    # Bridge vsock:14505 → PipeWire PA Unix socket, for opted-in VMs only
    systemd.user.services.pulse-vsock = {
      description = "PulseAudio vsock bridge for waypipe VMs (port 14505)";
      wantedBy = ["default.target"];
      after = ["pipewire-pulse.service"];
      serviceConfig = {
        ExecStart = "${pkgs.socat}/bin/socat VSOCK-LISTEN:14505,reuseaddr,fork,max-children=8 EXEC:${pulseGateScript}";
        Restart = "always";
        RestartSec = "3s";
      };
    };

    # ── Notification forwarding for waypipe VMs ───────────────────────────────
    # One listener serves every VM; per-VM authorization happens in
    # notifyForwardScript against the registry's notifyForward flag, which is
    # the same meta.nix value that enables the VM-side relay.
    systemd.user.services.vm-notify-relay = {
      description = "VM notification relay listener (vsock:14518)";
      wantedBy = ["default.target"];
      serviceConfig = {
        ExecStart = "${pkgs.socat}/bin/socat VSOCK-LISTEN:14518,reuseaddr,fork,max-children=8 EXEC:${notifyForwardScript}";
        Restart = "always";
        RestartSec = "3s";
      };
    };
  }
