# Waybar Configuration - Island style
#
# Top LEFT:  workspaces  workspace-desc  focus
# Top RIGHT: pomo  sync  git  shards  vms  volume  temp  cpu  ram  fs  uptime  clock
# Bot LEFT:  power-profile  battery  rproc  cproc
# Bot RIGHT: rproc-bottom  cproc-bottom  vm-ram  vm-cpu  vm-sync-dev  vm-sync-stg  vm-fs  wifi-sync  vm-tun  vm-up
#
# Colors: ~/.config/waybar/colors.css  (written by hypr-apply-colors from wal)
# Scripts: pkgs.writeShellScript → nix store paths
#
# Gap geometry:
#   gaps_in  = gaps/2  (two windows each contribute → visual gap = gaps)
#   gaps_out = gaps    (from screen edge / exclusive zone to window)
#   exclusive-zone = barHeight + gaps  (Hyprland sees bar bottom as usable-area boundary)
#   margin-* = gaps    (screen edge to bar visual edge)
#   Result: uniform gaps px everywhere - screen-to-bar, bar-to-window, window-to-window
#
# To add modules, edit this file directly and add them to modules-right.
# Audio pills call the `audio` command; hardware that needs its own handling
# replaces it per machine via hydrix.audio.cli (modules/audio.nix).
#
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  fontFamily = config.hydrix.graphical.font.family or "Iosevka";
  fontSizeNum = let
    base = config.hydrix.graphical.font.size or 12;
    relation = config.hydrix.graphical.font.relations.waybar or 1.0;
    raw = builtins.floor (base * relation);
  in
    if raw < 11
    then 11
    else raw;
  fontSize = toString fontSizeNum;
  gaps = config.hydrix.graphical.ui.gaps or 10;
  # Pill internal padding scales with gaps (was hardcoded 3px, 0.3 solved to reproduce
  # that exact value at the previous default gaps=10).
  pillPaddingV = builtins.ceil (gaps * 0.3);
  pillPaddingH = 10;
  # Pill content height scales with font size (1.5 line-height factor solved to reproduce
  # the previous hardcoded 23px at the previous default fontSize=11, pillPaddingV=3).
  # Island modules float with pillVMargin on each side - bar height scales accordingly
  barHeight = builtins.ceil (fontSizeNum * 1.5) + 2 * pillPaddingV + 2 * pillVMargin;
  pillRadius = let
    ui = config.hydrix.graphical.ui;
  in
    toString (
      if ui.pillRadius != null
      then ui.pillRadius
      else builtins.floor (ui.cornerRadius * ui.pillRadiusScale)
    );
  pillBorder = toString (config.hydrix.graphical.ui.border or 2);
  # Pill fill is color0 at the shared overlay opacity; text stays opaque.
  pillOpacity = let
    o = config.hydrix.graphical.ui.opacity;
  in
    toString (o.overlayOverrides.waybar or o.overlay);
  pillShadow = config.hydrix.graphical.scaling.computed.shadow {
    blur = 4;
    alpha = 0.5;
  };
  # pillVMargin = gaps is the key invariant that makes all gaps uniform:
  #   screen→pill-top  = margin-top(0) + pillVMargin     = gaps
  #   pill-bottom→win  = actual_surface - pill_bottom    = pillVMargin = gaps
  #   screen→win-side  = gaps_out                        = gaps
  #   screen→pill-side = margin-left + pillHMargin       = gaps
  #   inner visual     = 2 * gaps_in ≈ gaps (exact for even gaps values)
  pillHMargin = 2;
  pillVMargin = gaps;
  homeDir = "/home/${username}";

  # Hydrix metrics timing
  hostPollInterval = toString (config.hydrix.vmMetrics.hostPollInterval or 5);
  staleThreshold = toString (config.hydrix.vmMetrics.staleThreshold   or 15);
  configDir = config.hydrix.paths.configDir or "${homeDir}/hydrix-config";
  barType = config.hydrix.graphical.waybar.barType or "dualbar";

  shouldActivate =
    (config.hydrix.hyprland.enable or false)
    && (config.hydrix.graphical.enable or false);
  isVM = (config.hydrix.vmType or null) != null && (config.hydrix.vmType or null) != "host";

  # ── Scripts ───────────────────────────────────────────────────────────────
  # Use pkgs.writeShellScript → clean nix store paths in JSON, no inline escaping.

  # Persistent modules (no `interval`): each prints a line when its value
  # changes and otherwise blocks on an event source, so nothing forks while
  # idle. `restart-interval` brings one back if its event source goes away.
  # `read -t` on a pipe nobody writes to is a fork-free sleep.

  # Active workspace label, on Hyprland workspace/monitor events and on
  # `ws-name` renames (files in /tmp/ws-names).
  workspaceDescScript = pkgs.writeShellScript "waybar-workspace-desc" ''
    VM_REGISTRY="/etc/hydrix/vm-registry.json"
    NAMES=/tmp/ws-names
    mkdir -p "$NAMES"
    declare -A labels
    if [ -f "$VM_REGISTRY" ]; then
      while IFS=$'\t' read -r w l; do
        [ -n "$w" ] && [ -z "''${labels[$w]+set}" ] && labels[$w]=$l
      done < <(${pkgs.jq}/bin/jq -r 'to_entries[] | select(.value.workspace != null)
        | "\(.value.workspace)\t\(.value.label // "")"' "$VM_REGISTRY")
    fi
    emit() {
      local ws desc=""
      ws=$(hyprctl activeworkspace -j 2>/dev/null | ${pkgs.jq}/bin/jq -r '.id // empty')
      if [ -n "$ws" ] && [ -f "$NAMES/$ws" ]; then
        read -r desc < "$NAMES/$ws" || true
      else
        case "$ws" in
          1) desc="HOST" ;;
          10) desc="ROUTER" ;;
          "") ;;
          *) desc=''${labels[$ws]:-} ;;
        esac
      fi
      echo "$desc"
    }
    emit
    sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"
    { ${pkgs.socat}/bin/socat -u "UNIX-CONNECT:$sock" - &
      ${pkgs.inotify-tools}/bin/inotifywait -mq -e close_write,delete,moved_to "$NAMES" &
      wait; } | while read -r line; do
      case "$line" in "workspace>>"* | "focusedmon>>"* | "$NAMES"*) emit ;; esac
    done
  '';

  focusScript = pkgs.writeShellScript "waybar-focus" ''
    DIR="$HOME/.cache/hydrix"
    mkdir -p "$DIR"
    emit() {
      local profile=""
      [ -f "$DIR/focus-mode" ] && read -r profile < "$DIR/focus-mode"
      if [ -n "$profile" ]; then echo "FOCUS ''${profile^^}"; else echo; fi
    }
    emit
    ${pkgs.inotify-tools}/bin/inotifywait -mq -e close_write,create,delete,moved_to,moved_from --format %f "$DIR" \
      | while read -r f; do [ "$f" = focus-mode ] && emit; done
  '';

  # Ticks once a second only while a timer counts down; otherwise waits for
  # the state file to appear or change.
  pomoScript = pkgs.writeShellScript "waybar-pomo" ''
    STATE_FILE="/tmp/pomodoro_state"
    exec {tick}<> <(:)
    while :; do
      if [ ! -f "$STATE_FILE" ]; then
        echo
        ${pkgs.inotify-tools}/bin/inotifywait -qq -e create,close_write,moved_to --include 'pomodoro_state$' /tmp
        continue
      fi
      read -r state start_time < "$STATE_FILE"
      printf -v now '%(%s)T' -1
      if [[ "$state" == PAUSED_* ]]; then
        remaining="$start_time"
        printf 'POMO %s %02d:%02d ⏸\n' "''${state#PAUSED_}" $((remaining / 60)) $((remaining % 60))
      else
        [ "$state" = "WORK" ] && duration=1500 || duration=300
        remaining=$((duration - (now - start_time)))
        if [ "$remaining" -gt 0 ]; then
          printf 'POMO %s %02d:%02d\n' "$state" $((remaining / 60)) $((remaining % 60))
          read -rt 1 -u "$tick" || true
          continue
        fi
        next="WORK"
        [ "$state" = "WORK" ] && next="PAUSE"
        echo "POMO ''${next}!"
      fi
      # Paused or expired: nothing changes until the state file does.
      ${pkgs.inotify-tools}/bin/inotifywait -qq -e close_write,delete_self,move_self "$STATE_FILE" || true
    done
  '';

  syncScript = pkgs.writeShellScript "waybar-sync" ''
    VM_REGISTRY="/etc/hydrix/vm-registry.json"
    [ -f "$VM_REGISTRY" ] || exit 0
    count=0
    while IFS= read -r profile; do
      vm_name=$(jq -r --arg p "$profile" '.[$p].vmName // empty' "$VM_REGISTRY" 2>/dev/null)
      [ -z "$vm_name" ] && continue
      systemctl is-active --quiet "microvm@$vm_name.service" 2>/dev/null || continue
      cid=$(jq -r --arg p "$profile" '.[$p].cid // empty' "$VM_REGISTRY" 2>/dev/null)
      [ -z "$cid" ] && continue
      response=$(echo "list" | timeout 2 socat - "VSOCK-CONNECT:$cid:14502" 2>/dev/null)
      [ -z "$response" ] && continue
      n=$(echo "$response" | jq -r '.packages | length' 2>/dev/null) || n=0
      count=$((count + n))
    done < <(jq -r 'keys[]' "$VM_REGISTRY" 2>/dev/null)
    [ "$count" -eq 0 ] && exit 0
    echo "SYNC $count"
  '';

  gitScript = pkgs.writeShellScript "waybar-git" ''
    count=$(git -C ${configDir} status --porcelain 2>/dev/null | wc -l) || count=0
    [ "$count" -ge 10 ] && class="active" || class=""
    ${pkgs.jq}/bin/jq -cn --arg t "GIT $count" --arg c "$class" '{"text":$t,"class":$c}'
  '';

  # Running microVM count: systemd keeps /run/systemd/units/invocation:<unit>
  # exactly while a unit runs, so count those and recount on create/delete.
  shardsScript = pkgs.writeShellScript "waybar-shards" ''
    dir=/run/systemd/units
    emit() {
      local units=("$dir"/invocation:microvm@*)
      if [ -L "''${units[0]}" ]; then echo "SHARDS ''${#units[@]}"; else echo; fi
    }
    emit
    ${pkgs.inotify-tools}/bin/inotifywait -mq -e create,delete --include 'invocation:microvm@' "$dir" \
      | while read -r _; do
        while read -rt 0.2 _; do :; done
        emit
      done
  '';

  # Running libvirt VM count. Every virsh call is a libvirt connection with
  # its own polkit authorization, so instead of polling, one `virsh event`
  # connection waits for lifecycle events and the count is redone on each.
  vmsScript = pkgs.writeShellScript "waybar-vms" ''
    if ! command -v virsh >/dev/null 2>&1; then
      echo
      exec ${pkgs.coreutils}/bin/sleep infinity
    fi
    uri=qemu:///system
    emit() {
      local n=0 name
      while read -r name; do [ -n "$name" ] && n=$((n + 1)); done \
        < <(virsh --connect "$uri" list --state-running --name 2>/dev/null)
      if [ "$n" -gt 0 ]; then echo "VMS $n"; else echo; fi
    }
    emit
    virsh --connect "$uri" event --loop --event lifecycle 2>/dev/null \
      | while read -r _; do
        while read -rt 0.5 _; do :; done
        emit
      done
    # libvirtd unreachable: don't let waybar's restart-interval turn this
    # into a fast retry loop.
    ${pkgs.coreutils}/bin/sleep 60
  '';

  # Host top-CPU process
  cprocDynamicScript = pkgs.writeShellScript "waybar-cproc-dynamic" ''
    top_line=$(${pkgs.procps}/bin/ps aux --sort=-%cpu 2>/dev/null | ${pkgs.gawk}/bin/awk 'NR==2 {print $11, $3}')
    proc=$(echo "$top_line" | ${pkgs.gawk}/bin/awk '{print $1}' | ${pkgs.gnused}/bin/sed 's:.*/::' | ${pkgs.coreutils}/bin/cut -c1-12 | ${pkgs.coreutils}/bin/tr '[:lower:]' '[:upper:]')
    pct=$(echo "$top_line" | ${pkgs.gawk}/bin/awk '{printf "%.0f", $2}')
    [ -z "$proc" ] && echo "CPROC IDLE" || echo "CPROC $proc $pct%"
  '';

  # Host top-RAM process
  rprocDynamicScript = pkgs.writeShellScript "waybar-rproc-dynamic" ''
    top_line=$(${pkgs.procps}/bin/ps aux --sort=-%mem 2>/dev/null | ${pkgs.gawk}/bin/awk 'NR==2 {print $11, $6}')
    proc=$(echo "$top_line" | ${pkgs.gawk}/bin/awk '{print $1}' | ${pkgs.gnused}/bin/sed 's:.*/::' | ${pkgs.coreutils}/bin/head -1 | ${pkgs.gnused}/bin/sed 's:.*/::' | ${pkgs.coreutils}/bin/cut -c1-12 | ${pkgs.coreutils}/bin/tr '[:lower:]' '[:upper:]')
    kb=$(echo "$top_line" | ${pkgs.gawk}/bin/awk '{print $2}')
    mb=$((kb / 1024))
    [ -z "$proc" ] && echo "RPROC IDLE" || echo "RPROC $proc ''${mb}M"
  '';

  # VM cache helper: emits nothing if offline/stale; otherwise sets CACHE var and continues
  # VM metric pills (one persistent reader per pill, field as argument):
  # prints on start and each time hydrix-vm-poller replaces its cache, hides
  # the pill when no VM is focused or the cache goes stale (read timeout, so
  # no clock polling). Parsing uses bash builtins only.
  vmMetricScript = pkgs.writeShellScript "waybar-vm-metric" ''
    field=$1
    CACHE="/tmp/hydrix-metrics-current"
    STALE=${staleThreshold}
    case "$field" in cpu | ram) json=1 ;; *) json=0 ;; esac
    hide() { if [ "$json" = 1 ]; then echo '{"text":""}'; else echo; fi; }
    render() {
      local -A m=()
      local k v u now text="" class="" t p a
      [ -f "$CACHE" ] || { hide; return; }
      while IFS='=' read -r k v; do m[$k]=$v; done < "$CACHE"
      # Numbers only before any arithmetic (the poller already filters).
      for k in updated hostcpu cpu ram rammb fs; do
        [[ -z ''${m[$k]-} || ''${m[$k]} =~ ^[0-9]+$ ]] || { hide; return; }
      done
      printf -v now '%(%s)T' -1
      u=''${m[updated]:-0}
      if [ "''${m[vm_online]:-}" != 1 ] || ((now - u > STALE)); then hide; return; fi
      case "$field" in
        cpu)
          v=''${m[hostcpu]:-}
          [ -n "$v" ] || { hide; return; }
          t=$(((v + 5) / 10))
          text="VCPU $((t / 10)).$((t % 10))"
          ((v >= 50)) && class=high
          ;;
        ram)
          v=''${m[ram]:-}
          [ -n "$v" ] || { hide; return; }
          t=$(((''${m[rammb]:-0} * 10 + 512) / 1024))
          text="VRAM $((t / 10)).$((t % 10))GB"
          ((v >= 50)) && class=high
          ;;
        fs) v=''${m[fs]:-}; [ -n "$v" ] && text="FS $v%" ;;
        fs-high) v=''${m[fs]:-}; [ -n "$v" ] && ((v >= 50)) && text="FS $v%" ;;
        syncdev) v=''${m[syncdev]:-}; [ -n "$v" ] && [ "$v" != 0 ] && text="DEV $v" ;;
        syncstg) v=''${m[syncstg]:-}; [ -n "$v" ] && [ "$v" != 0 ] && text="STG $v" ;;
        tun) v=''${m[tun]:-}; [ -n "$v" ] && [ "$v" != none ] && text="TUN $v" ;;
        up) v=''${m[uptime]:-}; [ -n "$v" ] && text="UP $v" ;;
        cproc | rproc)
          if [ "$field" = cproc ]; then v=''${m[top]:-}; else v=''${m[topmem]:-}; fi
          [ -n "$v" ] || { hide; return; }
          read -r p a _ <<< "$v"
          p=''${p^^}
          p=''${p:0:12}
          if [ "$field" = cproc ]; then text="CPROC $p $a%"; else text="RPROC $p ''${a}MB"; fi
          ;;
      esac
      if [ "$json" = 1 ]; then
        printf '{"text":"%s","class":"%s"}\n' "$text" "$class"
      else
        echo "$text"
      fi
    }
    render
    ${pkgs.inotify-tools}/bin/inotifywait -mq -e moved_to,close_write --include 'hydrix-metrics-current$' /tmp \
      | while :; do
        if read -rt "$STALE" _; then
          render
        else
          hide
          read -r _ || exit 0
          render
        fi
      done
  '';

  # VM metrics poller - polls current workspace VM every hostPollInterval seconds.
  # Writes per-VM files to /tmp/hydrix-metrics-<profile> and maintains a
  # /tmp/hydrix-metrics-current symlink that all VM modules read from.
  vmPollerScript = pkgs.writeShellScript "hydrix-vm-poller" ''
    VM_REGISTRY="/etc/hydrix/vm-registry.json"
    CURRENT_LINK="/tmp/hydrix-metrics-current"

    # The VM's reply is untrusted: keep only known keys whose values have the
    # expected form. Host-side keys are written after these, so a VM line can
    # never override them.
    _sanitize() {
      local k v name val
      while IFS='=' read -r k v; do
        case "$k" in
          cpu | ram | rammb | availmb | fs | syncdev | syncstg)
            [[ $v =~ ^[0-9]{1,10}$ ]] && printf '%s=%s\n' "$k" "$v"
            ;;
          uptime) [[ $v =~ ^[0-9DHM\ ]{1,20}$ ]] && printf 'uptime=%s\n' "$v" ;;
          tun) [[ $v =~ ^[A-Za-z0-9._-]{1,32}$ ]] && printf 'tun=%s\n' "$v" ;;
          top | topmem)
            val=''${v##* }
            name=''${v% *}
            name=''${name//[^A-Za-z0-9._-]/_}
            [[ $val =~ ^[0-9]{1,10}$ && -n $name ]] && printf '%s=%s %s\n' "$k" "''${name:0:16}" "$val"
            ;;
        esac
      done
    }

    _get_workspace() {
      ${pkgs.hyprland}/bin/hyprctl activeworkspace -j 2>/dev/null \
        | ${pkgs.jq}/bin/jq -r '.id // empty' | ${pkgs.coreutils}/bin/head -1
    }

    while true; do
      ws=$(_get_workspace)

      if [ -z "$ws" ] || ! printf '%s' "$ws" | ${pkgs.gnugrep}/bin/grep -qE '^[0-9]+$'; then
        ${pkgs.coreutils}/bin/rm -f "$CURRENT_LINK"
        ${pkgs.coreutils}/bin/sleep ${hostPollInterval}
        continue
      fi

      # Focus mode: if set, poll the focused VM type regardless of current workspace
      profile="" cid="" vm_name=""
      FOCUS_FILE="$HOME/.cache/hydrix/focus-mode"
      if [ -f "$FOCUS_FILE" ]; then
        focus_type=$(cat "$FOCUS_FILE")
        profile=$(${pkgs.jq}/bin/jq -r --arg t "$focus_type" \
          'to_entries[] | select(.key == $t) | .key' \
          "$VM_REGISTRY" 2>/dev/null | ${pkgs.coreutils}/bin/head -1)
        cid=$(${pkgs.jq}/bin/jq -r --arg t "$focus_type" \
          'to_entries[] | select(.key == $t) | .value.cid' \
          "$VM_REGISTRY" 2>/dev/null | ${pkgs.coreutils}/bin/head -1)
        vm_name=$(${pkgs.jq}/bin/jq -r --arg t "$focus_type" \
          'to_entries[] | select(.key == $t) | .value.vmName' \
          "$VM_REGISTRY" 2>/dev/null | ${pkgs.coreutils}/bin/head -1)
      fi

      # Fall back to workspace-based lookup if focus mode is off or type not found
      if [ -z "$profile" ] || [ "$profile" = "null" ]; then
        profile=$(${pkgs.jq}/bin/jq -r --argjson w "$ws" \
          'to_entries[] | select(.value.workspace == $w) | .key' \
          "$VM_REGISTRY" 2>/dev/null | ${pkgs.coreutils}/bin/head -1)
        cid=$(${pkgs.jq}/bin/jq -r --argjson w "$ws" \
          'to_entries[] | select(.value.workspace == $w) | .value.cid' \
          "$VM_REGISTRY" 2>/dev/null | ${pkgs.coreutils}/bin/head -1)
        vm_name=$(${pkgs.jq}/bin/jq -r --argjson w "$ws" \
          'to_entries[] | select(.value.workspace == $w) | .value.vmName' \
          "$VM_REGISTRY" 2>/dev/null | ${pkgs.coreutils}/bin/head -1)
      fi

      if [ -z "$profile" ] || [ "$profile" = "null" ]; then
        ${pkgs.coreutils}/bin/rm -f "$CURRENT_LINK"
        ${pkgs.coreutils}/bin/sleep ${hostPollInterval}
        continue
      fi

      metric_file="/tmp/hydrix-metrics-$profile"
      tmp_file="$metric_file.tmp"
      now=$(${pkgs.coreutils}/bin/date +%s)

      if ! /run/current-system/sw/bin/systemctl is-active --quiet "microvm@$vm_name" 2>/dev/null; then
        printf 'ws=%s\ncid=%s\nvm_name=%s\nvm_online=0\nupdated=%s\n' \
          "$ws" "$cid" "$vm_name" "$now" > "$tmp_file"
        ${pkgs.coreutils}/bin/mv "$tmp_file" "$metric_file"
        ${pkgs.coreutils}/bin/ln -sfn "$metric_file" "$CURRENT_LINK"
        ${pkgs.coreutils}/bin/sleep ${hostPollInterval}
        continue
      fi

      response=$(echo "all" | ${pkgs.coreutils}/bin/timeout 1 ${pkgs.socat}/bin/socat - "VSOCK-CONNECT:$cid:14501" 2>/dev/null | ${pkgs.coreutils}/bin/head -c 4096)
      if [ -n "$response" ]; then
        { _sanitize <<< "$response"
          printf 'ws=%s\ncid=%s\nvm_name=%s\nvm_online=1\nupdated=%s\n' "$ws" "$cid" "$vm_name" "$now"
        } > "$tmp_file"
      else
        printf 'ws=%s\ncid=%s\nvm_name=%s\nvm_online=0\nupdated=%s\n' \
          "$ws" "$cid" "$vm_name" "$now" > "$tmp_file"
      fi
      ${pkgs.coreutils}/bin/mv "$tmp_file" "$metric_file"
      ${pkgs.coreutils}/bin/ln -sfn "$metric_file" "$CURRENT_LINK"

      ${pkgs.coreutils}/bin/sleep ${hostPollInterval}
    done
  '';

  wifiSyncScript = pkgs.writeShellScript "waybar-wifi-sync" ''
    ROUTER_ALL_CACHE="/tmp/hydrix-eww-router-all.json"
    poll=""
    if [ -f "$ROUTER_ALL_CACHE" ]; then
      age=$(( $(${pkgs.coreutils}/bin/date +%s) - $(${pkgs.coreutils}/bin/stat -c %Y "$ROUTER_ALL_CACHE" 2>/dev/null || echo 0) ))
      [ "$age" -lt 15 ] && poll=$(${pkgs.jq}/bin/jq -c '.wifi' "$ROUTER_ALL_CACHE" 2>/dev/null)
    fi
    if [ -z "$poll" ]; then
      poll=$(echo "POLL" | ${pkgs.coreutils}/bin/timeout 2 \
        ${pkgs.socat}/bin/socat -t2 - VSOCK-CONNECT:200:14506 2>/dev/null)
    fi
    [ -z "$poll" ] && exit 0

    current=$(echo "$poll" | ${pkgs.jq}/bin/jq -r '.current // ""' 2>/dev/null)
    [ -z "$current" ] && exit 0

    pending=$(wifi-sync count "$poll" 2>/dev/null || echo 0)

    if [ "$pending" -gt 0 ]; then
      ${pkgs.jq}/bin/jq -cn \
        --arg t "WIFI +$pending" \
        --arg tt "$pending unsaved network(s) - run: wifi-sync pull" \
        --arg c "unsaved" \
        '{"text":$t,"tooltip":$tt,"class":$c}'
    else
      ${pkgs.jq}/bin/jq -cn \
        --arg t "WIFI $current" \
        '{"text":$t}'
    fi
  '';

  # Reads the cache /tmp/hydrix-gc-status, refreshed every 30min by the
  # hydrix-gc-check user timer (see host/microvm/default.nix) - never runs
  # `nix eval` itself, that would be too expensive for a UI poll interval.
  gcStatusScript = pkgs.writeShellScript "waybar-gc-status" ''
    CACHE="/tmp/hydrix-gc-status"
    [ -f "$CACHE" ] || exit 0
    count=$(${pkgs.jq}/bin/jq -r '.count // 0' "$CACHE" 2>/dev/null) || exit 0
    [ "$count" -eq 0 ] && exit 0
    names=$(${pkgs.jq}/bin/jq -r '.names | join(", ")' "$CACHE" 2>/dev/null)
    ${pkgs.jq}/bin/jq -cn \
      --arg t "GC +$count" \
      --arg tt "$count orphaned VM dir(s): $names - run: shard gc" \
      --arg c "unsaved" \
      '{"text":$t,"tooltip":$tt,"class":$c}'
  '';

  # Appends " HH:MM" to $time_suffix when a charge/discharge rate is available.
  # Reads $status (already set by the caller). Sourced into batteryScript and
  # monoBatteryScript so the estimate shares the BAT/CHR pill instead of its own.
  _batteryTimeSuffix = ''
    time_suffix=""
    power=$(cat /sys/class/power_supply/BAT*/power_now 2>/dev/null | head -1)
    if [ -n "$power" ] && [ "$power" -gt 0 ]; then
      energy_now=$(cat /sys/class/power_supply/BAT*/energy_now 2>/dev/null | head -1)
      remaining=""
      case "$status" in
        Discharging) remaining=$energy_now ;;
        Charging)
          energy_full=$(cat /sys/class/power_supply/BAT*/energy_full 2>/dev/null | head -1)
          remaining=$((energy_full - energy_now))
          ;;
      esac
      if [ -n "$remaining" ]; then
        mins=$((remaining * 60 / power))
        [ "$mins" -gt 0 ] && time_suffix=" - $(printf '%02d:%02d' $((mins/60)) $((mins%60)))"
      fi
    fi
  '';

  powerProfileScript = pkgs.writeShellScript "waybar-power-profile" ''
    STATE_FILE="/run/hydrix/power-mode-state"
    if [ -f "$STATE_FILE" ]; then
      profile=$(cat "$STATE_FILE")
    else
      profile=$(powerprofilesctl get 2>/dev/null \
        || cat /sys/firmware/acpi/platform_profile 2>/dev/null \
        || echo "?")
    fi
    case "$profile" in
      performance)    echo "PWR PERF" ;;
      balanced|auto)  echo "PWR BAL"  ;;
      powersave|power-saver|low-power) echo "PWR SAVE" ;;
      cooldown)       echo "PWR COOL" ;;
      *)              echo "PWR $(echo "$profile" | tr '[:lower:]' '[:upper:]')" ;;
    esac
  '';

  hostCpuScript = pkgs.writeShellScript "waybar-host-cpu" ''
    cpu=$(${pkgs.procps}/bin/vmstat 1 2 | awk 'END{printf "%.0f", 100-$15}')
    if [ "$cpu" -ge 50 ]; then class="high"; else class=""; fi
    ${pkgs.jq}/bin/jq -cn --arg t "CPU $cpu%" --arg c "$class" '{"text":$t,"class":$c}'
  '';

  # Waybar audio pills: print `audio <cmd>` (level or output) on start and
  # whenever PipeWire reports a sink/default change or an ALSA mixer control
  # changes (hardware volume set outside PipeWire). Machine-specific audio
  # handling lives behind the `audio` command (hydrix.audio.cli), not here.
  audioCmd = "${config.hydrix.audio.cli}/bin/audio";
  audioWatchScript = pkgs.writeShellScript "waybar-audio-watch" ''
    ${audioCmd} "$1"
    { ${pkgs.pulseaudio}/bin/pactl subscribe & ${pkgs.alsa-utils}/bin/alsactl monitor 2>/dev/null & wait; } \
      | while read -r line; do
        case "$line" in
          "Event '"*) case "$line" in *" on sink "* | *" on server "* | *" on card "*) ;; *) continue ;; esac ;;
        esac
        while read -rt 0.2 _; do :; done
        ${audioCmd} "$1"
      done
  '';

  hostMemScript = pkgs.writeShellScript "waybar-host-mem" ''
    pct=$(awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} END{printf "%.0f", (t-a)*100/t}' /proc/meminfo)
    if [ "$pct" -ge 50 ]; then class="high"; else class=""; fi
    ${pkgs.jq}/bin/jq -cn --arg t "RAM $pct%" --arg c "$class" '{"text":$t,"class":$c}'
  '';

  tempScript = pkgs.writeShellScript "waybar-temp" ''
    temp=$(cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null \
      | ${pkgs.coreutils}/bin/sort -rn | head -1)
    [ -z "$temp" ] && exit 0
    temp=$((temp / 1000))
    [ "$temp" -ge 80 ] && echo "TEMP $temp°C!" || echo "TEMP $temp°C"
  '';

  diskScript = pkgs.writeShellScript "waybar-disk" ''
    pct=$(${pkgs.coreutils}/bin/df / 2>/dev/null | awk 'NR==2{gsub(/%/,"",$5); print $5}')
    echo "FS $pct%"
  '';

  uptimeScript = pkgs.writeShellScript "waybar-uptime" ''
    up=$(awk '{s=int($1); h=int(s/3600); m=int((s%3600)/60); printf "%dH %02dM", h, m}' /proc/uptime)
    echo "UP $up"
  '';

  wlsunsetToggleScript = pkgs.writeShellScript "waybar-wlsunset-toggle" ''
    if ${pkgs.systemd}/bin/systemctl --user is-active --quiet wlsunset.service; then
      ${pkgs.systemd}/bin/systemctl --user stop wlsunset.service
    else
      ${pkgs.systemd}/bin/systemctl --user start wlsunset.service
    fi
  '';

  bluetoothScript = pkgs.writeShellScript "waybar-bluetooth" ''
    connected=$(${pkgs.bluez}/bin/bluetoothctl devices Connected 2>/dev/null | head -1)
    [ -z "$connected" ] && exit 0
    name=$(echo "$connected" | cut -d' ' -f3- | cut -c1-20 | tr '[:lower:]' '[:upper:]')
    ${pkgs.jq}/bin/jq -cn --arg t "BT $name" '{"text":$t,"class":"connected"}'
  '';

  batteryScript = pkgs.writeShellScript "waybar-battery" ''
    cap=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -1)
    status=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -1)
    [ -z "$cap" ] && exit 0
    case "$status" in
      Charging) lbl="CHR"; class="charging" ;;
      Full)     lbl="BAT"; class="full" ;;
      *)
        lbl="BAT"
        if   [ "$cap" -lt 5 ]; then class="flashing"
        elif [ "$cap" -lt 15 ]; then class="critical"
        elif [ "$cap" -lt 20 ]; then class="warning"
        else class=""
        fi ;;
    esac
    ${_batteryTimeSuffix}
    ${pkgs.jq}/bin/jq -cn --arg t "$lbl $cap$time_suffix" --arg c "$class" '{"text":$t,"class":$c}'
  '';

  # ── Monobar conditional variants ─────────────────────────────────────────
  # These scripts gate output on thresholds - waybar hides the pill when silent.

  monoGitScript = pkgs.writeShellScript "waybar-mono-git" ''
    count=$(git -C ${configDir} status --porcelain 2>/dev/null | wc -l) || count=0
    [ "$count" -lt 10 ] && exit 0
    ${pkgs.jq}/bin/jq -cn --arg t "GIT $count" --arg c "active" '{"text":$t,"class":$c}'
  '';

  monoTempScript = pkgs.writeShellScript "waybar-mono-temp" ''
    temp=$(cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null \
      | ${pkgs.coreutils}/bin/sort -rn | head -1)
    [ -z "$temp" ] && exit 0
    temp=$((temp / 1000))
    [ "$temp" -lt 70 ] && exit 0
    [ "$temp" -ge 80 ] && echo "TEMP $temp°C!" || echo "TEMP $temp°C"
  '';

  monoUptimeScript = pkgs.writeShellScript "waybar-mono-uptime" ''
    secs=$(${pkgs.gawk}/bin/awk '{printf "%d", $1}' /proc/uptime)
    [ "$secs" -lt 86400 ] && exit 0
    printf 'UP %dH %02dM\n' "$((secs/3600))" "$(( (secs%3600)/60 ))"
  '';

  monoBatteryScript = pkgs.writeShellScript "waybar-mono-battery" ''
    cap=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -1)
    status=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -1)
    [ -z "$cap" ] && exit 0
    case "$status" in
      Charging) lbl="CHR"; class="charging" ;;
      Full)     lbl="BAT"; class="full" ;;
      *)
        lbl="BAT"
        if   [ "$cap" -ge 80 ]; then class="full"
        elif [ "$cap" -lt 5 ]; then class="flashing"
        elif [ "$cap" -lt 15 ]; then class="critical"
        elif [ "$cap" -lt 20 ]; then class="warning"
        else class=""
        fi ;;
    esac
    ${_batteryTimeSuffix}
    ${pkgs.jq}/bin/jq -cn --arg t "$lbl $cap$time_suffix" --arg c "$class" '{"text":$t,"class":$c}'
  '';

  # ── Bar layouts ────────────────────────────────────────────────────────────

  topBar = {
    "reload_style_on_change" = true;
    layer = "top";
    position = "top";
    height = barHeight;
    spacing = 0;
    "exclusive-zone" = barHeight + gaps - 2 * pillVMargin;
    "margin-top" = gaps - pillVMargin;
    "margin-left" = gaps - pillHMargin;
    "margin-right" = gaps - pillHMargin;

    "modules-left" = [
      "hyprland/workspaces"
      "custom/workspace-desc"
      "custom/sep"
      "hyprland/window"
      "custom/focus"
    ];
    "modules-center" = [];
    "modules-right" = [
      "custom/pomo"
      "custom/sync"
      "custom/sep"
      "custom/git"
      "custom/shards"
      "custom/vms"
      "custom/sep"
      "custom/volume"
      "custom/audio"
      "custom/sep"
      "custom/temp"
      "custom/sep"
      "custom/cpu"
      "custom/memory"
      "custom/sep"
      "custom/disk"
      "custom/uptime"
      "custom/sep"
      "clock"
    ];

    "hyprland/workspaces" = {
      "disable-scroll" = true;
      format = "{name}";
      "on-click" = "activate";
      "sort-by-number" = true;
    };

    "custom/workspace-desc" = {
      exec = "${workspaceDescScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "hyprland/window" = {
      format = "[{class}] {title}";
      "max-length" = 60;
      "separate-outputs" = false;
      tooltip = false;
    };
    "custom/focus" = {
      exec = "${focusScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/pomo" = {
      exec = "${pomoScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "on-click" = "pomo";
    };
    "custom/sync" = {
      exec = "${syncScript}";
      interval = 120;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/git" = {
      exec = "${gitScript}";
      interval = 30;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/shards" = {
      exec = "${shardsScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vms" = {
      exec = "${vmsScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/sep" = {
      exec = "echo '|'";
      interval = "once";
      format = "{}";
      tooltip = false;
    };

    "custom/volume" = {
      exec = "${audioWatchScript} level";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "on-click" = "${audioCmd} toggle";
      "on-scroll-up" = "${audioCmd} volume +";
      "on-scroll-down" = "${audioCmd} volume -";
    };
    "custom/audio" = {
      exec = "${audioWatchScript} output";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "on-click" = "${audioCmd} toggle";
    };
    "custom/temp" = {
      exec = "${tempScript}";
      interval = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/memory" = {
      exec = "${hostMemScript}";
      interval = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/cpu" = {
      exec = "${hostCpuScript}";
      interval = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/disk" = {
      exec = "${diskScript}";
      interval = 30;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/uptime" = {
      exec = "${uptimeScript}";
      interval = 60;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    clock = {
      format = "ZEIT {:%H:%M:%S %d/%m}";
      interval = 1;
      tooltip = false;
      "on-click" = "${wlsunsetToggleScript}";
    };
  };

  bottomBar = {
    "reload_style_on_change" = true;
    layer = "top";
    position = "bottom";
    height = barHeight;
    spacing = 0;
    "exclusive-zone" = barHeight + gaps - 2 * pillVMargin;
    "margin-bottom" = gaps - pillVMargin;
    "margin-left" = gaps - pillHMargin;
    "margin-right" = gaps - pillHMargin;

    "modules-left" = [
      "custom/power-profile"
      "custom/battery"
      "custom/sep"
      "custom/rproc"
      "custom/cproc"
    ];
    "modules-center" = [];
    "modules-right" = [
      "custom/rproc-bottom"
      "custom/cproc-bottom"
      "custom/sep"
      "custom/vm-ram"
      "custom/vm-cpu"
      "custom/vm-sync-dev"
      "custom/vm-sync-stg"
      "custom/vm-fs"
      "custom/sep"
      "custom/wifi-sync"
      "custom/gc-status"
      "custom/vm-tun"
      "custom/vm-up"
    ];

    "custom/battery" = {
      exec = "${batteryScript}";
      interval = 30;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };

    "custom/power-profile" = {
      exec = "${powerProfileScript}";
      interval = 10;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/sep" = {
      exec = "echo '|'";
      interval = "once";
      format = "{}";
      tooltip = false;
    };
    "custom/rproc" = {
      exec = "${rprocDynamicScript}";
      interval = 3;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
    };
    "custom/cproc" = {
      exec = "${cprocDynamicScript}";
      interval = 3;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
    };
    "custom/rproc-bottom" = {
      exec = "${vmMetricScript} rproc";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
    };
    "custom/cproc-bottom" = {
      exec = "${vmMetricScript} cproc";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
    };
    "custom/vm-cpu" = {
      exec = "${vmMetricScript} cpu";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/vm-ram" = {
      exec = "${vmMetricScript} ram";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/vm-fs" = {
      exec = "${vmMetricScript} fs";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vm-sync-dev" = {
      exec = "${vmMetricScript} syncdev";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vm-sync-stg" = {
      exec = "${vmMetricScript} syncstg";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vm-tun" = {
      exec = "${vmMetricScript} tun";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
    };
    "custom/vm-up" = {
      exec = "${vmMetricScript} up";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/wifi-sync" = {
      exec = "${wifiSyncScript}";
      interval = 10;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
      "return-type" = "json";
    };
    "custom/gc-status" = {
      exec = "${gcStatusScript}";
      interval = 60;
      format = "{}";
      tooltip = true;
      escape = false;
      "return-type" = "json";
    };
  };

  monoBar = {
    "reload_style_on_change" = true;
    layer = "top";
    position = "top";
    height = barHeight;
    spacing = 0;
    "exclusive-zone" = barHeight + gaps - 2 * pillVMargin;
    "margin-top" = gaps - pillVMargin;
    "margin-left" = gaps - pillHMargin;
    "margin-right" = gaps - pillHMargin;

    "modules-left" = [
      "hyprland/workspaces"
      "custom/workspace-desc"
      "hyprland/window"
      "custom/focus"
    ];
    "modules-center" = [];
    "modules-right" = [
      "custom/pomo"
      "custom/sync"
      "custom/sep"
      "custom/git"
      "custom/shards"
      "custom/vms"
      "custom/sep"
      "custom/volume"
      "custom/audio"
      "custom/bluetooth"
      "custom/sep"
      "custom/temp"
      "custom/cpu"
      "custom/memory"
      "custom/sep"
      "custom/disk"
      "custom/uptime"
      "custom/sep"
      "custom/vm-cpu"
      "custom/vm-ram"
      "custom/vm-fs"
      "custom/vm-sync-dev"
      "custom/vm-sync-stg"
      "custom/vm-tun"
      "custom/sep"
      "custom/wifi-sync"
      "custom/gc-status"
      "custom/sep"
      "custom/power-profile"
      "custom/battery"
      "custom/sep"
      "clock"
    ];

    "hyprland/workspaces" = {
      "disable-scroll" = true;
      format = "{name}";
      "on-click" = "activate";
      "sort-by-number" = true;
    };

    "custom/workspace-desc" = {
      exec = "${workspaceDescScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "hyprland/window" = {
      format = "[{class}] {title}";
      "max-length" = 60;
      "separate-outputs" = false;
      tooltip = false;
    };
    "custom/focus" = {
      exec = "${focusScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/pomo" = {
      exec = "${pomoScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "on-click" = "pomo";
    };
    "custom/sync" = {
      exec = "${syncScript}";
      interval = 120;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/git" = {
      exec = "${monoGitScript}";
      interval = 30;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/shards" = {
      exec = "${shardsScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vms" = {
      exec = "${vmsScript}";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/sep" = {
      exec = "echo '|'";
      interval = "once";
      format = "{}";
      tooltip = false;
    };
    "custom/volume" = {
      exec = "${audioWatchScript} level";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "on-click" = "${audioCmd} toggle";
      "on-scroll-up" = "${audioCmd} volume +";
      "on-scroll-down" = "${audioCmd} volume -";
    };
    "custom/audio" = {
      exec = "${audioWatchScript} output";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "on-click" = "${audioCmd} toggle";
    };
    "custom/bluetooth" = {
      exec = "${bluetoothScript}";
      interval = 10;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/temp" = {
      exec = "${monoTempScript}";
      interval = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/memory" = {
      exec = "${hostMemScript}";
      interval = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/cpu" = {
      exec = "${hostCpuScript}";
      interval = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/disk" = {
      exec = "${diskScript}";
      interval = 30;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/uptime" = {
      exec = "${monoUptimeScript}";
      interval = 60;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    clock = {
      format = "ZEIT {:%H:%M:%S %d/%m}";
      interval = 1;
      tooltip = false;
      "on-click" = "${wlsunsetToggleScript}";
    };
    "custom/power-profile" = {
      exec = "${powerProfileScript}";
      interval = 10;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/battery" = {
      exec = "${monoBatteryScript}";
      interval = 30;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/vm-cpu" = {
      exec = "${vmMetricScript} cpu";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/vm-ram" = {
      exec = "${vmMetricScript} ram";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
      "return-type" = "json";
    };
    "custom/vm-fs" = {
      exec = "${vmMetricScript} fs-high";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vm-sync-dev" = {
      exec = "${vmMetricScript} syncdev";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vm-sync-stg" = {
      exec = "${vmMetricScript} syncstg";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/vm-tun" = {
      exec = "${vmMetricScript} tun";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = true; # router/VM-supplied text
    };
    "custom/vm-up" = {
      exec = "${vmMetricScript} up";
      "restart-interval" = 5;
      format = "{}";
      tooltip = false;
      escape = false;
    };
    "custom/wifi-sync" = {
      exec = "${wifiSyncScript}";
      interval = 10;
      format = "{}";
      tooltip = true;
      escape = true; # router/VM-supplied text
      "return-type" = "json";
    };
    "custom/gc-status" = {
      exec = "${gcStatusScript}";
      interval = 60;
      format = "{}";
      tooltip = true;
      escape = false;
      "return-type" = "json";
    };
  };

  bars =
    if barType == "monobar"
    then [monoBar]
    else [topBar bottomBar];
  # The waybar glitch (Hydrix hydrix.glitch.waybar, values in modules/glitch.nix):
  # the bars with the pills' appear wrappers, and their keyframes in the stylesheet.
  wg = config.hydrix.glitch.tools.waybar;
  configJson = builtins.toJSON (wg.wrapBars bars);

  defaultColorsCSS = ''
    @define-color background #0c0c0c;
    @define-color foreground #d8dee9;
    @define-color accent     #7aa2f7;
    @define-color alert      #bf616a;
    @define-color color6     #5e81ac;
    @define-color color8     #4c566a;
    @define-color vram       #bf616a;
    @define-color vcpu       #bf616a;
    @define-color color2     #a3be8c;
    @define-color color4     #81a1c1;
  '';

  # The stylesheet with and without the glitch bursts (`hydrix-glitch on|off`).
  styleFor = on: ''
    @import url("file://${homeDir}/.config/waybar/colors.css");

    * {
      font-family: ${fontFamily}, monospace;
      font-size: ${fontSize}px;
      border: none;
      border-radius: 0;
      min-height: 0;
      padding: 0;
      margin: 0;
    }

    /* Transparent bar - modules provide all visual weight */
    window#waybar {
      background: transparent;
    }

    /* Hide window title pill when no window is focused */
    window#waybar.empty #window {
      background: transparent;
      border-color: transparent;
      color: transparent;
      box-shadow: none;
      padding: 0;
      margin: 0;
    }

    /* ── Separator - spacing only, no visible glyph ─────────────────── */
    #custom-sep {
      background: transparent;
      border: none;
      color: transparent;
      font-size: 10px;
      padding: 0 2px;
      margin: 5px 4px;
      border-radius: ${pillRadius}px;
    }

    /* ── Island pill - default style for all modules ─────────────────── *
     *                                                                     *
     *  Color semantics:                                                   *
     *   @accent     - active time state: clock (anchor), pomo (timer)    *
     *   @alert      - needs action: focus mode active, staged packages    *
     *   @color6     - VM-sourced data: text color distinguishes from host *
     *   @foreground - all neutral informational modules (default below)   *
     * ──────────────────────────────────────────────────────────────────── */
    #workspaces,
    #clock,
    #custom-cpu,
    #custom-memory,
    #custom-temp,
    #custom-disk,
    #custom-volume,
    #custom-audio,
    #custom-uptime,
    #custom-workspace-desc,
    #window,
    #custom-focus,
    #custom-pomo,
    #custom-sync,
    #custom-git,
    #custom-shards,
    #custom-vms,
    #custom-bluetooth,
    #custom-power-profile,
    #custom-battery,
    #custom-rproc,
    #custom-cproc,
    #custom-rproc-bottom,
    #custom-cproc-bottom,
    #custom-vm-cpu,
    #custom-vm-ram,
    #custom-vm-fs,
    #custom-vm-sync-dev,
    #custom-vm-sync-stg,
    #custom-vm-tun,
    #custom-vm-up,
    #custom-wifi-sync,
    #custom-gc-status {
      background: alpha(@background, ${pillOpacity});
      color: @foreground;
      border: none;
      border-radius: ${pillRadius}px;
      padding: ${toString pillPaddingV}px ${toString pillPaddingH}px;
      margin: ${toString pillVMargin}px ${toString pillHMargin}px;
      box-shadow: ${pillShadow.css};
    }

    /* Battery low/charging states - base pill styling comes from the shared rule above */
    #custom-battery.warning  { color: @accent; }
    #custom-battery.critical { color: @accent; }
    #custom-battery.charging { color: @accent; }
    #custom-battery.full     { color: @accent; }

    /* Glitch bursts: a pill's state change, and the battery below 5% */
    ${wg.css {
        pills = wg.pills bars;
        shadowCss = pillShadow.css;
        opacity = pillOpacity;
      }
      on}

    /* Below 5% - alternate the pill between the normal background and the critical fill
       every second (battery-glitch: glitching at every switch with the glitch on) */
    #custom-battery.flashing {
      animation: battery-glitch 2s linear infinite;
    }

    /* @accent - clock (time anchor) and pomo (active timer) */
    #clock { color: @accent; }
    #custom-pomo  { color: @accent; }

    /* @alert - requires attention or action */
    #custom-focus { color: @accent; }
    #custom-sync  { color: @alert; }

    /* GIT active - accent when ≥10 uncommitted */
    #custom-git.active { color: @accent; }

    /* Bluetooth connected - accent to draw attention */
    #custom-bluetooth.connected { color: @accent; }

    /* CPU / RAM - full color fill at ≥50% (host and VM alike) */
    #custom-cpu.high    { background: @vcpu; color: @background; }
    #custom-memory.high { background: @vram; color: @background; }

    /* VM CPU / RAM - inverted: colored text only, no fill (distinguishes VM readout from host) */
    #custom-vm-cpu.high { color: @vcpu; }
    #custom-vm-ram.high { color: @vram; }

    /* @color6 text - VM-sourced metrics (distinguishes VM data from host) */
    #custom-rproc-bottom,
    #custom-cproc-bottom,
    #custom-vm-cpu,
    #custom-vm-ram,
    #custom-vm-fs,
    #custom-vm-sync-dev,
    #custom-vm-sync-stg,
    #custom-vm-tun,
    #custom-vm-up,
    #custom-wifi-sync,
    #custom-gc-status { color: @color6; }

    /* Hover: invert any pill */
    #clock:hover,
    #custom-cpu:hover,
    #custom-memory:hover,
    #custom-temp:hover,
    #custom-disk:hover,
    #custom-volume:hover,
    #custom-audio:hover,
    #custom-uptime:hover,
    #custom-workspace-desc:hover,
    #window:hover,
    #custom-focus:hover,
    #custom-pomo:hover,
    #custom-sync:hover,
    #custom-git:hover,
    #custom-shards:hover,
    #custom-vms:hover,
    #custom-bluetooth:hover,
    #custom-power-profile:hover,
    #custom-battery:hover,
    #custom-rproc:hover,
    #custom-cproc:hover,
    #custom-rproc-bottom:hover,
    #custom-cproc-bottom:hover,
    #custom-vm-cpu:hover,
    #custom-vm-ram:hover,
    #custom-vm-fs:hover,
    #custom-vm-sync-dev:hover,
    #custom-vm-sync-stg:hover,
    #custom-vm-tun:hover,
    #custom-vm-up:hover,
    #custom-wifi-sync:hover,
    #custom-gc-status:hover {
      background: alpha(@foreground, 0.9);
      color: @background;
      transition: 0.3s;
    }

    /* ── Workspaces ──────────────────────────────────────────────────── */
    #workspaces { padding: 0; }
    #custom-workspace-desc { margin-right: 14px; }

    #workspaces button {
      all: initial;
      font-family: ${fontFamily}, monospace;
      font-size: ${fontSize}px;
      padding: 2px 12px;
      color: @foreground;
      background: transparent;
      border-right: 1px solid alpha(@foreground, 0.2);
    }

    #workspaces button.active  { color: @accent; }
    #workspaces button.empty   { color: alpha(@foreground, 0.35); }
    #workspaces button:hover   { background: alpha(@foreground, 0.9); color: @background; transition: 0.3s; }

    #workspaces button:first-child             { border-radius: ${pillRadius}px 0 0 ${pillRadius}px; }
    #workspaces button:last-child              { border-radius: 0 ${pillRadius}px ${pillRadius}px 0; border-right: none; }
    #workspaces button:first-child:last-child  { border-radius: ${pillRadius}px; }

    /* Tooltip */
    tooltip {
      border-radius: ${pillRadius}px;
      background: alpha(@background, ${pillOpacity});
      border: ${pillBorder}px solid alpha(@foreground, 0.4);
      color: @foreground;
    }
  '';
  styleCSS = styleFor wg.bursts;

  # Script that seeds waybar config files on first session - same content as the
  # home.activation hook but runs as a user service before waybar starts, ensuring
  # the files exist even when home-manager activation races with session startup.
  waybarInitScript = pkgs.writeShellScript "waybar-init" ''
    _dir="$HOME/.config/waybar"
    mkdir -p "$_dir"
    # Write only if absent - home.activation.waybarFiles owns structural updates on rebuild.
    [ -f "$_dir/config" ]     || printf '%s' ${lib.escapeShellArg configJson} > "$_dir/config"
    [ -f "$_dir/style.css" ]  || printf '%s' ${lib.escapeShellArg styleCSS} > "$_dir/style.css"
    [ -f "$_dir/colors.css" ] || printf '%s' ${lib.escapeShellArg defaultColorsCSS} > "$_dir/colors.css"
  '';
