# hydrix-menu: the one menu every Hydrix launcher and picker calls.
#
#   hydrix-menu dmenu [--prompt P] [--lines N] [--width W] [--password]
#   hydrix-menu drun | run
#
# dmenu reads lines on stdin and prints the choice. drun and run start the
# chosen application or PATH program. The program behind it is
# hydrix.graphical.ui.launcher.menu (same interface, but drun/run print the
# command; hydrix-menu starts it through `hyprctl dispatch exec`), or wofi
# with the Hydrix wofi style (wofi.nix) when that is null.
#
# Imported by each module that calls it (wofi.nix, waypipe.nix, focus-mode.nix);
# the derivation is the same for all of them.
{
  config,
  lib,
  pkgs,
}: let
  menu = config.hydrix.graphical.ui.launcher.menu;
  ui = config.hydrix.graphical.ui;
  wofi = "${pkgs.wofi}/bin/wofi";
  hyprctl = "${pkgs.hyprland}/bin/hyprctl";
in
  pkgs.writeShellScriptBin "hydrix-menu" (''
      set -uo pipefail
      mode=''${1:-}
      case "$mode" in
        dmenu | drun | run) shift ;;
        *)
          echo "usage: hydrix-menu dmenu [--prompt P] [--lines N] [--width W] [--password] | drun | run" >&2
          exit 2
          ;;
      esac
    ''
    + (
      if menu != null
      then ''
        [ "$mode" = dmenu ] && exec ${menu} dmenu "$@"
        cmd=$(${menu} "$mode" "$@") || exit 1
        [ -n "$cmd" ] || exit 1
        ${
          if config.hydrix.hyprland.configFormat == "lua"
          then ''${hyprctl} dispatch "hl.dsp.exec_cmd([==[$cmd]==])" >/dev/null''
          else ''${hyprctl} dispatch exec "$cmd" >/dev/null''
        }
      ''
      else ''
        # use_search_box=false: a plain entry, without GtkSearchEntry's glyph and
        # clear button. no_actions=true: no expander on multi-action entries.
        common=(--style="$HOME/.config/wofi/style.css" --width=${toString ui.launcher.width}
          --define=use_search_box=false --define=no_actions=true --insensitive)
        if [ "$mode" != dmenu ]; then
          exec ${wofi} --show "$mode" "''${common[@]}" --height=${toString ui.launcher.height} \
            --show-icons --define=icon_theme=Papirus --prompt= 2>/dev/null
        fi
        args=() lines=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --prompt) args+=(--prompt="$2"); shift 2 ;;
            --width) args+=(--width="$2"); shift 2 ;;
            --lines) lines=$2; shift 2 ;;
            --password) args+=(--password); shift ;;
            *) shift ;;
          esac
        done
        # --lines: sized to that many rows (an empty list leaves just the input row).
        if [ -n "$lines" ]; then
          args+=(--lines="$lines" --define=dynamic_lines=true --hide-scroll)
        else
          args+=(--height=${toString ui.launcher.height})
        fi
        exec ${wofi} --show dmenu "''${common[@]}" "''${args[@]}" 2>/dev/null
      ''
    ))
