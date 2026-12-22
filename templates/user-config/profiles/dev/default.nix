# Dev Profile - User Customizations
#
# This is layered ON TOP of Hydrix's base dev profile.
# Hydrix base provides: waypipe forwarding, sound, graphical stack
# This profile adds: packages, Docker, development tools
#
{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    # Profile-specific packages
    ./packages.nix
  ];

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # Custom hostname (default: dev-vm)
  # Safe to change at any time: volumes, MAC, and LUKS key off storeName, not hostname.
  # hydrix.vm.hostname = "my-dev";

  # Colorscheme for this VM (default: the host\'s; see colorschemes/):
  # hydrix.colorscheme = "hydrix";

  # Firefox user-agent: unset (null) keeps the real UA — useful when testing
  # web apps where accurate browser detection matters.
  # hydrix.graphical.firefox.userAgent = "edge-windows";
  # Extensions to force-install in this profile.
  hydrix.graphical.firefox.extensions = [
    "ublock-origin"
    "pywalfox"
    "vimium-ff"
    # More: any name in hydrix.graphical.firefox.extensionRegistry; add others with
    # firefox-extension-add <slug> (prints the registry entry for hydrix.graphical.firefox.extensionRegistry).
  ];

  # Host color inheritance is on by default (hydrix.vmColors.enable = false to opt out)

  # Repos: this VM clones nothing and holds no GitHub key. Declare repos in
  # layers/hosts.nix (hydrix.repos.entries) and share them with this VM from there
  # (hydrix.microvmHost.byName.<this vm>.repos = { notes = "rw"; };): the host's clone,
  # editable, with .git and secrets read-only, so the host commits and the git VM pushes.
  # "ro" shares it read-only.

  # MicroVM storage (CID, network and resources come from meta.nix)
  hydrix.microvm = {
    # The VM keeps all of mem and returns cold page cache to the host itself.
    # memoryReclaim.enable = false; # off: keep the cache (then shrinkMemory on the host)
    persistence = {
      enable = true;
      homeSize = 51200; # 50GB
    };
    # Docker on demand (sudo systemctl start docker), images on a 20GB volume
    docker.enable = true;
  };

  # =========================================================================
  # SERVICES
  # =========================================================================

  # Tailscale VPN (run `tailscale up` after first boot to authenticate)
  services.tailscale.enable = true;

  # Kernel hardening (hydrix.vmHardening), loosened for development: debuggers attach
  # to your own processes, io_uring for root only. Docker and Tailscale modules are loaded
  # before the module lock by vm-hardening.nix.
  boot.kernel.sysctl."kernel.yama.ptrace_scope" = 1;
  boot.kernel.sysctl."kernel.io_uring_disabled" = 1;

  # =========================================================================
  # EXTRA PACKAGES
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   vscode
  #   jetbrains.idea-community
  # ];
}
