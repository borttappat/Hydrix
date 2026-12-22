# Comms Profile Packages
#
# Minimal communication toolkit.
# Core VM packages come from Hydrix (hydrix.packages.defaults) and layers/guests.nix.
#
{ config, lib, pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Chat client (native Wayland in VMs: Hydrix sets XDG_SESSION_TYPE=wayland)
    signal-desktop


    # Archive tools
    unzip
    p7zip

    # Route specific commands through the Tor SOCKS proxy (services.tor.client,
    # enabled by default for this profile — see vm/profiles/comms/services.nix)
    torsocks
  ];
}
