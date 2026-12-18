# Lurking Profile - User Customizations
#
# This is layered ON TOP of Hydrix's base lurking profile.
# Hydrix base provides: waypipe forwarding, sound, graphical stack
# This profile adds: Tor, anonymous browsing packages
#
# EPHEMERAL by design - all data lost on restart for maximum privacy.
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
    # Profile-specific packages
    ./packages.nix
    # Custom packages (added via vm-sync pull)
    ./packages
  ];

  # Zero freed memory at once, so nothing freed lingers in RAM. Costs about 12s per boot
  # (all guest RAM is zeroed at startup), so only this VM has it (modules/vm-hardening.nix).
  boot.kernelParams = ["init_on_free=1"];

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # Custom hostname (default: lurking-vm)
  # Note: this VM is ephemeral — no persistent volume to orphan.
  # hydrix.vm.hostname = "my-lurking";

  # Colorscheme for this VM
  hydrix.colorscheme = "hydrix";

  # Firefox user-agent: "firefox-windows" matches the Tor Browser UA, maximising
  # anonymity set when browsing over Tor (all Tor Browser users look identical).
  # Presets: "edge-windows" | "chrome-windows" | "chrome-mac" | "safari-mac" | "firefox-windows"
  hydrix.graphical.firefox.userAgent = "firefox-windows";
  # Minimal extension set — ephemeral profile, no password manager
  # Available: ublock-origin, pywalfox, vimium-ff, detach-tab,
  #            bitwarden, foxyproxy, wappalyzer, singlefile, darkreader, styl-us
  hydrix.graphical.firefox.extensions = [
    "ublock-origin"
    "pywalfox"
    "vimium-ff"
    "detach-tab"
  ];
  # Theme DuckDuckGo with wal colors on a fresh ephemeral profile.
  hydrix.graphical.firefox.walDuckduckgo.enable = true;

  # Clean ephemeral new-tab page: no search widget, shortcuts, or weather.
  programs.firefox.policies.Preferences = {
    "browser.newtabpage.activity-stream.showSearch" = {
      Value = false;
      Status = "locked";
    };
    "browser.newtabpage.activity-stream.feeds.topsites" = {
      Value = false;
      Status = "locked";
    };
    "browser.newtabpage.activity-stream.showWeather" = {
      Value = false;
      Status = "locked";
    };
  };

  # Inherit host colors for consistent look
  hydrix.vmColors.enable = true;

  # MicroVM resources (ephemeral - no persistence)
  hydrix.microvm = {
    inherit (meta) vsockCid bridge tapId mem vcpu memLowFloorMb memFloorMb cpuLowFloorPct cpuFloorPct;
    # The VM keeps all of mem and returns cold page cache to the host itself.
    # memoryReclaim.enable = false; # off: keep the cache (then shrinkMemory on the host)
    persistence.enable = false;
  };
  hydrix.networking.vmSubnet = meta.subnet;

  # =========================================================================
  # SERVICES
  # =========================================================================

  services.tor = {
    enable = true;
    client.enable = true;
  };

  # Tor hardening - bridges censorship, protects against traffic analysis
  hydrix.tor.hardening = {
    enable = true;

    # Get bridges from torproject.org (send email: getobfs4bridges@torproject.org)
    # bridgeType = "obfs4";  # Uncomment and set after getting bridge lines
    # customBridges = ''
    #   Bridge obfs4 1.2.3.4:443 0000000000000000000000000000000000000000 iat-mode=0
    # '';

    # Level controls how router-side traffic shaping should behave
    # (Router VM must also be configured for this to take effect)
    level = "moderate"; # minimal | moderate | paranoid
  };

  # =========================================================================
  # EXTRA PACKAGES
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   # Your packages
  # ];
}
