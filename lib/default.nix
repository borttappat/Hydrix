# Hydrix Library - Helper functions for building Hydrix systems
#
# Usage in user's flake:
#
#   outputs = { hydrix, ... }: {
#     nixosConfigurations.myhost = hydrix.lib.mkHost {
#       system = "x86_64-linux";
#       modules = [ ./machine.nix ];
#     };
#   };
{inputs}: let
  inherit (inputs) home-manager microvm;

  # Unstable overlay (always available as pkgs.unstable)
  overlay-unstable = nixpkgsUnstable: final: prev: {
    unstable = import nixpkgsUnstable {
      inherit (prev.stdenv.hostPlatform) system;
      config.allowUnfree = true;
    };
  };

  # Packages Hydrix adds for configs to use.
  overlay-hydrix = final: prev: {
    # Iosevka in its normal width, every weight and slant: the Extended width is the other
    # half of the package and unused. The files are copied out, so the full package is only
    # needed to build this, not kept in the closure.
    iosevka-normal = prev.runCommand "iosevka-normal-${prev.iosevka.version}" {} ''
      mkdir -p $out/share/fonts/truetype
      for f in ${prev.iosevka}/share/fonts/truetype/Iosevka-*.ttf; do
        case "''${f##*/}" in
          Iosevka-Extended*) ;;
          *) cp "$f" $out/share/fonts/truetype/ ;;
        esac
      done
    '';
  };

  optionsModules = [
    ../shared/options.nix
    ../shared/cli-options.nix
    ../shared/repos-options.nix
    ../host/options.nix
    ../vm/options.nix
    ../theming/options.nix
    ../theming/glitch/options.nix
    ../theming/quickshell/options.nix
  ];

  # The modules every Hydrix system starts from. core adds shared/core (shell,
  # packages, audio, nix settings), which the headless infra VMs leave out.
  baseModules = {
    core,
    nixpkgs ? inputs.nixpkgs,
    nixpkgsUnstable ? inputs.nixpkgs-unstable,
  }:
    [
      {nixpkgs.config.allowUnfree = true;}
      {nixpkgs.overlays = [(overlay-unstable nixpkgsUnstable) overlay-hydrix];}
      ../shared/ca-distrust.nix
    ]
    ++ optionsModules
    ++ nixpkgs.lib.optional core ../shared/core
    ++ [
      home-manager.nixosModules.home-manager
      {
        home-manager.useGlobalPkgs = true;
        home-manager.useUserPackages = true;
      }
    ];

  # nixosSystem over baseModules, stylix when the inputs carry it, then modules.
  # nixpkgs: caller or tier override (e.g. inputs.nixpkgs-profile), defaulting to Hydrix's pin.
  mkSystem = {
    system ? "x86_64-linux",
    nixpkgs ? inputs.nixpkgs,
    nixpkgsUnstable ? inputs.nixpkgs-unstable,
    extraInputs ? {},
    core ? true,
    specialArgs ? {},
    modules,
  }: let
    allInputs =
      inputs
      // extraInputs
      // {
        inherit nixpkgs;
        nixpkgs-unstable = nixpkgsUnstable;
      };
  in
    nixpkgs.lib.nixosSystem {
      inherit system;
      specialArgs =
        specialArgs
        // {
          inputs = allInputs;
          hasStylix = allInputs ? stylix;
        };
      modules =
        baseModules {inherit core nixpkgs nixpkgsUnstable;}
        ++ nixpkgs.lib.optional (allInputs ? stylix) allInputs.stylix.nixosModules.stylix
        ++ modules allInputs;
    };

  # A module from an input, when the inputs carry it.
  inputModule = allInputs: input: module:
    inputs.nixpkgs.lib.optional (allInputs ? ${input}) allInputs.${input}.nixosModules.${module};

  # The user's profile directory on top of everything else, when it has one. Every *.nix file in
  # its packages/ is a package expression `{pkgs}: <derivation>` (hydrix package pull, or by hand),
  # installed in the VM; a packages/default.nix (older configs) does that itself instead.
  userProfileModules = userProfiles: profile: let
    inherit (inputs.nixpkgs) lib;
    dir = userProfiles + "/${profile}";
    packagesDir = dir + "/packages";
    packagesModule = {pkgs, ...}: {
      environment.systemPackages =
        map (name: import (packagesDir + "/${name}") {inherit pkgs;})
        (builtins.attrNames (lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".nix" name)
            (builtins.readDir packagesDir)));
    };
  in
    lib.optionals (userProfiles != null && builtins.pathExists dir) (
      [dir]
      ++ lib.optional
      (builtins.pathExists packagesDir && !builtins.pathExists (packagesDir + "/default.nix"))
      packagesModule
    );

  # Headless infra VMs (router, builder, infra-base): no shared/core.
  mkInfraSystem = {
    system ? "x86_64-linux",
    nixpkgs ? inputs.nixpkgs,
    nixpkgsUnstable ? inputs.nixpkgs-unstable,
    extraInputs ? {},
    modules,
  }:
    mkSystem {
      inherit system nixpkgs nixpkgsUnstable extraInputs;
      core = false;
      modules = _: [microvm.nixosModules.microvm] ++ modules;
    };

  # Router VMs: the networks they serve and the WiFi card they take.
  routerModules = {
    wifiPciAddress,
    extraNetworks,
    profileNetworks,
  }:
    inputs.nixpkgs.lib.optional (wifiPciAddress != "") {
      hydrix.hardware.vfio.wifiPciAddress = wifiPciAddress;
    }
    ++ inputs.nixpkgs.lib.optional (extraNetworks != []) {
      hydrix.networking.extraNetworks = extraNetworks;
    }
    ++ inputs.nixpkgs.lib.optional (profileNetworks != []) {
      hydrix.networking.profileNetworks = profileNetworks;
    };

  hydrixLib = {
    # =========================================================================
    # mkHost - Create a Hydrix host configuration
    # =========================================================================
    mkHost = {
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      modules ? [],
      specialArgs ? {},
      extraInputs ? {},
      userColorschemesDir ? null,
    }:
      mkSystem {
        inherit system nixpkgs nixpkgsUnstable specialArgs extraInputs;
        modules = allInputs:
          inputModule allInputs "nix-index-database" "nix-index"
          ++ inputModule allInputs "disko" "disko"
          ++ [
            {hydrix.userColorschemesDir = userColorschemesDir;}
            # Host-only defaults (GTK dark theme, etc.)
            ../host/base/host-base.nix
            # Base system modules (services, virtualization)
            ../host/base/services.nix
            ../host/libvirt/virt.nix
            ../host/base/sops.nix

            # Host scripts (rebuild, shard CLI, etc.)
            ../host/base/hydrix-scripts.nix

            # MicroVM host management (virtiofsd, TAP interfaces)
            ../host/microvm

            # Builder VM host integration
            ../host/vm-integration/builder-host.nix

            # Git-sync VM host integration
            ../host/vm-integration/gitsync-host.nix

            # Host-specific modules (networking, VFIO, specialisations, hardware)
            ../host

            # MicroVM host support
            microvm.nixosModules.host

            # Graphical environment (waypipe VM forwarding lives in theming/wm/hyprland/waypipe.nix)
            ../theming

            # VM theme sync (host-side wal cache watcher; no-op unless hydrix.vmThemeSync.enable)
            ../host/vm-theme-sync.nix

            # Set vmType to host
            {hydrix.vmType = "host";}
          ]
          ++ modules;
      };

    # =========================================================================
    # mkMicroVM - Create a MicroVM configuration
    # =========================================================================
    # userProfiles: Optional path to user's profiles directory (e.g., ./profiles)
    #               User profiles are layered ON TOP of Hydrix base profiles
    #               allowing customization without losing base functionality
    # hostConfig:   Optional module with host settings VMs should inherit at build time
    #               (font family, etc.) Applied after base profile, before user overrides.
    # nixpkgs:      A tier's own nixpkgs pin (e.g. inputs.nixpkgs-profile).
    mkMicroVM = {
      system ? "x86_64-linux",
      profile,
      hostname,
      modules ? [],
      extraInputs ? {},
      userProfiles ? null,
      hostConfig ? {},
      userColorschemesDir ? null,
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
    }:
      mkSystem {
        inherit system nixpkgs nixpkgsUnstable extraInputs;
        modules = allInputs:
          inputModule allInputs "nix-index-database" "nix-index"
          ++ [
            {hydrix.userColorschemesDir = userColorschemesDir;}
            microvm.nixosModules.microvm
            ../vm/microvm/infra/microvm-profile-base.nix
            ../vm/pentest # off until a profile sets hydrix.pentest.enable
            ../host/vm-theme-sync.nix
          ]
          ++ nixpkgs.lib.optionals (builtins.pathExists ../vm/profiles/${profile}) [
            ../vm/profiles/${profile}
          ]
          ++ [
            {
              hydrix.vm.storeName = nixpkgs.lib.mkForce hostname;
              # The profile name (browsing, dev, ...): the store name carries the machine serial,
              # nothing depends on the hostname (volumes, MAC and LUKS use the store name).
              hydrix.vm.hostname = nixpkgs.lib.mkDefault profile;
              hydrix.vmType = nixpkgs.lib.mkDefault profile;
            }
          ]
          ++ modules
          ++ nixpkgs.lib.optional (hostConfig != {}) hostConfig
          ++ userProfileModules userProfiles profile;
      };

    # =========================================================================
    # mkMicrovmRouter - Create the MicroVM router
    # =========================================================================
    # wifiPciAddress: PCI address of WiFi card for VFIO passthrough (e.g., "00:14.3")
    #                 Detected by the installer and stored in machine config.
    #                 Pass it here so the router VM can use it for PCI passthrough.
    mkMicrovmRouter = {
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      hostname ? "microvm-router",
      wifiPciAddress ? "",
      extraNetworks ? [],
      profileNetworks ? [],
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system nixpkgs nixpkgsUnstable extraInputs;
        modules =
          [
            ../vm/microvm/infra/microvm-router.nix
            {hydrix.vm.storeName = hostname;}
          ]
          ++ routerModules {inherit wifiPciAddress extraNetworks profileNetworks;}
          ++ modules;
      };

    # =========================================================================
    # mkMicrovmRouterStable - Create the immutable fallback router VM
    # =========================================================================
    # Same parameters as mkMicrovmRouter: the stable router receives the same
    # profile/extra network data so it serves all the same subnets.
    # Uses separate TAP names (mv-rts-*) so both routers can coexist in config.
    # autostart = false; starts only via OnFailure on the main router.
    mkMicrovmRouterStable = {
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      hostname ? "microvm-router-stable",
      wifiPciAddress ? "",
      extraNetworks ? [],
      profileNetworks ? [],
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system nixpkgs nixpkgsUnstable extraInputs;
        modules =
          [
            ../vm/microvm/infra/microvm-router-stable.nix
            {networking.hostName = hostname;}
          ]
          ++ routerModules {inherit wifiPciAddress extraNetworks profileNetworks;}
          ++ modules;
      };

    # =========================================================================
    # mkBreakglass - Standalone minimal TTY recovery system (pinned, off rebuild)
    # =========================================================================
    mkBreakglass = {
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      modules ? [],
      specialArgs ? {},
      extraInputs ? {},
    }:
      mkSystem {
        inherit system nixpkgs nixpkgsUnstable specialArgs extraInputs;
        core = false;
        # disko: on a disko install the root filesystem (and its LUKS device) come from the
        # machine's hydrix.disko layout, the same as for the host
        modules = allInputs:
          inputModule allInputs "disko" "disko"
          ++ [
            ../host/breakglass.nix
            ../host/disko.nix
            {hydrix.vmType = "host";}
          ]
          ++ modules;
      };

    # =========================================================================
    # mkMicrovmHostroute - Rootless, ephemeral host-to-router gateway VM
    # =========================================================================
    mkMicrovmHostroute = {
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      name ? "microvm-hostroute",
      cid ? 218,
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system nixpkgs nixpkgsUnstable extraInputs;
        modules =
          [
            ../vm/microvm/infra/microvm-hostroute.nix
            {
              networking.hostName = name;
              microvm.vsock.cid = cid;
            }
          ]
          ++ modules;
      };

    # =========================================================================
    # mkMicrovmBuilder - Create the MicroVM builder for isolated-host builds
    # =========================================================================
    # hostUsername: Username on the host machine (for mounting ~/hydrix-config)
    # name/cid/tapId/tapMac/storeTier: a second builder that owns a tier store
    #   (hydrix.builder.storeTier) instead of writing the host store.
    mkMicrovmBuilder = {
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      hostUsername, # Required: host user whose hydrix-config to mount
      modules ? [],
      extraInputs ? {},
      name ? "microvm-builder",
      cid ? 210,
      tapId ? "mv-builder",
      tapMac ? "02:00:00:02:10:01",
      storeTier ? null,
    }:
      mkInfraSystem {
        inherit system nixpkgs nixpkgsUnstable extraInputs;
        modules =
          [
            ../vm/microvm/infra/microvm-builder.nix
            {
              networking.hostName = name;
              microvm.vsock.cid = cid;
              hydrix.builder = {inherit hostUsername tapId tapMac storeTier;};
            }
          ]
          ++ modules;
      };

    # =========================================================================
    # mkInfraVm - Create a user-declared headless infrastructure VM
    # =========================================================================
    # Provides a minimal headless base (console socket, virtiofs store, DHCP).
    # The caller supplies CID, TAP interface, and VM-specific services via modules.
    #
    # Typical use in flake.nix (auto-generated from infra/<name>/meta.nix):
    #   "microvm-vault" = hydrix.lib.mkInfraVm {
    #     name    = "vault";
    #     modules = [ ./infra/vault/default.nix ];
    #   };
    #
    # The caller's module is expected to set:
    #   microvm.vsock.cid     (unique vsock CID)
    #   microvm.interfaces    (TAP interface, id + mac)
    #   plus any VM-specific services, users, volumes
    #
    mkInfraVm = {
      name,
      system ? "x86_64-linux",
      nixpkgs ? inputs.nixpkgs,
      nixpkgsUnstable ? inputs.nixpkgs-unstable,
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system nixpkgs nixpkgsUnstable extraInputs;
        modules =
          [
            ../vm/microvm/infra/microvm-infra-base.nix
            {networking.hostName = "microvm-${name}";}
          ]
          ++ modules;
      };
  };
in
  hydrixLib
  // {
    mkFlake = import ./mk-flake.nix {
      inherit inputs hydrixLib;
    };

    # Lua value helpers for hydrix.hyprland.config (`mkRaw "expr"`, `mkGradient { colors; }`),
    # so user modules never import a Hydrix file path.
    hyprland = {
      inherit (import ../theming/wm/hyprland/render.nix {inherit (inputs.nixpkgs) lib;}) mkRaw mkGradient;
    };

    # Hydrix's active nixpkgs pins (follow the caller's pin when hydrix.inputs.*.follows is set).
    inherit (inputs) nixpkgs nixpkgs-unstable;

    # Files Hydrix ships for user configs to point at (wallpaper for GRUB and SDDM).
    assets = {
      wallpaper = "${inputs.self}/theming/wallpapers/Hydrix.png";
    };
  }
