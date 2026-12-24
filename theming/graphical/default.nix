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
    ../fonts               # Font packages (hydrix.graphical.font.package, extraPackages)
    ../wm/focus-mode.nix   # Focus mode (lock keybindings to single VM type)
    # NixOS-level WM modules: system packages, portals, PAM, session scripts.
    # Gated on hydrix.hyprland.enable inside each file.
    ../wm/hyprland
  ] ++ lib.optional hasStylix ./stylix.nix;  # Opt-in: only if the consuming flake supplies the `stylix` input

  config = lib.mkMerge [
    # graphical.enable is a plain mkEnableOption (false), so a plumbing-only host
    # stays desktop-free; generated machine configs set it alongside hyprland.enable.
    (lib.mkIf cfg.enable {
      # A file in the way of a home-manager link is moved to <file>.hm-backup, replacing an
      # older one: one backup per file, like hydrix.configFiles' .bak.
      home-manager.backupFileExtension = "hm-backup";
      home-manager.overwriteBackup = true;

      # Required when any home-manager module enables xdg.portal (e.g. Hyprland)
      environment.pathsToLink = [ "/share/applications" "/share/xdg-desktop-portal" ];

      # Links into a home-manager generation the store no longer has (garbage collected while
      # nothing pointed at it) are removed before activation: home-manager can't place a
      # file below a dangling directory link. Top-level dotfiles, ~/.config and ~/.local only.
      home-manager.sharedModules = [
        ({lib, ...}: {
          home.activation.hydrixDanglingLinks = lib.hm.dag.entryBefore ["checkLinkTargets"] ''
            for _d in "$HOME" "$HOME/.config" "$HOME/.local"; do
              [ -d "$_d" ] || continue
              _depth=""
              [ "$_d" = "$HOME" ] && _depth="-maxdepth 1"
              # shellcheck disable=SC2086
              ${pkgs.findutils}/bin/find "$_d" -xdev $_depth -xtype l \
                -lname '${builtins.storeDir}/*-home-manager-files/*' -print0 |
                while IFS= read -r -d "" _l; do
                  warnEcho "Removing dangling home-manager link $_l"
                  run rm "$_l"
                done
            done
          '';
        })
      ];
    })
  ];
}
