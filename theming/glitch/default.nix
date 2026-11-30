# The glitch look (options: theming/glitch/options.nix, hydrix.glitch).
#
# Everything draws with hydrix-ui (hydrix-ui/, Rust: the shared ui library,
# hydrix-glitch-title and hydrix-launcher), placed and sized like the Plymouth
# splash title (theming/boot/plymouth.nix), so a burst on the desktop lands where
# the splash's did.
#
# - indicator: after each workspace switch the workspace name (and its VM) shows
#   for showMs where the splash title sits, glitched, then fades. Once per login
#   startupText. `hydrix-glitch-say [--top] TEXT` shows any text the same way
#   (queued; --top: top right, below the bar); shard sends VM start stages
#   through it (hydrix.microvmHost.statusCommand). A layer-shell surface over
#   everything that never takes input. Glitch colors: the text in wal color1,
#   ghosts and blocks in the window border gradient's two stops, the host's or the
#   VM's (border-colors.nix, hydrix-focus included).
# - notifications: the indicator is the notification daemon instead of swaync:
#   host notifications bottom right, VM ones top right, all kept in
#   $XDG_RUNTIME_DIR/hydrix-notify until reboot; category hydrix-log ones only
#   there. `hydrix-notify list [N] | mute | unmute | size [+|-|SCALE] | clear |
#   status`; `hydrix-notify-panel` lists them in a floating terminal.
# - windows: the same service glitches new windows (windows.open), windows taking
#   focus (windows.focus) and windows filling a closed one's space (windows.fill),
#   as the launcher glitches in. The window's fade-in under it:
#   theming/wm/hyprland/hyprland.nix.
# - local settings: ~/.config/hydrix/glitch.conf overrides strengths, frames and the
#   move time at runtime (hydrix-ui/ui/src/local.rs); written commented once
#   (localSettings), never overwritten.
# - login, lock: "LOGIN" in SDDM (hydrix.sddm.title) and "LOCKED" frames for
#   hyprlock (`tools.lockTitle`), rendered with the declared colors and again with
#   wal's whenever the colorscheme changes.
# - splash: plymouth.nix. launcher: launcher.nix.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.glitch;
  ply = config.hydrix.plymouth;
  desktop = cfg.enable && config.hydrix.graphical.enable && config.hydrix.hyprland.enable;

  pkg = pkgs.callPackage ./hydrix-ui/package.nix {};
  # Only this program on PATH: the package's raw hydrix-launcher would shadow
  # the wrapper launcher.nix installs.
  titleBin = pkgs.runCommand "hydrix-glitch-title-bin" {} ''
    mkdir -p $out/bin
    ln -s ${pkg}/bin/hydrix-glitch-title $out/bin/
  '';
  say = pkgs.writeShellScriptBin "hydrix-glitch-say" ''
    exec ${pkg}/bin/hydrix-glitch-title say "$@"
  '';
  hydrixNotify = pkgs.writeShellScriptBin "hydrix-notify" ''
    exec ${pkg}/bin/hydrix-glitch-title notify "$@"
  '';
  panel = pkgs.writeShellScriptBin "hydrix-notify-panel" ''
    exec ${pkgs.alacritty}/bin/alacritty --class hypr-float -e ${pkgs.bash}/bin/bash -c \
      '${hydrixNotify}/bin/hydrix-notify list 50 | ${pkgs.less}/bin/less -R +G'
  '';

  # The border gradient's two stops, the host's or a VM's ($1: registry key or
  # label), as window borders draw them.
  borderColors = import ../wm/hyprland/border-colors.nix {inherit config lib pkgs;};
  borderCmd = pkgs.writeShellScript "hydrix-glitch-border" ''
    # shellcheck source=/dev/null
    . ${borderColors}
    if [ $# -gt 0 ]; then first=$(_border_vm "$1"); else first=$(_border_host); fi
    printf '%s %s\n' "$first" "$(_border_base)"
  '';

  # With swaync as the daemon: each summary's first line to the indicator (a
  # second line would show without the relay's [<label>] prefix), VM ones top right.
  swayncHook = pkgs.writeShellScript "hydrix-glitch-notify" ''
    [ "''${SWAYNC_APP_NAME:-}" = SwayNotificationCenter ] && exit 0
    [ "''${SWAYNC_CATEGORY:-}" = hydrix-log ] && exit 0
    dnd=$(${pkgs.coreutils}/bin/timeout 1 ${pkgs.swaynotificationcenter}/bin/swaync-client --skip-wait --get-dnd 2>/dev/null)
    [ "$dnd" = true ] && exit 0
    text=''${SWAYNC_SUMMARY:-}
    [ -n "$text" ] || text=''${SWAYNC_BODY:-}
    text=''${text%%$'\n'*}
    [ -n "$text" ] || exit 0
    case ''${SWAYNC_CATEGORY:-} in
      hydrix-vm-*) exec ${say}/bin/hydrix-glitch-say --top "$text" ;;
      *) exec ${say}/bin/hydrix-glitch-say "$text" ;;
    esac
  '';

  # The splash title's layout as fractions of the output height: title height,
  # the margin below it, and the progress bar plus gap to its right.
  refHeight = 1800.0;
  titleSize = builtins.floor (ply.fontSize * 1.6 * ply.titleScale);
  fontRatio = ply.fontSize / refHeight;
  titleRatio = titleSize / refHeight;
  rightRatio = ply.messageMargin + fontRatio / 6 + fontRatio * 0.9;
  font = "${ply.fontPackage}/share/fonts/truetype/Iosevka-Bold.ttf";
  kerningEm = toString (6.0 / titleSize);
  # Declared splash colors (text, ghosts, blocks); wal's replace them while active.
  declaredColors = with ply.colors; lib.concatStringsSep "," [accent highlight warn accentBright highlight];

  framesCmd = "${pkg}/bin/hydrix-glitch-title frames ${lib.escapeShellArgs [
    "--font"
    font
    "--height"
    (toString titleSize)
    "--kerning-em"
    kerningEm
    "--frames"
    (toString cfg.frames)
    "--colors"
    declaredColors
  ]}";

  loginFrames = pkgs.runCommand "hydrix-login-title" {} ''
    ${framesCmd} --wal-dir /nonexistent $out/login LOGIN
  '';
  # Runs after the boot-theme sync, which writes theme.conf.user only while a wal
  # scheme is active.
  sddmDir = "/var/lib/hydrix-boot-theme/sddm";
  walDir = "${config.users.users.${config.hydrix.username}.home}/.cache/wal";
  sddmTitleSync = pkgs.writeShellScript "hydrix-sddm-title-sync" ''
    set -eu
    if [ -f ${sddmDir}/theme.conf.user ]; then
      ${framesCmd} --wal-dir ${walDir} ${sddmDir}/title/login LOGIN
      printf 'titleImage="%s"\n' ${sddmDir}/title/login.png >> ${sddmDir}/theme.conf.user
    else
      rm -rf ${sddmDir}/title
    fi
  '';

  # Not ~/.cache/hydrix/hyprlock: a lock script may recreate that one at every lock.
  lockTitle = "${config.users.users.${config.hydrix.username}.home}/.cache/hydrix/lock-title/locked";

  args = lib.escapeShellArgs ([
      "--font"
      font
      "--title-ratio"
      (toString titleRatio)
      "--bottom-ratio"
      (toString ply.messageMargin)
      "--right-ratio"
      (toString rightRatio)
      "--kerning-em"
      kerningEm
      "--frames"
      (toString cfg.frames)
      "--frame-ticks"
      (toString (lib.max 1 (cfg.frameMs / 20)))
      "--show-ms"
      (toString cfg.indicator.showMs)
      "--fade-ms"
      (toString cfg.indicator.fadeMs)
      "--debounce-ms"
      (toString cfg.indicator.debounceMs)
      "--startup-text"
      cfg.indicator.startupText
      "--notify-scale"
      (toString cfg.notifications.scale)
      "--notify-show-ms"
      (toString cfg.notifications.showMs)
      "--border-cmd"
      "${borderCmd}"
      "--colors"
      declaredColors
    ]
    ++ lib.optional cfg.indicator.glitchOut "--glitch-out"
    ++ lib.optional cfg.notifications.enable "--notifications"
    ++ lib.optionals cfg.windows.open ["--windows-open" "--windows-open-style" cfg.windows.openStyle]
    ++ lib.optional cfg.windows.focus "--windows-focus"
    ++ lib.optional cfg.windows.fill "--windows-fill"
    ++ [
      "--window-strength"
      (toString cfg.windows.strength)
      "--window-focus-strength"
      (toString cfg.windows.focusStrength)
      "--window-focus-frames"
      (toString cfg.windows.focusFrames)
      "--window-fill-strength"
      (toString cfg.windows.fillStrength)
      "--window-move-ms"
      (toString cfg.windows.moveMs)
    ]);

  windowsOn = cfg.windows.open || cfg.windows.focus || cfg.windows.fill;

  # Every local key, commented out at its declared value.
  localTemplate = pkgs.writeText "glitch.conf" ''
    # Local glitch settings, read at runtime: no rebuild needed. Uncomment a line to
    # change it; the values shown were declared (hydrix.glitch) when this file was
    # written. The launcher reads it at every open, hydrix-glitch-title whenever it
    # changes. Delete the file to get a fresh copy at the next rebuild.

    # launcher.strength = ${toString cfg.launcher.strength}
    # launcher.open_frames = ${toString cfg.launcher.openFrames}
    # launcher.close_frames = ${toString cfg.launcher.closeFrames}

    # Windows opening, taking focus and filling a closed window's space.
    # windows.strength = ${toString cfg.windows.strength}
    # windows.focus_strength = ${toString cfg.windows.focusStrength}
    # windows.focus_frames = ${toString cfg.windows.focusFrames}
    # windows.fill_strength = ${toString cfg.windows.fillStrength}
    # How long windows take to move into freed space, ms (0: Hyprland's own).
    # windows.move_ms = ${toString cfg.windows.moveMs}
  '';