in {
  options.hydrix.graphical.waybar = {
    barType = lib.mkOption {
      type = lib.types.enum ["dualbar" "monobar"];
      default = "monobar";
      description = ''
        Waybar layout profile.
        dualbar - top + bottom bars, all modules always visible.
        monobar - single top bar; conditional modules hide below threshold.
      '';
    };
  };

  config = lib.mkIf shouldActivate {
    hydrix.glitch.waybar.style = styleFor;

    home-manager.users.${username} = {lib, ...}: {
      # All three waybar files are written as mutable regular files - not nix store symlinks.
      # This allows live editing (waybar reloads CSS on SIGUSR2, config on restart).
      # Delete a file to have the next rebuild regenerate it from Nix.
      home.activation.waybarFiles = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/waybar"
        mkdir -p "$_dir"

        # Remove any stale nix store symlink, then write only when content changed.
        # Returns 0 if the file was (re)written.
        _waybarWrite() {
          [ -L "$1" ] && rm -f "$1"
          printf '%s' "$2" | cmp -s - "$1" && return 1
          printf '%s' "$2" > "$1"
        }

        _waybarRestart=
        _waybarWrite "$_dir/config" ${lib.escapeShellArg configJson} && _waybarRestart=1
        # reload_style_on_change makes waybar pick up style.css itself.
        _waybarWrite "$_dir/style.css" ${lib.escapeShellArg styleCSS} || true

        # colors.css - only write default if absent (hypr-apply-colors owns this file)
        if [ ! -f "$_dir/colors.css" ]; then
          printf '%s' ${lib.escapeShellArg defaultColorsCSS} > "$_dir/colors.css"
        fi

        # waybar does not hot-reload its config, so restart it when that changed.
        # try-restart is a no-op if waybar isn't running yet (first boot, headless rebuild).
        if [ -n "$_waybarRestart" ]; then
          ${pkgs.systemd}/bin/systemctl --user try-restart waybar.service 2>/dev/null || true
        fi
      '';

      # Seeds waybar config files before waybar starts - guards against the race where
      # home-manager activation (system service) hasn't written configs yet on first boot.
      systemd.user.services.waybar-init = {
        Unit = {
          Description = "Seed waybar config files for first session";
          Before = ["waybar.service"];
        };
        Service = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${waybarInitScript}";
        };
        Install.WantedBy = ["waybar.service"];
      };

      # Waybar - managed by systemd so lifecycle is serialised (no pkill races).
      # Started by hyprland-session.target; restarted by waybar-monitor-watch on monitor events.
      systemd.user.services.waybar = lib.mkIf shouldActivate {
        Unit = {
          Description = "Waybar status bar";
          After = ["hyprland-session.target" "waybar-init.service"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${pkgs.waybar}/bin/waybar";
          Restart = "on-failure";
          RestartSec = 1;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };

      # VM metrics poller: polls current workspace VM and writes /tmp/hydrix-metrics-current
      # so that all VM bottom-bar modules (vm-cpu, vm-ram, rproc-bottom, etc.) have data.
      systemd.user.services.hydrix-vm-poller = lib.mkIf (!isVM) {
        Unit = {
          Description = "Hydrix VM metrics poller";
          After = ["graphical-session.target"];
          PartOf = ["graphical-session.target"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${vmPollerScript}";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = ["graphical-session.target"];
      };
    };
  }; # config
}
