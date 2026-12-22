# Hyprland Window Manager Module
#
# NixOS-level Hyprland setup: enables compositor, portals, packages.
# Gated on hydrix.hyprland.enable.
#
# Hyprland config (keybindings, rules, aesthetics) lives in:
#   modules/wm/hyprland/hyprland.nix
# App launcher lives in:
#   launcher.nix (hydrix-apps, vm-launch; menus through hydrix-menu, menu.nix)
#
# Use `hyprland-launch` to start Hyprland: it supervises Hyprland (restart after a
# crash, fallback config, see hyprlandSupervise) with stdout/stderr piped to the
# journal instead of the controlling TTY. Login managers (SDDM) exec a raw
# binary via argv with no shell, so there's no way to redirect output at the Exec=
# level; without this, Hyprland's startup log briefly flashes on the VT before the
# compositor takes over the display.
#
{
  config,
  pkgs,
  lib,
  ...
}: let
  cfg = config.hydrix.graphical;

  kb = cfg.keyboard;
  term = config.hydrix.terminal;
  menu = import ./menu.nix {inherit config lib pkgs;};

  # Minimal session used when the real config is missing or keeps crashing Hyprland: a
  # terminal, a launcher and window management, nothing that could be the crash cause (no
  # plugins, no VM integration). waypipe-connect refuses VMs here, as hypr-clip-guard is absent.
  render = import ./render.nix {inherit lib;};
  bind = mods: key: dispatch: {inherit mods key dispatch;};
  fallbackModel = {
    monitors =
      lib.optional ((cfg.scaling.hyprInternalScale or null) != null) {
        output = cfg.scaling.hyprInternalOutput or "eDP-1";
        position = "0x0";
        scale = toString cfg.scaling.hyprInternalScale;
      }
      ++ [
        {
          output = "";
          scale = "1";
        }
      ];
    settings = {
      input = {
        kb_layout = kb.layout;
        kb_variant = kb.variant;
        kb_options = kb.xkbOptions;
      };
      misc = {
        disable_hyprland_logo = true;
        disable_splash_rendering = true;
        background_color = "rgba(000000ff)";
        disable_watchdog_warning = true;
      };
    };
    execOnce = [
      ''hyprctl seterror "rgba(ff5555ff)" "Hydrix fallback session: the regular Hyprland config is missing or crashed Hyprland. No VM windows here. SUPER+Return terminal, SUPER+D launcher, SUPER+CTRL+SHIFT+E exit (log in again for the regular session). Log: journalctl -t hyprland"''
    ];
    binds =
      [
        (bind ["SUPER"] "Return" {exec = term;})
        (bind ["SUPER"] "D" {exec = "${menu}/bin/hydrix-menu drun";})
        (bind ["SUPER"] "Q" {"window.close" = {};})
        (bind ["SUPER"] "F" {"window.fullscreen" = {mode = "fullscreen";};})
        (bind ["SUPER" "SHIFT"] "space" {"window.float" = {};})
        (bind ["SUPER" "CTRL" "SHIFT"] "E" {exit = {};})
      ]
      ++ lib.concatMap (d: [
        (bind ["SUPER"] d.k {focus.direction = d.d;})
        (bind ["SUPER"] d.a {focus.direction = d.d;})
        (bind ["SUPER" "SHIFT"] d.k {"window.move".direction = d.d;})
        (bind ["SUPER" "SHIFT"] d.a {"window.move".direction = d.d;})
      ]) [
        {
          k = "h";
          a = "left";
          d = "left";
        }
        {
          k = "j";
          a = "down";
          d = "down";
        }
        {
          k = "k";
          a = "up";
          d = "up";
        }
        {
          k = "l";
          a = "right";
          d = "right";
        }
      ]
      ++ lib.concatMap (n: [
        (bind ["SUPER"] (toString n) {focus.workspace = n;})
        (bind ["SUPER" "SHIFT"] (toString n) {"window.move".workspace = n;})
      ]) (lib.range 1 9)
      ++ [
        ((bind ["SUPER"] "mouse:272" {"window.drag" = {};}) // {mouse = true;})
        ((bind ["SUPER"] "mouse:273" {"window.resize" = {};}) // {mouse = true;})
      ];
  };
  fallbackConf = pkgs.writeText "hyprland-fallback.lua" (render.renderLua fallbackModel);

  # Supervises Hyprland in place of start-hyprland, whose watchdog restarts a crashed
  # Hyprland in safe mode: upstream's example config (kitty on SUPER+Q) until "Load config"
  # is clicked. Here a crash restarts the regular config; two crashes within a minute of
  # starting switch to fallbackConf; two quick crashes of that end the session. A missing
  # config starts fallbackConf too, where Hyprland would generate its example config.
  # Exit status 0 (exit dispatcher) and SIGTERM/SIGHUP (logout) end the session as usual.
  hyprlandSupervise = pkgs.writeShellScript "hyprland-supervise" ''
    cfgdir="''${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
    mode=regular
    [ -e "$cfgdir/hyprland.lua" ] || mode=fallback
    stopping=0
    trap 'stopping=1' TERM HUP INT
    quick=0
    while :; do
      started=$(${pkgs.coreutils}/bin/date +%s)
      echo "hyprland-launch: starting Hyprland ($mode config)"
      if [ "$mode" = fallback ]; then
        Hyprland --config ${fallbackConf} "$@"
      else
        Hyprland "$@"
      fi
      rc=$?
      case "$rc" in 0|129|130|143) exit "$rc" ;; esac
      [ "$stopping" = 1 ] && exit "$rc"
      echo "hyprland-launch: Hyprland exited with status $rc ($mode config)"
      [ $(( $(${pkgs.coreutils}/bin/date +%s) - started )) -ge 60 ] && quick=0
      quick=$((quick + 1))
      if [ "$quick" -ge 2 ]; then
        if [ "$mode" = fallback ]; then
          echo "hyprland-launch: the fallback config crashed twice, giving up"
          exit "$rc"
        fi
        mode=fallback
        quick=0
      fi
    done
  '';

  hyprlandLaunch = pkgs.writeShellScriptBin "hyprland-launch" ''
    exec ${pkgs.systemd}/bin/systemd-cat -t hyprland ${hyprlandSupervise} "$@"
  '';

  # Ephemeral, per-invocation XWayland via xwayland-satellite. Keeps the host
  # Hyprland session pure Wayland (`xwayland.enabled = false`, DISPLAY unset),
  # spawning a private XWayland display strictly for one command's process tree
  # and tearing it down immediately on exit.
  xrunPkg = pkgs.writeShellScriptBin "xrun" ''
    set -euo pipefail
    if [[ $# -eq 0 || "$1" == "-h" || "$1" == "--help" ]]; then
      echo "Usage: xrun <command> [args...]"
      echo "Runs an X11 app inside an ephemeral per-app xwayland-satellite instance."
      exit 0
    fi

    if [[ -n "''${DISPLAY:-}" ]]; then
      exec "$@"
    fi

    disp=""
    for n in $(${pkgs.coreutils}/bin/seq 50 99); do
      if [[ ! -e "/tmp/.X11-unix/X''${n}" && ! -e "/tmp/.X''${n}-lock" ]]; then
        disp=":''${n}"
        break
      fi
    done
    if [[ -z "$disp" ]]; then
      echo "xrun: no free X display found in :50..:99" >&2
      exit 1
    fi

    log=$(${pkgs.coreutils}/bin/mktemp -t xrun-satellite.XXXXXX)
    ${pkgs.xwayland-satellite}/bin/xwayland-satellite "$disp" >"$log" 2>&1 &
    sat_pid=$!

    cleanup() {
      kill "$sat_pid" 2>/dev/null || true
      wait "$sat_pid" 2>/dev/null || true
      ${pkgs.coreutils}/bin/rm -f "$log"
    }
    trap cleanup EXIT INT TERM

    sock="/tmp/.X11-unix/X''${disp#:}"
    ready=0
    for _ in $(${pkgs.coreutils}/bin/seq 100); do
      if [[ -S "$sock" ]]; then
        ready=1
        break
      fi
      if ! kill -0 "$sat_pid" 2>/dev/null; then
        echo "xrun: xwayland-satellite exited early:" >&2
        ${pkgs.coreutils}/bin/cat "$log" >&2
        exit 1
      fi
      ${pkgs.coreutils}/bin/sleep 0.05
    done

    if [[ "$ready" != 1 ]]; then
      echo "xrun: timed out waiting for $sock" >&2
      ${pkgs.coreutils}/bin/cat "$log" >&2
      exit 1
    fi

    rc=0
    DISPLAY="$disp" "$@" || rc=$?
    exit "$rc"
  '';
in {
  # components/: the parts a config can fork (`hydrix fork <name>`, ../../../lib/components.nix).
  imports = [
    ./hyprland.nix
    ./session.nix
    ./hyprimate.nix
    ./lockscreen.nix
    ./launcher.nix
    ./waypipe.nix
    ./components/hyprland-settings
    ./components/hyprland-binds
  ];

  config = lib.mkIf (cfg.enable && config.hydrix.hyprland.enable) {
    # hydrix.hyprland.fromUnstable: compositor, plugins and portal from one nixpkgs, so
    # plugin headers always match the running Hyprland.
    nixpkgs.overlays = lib.mkIf config.hydrix.hyprland.fromUnstable [
      (final: prev: {
        inherit (final.unstable) hyprland hyprlandPlugins xdg-desktop-portal-hyprland;
      })
    ];

    programs.hyprland = {
      enable = true;
      # Always the XWayland-capable build: it is the one in the binary cache,
      # and turning this off makes NixOS rebuild Hyprland from source. With
      # hydrix.hyprland.xwayland.enable off, XWayland is disabled at runtime
      # instead (`xwayland = { enabled = false }` in hydrix-generated.lua).
      xwayland.enable = lib.mkDefault true;
    };

    # Hydrix renders Lua config and IPC, which requires Hyprland 0.57+.
    assertions = [
      {
        assertion = lib.versionAtLeast config.programs.hyprland.package.version "0.57";
        message = "Hydrix requires Hyprland 0.57 or later (Lua config), got ${config.programs.hyprland.package.version}; enable hydrix.hyprland.fromUnstable if your nixpkgs channel ships an older version.";
      }
    ];

    # XDG portal for screen sharing, file pickers, etc.
    # xdg-desktop-portal-hyprland is intentionally NOT listed here —
    # home-manager's wayland.windowManager.hyprland (systemd.enable = true)
    # activates it via systemd.user.packages. Listing it in extraPortals too
    # causes a duplicate xdg-desktop-portal-hyprland.service symlink → build failure.
    xdg.portal = {
      enable = lib.mkDefault true;
      extraPortals = [pkgs.xdg-desktop-portal-gtk];
      config.hyprland.default = ["hyprland" "gtk"];
    };

    # Required by home-manager's xdg.portal with useUserPackages enabled
    environment.pathsToLink = ["/share/applications" "/share/xdg-desktop-portal"];

    environment.systemPackages = with pkgs; [
      hyprlandLaunch # Session entry point: supervised Hyprland, log to the journal
      xrunPkg # On-demand per-app ephemeral XWayland (xwayland-satellite)
      hyprlock # Screen locker
      hyprpicker # Color picker (Wayland-native)
      wl-clipboard # wl-copy / wl-paste
      wlr-randr # xrandr equivalent for wlroots
      grim # Screenshot
      slurp # Region select (for grim)
      libnotify # notify-send (daemon: swaync, theming/programs/swaync.nix)

      # socat for VM app forwarding; the patched waypipe comes from ./waypipe.nix
      socat
    ];

    # Polkit agent (needed by Hyprland for auth dialogs)
    security.polkit.enable = true;

    # PAM for hyprlock authentication
    security.pam.services.hyprlock.enable = lib.mkDefault true;
  };
}
