# Comms Profile - User Customizations
#
# This is layered ON TOP of Hydrix's base comms profile.
# Hydrix base provides: waypipe forwarding, sound (required for calls), graphical stack
# This profile adds: packages (Signal, Firefox)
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

  # Custom hostname (default: comms-vm)
  # Safe to change at any time: volumes, MAC, and LUKS key off storeName, not hostname.
  # hydrix.vm.hostname = "my-comms";

  # Colorscheme for this VM
  hydrix.colorscheme = "hydrix";

  # Firefox user-agent: avoid standing out on messaging platforms.
  # Presets: "edge-windows" | "chrome-windows" | "chrome-mac" | "safari-mac" | "firefox-windows"
  hydrix.graphical.firefox.userAgent = "chrome-windows";
  # Extensions to force-install in this profile.
  hydrix.graphical.firefox.extensions = [
    "ublock-origin"
    "pywalfox"
    "vimium-ff"
    # More: any name in hydrix.graphical.firefox.extensionRegistry; add others with
    # firefox-extension-add <slug> (prints the registry entry for modules/firefox.nix).
  ];

  # Inherit host colors for consistent look
  hydrix.vmColors.enable = true;

  # MicroVM storage (CID, network and resources come from meta.nix)
  hydrix.microvm = {
    # The VM keeps all of mem and returns cold page cache to the host itself.
    # memoryReclaim.enable = false; # off: keep the cache (then shrinkMemory on the host)
    persistence = {
      enable = true;
      homeSize = 10240; # 10GB - accounts, chat history, credentials
    };
    # Set persistence.enable = false for ephemeral/privacy-first comms
  };

  # =========================================================================
  # EXTRA PACKAGES
  # =========================================================================

  # environment.systemPackages = with pkgs; [
  #   slack
  #   zoom-us
  # ];
}
