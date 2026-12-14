# Host Packages - Core packages for the HOST system (all boot modes)
#
# Imported via specialisations/_base.nix so these are available in
# lockdown, administrative, and fallback modes.
#
# VM packages go in shared/vm-packages.nix instead.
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

  # GTK dark theme
  environment.etc."gtk-3.0/settings.ini".text = ''
    [Settings]
    gtk-application-prefer-dark-theme=1
  '';
}
