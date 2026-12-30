# QuickShell status bar (monobar and dualbar, island pills and pill glitches,
# full usability with or without glitching).
#
# Preview without touching the live bar:
#   hydrix.quickshell.bar.preview = true;
#   hydrix preview bar                 # floating preview window (g: glitch, m: mono/dual, Esc: quit)
#   hydrix preview bar --swap          # stops the live bar, shows the preview in its place, restores on Ctrl+C
#   hydrix preview bar --dualbar       # force dualbar layout in preview
#   hydrix preview bar --no-glitch
#   hydrix preview bar --live ~/hydrix-config/local/quickshell-bar
#
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.quickshell.bar;
  installed = cfg.enable || cfg.preview;
  username = config.hydrix.username;
  isHost = config.hydrix.isHost;
  # Unsaved router networks (hydrix wifi count); 0 on a system without it.
  wifiCmd = config.hydrix.cli.commands.wifi.run or "false";
  # Click actions: hydrix focus and hydrix isolate, where those commands exist.
  focusRun = config.hydrix.cli.commands.focus.run or null;
  isolateRun = config.hydrix.cli.commands.isolate.run or null;
  hostPollInterval = toString (config.hydrix.vmMetrics.hostPollInterval or 5);

  hyprlandPkg = pkgs.hyprland;

  ui = config.hydrix.graphical.ui;
  gl = config.hydrix.glitch;
  fontFamily = config.hydrix.graphical.font.family or "Iosevka";
  fontSizePx = lib.max 11 (config.hydrix.graphical.font.pxFor "quickshell");

  gaps = ui.gaps or 10;
  pillPadBottom = builtins.ceil (gaps * 0.3);
  pillPadTop = pillPadBottom + 1;
  pillPadH = 10;
  pillHMargin = 2;
  pillVMargin = gaps;
  barHeight = builtins.ceil (fontSizePx * 1.5) + pillPadTop + pillPadBottom + 2 * pillVMargin;

  pillRadius =
    if ui.pillRadius != null
    then ui.pillRadius
    else builtins.floor (ui.cornerRadius * ui.pillRadiusScale);

  pillOpacity = ui.opacity.overlayOverrides.bar or ui.opacity.overlay;
  pillShadow = ui.shadowFor {
    blur = 4;
    alpha = 0.5;
  };
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;
  barShadowAlpha = lib.min 1.0 (0.5 * ui.shadow.strength);

  configDir = config.hydrix.paths.configDir or "/home/${username}/hydrix-config";
  staleThreshold = toString (config.hydrix.vmMetrics.staleThreshold or 15);
  menusOn = cfg.menus.enable;
  fetchers = import ./fetchers.nix {inherit config lib pkgs;};
  vmRegistry = config.hydrix.networking.vmRegistry or {};
  focusCfg = config.hydrix.vmThemeSync.focusDaemon;
  hasAudioCli = config.hydrix ? audio && config.hydrix.audio ? cli;
  audioCmd =
    if hasAudioCli
    then "${config.hydrix.audio.cli}/bin/audio"
    else "audio";

  # ── Standalone bar helper scripts ──────────────────────────────────────────

  wsNameScript = pkgs.writeShellScriptBin "ws-name" ''
    mkdir -p /tmp/ws-names
    ws=$(${hyprlandPkg}/bin/hyprctl activeworkspace -j 2>/dev/null \
      | ${pkgs.jq}/bin/jq -r '.id')
    if [ -z "$*" ]; then
      rm -f "/tmp/ws-names/$ws"
    else
      printf '%s' "''${*^^}" > "/tmp/ws-names/$ws"
    fi
  '';

  wsDescScript = pkgs.writeShellApplication {
    name = "hydrix-bar-ws-desc";
    runtimeInputs = [hyprlandPkg pkgs.jq pkgs.socat pkgs.inotify-tools pkgs.coreutils];
    text = ''
      VM_REGISTRY="/etc/hydrix/vm-registry.json"
      NAMES=/tmp/ws-names
      # hydrix-bar-ws-desc focus (a click on the label): focus mode on the active workspace's
      # VM, or off when it is on that VM already. Nothing on a workspace without one.
      if [ "''${1:-}" = focus ]; then
        ${
        if focusRun == null
        then "exit 0"
        else ''
          ws=$(hyprctl activeworkspace -j 2>/dev/null | jq -r '.id // empty')
          [ -n "$ws" ] || exit 0
          vm=$(jq -r --argjson w "$ws" \
            'first(to_entries[] | select(.value.workspace == $w and .value.hasDisplay) | .key) // empty' \
            "$VM_REGISTRY" 2>/dev/null || true)
          [ -n "$vm" ] || exit 0
          current=""
          if [ -f "$HOME/.cache/hydrix/focus-mode" ]; then
            read -r current < "$HOME/.cache/hydrix/focus-mode" || true
          fi
          if [ "$current" = "$vm" ]; then
            exec ${focusRun} off
          fi
          exec ${focusRun} "$vm"
        ''
      }
      fi
      mkdir -p "$NAMES"
      emit() {
        local ws desc=""
        ws=$(hyprctl activeworkspace -j 2>/dev/null | jq -r '.id // empty')
        if [ -n "$ws" ] && [ -f "$NAMES/$ws" ]; then
          read -r desc < "$NAMES/$ws" || true
        else
          case "$ws" in
            10) desc="ROUTER" ;;
            "") ;;
            *) desc=$(jq -r --argjson w "$ws" \
                 'first(.[] | select(.workspace == $w) | .label // empty) // empty' \
                 "$VM_REGISTRY" 2>/dev/null || true) ;;
          esac
        fi
        echo "$desc"
      }
      emit
      sock="$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket2.sock"
      { socat -u "UNIX-CONNECT:$sock" - &
        inotifywait -mq -e close_write,delete,moved_to "$NAMES" &
        wait; } | while read -r line; do
        case "$line" in "workspace>>"* | "focusedmon>>"* | "$NAMES"*) emit ;; esac
      done
    '';
  };

  focusScript = pkgs.writeShellApplication {
    name = "hydrix-bar-focus";
    runtimeInputs = [pkgs.inotify-tools pkgs.coreutils];
    text = ''
      DIR="$HOME/.cache/hydrix"
      mkdir -p "$DIR"
      emit() {
        local profile=""
        [ -f "$DIR/focus-mode" ] && read -r profile < "$DIR/focus-mode" || true
        if [ -n "$profile" ]; then echo "FOCUS ''${profile^^}"; else echo; fi
      }
      emit
      inotifywait -mq -e close_write,create,delete,moved_to,moved_from --format %f "$DIR" \
        | while read -r f; do [ "$f" = focus-mode ] && emit; done
    '';
  };

  pomoScript = pkgs.writeShellApplication {
    name = "hydrix-bar-pomo";
    runtimeInputs = [pkgs.inotify-tools];
    text = ''
      STATE_FILE="/tmp/pomodoro_state"
      exec {tick}<> <(:)
      while :; do
        if [ ! -f "$STATE_FILE" ]; then
          echo
          inotifywait -qq -e create,close_write,moved_to --include 'pomodoro_state$' /tmp
          continue
        fi
        read -r state start_time < "$STATE_FILE"
        printf -v now '%(%s)T' -1
        if [[ "$state" == PAUSED_* ]]; then
          remaining="$start_time"
          printf 'POMO %s %02d:%02d PAUSED\n' "''${state#PAUSED_}" $((remaining / 60)) $((remaining % 60))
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
        inotifywait -qq -e close_write,delete_self,move_self "$STATE_FILE" || true
      done
    '';
  };

  shardsScript = pkgs.writeShellApplication {
    name = "hydrix-bar-shards";
    runtimeInputs = [pkgs.inotify-tools];
    text = ''
      dir=/run/systemd/units
      emit() {
        local units=("$dir"/invocation:microvm@*)
        if [ -L "''${units[0]}" ]; then echo "SHARDS ''${#units[@]}"; else echo; fi
      }
      emit
      inotifywait -mq -e create,delete --include 'invocation:microvm@' "$dir" \
        | while read -r _; do
          while read -rt 0.2 _; do :; done
          emit
        done
    '';
  };

  vmsScript = pkgs.writeShellApplication {
    name = "hydrix-bar-vms";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      if ! command -v virsh >/dev/null 2>&1; then
        echo
        exec sleep infinity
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
      sleep 60
    '';
  };

  # Host network gate: online or offline on each change, nothing while the pill is off.
  hostNetScript = pkgs.writeShellApplication {
    name = "hydrix-bar-hostnet";
    runtimeInputs = [pkgs.systemd pkgs.coreutils pkgs.util-linux pkgs.gnused pkgs.libnotify];
    text =
      if cfg.hostNetwork.enable
      then ''
        # hydrix-bar-hostnet toggle (a click on the pill): hydrix isolate toggle, no question.
        # A click while one runs is ignored; a failure shows as a notification.
        if [ "''${1:-}" = toggle ]; then
          ${
          if isolateRun == null
          then "exit 0"
          else ''
            rc=0
            out=$(flock -n -E 200 "''${XDG_RUNTIME_DIR:-/tmp}/hydrix-bar-hostnet.lock" \
              ${isolateRun} toggle -y 2>&1) || rc=$?
            if [ "$rc" -ne 0 ] && [ "$rc" -ne 200 ]; then
              notify-send -a hydrix "Host network" \
                "$(printf '%s\n' "$out" | sed 's/\x1b\[[0-9;]*m//g' | tail -n 3)" || true
            fi
            exit 0
          ''
        }
        fi
        last=""
        while :; do
          if systemctl is-active --quiet microvm@microvm-gate.service; then
            state=online
          else
            state=offline
          fi
          if [ "$state" != "$last" ]; then
            echo "$state"
            last="$state"
          fi
          sleep 2
        done
      ''
      else ''
        echo
        exec sleep infinity
      '';
  };

  audioScript = pkgs.writeShellApplication {
    name = "hydrix-bar-audio";
    runtimeInputs = [pkgs.pulseaudio pkgs.alsa-utils];
    text = ''
      ${audioCmd} "$1" || true
      { pactl subscribe & alsactl monitor 2>/dev/null & wait; } \
        | while read -r line; do
          case "$line" in
            "Event '"*) case "$line" in *" on sink "* | *" on server "* | *" on card "*) ;; *) continue ;; esac ;;
          esac
          while read -rt 0.2 _; do :; done
          ${audioCmd} "$1" || true
        done
    '';
  };

  # Single persistent inotify reader replacing 9 separate per-pill VM scripts.
  vmMetricsScript = pkgs.writeShellApplication {
    name = "hydrix-bar-vm-metrics";
    runtimeInputs = [pkgs.inotify-tools pkgs.jq];
    text = ''
      CACHE="/tmp/hydrix-metrics-current"
      STALE=${staleThreshold}
      empty='{"online":false,"cpu":"","cpuHigh":false,"ram":"","ramHigh":false,"fs":"","fsHigh":"","syncdev":"","syncstg":"","tun":"","up":"","cproc":"","rproc":""}'
      render() {
        local -A m=()
        local k v u now t p a
        [ -f "$CACHE" ] || { echo "$empty"; return; }
        while IFS='=' read -r k v; do m[$k]=$v; done < "$CACHE"
        for k in updated hostcpu ram rammb fs; do
          [[ -z ''${m[$k]-} || ''${m[$k]} =~ ^[0-9]+$ ]] || { echo "$empty"; return; }
        done
        printf -v now '%(%s)T' -1
        u=''${m[updated]:-0}
        if [ "''${m[vm_online]:-}" != 1 ] || ((now - u > STALE)); then
          echo "$empty"; return
        fi

        local cpu="" cpuHigh=false ram="" ramHigh=false fs="" fsHigh=""
        local syncdev="" syncstg="" tun="" up="" cproc="" rproc=""

        if [ -n "''${m[hostcpu]:-}" ]; then
          v=''${m[hostcpu]}; t=$(((v + 5) / 10))
          cpu="VCPU $((t / 10)).$((t % 10))"
          ((v >= 50)) && cpuHigh=true
        fi
        if [ -n "''${m[ram]:-}" ]; then
          v=''${m[ram]}; t=$(((''${m[rammb]:-0} * 10 + 512) / 1024))
          ram="VRAM $((t / 10)).$((t % 10))GB"
          ((v >= 50)) && ramHigh=true
        fi
        if [ -n "''${m[fs]:-}" ]; then
          v=''${m[fs]}
          fs="FS $v%"
          ((v >= 50)) && fsHigh="FS $v%"
        fi
        [ -n "''${m[syncdev]:-}" ] && [ "''${m[syncdev]}" != 0 ] && syncdev="DEV ''${m[syncdev]}"
        [ -n "''${m[syncstg]:-}" ] && [ "''${m[syncstg]}" != 0 ] && syncstg="STG ''${m[syncstg]}"
        [ -n "''${m[tun]:-}" ] && [ "''${m[tun]}" != none ] && tun="TUN ''${m[tun]}"
        [ -n "''${m[uptime]:-}" ] && up="UP ''${m[uptime]}"
        if [ -n "''${m[top]:-}" ]; then
          read -r p a _ <<< "''${m[top]}"
          p=''${p^^}; p=''${p:0:12}
          cproc="CPROC $p $a%"
        fi
        if [ -n "''${m[topmem]:-}" ]; then
          read -r p a _ <<< "''${m[topmem]}"
          p=''${p^^}; p=''${p:0:12}
          rproc="RPROC $p ''${a}MB"
        fi

        jq -cn \
          --arg cpu "$cpu" --argjson cpuHigh "$cpuHigh" \
          --arg ram "$ram" --argjson ramHigh "$ramHigh" \
          --arg fs "$fs" --arg fsHigh "$fsHigh" \
          --arg syncdev "$syncdev" --arg syncstg "$syncstg" \
          --arg tun "$tun" --arg up "$up" \
          --arg cproc "$cproc" --arg rproc "$rproc" \
          '{online:true,cpu:$cpu,cpuHigh:$cpuHigh,ram:$ram,ramHigh:$ramHigh,fs:$fs,fsHigh:$fsHigh,syncdev:$syncdev,syncstg:$syncstg,tun:$tun,up:$up,cproc:$cproc,rproc:$rproc}'
      }
      render
      inotifywait -mq -e moved_to,close_write --include 'hydrix-metrics-current$' /tmp \
        | while :; do
          if read -rt "$STALE" _; then
            render
          else
            echo "$empty"
            read -r _ || exit 0
            render
          fi
        done
    '';
  };

  # Combined 5s host metrics poll (CPU, RAM, temp, disk, uptime, power, battery, BT).
  sysScript = pkgs.writeShellApplication {
    name = "hydrix-bar-sys";
    runtimeInputs = [pkgs.procps pkgs.gawk pkgs.coreutils pkgs.bluez pkgs.jq];
    text = ''
      cpu=$(vmstat 1 2 | awk 'END{printf "%.0f", 100-$15}')
      cpuHigh=false; [ "$cpu" -ge 50 ] && cpuHigh=true

      mem=$(awk '/^MemTotal/{t=$2} /^MemAvailable/{a=$2} END{printf "%.0f", (t-a)*100/t}' /proc/meminfo)
      memHigh=false; [ "$mem" -ge 50 ] && memHigh=true

      temp_raw=$(cat /sys/class/thermal/thermal_zone*/temp 2>/dev/null | sort -rn | head -1 || true)
      temp=""; tempMono=""
      if [ -n "$temp_raw" ]; then
        tc=$((temp_raw / 1000))
        if [ "$tc" -ge 80 ]; then temp="TEMP ''${tc}°C!"; else temp="TEMP ''${tc}°C"; fi
        [ "$tc" -ge 70 ] && tempMono="$temp"
      fi

      disk_pct=$(df / 2>/dev/null | awk 'NR==2{gsub(/%/,"",$5); print $5}' || echo 0)
      disk="FS ''${disk_pct}%"

      up_secs=$(awk '{printf "%d", $1}' /proc/uptime)
      uptime=$(printf 'UP %dH %02dM' $((up_secs/3600)) $(((up_secs%3600)/60)))
      uptimeMono=""
      [ "$up_secs" -ge 86400 ] && uptimeMono="$uptime"

      ${
        if cfg.powerProfileCommand != null
        then ''profile=$(${cfg.powerProfileCommand} 2>/dev/null || echo "?")''
        else ''profile=$(powerprofilesctl get 2>/dev/null || cat /sys/firmware/acpi/platform_profile 2>/dev/null || echo "?")''
      }
      case "$profile" in
        performance) power="PWR PERF" ;;
        balanced|auto) power="PWR BAL" ;;
        powersave|power-saver|low-power) power="PWR SAVE" ;;
        cooldown) power="PWR COOL" ;;
        *) power="PWR ''${profile^^}" ;;
      esac

      cap=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -1 || true)
      status=$(cat /sys/class/power_supply/BAT*/status 2>/dev/null | head -1 || true)
      battery=""; batteryClass=""; batteryMono=""; batteryMonoClass=""
      if [ -n "$cap" ]; then
        time_suffix=""
        pw=$(cat /sys/class/power_supply/BAT*/power_now 2>/dev/null | head -1 || true)
        if [ -n "$pw" ] && [ "$pw" -gt 0 ]; then
          enow=$(cat /sys/class/power_supply/BAT*/energy_now 2>/dev/null | head -1 || true)
          rem=""
          case "$status" in
            Discharging) rem=$enow ;;
            Charging)
              efull=$(cat /sys/class/power_supply/BAT*/energy_full 2>/dev/null | head -1 || true)
              rem=$((efull - enow)) ;;
          esac
          if [ -n "$rem" ]; then
            mins=$((rem * 60 / pw))
            [ "$mins" -gt 0 ] && time_suffix=" - $(printf '%02d:%02d' $((mins/60)) $((mins%60)))"
          fi
        fi
        case "$status" in
          Charging) lbl="CHR"; batteryClass="charging"; batteryMonoClass="charging" ;;
          Full)     lbl="BAT"; batteryClass="full"; batteryMonoClass="full" ;;
          *)
            lbl="BAT"
            if   [ "$cap" -lt 5 ];  then batteryClass="flashing"; batteryMonoClass="flashing"
            elif [ "$cap" -lt 15 ]; then batteryClass="critical"; batteryMonoClass="critical"
            elif [ "$cap" -lt 20 ]; then batteryClass="warning";  batteryMonoClass="warning"
            elif [ "$cap" -ge 80 ]; then batteryClass="";         batteryMonoClass="full"
            fi ;;
        esac
        battery="$lbl ''${cap}''${time_suffix}"
        batteryMono="$battery"
      fi

      bt=""
      connected=$(bluetoothctl devices Connected 2>/dev/null | head -1 || true)
      if [ -n "$connected" ]; then
        bname=$(echo "$connected" | cut -d' ' -f3- | cut -c1-20 | tr '[:lower:]' '[:upper:]')
        bt="BT $bname"
      fi

      jq -cn \
        --arg cpu "CPU ''${cpu}%" --argjson cpuHigh "$cpuHigh" \
        --arg mem "RAM ''${mem}%" --argjson memHigh "$memHigh" \
        --arg temp "$temp" --arg tempMono "$tempMono" \
        --arg disk "$disk" --arg uptime "$uptime" --arg uptimeMono "$uptimeMono" \
        --arg power "$power" \
        --arg battery "$battery" --arg batteryClass "$batteryClass" \
        --arg batteryMono "$batteryMono" --arg batteryMonoClass "$batteryMonoClass" \
        --arg bt "$bt" \
        '{cpu:$cpu,cpuHigh:$cpuHigh,mem:$mem,memHigh:$memHigh,temp:$temp,tempMono:$tempMono,disk:$disk,uptime:$uptime,uptimeMono:$uptimeMono,power:$power,battery:$battery,batteryClass:$batteryClass,batteryMono:$batteryMono,batteryMonoClass:$batteryMonoClass,bt:$bt}'
    '';
  };

  wifiScript = pkgs.writeShellApplication {
    name = "hydrix-bar-wifi";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.coreutils];
    text = ''
      ROUTER_ALL_CACHE="/tmp/hydrix-router-all.json"
      poll=""
      if [ -f "$ROUTER_ALL_CACHE" ]; then
        age=$(( $(date +%s) - $(stat -c %Y "$ROUTER_ALL_CACHE" 2>/dev/null || echo 0) ))
        [ "$age" -lt 15 ] && poll=$(jq -c '.wifi' "$ROUTER_ALL_CACHE" 2>/dev/null || true)
      fi
      if [ -z "$poll" ]; then
        poll=$(echo "POLL" | timeout 2 socat -t2 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      fi
      current=$(jq -r '.current // ""' <<< "$poll" 2>/dev/null || true)
      if [ -z "$current" ]; then
        echo '{"text":"","tooltip":"","unsaved":false}'
        exit 0
      fi
      pending=$(printf '%s' "$poll" | ${wifiCmd} count - 2>/dev/null || echo 0)
      if [ "$pending" -gt 0 ]; then
        jq -cn --arg t "WIFI +$pending" \
          --arg tt "$pending unsaved network(s) - run: hydrix wifi pull" \
          '{text:$t,tooltip:$tt,unsaved:true}'
      else
        jq -cn --arg t "WIFI $current" '{text:$t,tooltip:"",unsaved:false}'
      fi
    '';
  };

  # The WIFI menu's switch: the router brings up a network it knows (WIFIUP, in the
  # background there), then the menu's router snapshot is refreshed once it has had time.
  wifiUpScript = pkgs.writeShellApplication {
    name = "hydrix-bar-wifi-up";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.libnotify fetchers.dashRouterStats];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      ssid="''${1:-}"
      [ -n "$ssid" ] || exit 1
      resp=$(printf 'WIFIUP\n%s\n' "$ssid" | socat -T5 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      if ! jq -e '.ok' <<< "$resp" >/dev/null 2>&1; then
        err=$(jq -r '.error // "no response from router"' <<< "''${resp:-null}" 2>/dev/null || echo "no response from router")
        notify-send -a wifi -u critical "WiFi switch failed: $ssid" "$err"
        exit 1
      fi
      notify-send -a wifi "WiFi" "Switching to $ssid"
      sleep 10
      hydrix-dash-router-stats >/dev/null || true
    '';
  };

  slowScript = pkgs.writeShellApplication {
    name = "hydrix-bar-slow";
    runtimeInputs = [pkgs.git pkgs.jq pkgs.socat pkgs.coreutils pkgs.systemd];
    text = ''
      gcount=$(git --no-optional-locks -C "${configDir}" status --porcelain 2>/dev/null | wc -l || echo 0)
      git="GIT $gcount"
      gitActive=false; gitMono=""
      if [ "$gcount" -ge 10 ]; then gitActive=true; gitMono="$git"; fi

      scount=0
      VM_REGISTRY="/etc/hydrix/vm-registry.json"
      if ${lib.boolToString config.hydrix.package.enable} && [ -f "$VM_REGISTRY" ]; then
        while IFS= read -r profile; do
          vm_name=$(jq -r --arg p "$profile" '.[$p].vmName // empty' "$VM_REGISTRY" 2>/dev/null || true)
          [ -z "$vm_name" ] && continue
          systemctl is-active --quiet "microvm@$vm_name.service" 2>/dev/null || continue
          cid=$(jq -r --arg p "$profile" '.[$p].cid // empty' "$VM_REGISTRY" 2>/dev/null || true)
          [ -z "$cid" ] && continue
          resp=$(echo "list" | timeout 2 socat - "VSOCK-CONNECT:$cid:${toString config.hydrix.networking.vsockPorts.staging}" 2>/dev/null || true)
          [ -z "$resp" ] && continue
          n=$(jq -r '.packages | length' <<< "$resp" 2>/dev/null || echo 0)
          scount=$((scount + n))
        done < <(jq -r 'to_entries[] | select(.value.packageSource == true) | .key' "$VM_REGISTRY" 2>/dev/null)
      fi
      sync=""; [ "$scount" -gt 0 ] && sync="SYNC $scount"

      gc=""; gcTooltip=""
      if [ -f "/tmp/hydrix-gc-status" ]; then
        gcc=$(jq -r '.count // 0' /tmp/hydrix-gc-status 2>/dev/null || echo 0)
        if [ "$gcc" -gt 0 ]; then
          gcn=$(jq -r '.names | join(", ")' /tmp/hydrix-gc-status 2>/dev/null || true)
          gc="GC +$gcc"
          gcTooltip="$gcc orphaned VM dir(s): $gcn - run: shard gc"
        fi
      fi

      jq -cn \
        --arg git "$git" --argjson gitActive "$gitActive" --arg gitMono "$gitMono" \
        --arg sync "$sync" --arg gc "$gc" --arg gcTooltip "$gcTooltip" \
        '{git:$git,gitActive:$gitActive,gitMono:$gitMono,sync:$sync,gc:$gc,gcTooltip:$gcTooltip}'
    '';
  };

  wlsunsetToggle = pkgs.writeShellApplication {
    name = "hydrix-bar-wlsunset-toggle";
    runtimeInputs = [pkgs.systemd];
    text = ''
      if systemctl --user is-active --quiet wlsunset.service; then
        systemctl --user stop wlsunset.service
      else
        systemctl --user start wlsunset.service
      fi
    '';
  };

  # ── Config + QML bundle ────────────────────────────────────────────────────

  configJson = pkgs.writeText "quickshell-bar-config.json" (builtins.toJSON {
    inherit fontFamily fontSizePx gaps;
    shadowEnabled = shadowOn;
    # Dropdown menus: the popups' panel look and the dashboard's graphs and VM colors.
    panelRadius = ui.panelRadius;
    panelOpacity = ui.opacity.overlayOverrides.notifications or ui.opacity.overlay;
    borderWidth = ui.border;
    graphHeight = config.hydrix.quickshell.dashboard.graphs.height;
    vmBorders = lib.mapAttrs (_: v: v.focusBorder) (
      lib.filterAttrs (_: v: (v.focusBorder or null) != null) vmRegistry
    );
    focusColors = {
      dynamicMap = focusCfg.dynamicColorMap;
      baseColor = focusCfg.baseColor;
      hostColor = focusCfg.hostColor;
    };
    menus = {
      enable = menusOn;
      # hydrix-qs-vm-action (popups) runs the shard rows' stop and restart.
      vmActions = config.hydrix.quickshell.popups.enable or false;
      audio = audioCmd;
      powerModes = cfg.power.modes;
      powerSet =
        if cfg.power.setCommand != null
        then cfg.power.setCommand
        else "";
      wifiUp = "${wifiUpScript}/bin/hydrix-bar-wifi-up";
    };
    launcher = {
      openFrames = gl.launcher.openFrames or gl.frames or 6;
      closeFrames = gl.launcher.closeFrames or 5;
      strength = gl.launcher.strength or 0.5;
    };
    bar = {
      inherit (cfg) barType;
      inherit barHeight pillRadius pillOpacity pillPadTop pillPadBottom pillPadH pillHMargin pillVMargin;
      shadowAlpha = barShadowAlpha;
      shadowRoom = pillShadow.room;
    };
    glitch = {
      enable = cfg.glitch.enable;
      bursts = cfg.glitch.bursts;
      frames = cfg.glitch.frames;
      frameMs = cfg.glitch.frameMs;
      speed = gl.speed or 1.0;
      strength = cfg.glitch.strength;
    };
  });

  # Its QML: ./modules.nix lists the files, ./qml-dir.nix layers forks over them.
  qmlDir = import ./qml-dir.nix {inherit config lib pkgs;} "bar" configJson;

  # VM metrics poller: writes /tmp/hydrix-metrics-current for VM bar pills.
  vmPollerScript = pkgs.writeShellApplication {
    name = "hydrix-vm-poller";
    runtimeInputs = [hyprlandPkg pkgs.jq pkgs.coreutils pkgs.gnugrep pkgs.gawk pkgs.socat pkgs.systemd];
    text = ''
      VM_REGISTRY="/etc/hydrix/vm-registry.json"
      CURRENT_LINK="/tmp/hydrix-metrics-current"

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

      while true; do
        ws=$(hyprctl activeworkspace -j 2>/dev/null | jq -r '.id // empty' | head -1 || true)
        if [ -z "$ws" ] || ! printf '%s' "$ws" | grep -qE '^[0-9]+$'; then
          rm -f "$CURRENT_LINK"
          sleep ${hostPollInterval}
          continue
        fi

        profile="" cid="" vm_name=""
        FOCUS_FILE="$HOME/.cache/hydrix/focus-mode"
        if [ -f "$FOCUS_FILE" ] && [ -r "$VM_REGISTRY" ]; then
          focus_type=$(cat "$FOCUS_FILE")
          read -r profile cid vm_name < <(jq -r --arg t "$focus_type" \
            'first(to_entries[] | select(.key == $t) | "\(.key) \(.value.cid) \(.value.vmName)") // empty' \
            "$VM_REGISTRY" 2>/dev/null || true)
        fi
        if [ -z "$profile" ] && [ -r "$VM_REGISTRY" ]; then
          read -r profile cid vm_name < <(jq -r --argjson w "$ws" \
            'first(to_entries[] | select(.value.workspace == $w) | "\(.key) \(.value.cid) \(.value.vmName)") // empty' \
            "$VM_REGISTRY" 2>/dev/null || true)
        fi

        if [ -z "$profile" ]; then
          rm -f "$CURRENT_LINK"
          sleep ${hostPollInterval}
          continue
        fi

        metric_file="/tmp/hydrix-metrics-$profile"
        tmp_file="$metric_file.tmp"
        now=$(date +%s)

        if ! systemctl is-active --quiet "microvm@$vm_name" 2>/dev/null; then
          printf 'ws=%s\ncid=%s\nvm_name=%s\nvm_online=0\nupdated=%s\n' \
            "$ws" "$cid" "$vm_name" "$now" > "$tmp_file"
          mv "$tmp_file" "$metric_file"
          ln -sfn "$metric_file" "$CURRENT_LINK"
          sleep ${hostPollInterval}
          continue
        fi

        cpu_ns=$(systemctl show "microvm@$vm_name" -p CPUUsageNSec --value 2>/dev/null || true)
        now_ns=$(date +%s%N)
        prev_file="/tmp/hydrix-hostcpu-prev-$profile"
        hostcpu=0
        if [ -n "$cpu_ns" ] && [ "$cpu_ns" != "[not set]" ]; then
          if [ -f "$prev_file" ]; then
            read -r prev_ns prev_cpu_ns < "$prev_file" || true
            if [ -n "''${prev_ns:-}" ] && [ -n "''${prev_cpu_ns:-}" ] && [ "$now_ns" -gt "$prev_ns" ]; then
              delta_wall=$((now_ns - prev_ns))
              delta_cpu=$((cpu_ns - prev_cpu_ns))
              [ "$delta_cpu" -lt 0 ] && delta_cpu=0
              hostcpu=$(awk -v dc="$delta_cpu" -v dw="$delta_wall" 'BEGIN{ if (dw > 0) { v = dc * 100 / dw; if (v > 100) v = 100; printf "%.0f", v } else print 0 }')
            fi
          fi
          printf '%s %s\n' "$now_ns" "$cpu_ns" > "$prev_file"
        fi

        response=$(echo "all" | timeout 1 socat - "VSOCK-CONNECT:$cid:14501" 2>/dev/null | head -c 4096 || true)
        if [ -n "$response" ]; then
          { _sanitize <<< "$response"
            printf 'ws=%s\ncid=%s\nvm_name=%s\nvm_online=1\nhostcpu=%s\nupdated=%s\n' "$ws" "$cid" "$vm_name" "$hostcpu" "$now"
          } > "$tmp_file"
        else
          printf 'ws=%s\ncid=%s\nvm_name=%s\nvm_online=0\nupdated=%s\n' \
            "$ws" "$cid" "$vm_name" "$now" > "$tmp_file"
        fi
        mv "$tmp_file" "$metric_file"
        ln -sfn "$metric_file" "$CURRENT_LINK"
        sleep ${hostPollInterval}
      done
    '';
  };

  barRuntimePkgs =
    [
      wsDescScript
      focusScript
      pomoScript
      shardsScript
      vmsScript
      hostNetScript
      audioScript
      vmMetricsScript
      sysScript
      wifiScript
      slowScript
      wlsunsetToggle
    ]
    ++ lib.optionals menusOn [
      pkgs.socat
      fetchers.dashMvmStatus
      fetchers.dashVmUsage
      fetchers.dashGraphHistory
      fetchers.dashRouterStats
      fetchers.dashVpnToggle
    ];

  runDaemon = pkgs.writeShellApplication {
    name = "quickshell-bar";
    runtimeInputs = [pkgs.quickshell] ++ barRuntimePkgs;
    text = ''
      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_BAR_MODE=layer
      export HYDRIX_QS_CONFIG="${qmlDir}/config.json"
      exec quickshell -p "${qmlDir}/bar.qml"
    '';
  };

  previewCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-bar-preview";
    runtimeInputs = [pkgs.quickshell pkgs.jq pkgs.coreutils pkgs.systemd] ++ barRuntimePkgs;
    text = ''
      mode="window"
      swap=0
      no_glitch=0
      bar_type=""
      qml_path="${qmlDir}/bar.qml"
      cfg_file="${qmlDir}/config.json"

      usage() {
        cat <<'EOF'
      usage: hydrix preview bar [--swap] [--monobar|--dualbar] [--no-glitch] [--live PATH]
        (default)    floating preview window (g: glitch, m: mono/dual, Esc/q: quit)
        --swap       temporarily stop quickshell-bar.service, show the preview live,
                     and restart it on exit (Ctrl+C)
        --monobar    preview single top bar
        --dualbar    preview top + bottom bars
        --no-glitch  run with pill glitch effects disabled
        --live PATH  load QML from DIR or bar.qml (e.g. ~/hydrix-config/local/quickshell-bar)
      EOF
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          --swap) swap=1; mode="layer"; shift ;;
          --monobar) bar_type="monobar"; shift ;;
          --dualbar) bar_type="dualbar"; shift ;;
          --no-glitch) no_glitch=1; shift ;;
          --live) qml_path="$2"; shift 2 ;;
          -h|--help) usage; exit 0 ;;
          *) echo "unknown arg: $1" >&2; usage >&2; exit 1 ;;
        esac
      done
      [ -d "$qml_path" ] && qml_path="$qml_path/bar.qml"

      tmp_cfg=""
      stopped_svc=""
      cleanup() {
        [ -n "$tmp_cfg" ] && rm -f "$tmp_cfg"
        if [ -n "$stopped_svc" ]; then
          systemctl --user start "$stopped_svc" 2>/dev/null || true
        fi
      }
      trap cleanup EXIT INT TERM

      if [ "$no_glitch" = 1 ]; then
        tmp_cfg=$(mktemp /tmp/hydrix-qs-bar-cfg.XXXXXX.json)
        jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
        cfg_file="$tmp_cfg"
      fi

      if [ "$swap" = 1 ] && systemctl --user is-active --quiet quickshell-bar.service 2>/dev/null; then
        stopped_svc=quickshell-bar.service
        systemctl --user stop "$stopped_svc"
      fi

      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_BAR_MODE="$mode"
      export HYDRIX_QS_BAR_TYPE="$bar_type"
      export HYDRIX_QS_CONFIG="$cfg_file"
      quickshell -p "$qml_path"
    '';
  };
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable && installed) {
    hydrix.cli.previews.bar = {
      run = "${previewCmd}/bin/hydrix-qs-bar-preview";
      description = "the QuickShell bar in a window, or live in its place (--swap)";
    };

    home-manager.users.${username} = {
      home.packages =
        [
          pkgs.quickshell
          wsNameScript
        ]
        ++ lib.optionals cfg.enable [runDaemon];

      systemd.user.services.quickshell-bar = lib.mkIf cfg.enable {
        Unit = {
          Description = "QuickShell status bar";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${runDaemon}/bin/quickshell-bar";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };

      systemd.user.services.hydrix-vm-poller = lib.mkIf (cfg.enable && isHost) {
        Unit = {
          Description = "Hydrix VM metrics poller";
          After = ["graphical-session.target"];
          PartOf = ["graphical-session.target"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${vmPollerScript}/bin/hydrix-vm-poller";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = ["graphical-session.target"];
      };
    };
  };
}
