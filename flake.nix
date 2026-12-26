{
  description = "Hydrix - Options-driven VM isolation framework";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    microvm.url = "github:astro/microvm.nix";
  };

  outputs = { self, nixpkgs, ... }@inputs:
  let
    system = "x86_64-linux";
    pkgs = nixpkgs.legacyPackages.${system};

    lib = import ./lib { inherit inputs; };
    installerPkg = import ./installer/package.nix {
      inherit pkgs self;
      lib = pkgs.lib;
    };
    kexecPkg = import ./installer/kexec.nix {
      inherit nixpkgs pkgs system;
      lib = pkgs.lib;
    };

  in {
    # =========================================================================
    # INSTALLER (nixos-anywhere remote + live-ISO local + WiFi-capable kexec)
    # =========================================================================
    packages.${system} = {
      install = installerPkg;
      kexec = kexecPkg;
      default = installerPkg;
    };

    apps.${system} = {
      install = {
        type = "app";
        program = "${installerPkg}/bin/hydrix-install";
      };
      default = {
        type = "app";
        program = "${installerPkg}/bin/hydrix-install";
      };
    };

    # =========================================================================
    # CHECKS - nix flake check: the template, a minimal config, binds
    # =========================================================================
    checks.${system} = import ./checks { inherit self inputs pkgs; };

    # =========================================================================
    # LIB - Helper functions for users
    # =========================================================================
    inherit lib;

    # =========================================================================
    # NIXOS MODULES - Import these in your config
    # =========================================================================
    nixosModules = {
      # Core options - defines all hydrix.* options (split by concern)
      options         = ./shared/options.nix;
      options-host    = ./host/options.nix;
      options-vm      = ./vm/options.nix;
      options-theming = ./theming/options.nix;

      # Module sets
      core     = ./shared/core;
      host     = ./host;
      vm       = ./vm;
      graphical = ./theming;

      # Individual host modules
      pentest-lan    = ./host/pentest-lan.nix;
      vm-theme-sync  = ./host/vm-theme-sync.nix;

      # Profiles (folder-based)
      pentest  = ./vm/profiles/pentest;
      browsing = ./vm/profiles/browsing;
      dev      = ./vm/profiles/dev;
      comms    = ./vm/profiles/comms;
      lurking  = ./vm/profiles/lurking;

      # Default = shared options + core (minimal)
      default = { ... }: {
        imports = [
          ./shared/options.nix
          ./shared/cli-options.nix
          ./host/options.nix
          ./vm/options.nix
          ./theming/options.nix
          ./shared/core
        ];
      };
    };

    # =========================================================================
    # TEMPLATES - For generating user config
    # =========================================================================
    templates = {
      # Default user config template
      default = {
        path = ./templates/user-config;
        description = "Hydrix user configuration (local flake)";
      };
    };

    # =========================================================================
    # DEV SHELL
    # =========================================================================
    # Framework provides lib, modules, and default nixpkgs/home-manager pins.
    # Users follow Hydrix's nixpkgs by default or override it in their hydrix-config flake.
  };
}
