# Host Packages - Core packages for the HOST system
#
# Imported on the single-entry host configuration.
# Break-glass recovery overrides go in modules/breakglass.nix (optional).
# VM packages go in modules/vm-packages.nix instead.
# Profile-specific packages go in profiles/<type>/packages.nix
#
{ config, lib, pkgs, ... }:

let
  cfg = config.hydrix;
in {
  imports = [
    ./shell-packages.nix
  ];

  environment.systemPackages = with pkgs; [
    # Editors
    vim
    nano

    # Compilers/Languages (basic)
    python3

    # Media (mpv without yt-dlp: host is offline by default unless hostnet is on)
    (mpv.override {youtubeSupport = false;})

    # File management
    ranger
    file
    tree

    # System monitoring
    htop

    # Network tools
    curl

    # Version control (the host has no GitHub credential; pushes go through gitsync)
    git

    # Nix tools
    unstable.nix-output-monitor
    nh

    # Archive tools
    unzip
    p7zip

    # System utilities
    cryptsetup  # LUKS unlock for encrypted microVM volumes
    killall
    pciutils
    usbutils
    lshw
    findutils
    inetutils
    udisks
    tealdeer
    coreutils
    gnugrep
    gnused
    gawk

    # GTK theme support
    adwaita-icon-theme
    gsettings-desktop-schemas
  ];

  services.dbus.enable = true;

  # Doc outputs and info pages (python, qemu, pipewire, nix, ...); man pages stay.
  documentation.doc.enable = lib.mkDefault false;
  documentation.info.enable = lib.mkDefault false;

  # Home Manager's qt.enable pulls Qt5 (qt5ct/qt5-base) alongside Qt6 QuickShell;
  # uncomment if you don't run Qt5 apps on the host.
  # home-manager.users.${cfg.username}.qt.enable = false;
}
