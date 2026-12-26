# theming/quickshell/notifications.nix: QuickShell floating notification center
# (and optional standalone D-Bus notification daemon).
#
# By default (daemon = false), hydrix-glitch stays the live D-Bus notification
# daemon so incoming notifications render in hydrix-glitch's background glitch
# title style (bottom-right host, top-right VM in VM border colors), while
# Mod+Shift+N opens this floating keyboard-driven QuickShell notification
# center backed by $XDG_RUNTIME_DIR/hydrix-notify/{history.jsonl,muted}.
#
# Set daemon = true only if you want QuickShell to own org.freedesktop.Notifications
# itself (replacing hydrix-glitch's notification daemon / swaync with card popups).
#
# Preview safely:
#   hydrix.quickshell.notifications.preview = true;
#   hydrix preview notify              # floating sandbox (n: sample, c: clear, Esc: quit)
#   hydrix preview notify --history    # preview live hydrix-notify history.jsonl
#   hydrix preview notify --swap       # temporarily test standalone NotificationServer
#   hydrix preview notify --no-glitch
#   hydrix preview notify --live ~/hydrix-config/local/quickshell/notifications.qml
#
# Enable:
#   hydrix.quickshell.notifications.enable = true;
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.quickshell.notifications;
  installed = cfg.enable || cfg.preview;
  overrideDir = config.hydrix.quickshell.overrideDir;
  username = config.hydrix.username;

  gfx = config.hydrix.graphical;
  ui = gfx.ui;
  n = ui.notifications;
  gl = config.hydrix.glitch;

  fontFamily = gfx.font.family or "Iosevka";
  fontSizePx = lib.max 11 (gfx.font.pxFor "notifications");
  notifyOpacity = ui.opacity.overlayOverrides.notifications or ui.opacity.overlay;
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;

  offsetX = ui.gaps + n.offset + n.offsetCompensation.x;
  offsetY = n.offset + n.offsetCompensation.y;
  barType = config.hydrix.quickshell.bar.barType or "monobar";
  panelBottom =
    offsetY
    + (
      if barType == "monobar"
      then ui.gaps
      else 0
    );

  # Per-VM focusBorder hex map from the registry so VM-tagged notifications
  # match their window border colors (same as swaync-apply-colors).
  vmRegistry = config.hydrix.networking.vmRegistry or {};
  vmBorders = lib.mapAttrs (_: v: v.focusBorder) (
    lib.filterAttrs (_: v: (v.focusBorder or null) != null) vmRegistry
  );

  configJson = pkgs.writeText "quickshell-notifications-config.json" (builtins.toJSON {
    inherit fontFamily fontSizePx;
    panelRadius = ui.panelRadius;
    borderWidth = ui.border;
    shadowEnabled = shadowOn;
    notifications = {
      popups = cfg.popups;
      width = n.width;
      inherit offsetX offsetY panelBottom vmBorders;
      opacity = notifyOpacity;
      timeoutLow = n.timeout.low;
      timeoutNormal = n.timeout.normal;
      timeoutCritical = n.timeout.critical;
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

  qmlDir = pkgs.runCommand "hydrix-quickshell-notifications" {} ''
    mkdir -p "$out/notifications"
    cp ${./qml}/Theme.qml "$out/"
    cp ${./qml}/PanelGlitch.qml "$out/"
    cp ${./qml}/notifications.qml "$out/"
    cp ${./qml/notifications}/NotifyCard.qml "$out/notifications/"
    cp ${./qml/notifications}/NotifyPanel.qml "$out/notifications/"
    ${lib.optionalString (overrideDir != null) ''
      for f in Theme.qml PanelGlitch.qml notifications.qml notifications/NotifyCard.qml notifications/NotifyPanel.qml; do
        [ -f "${overrideDir}/$f" ] && cp -f "${overrideDir}/$f" "$out/$f"
      done
    ''}
    cp ${configJson} "$out/config.json"
  '';

  runDaemon = pkgs.writeShellApplication {
    name = "quickshell-notifications";
    runtimeInputs = [pkgs.quickshell];
    text = ''
      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_NOTIFY_MODE=daemon
      export HYDRIX_QS_CONFIG="${qmlDir}/config.json"
      exec quickshell -p "${qmlDir}/notifications.qml"
    '';
  };

  panelToggle = pkgs.writeShellApplication {
    name = "hydrix-qs-notify-panel";
    runtimeInputs = [pkgs.quickshell pkgs.systemd pkgs.gawk pkgs.coreutils];
    text = ''
      ${
        if cfg.daemon
        then ''
          if ! quickshell -p "${qmlDir}/notifications.qml" ipc call notify togglePanel 2>/dev/null; then
            pid=$(systemctl --user show -p MainPID --value quickshell-notifications.service 2>/dev/null || true)
            if [ -n "$pid" ] && [ "$pid" != "0" ]; then
              exec quickshell ipc --pid "$pid" call notify togglePanel
            fi
            exit 1
          fi
        ''
        else ''
          if quickshell -p "${qmlDir}/notifications.qml" ipc call notify closePanel 2>/dev/null; then
            exit 0
          fi
          export QT_QPA_PLATFORM=wayland
          export QT_SCALE_FACTOR=1
          export HYDRIX_QS_NOTIFY_MODE=history
          export HYDRIX_QS_CONFIG="${qmlDir}/config.json"
          exec quickshell -p "${qmlDir}/notifications.qml"
        ''
      }
    '';
  };

  previewCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-notify-preview";
    runtimeInputs = [pkgs.quickshell pkgs.jq pkgs.gawk pkgs.coreutils pkgs.systemd];
    text = ''
      mode="preview"
      swap=0
      no_glitch=0
      force_popups=0
      qml_path="${qmlDir}/notifications.qml"
      cfg_file="${qmlDir}/config.json"

      usage() {
        cat <<'EOF'
      usage: hydrix preview notify [--history] [--swap] [--popups] [--no-glitch] [--live PATH]
        (default)    floating sandbox preview (n: sample, c: clear, Esc/q: quit);
                     never claims D-Bus so hydrix-glitch/swaync stay untouched
        --history    open the live hydrix-notify history.jsonl center
        --swap       temporarily stop swaync.service, run live NotificationServer,
                     and restart swaync.service on exit (Ctrl+C)
        --popups     force top-right popups on (with --swap)
        --no-glitch  run with glitch effects disabled (clean fade)
        --live PATH  load QML from DIR or notifications.qml (e.g. ~/hydrix-config/local/quickshell)
      EOF
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          --history) mode="history"; shift ;;
          --swap) swap=1; mode="daemon"; shift ;;
          --popups) force_popups=1; shift ;;
          --no-glitch) no_glitch=1; shift ;;
          --live) qml_path="$2"; shift 2 ;;
          -h|--help) usage; exit 0 ;;
          *) echo "unknown arg: $1" >&2; usage >&2; exit 1 ;;
        esac
      done
      [ -d "$qml_path" ] && qml_path="$qml_path/notifications.qml"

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
        tmp_cfg=$(mktemp /tmp/hydrix-qs-notify-cfg.XXXXXX.json)
        jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
        cfg_file="$tmp_cfg"
      fi

      if [ "$swap" = 1 ]; then
        for svc in quickshell-notifications.service swaync.service; do
          if systemctl --user is-active --quiet "$svc" 2>/dev/null; then
            stopped_svc="$svc"
            systemctl --user stop "$svc"
            break
          fi
        done
      fi

      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_NOTIFY_MODE="$mode"
      export HYDRIX_QS_NOTIFY_POPUPS="$force_popups"
      export HYDRIX_QS_CONFIG="$cfg_file"
      quickshell -p "$qml_path"
    '';
  };
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable && installed) {
    # Only release org.freedesktop.Notifications when explicitly running
    # QuickShell as the standalone D-Bus daemon (daemon = true). By default,
    # hydrix-glitch keeps owning D-Bus and rendering background glitch titles.
    hydrix.glitch.notifications.enable = lib.mkIf (cfg.enable && cfg.daemon) (lib.mkOverride 1100 false);
    hydrix.graphical.ui.notifications.daemon = lib.mkIf (cfg.enable && cfg.daemon) (lib.mkOverride 1100 "none");

    hydrix.cli.previews.notify = {
      run = "${previewCmd}/bin/hydrix-qs-notify-preview";
      description = "QuickShell notifications in a sandbox window";
    };

    home-manager.users.${username} = {
      home.packages =
        [
          pkgs.quickshell
          pkgs.libnotify
        ]
        ++ lib.optionals cfg.enable [
          panelToggle
        ]
        ++ lib.optionals (cfg.enable && cfg.daemon) [
          runDaemon
        ];

      systemd.user.services.quickshell-notifications = lib.mkIf (cfg.enable && cfg.daemon) {
        Unit = {
          Description = "QuickShell notification daemon";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${runDaemon}/bin/quickshell-notifications";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };
    };
  };
}
