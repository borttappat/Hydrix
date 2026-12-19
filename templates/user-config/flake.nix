# Hydrix User Configuration
#
# Manages all your Hydrix machines from a single flake. Each machine has its own
# file in machines/<serial>.nix (named by hardware serial).
#
# Usage:
#   rebuild                    # Rebuild host (auto-detects machine by serial)
#   hostnet on | off | status  # Toggle host internet via microvm-hostroute
#   hydrix-breakglass update   # Update standalone pinned break-glass boot entry
#   shard -b browsing          # Build a profile VM
#
# All VM/infra/task discovery, registry, store-tier, router, and builder wiring
# lives in Hydrix (`hydrix.lib.mkFlake`) so `nix flake update hydrix` upgrades
# framework plumbing automatically without touching this file.
{
  description = "My Hydrix Machines";

  inputs = {
    # Hydrix framework (fork support: git+https://github.com/<youruser>/Hydrix.git)
    hydrix.url = "@HYDRIX_URL@";
    hydrix.inputs.nixpkgs.follows = "nixpkgs";
    hydrix.inputs.nixpkgs-unstable.follows = "nixpkgs-unstable";

    # NixOS channels (change nixpkgs.url to switch channels for host and VMs)
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    # Separate pin for the profile store tier (VMs with storeTier = "profile").
    # Canary: `nix flake update nixpkgs-profile` moves only this tier.
    nixpkgs-profile.url = "github:nixos/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    # Optional Stylix auto-theming (uncomment if you want broader auto-theming):
    #   stylix.url = "github:danth/stylix/release-26.05";
    #   stylix.inputs.nixpkgs.follows = "nixpkgs";
    #   hydrix.inputs.stylix.follows = "stylix";

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    nix-index-database.url = "github:Mic92/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = {hydrix, ...} @ inputs:
    hydrix.lib.mkFlake {
      root = ./.;
      inherit inputs;
      hostUsername = "@USERNAME@";

      # Imported on BOTH the host and every profile/task VM
      sharedModules = [
        ./modules/common.nix # Locale, timezone, scaling
        ./modules/user.nix # Username, colorscheme, git identity
        ./modules/fonts.nix # Font packages and profiles
        ./modules/vim.nix # Vim and .vimrc
        ./modules/starship.nix # Starship prompt
        ./modules/fish.nix # Shell abbreviations + functions
        ./modules/alacritty.nix # Terminal cursor, keyboard overrides
        ./modules/notifications.nix # Notification preferences
        ./modules/helix.nix # Helix editor config
        ./modules/ranger.nix # File manager mappings + rifle rules
        ./modules/zathura.nix # PDF viewer settings
        ./modules/firefox.nix # Shared Firefox defaults (extensions, UA, UI prefs)
      ];

      # Imported on hosts ONLY
      hostModules = [
        ./modules/host.nix # Shared host packages & services
        ./modules/repos.nix # Declarative git repos (host clones, git VM, VM views)
        ./modules/vms.nix # Per-VM settings shared across machines (byName)
        ./modules/graphical.nix # UI preferences (opacity, shadows, lockscreen)
        ./modules/hyprland.nix # Hyprland appearance, keybindings, rules
        ./modules/quickshell.nix # QuickShell bar, launcher, notifications, popups, dashboard
        ./modules/sddm.nix # SDDM login manager
        ./modules/greetd.nix # Backup login manager (tuigreet/regreet)
        ./modules/grub-theme.nix # GRUB bootloader theme
        ./modules/plymouth.nix # Plymouth boot splash
        ./modules/glitch.nix # The glitch look (hydrix.glitch)
      ];

      # Router-served networks for standalone libvirt VMs (pair with hydrix.libvirt.defaultBridge)
      standaloneNetworks = [
        # { name = "libvirt"; subnet = "192.168.130"; routerTap = "mv-router-libv"; }
      ];

      # Uncomment to expose `packages.x86_64-linux.base-{browsing,pentest,dev,comms}`
      # for `build-base` (standalone XFCE libvirt VM images):
      # libvirtImages = true;
    };
}
