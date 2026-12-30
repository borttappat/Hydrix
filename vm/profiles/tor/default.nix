# Tor Profile - Base configuration for darknet surf VMs
#
# This is the HYDRIX BASE profile - infrastructure only.
# MicroVMs use this directly (headless, waypipe forwarding).
#
# EPHEMERAL by design: privacy focused, all data wiped on every restart.
#
# Services (Tor) and packages are configured in the user's
# hydrix-config/profiles/tor/.
{
  config,
  lib,
  ...
}: let
  meta = config.hydrix.microvm.defaultProfiles.tor;
in {
  hydrix.vmType = lib.mkDefault "tor";

  # Default networking/identity from hydrix.microvm.defaultProfiles -- lets this VM
  # build and be reachable through the router with zero hydrix-config customization.
  # hydrix-config's own profiles/tor/default.nix (plain assignment, from its
  # meta.nix) fully overrides these.
  hydrix.microvm.vsockCid = lib.mkDefault meta.vsockCid;
  hydrix.microvm.bridge = lib.mkDefault meta.bridge;
  hydrix.microvm.tapId = lib.mkDefault meta.tapId;
  hydrix.networking.vmSubnet = lib.mkDefault meta.subnet;
}
