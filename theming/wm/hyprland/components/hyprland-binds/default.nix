# Component hyprland-binds: Hydrix's default bind set (./binds.nix) and the resize submap.
# Each bind field is a default, so a config changes one bind by name without forking this.
# `hydrix fork hyprland-binds` copies this directory to the config's local/hyprland-binds/,
# which then replaces it. Only values here: the options stay declared by Hydrix.
{
  config,
  lib,
  ...
}: let
  defaults = import ./binds.nix {inherit lib;};
in
  lib.mkIf config.hydrix.hyprland.enable {
    hydrix.hyprland.binds = lib.mapAttrs (_: lib.mapAttrs (_: lib.mkDefault)) defaults.binds;
    hydrix.hyprland.config.submaps = lib.mkOptionDefault defaults.submaps;
  }
