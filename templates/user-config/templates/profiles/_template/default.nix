# __NAME_CAP__ Profile - User Customizations
#
# This is layered ON TOP of Hydrix's base profile (if one exists for this type),
# or stands alone as a new VM type discovered by the flake.
# Hydrix base provides: sound, graphical stack.
# This profile adds: packages, colorscheme, resource sizing.
#
{ config, lib, pkgs, ... }:
let meta = import ./meta.nix; in
{
  imports = [
    # Core VM packages (editors, shell, utils), shared across all VMs
    ../../modules/vm-packages.nix
    # Guest kernel hardening on the stock kernel (sysctls, boot parameters, module lock)
    ../../modules/vm-hardening.nix
    # Trimmed guest kernel, off until enabled below (hydrix.vmKernel)
    ../../modules/vm-kernel.nix
    # Profile-specific packages
    ./packages.nix
    # Custom packages: every *.nix file in ./packages (vm-sync pull, or copied in by hand)
    ./packages
    # Note: waypipe-vm.nix is auto-included by the Hydrix framework (vm-base.nix)
    # for all profile VMs. No explicit import needed here.
  ];

  # Trimmed guest kernel (modules/vm-kernel.nix): strips bluetooth, wifi, USB peripheral,
  # sound and GPU drivers. Compiled locally on the first build, so off by default.
  # hydrix.vmKernel.enable = true;

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # VM type (must match profile name for auto-include modules)
  hydrix.vmType = "__NAME__";

  # Custom hostname (default: __NAME__). Safe to change at any time: volumes, MAC and LUKS
  # are named after the VM's store name, not its hostname.
  # hydrix.vm.hostname = "__NAME__-custom";

  # Colorscheme for this VM (see colorschemes/ for options)
  hydrix.colorscheme = "__COLORSCHEME__";

  # Firefox user-agent: blend in or null for the real UA.
  # Presets: "edge-windows" | "chrome-windows" | "chrome-mac" | "safari-mac" | "firefox-windows"
  # hydrix.graphical.firefox.userAgent = "edge-windows";

  # MicroVM resources. mem/vcpu are ceilings. The VM keeps all of mem: it drops
  # cold page cache itself and the freed memory goes back to the host
  # (memoryReclaim below), so it only costs what it uses and never waits for
  # memory. The elastic daemon (hydrix.vmElastic, auto-enabled per profile from
  # these meta.nix values) scales CPU down to cpuLowFloorPct while a window is
  # open but idle and to cpuFloorPct with no windows open. The RAM floors
  # (memLowFloorMb/memFloorMb) only apply with hydrix.vmElastic.shrinkMemory,
  # which balloons idle VMs instead. To override for just one machine,
  # plain-assign the field on hydrix.vmElastic.vms.__NAME__ in
  # machines/<serial>.nix instead of editing this profile, e.g.:
  #   hydrix.vmElastic.vms.__NAME__.cpuFloorPct = 40;
  #   memoryReclaim.intervalSec = 30; # seconds between passes
  #   memoryReclaim.percent = 50;     # share of the cold cache dropped per pass
  #   memoryReclaim.compactMinMb = 256; # compact when this much free memory is too fragmented to return, null: never
  #   memoryReclaim.compactIntervalSec = 300; # least time between compactions
  #   memoryReclaim.compactRetrySec = 60; # sooner when a compaction left too much behind
  #   memoryReclaim.reportingOrder = 5; # smallest free block reported (128KB), null: kernel default
  hydrix.microvm = {
    notifyForward.enable = meta.notifyForward;
    inherit (meta) vsockCid bridge tapId mem vcpu memLowFloorMb memFloorMb cpuLowFloorPct cpuFloorPct;
    # The VM keeps all of mem and returns cold page cache to the host itself.
    # memoryReclaim.enable = false; # off: keep the cache (then shrinkMemory on the host)
    persistence = {
      enable = true;     # false: ephemeral, a fresh home each boot (comms, lurking)
      homeSize = 10240;  # 10GB, adjust as needed
    };
    # docker.enable = true; # data on its own volume, or inside the encrypted home
  };
  hydrix.networking.vmSubnet = meta.subnet;

  # Inherit host colors for consistent look
  # full = use all host colors | dynamic = host bg + vm text | none = ignore host
  hydrix.vmColors.enable = true;

  # =========================================================================
  # VPN ROUTING (optional)
  # =========================================================================
  # A network exits through Mullvad when its name is in networks in vpn/mullvad.nix
  # and its conf is in secrets/mullvad.yaml. At runtime, in the router console:
  #
  #   vpn-assign off __NAME__      # direct, bypassing the tunnel
  #   vpn-assign on __NAME__       # back through wg-__NAME__
  #   vpn-assign __NAME__ blocked  # kill switch

  # =========================================================================
  # SSH SERVER (optional, off by default)
  # =========================================================================

  # services.openssh.enable = true;

  # =========================================================================
  # EXTRA PACKAGES (optional, prefer packages.nix for larger sets)
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   your-package
  # ];
}
