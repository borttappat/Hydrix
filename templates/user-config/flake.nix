# Hydrix User Configuration
#
# Manages all your Hydrix machines from a single flake. Each machine has its own
# file in machines/<serial>.nix (named by hardware serial); settings shared between
# systems go in layers/ (base, common, hosts, guests), profile VMs in profiles/<name>/.
# Everything else is Hydrix's default: `hydrix diff` shows what this config changes.
#
# Usage:
#   rebuild                    # Rebuild host (auto-detects machine by serial)
#   hydrix isolate [on|off]    # Host isolated (on) or online via microvm-hostroute (off)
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
