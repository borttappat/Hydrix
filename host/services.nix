# Host Services - System services for the host
{ config, lib, pkgs, ... }:

let
  cfg = config.hydrix;
in {
  config = lib.mkIf (cfg.isHost) {
    # Basic services
    services.printing.enable = false;
  };
}
