# An existing NixOS system brought in through mkFlake's hosts argument: its own boot
# loader, no disko, no hydrix-config directories.
{...}: {
  hydrix.username = "alice";
  networking.hostName = "box";
  boot.loader.systemd-boot.enable = true;
  system.stateVersion = "26.05";
}
