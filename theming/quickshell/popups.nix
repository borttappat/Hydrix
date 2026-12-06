# custom/quickshell-popups.nix: Unified floating QuickShell popup suite
# sharing Theme.qml, PanelGlitch.qml, and PopupShell.qml.
#
# Provides toggle-on-repress floating overlays with launcher-matched open/close
# glitch + fade animations (clean fades when hydrix-glitch is off):
#   hydrix-qs-help       Tools & Bindings helper + interactive command palette (Mod+I)
#   hydrix-qs-bluetooth  Bluetooth manager (Mod+Shift+B, replaces bluetui)
#   hydrix-qs-audio      Audio mixer & quick output switcher (Mod+Shift+A)
#   hydrix-qs-wallpaper  Wallpaper & wal theme picker with hi-res preview (Mod+Ctrl+W, replaces wp)
#   hydrix-qs-vault      Vault credential picker with VM-isolated copy (Mod+P, replaces vault-pick)
#   hydrix-qs-vms        Floating VM control panel (Mod+M, press t for full hydrix-tui)
#   hydrix-qs-power      Session & power menu (Mod+Shift+Q)
{
  config,
  lib,
  pkgs,
  hyprland ? null,
  ...
}: let
  cfg = config.hydrix.quickshell.popups;
  overrideDir = config.hydrix.quickshell.overrideDir;
  username = config.hydrix.username;

  hyprlandPkg =
    if (config.hydrix.hyprland.pinnedInput or false) && hyprland != null
    then hyprland.packages.${pkgs.stdenv.hostPlatform.system}.hyprland
    else pkgs.hyprland;
  hyprLua = config.hydrix.hyprland.configFormat == "lua";

  gfx = config.hydrix.graphical;
  ui = gfx.ui;
  gl = config.hydrix.glitch;
  configDir = config.hydrix.paths.configDir or "/home/${username}/hydrix-config";

  fontFamily = gfx.font.family or "Iosevka";
  fontSizePx = lib.max 11 (builtins.floor (gfx.font.size * (gfx.font.relations.notifications or 1.0) * 4 / 3));
  panelOpacity = ui.opacity.overlayOverrides.notifications or ui.opacity.overlay;
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;
  hasAudioCli = config.hydrix ? audio && config.hydrix.audio ? cli;
  audioCmd =
    if hasAudioCli
    then "${config.hydrix.audio.cli}/bin/audio"
    else "audio";

  configJson = pkgs.writeText "quickshell-popups-config.json" (builtins.toJSON {
    inherit fontFamily fontSizePx panelOpacity;
    panelRadius = ui.panelRadius;
    borderWidth = ui.border;
    shadowEnabled = shadowOn;
    launcher = {
      terminal = config.hydrix.terminal;
      openFrames = gl.launcher.openFrames or gl.frames or 6;
      closeFrames = gl.launcher.closeFrames or 5;
      strength = gl.launcher.strength or 0.5;
    };
    glitch = {
      enable = cfg.glitch.enable;
      bursts = cfg.glitch.bursts;
      frames = gl.frames or 6;
      frameMs = gl.frameMs or 40;
      strength = gl.launcher.strength or 0.5;
    };
  });

  qmlDir = pkgs.runCommand "hydrix-quickshell-popups" {} ''
    mkdir -p "$out"
    cp ${./qml}/Theme.qml "$out/"
    cp ${./qml}/PanelGlitch.qml "$out/"
    cp ${./qml}/PopupShell.qml "$out/"
    cp ${./qml}/help.qml "$out/"
    cp ${./qml}/bluetooth.qml "$out/"
    cp ${./qml}/audio.qml "$out/"
    cp ${./qml}/wallpaper.qml "$out/"
    cp ${./qml}/vault.qml "$out/"
    cp ${./qml}/vms.qml "$out/"
    cp ${./qml}/files.qml "$out/"
    cp ${./qml}/power.qml "$out/"
    ${lib.optionalString (overrideDir != null) ''
      for f in Theme.qml PanelGlitch.qml PopupShell.qml help.qml bluetooth.qml audio.qml wallpaper.qml vault.qml vms.qml files.qml power.qml; do
        [ -f "${overrideDir}/$f" ] && cp -f "${overrideDir}/$f" "$out/$f"
      done
    ''}
    cp ${configJson} "$out/config.json"
  '';

  mkPopup = {
    name,
    qml,
    ipc,
    extraInputs ? [],
    extraEnv ? "",
  }:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [pkgs.quickshell pkgs.jq pkgs.coreutils] ++ extraInputs;
      text = ''
        no_glitch=0
        qml_path="${qmlDir}/${qml}"
        cfg_file="${qmlDir}/config.json"

        while [ $# -gt 0 ]; do
          case "$1" in
            --no-glitch) no_glitch=1; shift ;;
            --live) qml_path="$2"; shift 2 ;;
            -h|--help)
              echo "usage: ${name} [--no-glitch] [--live PATH]"
              exit 0 ;;
            *) shift ;;
          esac
        done
        [ -d "$qml_path" ] && qml_path="$qml_path/${qml}"

        if quickshell -p "$qml_path" ipc call ${ipc} closePanel 2>/dev/null; then
          exit 0
        fi

        tmp_cfg=""
        # shellcheck disable=SC2329
        cleanup() { [ -n "$tmp_cfg" ] && rm -f "$tmp_cfg"; }
        trap cleanup EXIT INT TERM

        if [ "$no_glitch" = 1 ]; then
          tmp_cfg=$(mktemp /tmp/hydrix-qs-popcfg.XXXXXX.json)
          jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
          cfg_file="$tmp_cfg"
        fi

        export QT_QPA_PLATFORM=wayland
        export QT_SCALE_FACTOR=1
        export HYDRIX_QS_CONFIG="$cfg_file"
        ${extraEnv}
        exec quickshell -p "$qml_path"
      '';
    };

  helpCmd = mkPopup {
    name = "hydrix-qs-help";
    qml = "help.qml";
    ipc = "help";
  };

  bluetoothCmd = mkPopup {
    name = "hydrix-qs-bluetooth";
    qml = "bluetooth.qml";
    ipc = "bluetooth";
    extraInputs = [pkgs.bluez pkgs.gnugrep pkgs.gnused];
  };

  audioCmdPkg = mkPopup {
    name = "hydrix-qs-audio";
    qml = "audio.qml";
    ipc = "audio";
    extraInputs = [pkgs.pulseaudio] ++ lib.optional hasAudioCli config.hydrix.audio.cli;
    extraEnv = ''
      export HYDRIX_QS_AUDIO_CMD="${audioCmd}"
    '';
  };

  wallpaperCmd = mkPopup {
    name = "hydrix-qs-wallpaper";
    qml = "wallpaper.qml";
    ipc = "wallpaper";
    extraInputs = [pkgs.findutils pkgs.util-linux];
    extraEnv = ''
      export HYDRIX_QS_WP_DIRS="$HOME/wallpapers:${configDir}/wallpapers"
    '';
  };

  vmActionCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-vm-action";
    runtimeInputs = [pkgs.libnotify pkgs.gnused pkgs.coreutils pkgs.systemd pkgs.gawk pkgs.socat pkgs.jq];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      action="''${1:-}"
      key="''${2:-}"
      vm_name="''${3:-$key}"
      label="''${4:-$key}"
      extra="''${5:-}"
      term="${config.hydrix.terminal}"

      [ -n "$action" ] && [ -n "$key" ] || exit 1

      tmp=$(mktemp -p "''${XDG_RUNTIME_DIR:-/tmp}" hydrix-qs-vmact.XXXXXX)
      # shellcheck disable=SC2329
      cleanup() { rm -f "$tmp"; }
      trap cleanup EXIT INT TERM

      esc=$(printf '\033')
      bel=$(printf '\007')
      cr=$(printf '\r')

      clean_output() {
        sed -E "s/''${cr}$//; s/.*''${cr}//; s/''${esc}\\[[0-9;?]*[a-zA-Z]//g; s/''${esc}\\][^''${bel}]*''${bel}//g" "$1" \
          | awk '
            { lines[NR] = $0 }
            END {
              start = 1
              while (start <= NR && lines[start] ~ /^[[:space:]]*$/) start++
              end = NR
              while (end >= start && lines[end] ~ /^[[:space:]]*$/) end--
              total = end - start + 1
              if (total <= 0) exit
              max = 32
              if (total > max) {
                printf "... (%d earlier lines omitted)\n", total - max
                start = end - max + 1
              }
              for (i = start; i <= end; i++) print lines[i]
            }
          ' | head -c 2600
      }

      announce=""
      done_label=""
      rc=0

      case "$action" in
        start)
          announce="starting..."
          done_label="started"
          ;;
        stop)
          announce="stopping..."
          done_label="stopped"
          ;;
        restart)
          announce="restarting..."
          done_label="restarted"
          ;;
        rebuild)
          announce="rebuilding..."
          done_label="rebuilt"
          ;;
        build)
          announce="building..."
          done_label="built"
          ;;
        switch)
          announce="switching..."
          done_label="switched"
          ;;
        backup)
          announce="creating backup..."
          done_label="backup created"
          ;;
        vpn)
          target="''${extra:-on}"
          announce="VPN -> ''${target}..."
          done_label="VPN ''${target}"
          ;;
        terminal)
          announce="launching ''${term}..."
          done_label="''${term} launched"
          ;;
        app)
          announce="launching ''${extra}..."
          done_label="''${extra} launched"
          ;;
        status)
          done_label="status"
          ;;
        logs)
          done_label="recent logs"
          ;;
        generations)
          done_label="generations"
          ;;
        *)
          notify-send -a shard -u critical "VM ''${label}: unknown action" "$action"
          exit 1
          ;;
      esac

      if [ -n "$announce" ]; then
        notify-send -a shard -u low "VM ''${label}: ''${announce}" "" 2>/dev/null || true
      fi

      case "$action" in
        start)
          shard start "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        stop)
          shard stop "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        restart)
          shard restart "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        rebuild)
          shard rebuild "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        build)
          shard build "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        switch)
          shard switch "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        backup)
          shard backup create "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        vpn)
          target="''${extra:-on}"
          resp=$(printf 'VPNSET\n%s %s\n' "$target" "$key" | socat -t20 -T20 - VSOCK-CONNECT:200:14506 2>&1 || true)
          if jq -e '.ok' <<< "$resp" >/dev/null 2>&1; then
            {
              printf 'VPN %s for %s\n' "$target" "$key"
              jq -r 'to_entries[] | select(.key != "ok") | "\(.key): \(.value)"' <<< "$resp" 2>/dev/null || true
            } >"$tmp"
          else
            err=$(jq -r '.error // empty' <<< "''${resp:-null}" 2>/dev/null || true)
            printf '%s\n' "''${err:-''${resp:-no response from router}}" >"$tmp"
            rc=1
          fi
          if command -v hydrix-dash-router-stats >/dev/null 2>&1; then
            hydrix-dash-router-stats >/dev/null 2>&1 || true
          fi
          ;;
        terminal)
          shard app "$key" "$term" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
        app)
          read -r -a app_args <<< "$extra"
          if [ "''${#app_args[@]}" -eq 0 ]; then
            echo "No app command provided" >"$tmp"
            rc=1
          else
            shard app "$key" "''${app_args[@]}" </dev/null >"$tmp" 2>&1 || rc=$?
          fi
          ;;
        status)
          {
            shard status "$key" </dev/null 2>&1 || rc=$?
            sw=$(shard switch-status "$key" </dev/null 2>&1 || true)
            if [ -n "$sw" ]; then
              printf '\n%s\n' "$sw"
            fi
          } >"$tmp"
          ;;
        logs)
          { sudo journalctl -u "microvm@''${vm_name}.service" -n 25 --no-pager --output=short-iso </dev/null; } >"$tmp" 2>&1 || rc=$?
          ;;
        generations)
          shard generations list "$key" </dev/null >"$tmp" 2>&1 || rc=$?
          ;;
      esac

      body=$(clean_output "$tmp")
      if [ "$rc" -eq 0 ]; then
        notify-send -a shard -u normal "VM ''${label}: ''${done_label}" "''${body:-Done}" 2>/dev/null || true
      else
        notify-send -a shard -u critical "VM ''${label}: ''${action} failed (exit ''${rc})" "''${body:-No output}" 2>/dev/null || true
      fi
      exit "$rc"
    '';
  };

  vmsCmd = mkPopup {
    name = "hydrix-qs-vms";
    qml = "vms.qml";
    ipc = "vms";
    extraInputs = [hyprlandPkg pkgs.gawk pkgs.systemd vmActionCmd];
    extraEnv = ''
      export HYDRIX_QS_HYPR_LUA="${
        if hyprLua
        then "1"
        else "0"
      }"
      export HYDRIX_QS_VM_ACTION="${vmActionCmd}/bin/hydrix-qs-vm-action"
    '';
  };

  powerCmd = mkPopup {
    name = "hydrix-qs-power";
    qml = "power.qml";
    ipc = "power";
    extraInputs = [pkgs.systemd];
  };

  filesCmd = mkPopup {
    name = "hydrix-qs-files";
    qml = "files.qml";
    ipc = "files";
    extraInputs = [hyprlandPkg pkgs.findutils pkgs.wl-clipboard pkgs.libnotify pkgs.systemd pkgs.xdg-utils];
  };

  # Vault picker preserves hypr-clip-guard VM clipboard isolation by recording the
  # previously focused window, closing the overlay first, refocusing it, and only
  # then calling `vault copy`.
  vaultCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-vault";
    runtimeInputs = [pkgs.quickshell hyprlandPkg pkgs.jq pkgs.coreutils pkgs.wl-clipboard pkgs.libnotify];
    text = ''
      no_glitch=0
      qml_path="${qmlDir}/vault.qml"
      cfg_file="${qmlDir}/config.json"

      while [ $# -gt 0 ]; do
        case "$1" in
          --no-glitch) no_glitch=1; shift ;;
          --live) qml_path="$2"; shift 2 ;;
          -h|--help)
            echo "usage: hydrix-qs-vault [--no-glitch] [--live PATH]"
            exit 0 ;;
          *) shift ;;
        esac
      done
      [ -d "$qml_path" ] && qml_path="$qml_path/vault.qml"

      if quickshell -p "$qml_path" ipc call vault closePanel 2>/dev/null; then
        exit 0
      fi

      prev=$(hyprctl activewindow -j 2>/dev/null | jq -r '.address // empty' || true)
      tmp_out=$(mktemp -p "''${XDG_RUNTIME_DIR:-/tmp}" hydrix-qs-vault.XXXXXX)
      tmp_cfg=""
      # shellcheck disable=SC2329
      cleanup() { rm -f "$tmp_out" "$tmp_cfg"; }
      trap cleanup EXIT INT TERM

      if [ "$no_glitch" = 1 ]; then
        tmp_cfg=$(mktemp /tmp/hydrix-qs-vcfg.XXXXXX.json)
        jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
        cfg_file="$tmp_cfg"
      fi

      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_CONFIG="$cfg_file"
      export HYDRIX_QS_VAULT_OUT="$tmp_out"
      export HYDRIX_QS_VAULT_CMD="vault"
      quickshell -p "$qml_path" || true

      [ -s "$tmp_out" ] || exit 0
      { read -r path; read -r field; } < "$tmp_out"
      [ -n "$path" ] || exit 0
      field="''${field:-password}"

      if [ -n "$prev" ]; then
        ${
        if hyprLua
        then ''hyprctl dispatch "hl.dsp.focus({ window = 'address:$prev' })" >/dev/null 2>&1 || true''
        else ''hyprctl dispatch focuswindow "address:$prev" >/dev/null 2>&1 || true''
      }
        sleep 0.05
      fi
      exec vault copy "$path" "$field"
    '';
  };
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable && cfg.enable) {
    home-manager.users.${username} = {
      home.packages = [
        pkgs.quickshell
        helpCmd
        bluetoothCmd
        audioCmdPkg
        wallpaperCmd
        vaultCmd
        vmsCmd
        vmActionCmd
        filesCmd
        powerCmd
      ];
    };
  };
}
