# Supply Host Module - Host-side support for the supply VM microVM
#
# The supply VM allows rebuilding Hydrix on an isolated host by running
# nix builds inside a separate microVM with network access.
#
# The supply VM functionality is integrated into the shard CLI:
#   shard start microvm-supply     # Stops host nix-daemon, starts supply
#   shard supply build <flake>     # Build in supply VM
#   shard supply status            # Check status
#   shard stop microvm-supply      # Stops supply, restarts nix-daemon
#
# This module enables the required host-side packages and services.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.supply;
in {
  config = lib.mkIf cfg.enable {
    # Declare the supply VM so it is built on first boot (hydrix-firstboot-vms)
    # and included in infrastructure-only builds (e.g. fresh isolated installs).
    # autostart = false: supply is not started automatically — only on demand.
    hydrix.microvmHost.vms."microvm-supply" = {
      enable = lib.mkDefault true;
      autostart = lib.mkDefault false;
    };

    # Ensure socat is available for vsock communication
    environment.systemPackages = [pkgs.socat];
  };
}
