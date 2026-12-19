# Host Configuration - Shared across all Hydrix hosts
#
# Single boot entry per generation; host internet is gated dynamically by
# microvm-hostroute (`hostnet on | off | status`).
# Machine-specific hardware and personal apps live in machines/<serial>.nix.
{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    ./host-packages.nix
  ];

  # Tailscale installed on host, kept off at boot (start manually after `hostnet on`)
  hydrix.services.tailscale.enable = lib.mkDefault false;

  programs.nix-index.enable = lib.mkDefault true;

  environment.systemPackages = with pkgs; [
    git
    gh
    gnumake
    iproute2
    iptables
    nftables
    tcpdump
    netcat-gnu
    socat
    bind.dnsutils
    rsync
    gnutar
    gzip
    xz
    parted
    gptfdisk
    cryptsetup
    smartmontools
    gnupg
    age
    sops
  ];
}
