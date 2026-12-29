# Surf Profile - User Customizations
#
# This is layered ON TOP of Hydrix's base surf profile.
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
    # Profile-specific packages
    ./packages.nix
  ];

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # Custom hostname (default: surf-vm)
  # Safe to change at any time: volumes, MAC, and LUKS key off storeName, not hostname.
  # hydrix.vm.hostname = "my-surf";

  # Colorscheme for this VM (default: the host\'s; see colorschemes/):
  # hydrix.colorscheme = "hydrix";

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
    # firefox-extension-add <slug> (prints the registry entry for hydrix.graphical.firefox.extensionRegistry).
  ];

  # MicroVM resources (must match CID in host scripts)
  # On lower-spec machines, or for single-tasked VMs like surf, you can cap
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

  # Host color inheritance is on by default (hydrix.vmColors.enable = false to opt out)

  # =========================================================================
  # VPN ROUTING
  # =========================================================================
  # A network exits through a VPN exit node when vpn/mullvad.nix gives it a boot route
  # (assign.surf = "<node>"; nodes: hydrix vpn list). At runtime, from the host:
  #
  #   shard router vpn surf <node>   # through another exit node
  #   shard router vpn surf off      # direct, bypassing the tunnel
  #   shard router vpn surf on       # back to its boot route
  #   shard router vpn surf blocked  # kill switch

  # =========================================================================
  # EXTRA PACKAGES
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   chromium
  #   thunderbird
  # ];
}
