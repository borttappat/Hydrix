# Firefox - User Configuration
#
# Framework (Hydrix theming/programs/firefox.nix) handles:
#   - Extension force-installation (with optional fetchurl hash-pinning)
#   - Wal-themed chrome, vimiumHints, vimiumUi, walMenus, walDuckduckgo, defaultZoom
#   - Privacy/telemetry policies, verticalTabs toolbar layout, pywalfox wrapper
#
# Available userAgent presets:
#   "edge-windows" | "chrome-windows" | "chrome-mac" | "safari-mac" | "firefox-windows" | null
#
# Built-in extension registry (select per-profile via firefox.extensions):
#   ublock-origin, pywalfox, vimium-ff, detach-tab, bitwarden,
#   foxyproxy, wappalyzer, singlefile, darkreader, styl-us
# Run `firefox-extension-add <slug>` to add custom extensions to extensionRegistry below.
{lib, ...}: {
  hydrix.graphical.firefox = {
    # Install Firefox on the host (offline while microvm-hostroute is stopped)
    hostEnable = lib.mkDefault true;

    # Default extension set for the host; profiles override in profiles/<name>/default.nix
    extensions = lib.mkDefault [
      "ublock-origin"
      "bitwarden"
      "vimium-ff"
      "darkreader"
      "pywalfox"
    ];

    # UI preferences (applied to all VMs/host)
    verticalTabs = lib.mkDefault true;
    uidensity = lib.mkDefault 1; # 0=normal, 1=compact, 2=touch
    search.default = lib.mkDefault "ddg";

    # Optional page zoom, homepage, new-tab, and decluttering:
    # defaultZoom = lib.mkDefault 110;
    # homepage = lib.mkDefault "https://example.com";
    # newTab = lib.mkDefault "about:blank";
    # hideFirefoxViewButton = lib.mkDefault true;
    # hideAllTabsButton = lib.mkDefault true;
    # hideSidebarLauncher = lib.mkDefault false;
    # hideExtensionIcons = lib.mkDefault true;
    # hideWindowControls = lib.mkDefault true;

    # Wal theming (all on by default except walDuckduckgo):
    # vimiumHints.enable = lib.mkDefault true;
    # vimiumUi.enable = lib.mkDefault true;
    # walMenus.enable = lib.mkDefault true;
    # walDuckduckgo.enable = lib.mkDefault false;
  };
}
