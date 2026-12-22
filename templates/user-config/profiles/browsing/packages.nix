# Browsing Profile Packages
#
# Minimal package set for web browsing and general leisure.
# Browser (firefox) is provided by the Hydrix graphical module.
# Core VM packages come from Hydrix (hydrix.packages.defaults) and layers/guests.nix.
#
{ config, lib, pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Document viewers
    zathura


    # Archive tools
    unzip
    unrar
    p7zip
  ];
}
