# hydrix-menu: the one menu every Hydrix launcher and picker calls.
#
#   hydrix-menu dmenu [--prompt P] [--lines N] [--width W] [--password]
#   hydrix-menu drun | run
#
# dmenu reads lines on stdin and prints the choice. drun and run start the
# chosen application or PATH program. The program behind it is
# hydrix.graphical.ui.launcher.menu (same interface, but drun/run print the
# command; hydrix-menu starts it through `hyprctl dispatch exec`).
#
# Imported by each module that calls it (launcher.nix, waypipe.nix, focus-mode.nix);
# the derivation is the same for all of them.
{
  config,
  lib,
  pkgs,
}: let
  menu = config.hydrix.graphical.ui.launcher.menu;
  hyprctl = "${pkgs.hyprland}/bin/hyprctl";
in
  pkgs.writeShellScriptBin "hydrix-menu" ''
    set -uo pipefail
    mode=''${1:-}
    case "$mode" in
      dmenu | drun | run) shift ;;
      *)
        echo "usage: hydrix launcher dmenu [--prompt P] [--lines N] [--width W] [--password] | drun | run" >&2
        exit 2
        ;;
    esac
    [ "$mode" = dmenu ] && exec ${menu} dmenu "$@"
    cmd=$(${menu} "$mode" "$@") || exit 1
    [ -n "$cmd" ] || exit 1
    ${hyprctl} dispatch "hl.dsp.exec_cmd([==[$cmd]==])" >/dev/null
  ''
