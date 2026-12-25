# Host Scripts - Hydrix management scripts
{ config, lib, pkgs, ... }:

let
  cfg = config.hydrix;
in {
  config = lib.mkIf (cfg.isHost) {
    # Note: 'rebuild' command is provided by modules/base/hydrix-scripts.nix
    # Note: hydrix isolate, 'hydrix-net-online' and 'router-status' are in host/hostnet.nix
  };
}
