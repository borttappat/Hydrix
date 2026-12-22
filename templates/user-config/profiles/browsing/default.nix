# Browsing Profile - User Customizations
#
# This is layered ON TOP of Hydrix's base browsing profile.
# Hydrix base provides: waypipe forwarding, sound, graphical stack
# This profile adds: packages, colorscheme, styling preferences
#
{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [
    # Core VM packages (editors, shell, utils)
    ../../modules/vm-packages.nix
    # Profile-specific packages
    ./packages.nix
  ];

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # Custom hostname (default: browsing-vm)
  # Safe to change at any time: volumes, MAC, and LUKS key off storeName, not hostname.
  # hydrix.vm.hostname = "my-browsing";

  # Colorscheme for this VM (see colorschemes/ in Hydrix repo)
  hydrix.colorscheme = "hydrix";

  # Firefox user-agent: blend in with the dominant browser/OS fingerprint.
  # Presets: "edge-windows" | "chrome-windows" | "chrome-mac" | "safari-mac" | "firefox-windows"
  # Or pass a raw UA string. null = use Firefox's real UA.
  hydrix.graphical.firefox.userAgent = "edge-windows";
  # Extensions to force-install in this profile.
  hydrix.graphical.firefox.extensions = [
    "ublock-origin"
    "pywalfox"
    "vimium-ff"
    # More: any name in hydrix.graphical.firefox.extensionRegistry; add others with
    # firefox-extension-add <slug> (prints the registry entry for modules/firefox.nix).
  ];

  # MicroVM resources (must match CID in host scripts)
  # On lower-spec machines, or for single-tasked VMs like browsing, you can cap
  # the virtiofsd thread pool to reduce idle host threads (default = host CPU count):
  # microvm.virtiofsd.threadPoolSize = lib.mkForce 1;
  hydrix.microvm = {
    # The VM keeps all of mem and returns cold page cache to the host itself.
    # memoryReclaim.enable = false; # off: keep the cache (then shrinkMemory on the host)
    persistence = {
      enable = true;
      homeSize = 10240; # 10GB
    };
  };

  # Inherit host colors for consistent look
  # full = use all host colors | dynamic = host bg + vm text | none = ignore host
  hydrix.vmColors.enable = true;

  # =========================================================================
  # VPN ROUTING
  # =========================================================================
  # A network exits through Mullvad when its name is in networks in vpn/mullvad.nix
  # and its conf is in secrets/mullvad.yaml. At runtime, in the router console:
  #
  #   vpn-assign browsing off      # direct, bypassing the tunnel
  #   vpn-assign browsing on       # back through wg-browsing
  #   vpn-assign browsing blocked  # kill switch

  # =========================================================================
  # EXTRA PACKAGES
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   chromium
  #   thunderbird
  # ];
}
