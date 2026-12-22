# Lurking Profile Packages
#
# Tor-focused browsing toolkit for darknet access.
# Minimal footprint, maximum privacy.
# Core VM packages come from Hydrix (hydrix.packages.defaults) and layers/guests.nix.
#
{ config, lib, pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Tor Browser - pre-configured for anonymity
    tor-browser

    # Torify commands - route any CLI through Tor
    torsocks

    # Anonymous file sharing
    onionshare


    # Archive tools
    unzip
    p7zip
  ];
}
