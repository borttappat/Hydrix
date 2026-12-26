# The runner for hydrix.graphical.colorHooks: `<runner> all|init|rest` runs every hook, the
# init ones, or the others, in order. refresh-colors, init-wal-cache and the microVM side of
# host/vm-theme-sync.nix call it, so no caller needs to know which programs are installed.
{
  config,
  lib,
  pkgs,
}: let
  hooks = lib.sort (a: b:
    if a.order == b.order
    then a.name < b.name
    else a.order < b.order)
  (lib.mapAttrsToList (name: h: h // {inherit name;}) config.hydrix.graphical.colorHooks);
  run = list:
    lib.concatMapStrings (h: ''
      (${h.command}) || echo "color hook ${h.name} failed" >&2
    '')
    list
    + ":";
in
  pkgs.writeShellScript "hydrix-color-hooks" ''
    case "''${1:-all}" in
      init)
        ${run (builtins.filter (h: h.init) hooks)}
        ;;
      rest)
        ${run (builtins.filter (h: !h.init) hooks)}
        ;;
      *)
        ${run hooks}
        ;;
    esac
  ''
