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
}: let
  meta = import ./meta.nix;
in {
  imports = [
    # Core VM packages (editors, shell, utils)
    ../../modules/vm-packages.nix
    # Guest kernel hardening on the stock kernel (sysctls, boot parameters, module lock)
    ../../modules/vm-hardening.nix
    # Profile-specific packages
    ./packages.nix
    # Custom packages (added via vm-sync pull)
    ./packages
  ];

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # Custom hostname (default: dev-vm)
  # WARNING: changing after first boot orphans the persistent volume.
  # hydrix.vm.hostname = "my-dev";

  # Colorscheme for this VM
  hydrix.colorscheme = "hydrix";

  # Firefox user-agent: unset (null) keeps the real UA — useful when testing
  # web apps where accurate browser detection matters.
  # hydrix.graphical.firefox.userAgent = "edge-windows";
  # Extensions to force-install in this profile.
  # Available: ublock-origin, pywalfox, vimium-ff, detach-tab,
  #            bitwarden, foxyproxy, wappalyzer, singlefile, darkreader, styl-us
  hydrix.graphical.firefox.extensions = [
    "ublock-origin"
    "pywalfox"
    "vimium-ff"
    "detach-tab"
    "bitwarden"
  ];

  # Inherit host colors for consistent look
  hydrix.vmColors.enable = true;

  # Repos: this VM clones nothing and holds no GitHub key. Declare repos in
  # modules/repos.nix and share them with this VM from the machine config
  # (hydrix.microvmHost.byName.<this vm>.repos = { notes = "rw"; };): the host's clone,
  # editable, with .git and secrets read-only, so the host commits and the git VM pushes.
  # "ro" shares it read-only.

  # MicroVM resources (must match CID in host scripts)
  hydrix.microvm = {
    # Forward VM notifications to a host popup, tagged with the VM name.
    # Toggle via notifyForward in meta.nix (also gates the host listener).
    notifyForward.enable = meta.notifyForward;
    inherit (meta) vsockCid bridge tapId mem vcpu memLowFloorMb memFloorMb cpuLowFloorPct cpuFloorPct;
    persistence = {
      enable = true;
      homeSize = 51200; # 50GB
      extraVolumes = [
        {
          name = "docker";
          size = 20480;
          mountPoint = "/var/lib/docker";
        }
      ];
    };
  };
  hydrix.networking.vmSubnet = meta.subnet;

  # =========================================================================
  # SERVICES
  # =========================================================================

  # Tailscale VPN (run `tailscale up` after first boot to authenticate)
  services.tailscale.enable = true;

  # Docker available but not started on boot
  # Start on demand: sudo systemctl start docker
  virtualisation.docker = {
    enable = true;
    enableOnBoot = false;
  };

  # No docker group: it is root without a password. docker runs through sudo, like pentest.

  # Kernel hardening (modules/vm-hardening.nix), loosened for development: debuggers attach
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
