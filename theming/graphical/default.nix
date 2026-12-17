# Graphical Environment Module
#
# Complete graphical environment for Hydrix:
# - Hyprland window manager with gaps
# - Native wal/pywal-driven theming (fonts, console colors, GTK/zathura/alacritty/
#   firefox/swaync/bar colors); Stylix is available as an opt-in (see stylix.nix)
#   for users who supply the `stylix` flake input and want broader auto-theming
# - Dynamic DPI scaling and hardware normalization
# - QuickShell, swaync, Alacritty
#
# All configuration through hydrix.graphical.* options (see options.nix)
#
# Usage:
#   hydrix.graphical.enable = true;
#   hydrix.graphical.font.family = "Iosevka";
#   hydrix.graphical.font.size = 10;
#   hydrix.graphical.ui.gaps = 8;

{ config, lib, pkgs, hasStylix ? false, ... }:

let
  cfg = config.hydrix.graphical;
  username = config.hydrix.username;
in {
  imports = [
    # Options are in theming/options.nix
    ./packages.nix         # WM, X11, theming packages
    ./native-theme.nix     # Fonts, console colors (always on, no Stylix needed)
    ./home.nix             # Home Manager programs
    ./scripts.nix          # Colorscheme management scripts
    ./pywal.nix            # pywal 3.3.0 pin, fast backend, scheme precache
    ../fonts                     # Per-font profiles (sizes, overrides, UI adjustments)
    ../wm/focus-mode.nix   # Focus mode (lock keybindings to single VM type)
    # NixOS-level WM modules: system packages, portals, PAM, session scripts.
    # Gated on hydrix.hyprland.enable inside each file.
    ../wm/hyprland
  ] ++ lib.optional hasStylix ./stylix.nix;  # Opt-in: only if the consuming flake supplies the `stylix` input

  config = lib.mkMerge [
    # graphical.enable is a plain mkEnableOption (false), so a plumbing-only host
    # stays desktop-free; generated machine configs set it alongside hyprland.enable.
    (lib.mkIf cfg.enable {
      home-manager.backupFileExtension = "hm-backup";

      # Required when any home-manager module enables xdg.portal (e.g. Hyprland)
      environment.pathsToLink = [ "/share/applications" "/share/xdg-desktop-portal" ];

      # Clean up old Home Manager backups before HM activation runs
      systemd.services.hm-backup-cleanup = {
        description = "Clean up old Home Manager backup files";
        before = [ "home-manager-${username}.service" ];
        wantedBy = [ "home-manager-${username}.service" ];
        serviceConfig = {
          Type = "oneshot";
          User = username;
          # -xdev: home-manager only writes in the home filesystem itself; repos and
          # other shares mounted inside it (VM repo views) are left alone.
          ExecStart = "${pkgs.findutils}/bin/find /home/${username} -xdev -name '*.hm-backup' -type f -delete";
        };
      };
    })
  ];
}
