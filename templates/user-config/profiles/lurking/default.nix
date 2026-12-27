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
}: {
  imports = [
    # Profile-specific packages
    ./packages.nix
  ];

  # Zero freed memory at once, so nothing freed lingers in RAM. Costs about 12s per boot
  # (all guest RAM is zeroed at startup), so only this VM has it (hydrix.vmHardening).
  boot.kernelParams = ["init_on_free=1"];

  # =========================================================================
  # VM IDENTITY & COLORS
  # =========================================================================

  # Custom hostname (default: lurking-vm)
  # Note: this VM is ephemeral — no persistent volume to orphan.
  # hydrix.vm.hostname = "my-lurking";

  # Colorscheme for this VM (default: the host\'s; see colorschemes/):
  # hydrix.colorscheme = "hydrix";

  # Firefox user-agent: "firefox-windows" matches the Tor Browser UA, maximising
  # anonymity set when browsing over Tor (all Tor Browser users look identical).
  # Presets: "edge-windows" | "chrome-windows" | "chrome-mac" | "safari-mac" | "firefox-windows"
  hydrix.graphical.firefox.userAgent = "firefox-windows";
  # Minimal extension set — ephemeral profile, no password manager
  hydrix.graphical.firefox.extensions = [
    "ublock-origin"
    "pywalfox"
    "vimium-ff"
    # More: any name in hydrix.graphical.firefox.extensionRegistry; add others with
    # firefox-extension-add <slug> (prints the registry entry for hydrix.graphical.firefox.extensionRegistry).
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

  # Host color inheritance is on by default (hydrix.vmColors.enable = false to opt out)

  # MicroVM storage (ephemeral, no persistence; CID, network and resources come from meta.nix)
  hydrix.microvm = {
    # The VM keeps all of mem and returns cold page cache to the host itself.
    # memoryReclaim.enable = false; # off: keep the cache (then shrinkMemory on the host)
    persistence.enable = false;
  };

  # =========================================================================
  # SERVICES
  # =========================================================================

  # Everything through Tor or dropped: TCP and DNS go through Tor, all else is blocked, and
  # Firefox uses Tor's SOCKS port. tor-status shows bootstrap and the exit check.
  hydrix.tor.hardening = {
    enable = true;
    # Bridges, if Tor is blocked where you are (fetch-tor-bridges says where to get them):
    # bridgeType = "obfs4";
    # customBridges = ''
    #   Bridge obfs4 192.0.2.1:443 0123456789ABCDEF0123456789ABCDEF01234567 cert=... iat-mode=0
    # '';
  };

  # =========================================================================
  # EXTRA PACKAGES
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   # Your packages
  # ];
}
