# Host Packages - Core packages for the HOST system (all boot modes)
#
# Imported via specialisations/_base.nix so these are available in
# lockdown, administrative, and fallback modes.
#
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

    # Media (mpv without yt-dlp: streaming needs network the host lacks in lockdown)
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
    cryptsetup  # LUKS unlock for encrypted microVM volumes (needed in lockdown too)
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
