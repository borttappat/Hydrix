# Administrative Mode - User customizations
#
# The framework handles all infrastructure:
#   - Default gateway through router VM
#   - DNS through router
#   - Libvirtd, firewall, virtualisation packages
#   - Mode identification
#
# Add your extra administrative packages and settings here (shared across all
# machines). Machine-only administrative additions go directly inside
# `specialisation.administrative.configuration` in machines/<serial>.nix.
# This file is imported INSIDE specialisation.administrative.configuration
# in your machine config.
#
{ config, lib, pkgs, ... }:

{
  # Enable host-level apps that are gated off in lockdown
  hydrix.graphical.firefox.hostEnable = true;
  hydrix.graphical.firefox.extensions = [
    "ublock-origin" "pywalfox" "vimium-ff" "detach-tab"
  ];
  programs.nix-index.enable = true;

  # Tailscale on the host (needs host internet, so administrative only):
  # hydrix.services.tailscale.enable = true;

  environment.systemPackages = with pkgs; [
    # Network tools
    iproute2
    iptables
    nftables
    tcpdump
    nmap
    netcat-gnu
    socat
    bind.dnsutils

    # Development
    gnumake

    # File management
    rsync

    # System administration
    parted
    gptfdisk
    cryptsetup
    smartmontools

    # Security tools
    gnupg
    age
    sops

    # Documentation
    man-pages
    man-pages-posix
  ];
}
