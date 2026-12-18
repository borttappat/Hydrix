# Browsing Profile Packages
#
# Minimal package set for web browsing and general leisure.
# Browser (firefox) is provided by the Hydrix graphical module.
# Core VM packages are in modules/vm-packages.nix.
#
{ config, lib, pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Document viewers
    zathura

    # TUI file manager
    ranger

    # Archive tools
    unzip
    unrar
    p7zip
  ];
}
