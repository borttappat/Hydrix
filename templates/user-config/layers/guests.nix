# Every profile and task VM. One VM's own settings go in profiles/<name>/.
{
  lib,
  pkgs,
  ...
}: {
  # A resident alacritty per VM: a new terminal opens as a window of it at once. Its
  # terminals share one process, so they all close if it exits.
  # hydrix.microvm.terminalDaemon.enable = lib.mkDefault true;

  # The guest keeps its cached view of the read-only /nix/store: much faster program
  # starts. Store paths never change, so the cache cannot go stale.
  # hydrix.microvm.storeCache = lib.mkDefault "always";

  # Packages in every profile VM (added to Hydrix's):
  # environment.systemPackages = with pkgs; [ wl-clipboard ];
}
