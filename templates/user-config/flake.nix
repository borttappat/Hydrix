# Hydrix User Configuration
#
# Manages all your Hydrix machines from a single flake. Each machine has its own
# file in machines/<serial>.nix (named by hardware serial); settings shared between
# systems go in layers/ (base, common, hosts, guests), profile VMs in profiles/<name>/.
# Everything else is Hydrix's default: `hydrix diff` shows what this config changes.
#
# Usage:
#   rebuild                    # Rebuild host (auto-detects machine by serial)
#   hydrix isolate [on|off]    # Host isolated (on) or online via microvm-gate (off)
#   hydrix breakglass update   # Update standalone pinned break-glass boot entry
#   shard -b surf          # Build a profile VM
#
# All VM/infra/task discovery, registry, store-tier, router, and supply wiring
# lives in Hydrix (`hydrix.lib.mkFlake`) so `nix flake update hydrix` upgrades
# framework plumbing automatically without touching this file.
{
  description = "My Hydrix Machines";

  inputs = {
    # Hydrix framework (fork support: git+https://github.com/<youruser>/Hydrix.git)
    # Hydrix provides default nixpkgs, nixpkgs-unstable (pkgs.unstable) and home-manager pins.
    hydrix.url = "@HYDRIX_URL@";

    # Optional: override Hydrix's nixpkgs channel (home-manager follows it automatically).
    # If you switch to a different NixOS release, override home-manager to match as well.
    #   nixpkgs.url = "github:nixos/nixpkgs/nixos-26.11";
    #   hydrix.inputs.nixpkgs.follows = "nixpkgs";
    #   nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";
    #   hydrix.inputs.nixpkgs-unstable.follows = "nixpkgs-unstable";
    #   home-manager.url = "github:nix-community/home-manager/release-26.11";
    #   home-manager.inputs.nixpkgs.follows = "nixpkgs";
    #   hydrix.inputs.home-manager.follows = "home-manager";

    # Optional: separate pin for the profile store tier (VMs with storeTier = "profile").
    # Canary: `nix flake update nixpkgs-profile` moves only this tier.
    #   nixpkgs-profile.url = "github:nixos/nixpkgs/nixos-26.11";

    # Optional Stylix auto-theming (uncomment if you want broader auto-theming):
    #   stylix.url = "github:danth/stylix/release-26.11";
    #   stylix.inputs.nixpkgs.follows = "hydrix/nixpkgs";

    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "hydrix/nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "hydrix/nixpkgs";

    nix-index-database.url = "github:Mic92/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "hydrix/nixpkgs";

    # BurpSuite for the pentest profile (profiles/pentest/burpsuite.nix). Remove it together
    # with that file's import to go without.
    burpsuite-nix.url = "github:Red-Flake/burpsuite-nix";
    burpsuite-nix.inputs.nixpkgs.follows = "hydrix/nixpkgs-unstable";
    burpsuite-nix.inputs.home-manager.follows = "hydrix/home-manager";
  };

  outputs = {hydrix, ...} @ inputs:
    hydrix.lib.mkFlake {
      root = ./.;
      inherit inputs;
      hostUsername = "@USERNAME@";

      # Flake inputs modules use as inputs.<name> (profiles/pentest/burpsuite.nix)
      extraInputs = {inherit (inputs) burpsuite-nix;};

      # Router-served networks for standalone libvirt VMs (pair with hydrix.libvirt.defaultBridge)
      standaloneNetworks = [
        {
          name = "libvirt";
          subnet = "192.168.130";
          routerTap = "mv-router-libv";
        }
      ];
    };
}
