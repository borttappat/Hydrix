# Host Modules - Configuration for the physical host machine
#
# All settings are read from config.hydrix.* options.
# No direct imports from local/ files.
{ config, lib, pkgs, ... }:

{
  imports = [
    ./users.nix
    ./vfio.nix
    ./networking.nix
    ./router.nix
    ./libvirt       # libvirtd, QEMU, virt-manager (standalone VMs)
    ./services.nix
    ./scripts.nix
    ./hostnet.nix
    ./boot-breakglass.nix
    ./disko.nix
    ./webcam-passthrough.nix
    ./usb.nix           # USB storage block, usb attach CLI, static VM devices
    ./passwords.nix       # Password frontends (vault, vault-pick) over the vault VM or host
    ./repos.nix           # hydrix.repos: host clones (shard git ensure), git boundary guards
    ./clock.nix           # Clock never goes back past the last known time (late RTC reset)
    ./memory-wipe.nix     # init_on_free and a free-memory wipe at shutdown
    ./pentest-lan.nix     # pentest-lan: VM access to the router uplink's LAN, port forwards
    ./news.nix            # Hydrix news: /etc/hydrix/news.json, hydrix news
    ./hydrix-cli.nix      # `hydrix` command: diff, news
    ./fish-completions.nix # Fish completions for the host commands (not shard, hydrix)
  ];
}
