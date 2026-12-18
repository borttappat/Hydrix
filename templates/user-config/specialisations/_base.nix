# Base Packages - Available in ALL modes
#
# The Hydrix framework handles all infrastructure (networking, VFIO, services).
# Package definitions are in modules/host-packages.nix.
#
# Imported by your machine config at the top level.
#
{ config, lib, pkgs, ... }:

{
  imports = [
    ../modules/host-packages.nix
  ];

  # nix-index-database ships a ~50MB index for command-not-found; keep it off in
  # offline lockdown (administrative.nix turns it on).
  programs.nix-index.enable = lib.mkOverride 900 false;
}