in {
  imports = [./plymouth.nix ./launcher.nix];

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      hydrix.glitch.tools = {
        frames = framesCmd;
        framesRaw = ["${pkg}/bin/hydrix-glitch-title" "frames-raw" "--frames" (toString cfg.frames) "--colors" declaredColors];
        hyprlockPatch = ./hyprlock-glitch-frames.patch;
        inherit titleSize refHeight rightRatio lockTitle;
        bottomRatio = ply.messageMargin;
      };
      assertions = [
        {
          assertion = cfg.notifications.enable -> cfg.indicator.enable;
          message = "hydrix.glitch.notifications.enable needs hydrix.glitch.indicator.enable: the indicator is the notification daemon.";
        }
        {
          assertion = windowsOn -> cfg.indicator.enable;
          message = "hydrix.glitch.windows needs hydrix.glitch.indicator.enable: the indicator's service draws it.";
        }
      ];
    })

    (lib.mkIf (desktop && cfg.indicator.enable) {
      hydrix.microvmHost.statusCommand = "${say}/bin/hydrix-glitch-say";
      hydrix.graphical.ui.notifications =
        if cfg.notifications.enable
        then {daemon = "none";}
        else {command = "${swayncHook}";};

      home-manager.users.${config.hydrix.username} = {
        home.packages = [titleBin say] ++ lib.optionals cfg.notifications.enable [hydrixNotify panel];
        systemd.user.services.hydrix-glitch-title = {
          Unit = {
            Description = "Glitched workspace names${lib.optionalString cfg.notifications.enable ", notifications"}${lib.optionalString windowsOn ", windows"}";
            After = ["hyprland-session.target"];
            PartOf = ["hyprland-session.target"];
          };
          Service = {
            ExecStart = "${pkg}/bin/hydrix-glitch-title ${args}";
            Restart = "on-failure";
            RestartSec = 2;
          };
          Install.WantedBy = ["hyprland-session.target"];
        };
      };
    })

    (lib.mkIf (cfg.enable && cfg.login.enable && config.hydrix.sddm.enable) {
      hydrix.sddm.title = {
        image = "${loginFrames}/login.png";
        inherit (cfg) frames frameMs;
        gapMinMs = cfg.gap.minMs;
        gapMaxMs = cfg.gap.maxMs;
        height = titleRatio;
        right = rightRatio;
        bottom = ply.messageMargin;
      };
      systemd.services = lib.mkIf config.hydrix.sddm.followWal (
        lib.genAttrs ["hydrix-boot-theme" "hydrix-boot-theme-init"]
        (_: {serviceConfig.ExecStartPost = [sddmTitleSync];})
      );
    })

    # Function form so `lib` is home-manager's (lib.hm.dag).
    (lib.mkIf (desktop && cfg.localSettings && (cfg.indicator.enable || cfg.launcher.enable)) {
      home-manager.users.${config.hydrix.username} = {lib, ...}: {
        home.activation.hydrixGlitchConf = lib.hm.dag.entryAfter ["writeBoundary"] ''
          conf="''${XDG_CONFIG_HOME:-$HOME/.config}/hydrix/glitch.conf"
          if [ ! -e "$conf" ]; then
            run mkdir -p "$(dirname "$conf")"
            run install -m 644 ${localTemplate} "$conf"
          fi
        '';
      };
    })

    # The LOCKED frames, before any lock and after colorscheme changes
    # (refresh-colors writes the trigger for every walrgb/apply/restore).
    (lib.mkIf (desktop && cfg.lock.enable) {
      home-manager.users.${config.hydrix.username} = {
        systemd.user.services.hydrix-lock-title = {
          Unit.Description = "Render the lock screen's glitched title";
          Service = {
            Type = "oneshot";
            ExecStart = "${framesCmd} ${lockTitle} LOCKED";
          };
          Install.WantedBy = ["hyprland-session.target"];
        };
        systemd.user.paths.hydrix-lock-title = {
          Unit.Description = "Re-render the lock title on colorscheme changes";
          Path.PathChanged = "%h/.cache/hydrix/boot-theme.trigger";
          Install.WantedBy = ["hyprland-session.target"];
        };
      };
    })
  ];
}
