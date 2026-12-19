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

  # Unstable overlay
  overlay-unstable = final: prev: {
    unstable = import inputs.nixpkgs-unstable {
      inherit (prev.stdenv.hostPlatform) system;
      config.allowUnfree = true;
    };
  };

  # Raises cptofs's LKL memory from 100M so make-disk-image can populate
  # large libvirt images. Applied in mkVM only: the patch changes lkl's hash,
  # so anywhere else it would force a local kernel-sized lkl build (e.g. the
  # nftables checkRuleset step) instead of using the binary cache.
  overlay-lkl-memory = final: prev: {
    lkl = prev.lkl.overrideAttrs (old: {
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace tools/lkl/cptofs.c \
            --replace-fail 'lkl_start_kernel("mem=100M")' 'lkl_start_kernel("mem=1024M")'
        '';
    });
  };

  optionsModules = [
    ../shared/options.nix
    ../shared/repos-options.nix
    ../host/options.nix
    ../vm/options.nix
    ../theming/options.nix
    ../theming/glitch/options.nix
    ../theming/quickshell/options.nix
  ];

  # The modules every Hydrix system starts from. core adds shared/core (shell,
  # packages, audio, nix settings), which the headless infra VMs leave out.
  baseModules = core:
    [
      {nixpkgs.config.allowUnfree = true;}
      {nixpkgs.overlays = [overlay-unstable];}
      ../shared/ca-distrust.nix
    ]
    ++ optionsModules
    ++ inputs.nixpkgs.lib.optional core ../shared/core
    ++ [
      home-manager.nixosModules.home-manager
      {
        home-manager.useGlobalPkgs = true;
        home-manager.useUserPackages = true;
      }
    ];

  # nixosSystem over baseModules, stylix when the inputs carry it, then modules.
  # nixpkgs: a tier's own pin (e.g. inputs.nixpkgs-profile), so one tier can move
  # to a newer nixpkgs before the others.
  mkSystem = {
    system ? "x86_64-linux",
    nixpkgs ? inputs.nixpkgs,
    extraInputs ? {},
    core ? true,
    specialArgs ? {},
    modules,
  }: let
    allInputs = inputs // extraInputs;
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
        baseModules core
        ++ nixpkgs.lib.optional (allInputs ? stylix) allInputs.stylix.nixosModules.stylix
        ++ modules (allInputs // {inherit nixpkgs;});
    };

  # A module from an input, when the inputs carry it.
  inputModule = allInputs: input: module:
    inputs.nixpkgs.lib.optional (allInputs ? ${input}) allInputs.${input}.nixosModules.${module};

  # The user's profile directory on top of everything else, when it has one.
  userProfileModules = userProfiles: profile:
    inputs.nixpkgs.lib.optional (userProfiles != null && builtins.pathExists (userProfiles + "/${profile}"))
    (userProfiles + "/${profile}");

  # Headless infra VMs (router, builder, infra-base): no shared/core.
  mkInfraSystem = {
    system ? "x86_64-linux",
    extraInputs ? {},
    modules,
  }:
    mkSystem {
      inherit system extraInputs;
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
      modules ? [],
      specialArgs ? {},
      extraInputs ? {},
      userColorschemesDir ? null,
    }:
      mkSystem {
        inherit system specialArgs extraInputs;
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

            # Host scripts (rebuild, shard CLI, hydrix-tui, etc.)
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
    }:
      mkSystem {
        inherit system nixpkgs;
        extraInputs = extraInputs // {inherit nixpkgs;};
        modules = allInputs:
          inputModule allInputs "nix-index-database" "nix-index"
          ++ [
            {hydrix.userColorschemesDir = userColorschemesDir;}
            microvm.nixosModules.microvm
            ../vm/microvm/infra/microvm-profile-base.nix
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
    #                 Detected by setup-hydrix.sh and stored in machine config.
    #                 Pass it here so the router VM can use it for PCI passthrough.
    mkMicrovmRouter = {
      system ? "x86_64-linux",
      hostname ? "microvm-router",
      wifiPciAddress ? "",
      extraNetworks ? [],
      profileNetworks ? [],
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system extraInputs;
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
      hostname ? "microvm-router-stable",
      wifiPciAddress ? "",
      extraNetworks ? [],
      profileNetworks ? [],
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system extraInputs;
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
      modules ? [],
      specialArgs ? {},
      extraInputs ? {},
    }:
      mkSystem {
        inherit system specialArgs extraInputs;
        core = false;
        modules = _:
          [
            ../host/breakglass.nix
            {hydrix.vmType = "host";}
          ]
          ++ modules;
      };

    # =========================================================================
    # mkMicrovmHostroute - Rootless, ephemeral host-to-router gateway VM
    # =========================================================================
    mkMicrovmHostroute = {
      system ? "x86_64-linux",
      name ? "microvm-hostroute",
      cid ? 218,
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system extraInputs;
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
    # mkMicrovmBuilder - Create the MicroVM builder for lockdown mode
    # =========================================================================
    # hostUsername: Username on the host machine (for mounting ~/hydrix-config)
    # name/cid/tapId/tapMac/storeTier: a second builder that owns a tier store
    #   (hydrix.builder.storeTier) instead of writing the host store.
    mkMicrovmBuilder = {
      system ? "x86_64-linux",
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
        inherit system extraInputs;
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
      modules ? [],
      extraInputs ? {},
    }:
      mkInfraSystem {
        inherit system extraInputs;
        modules =
          [
            ../vm/microvm/infra/microvm-infra-base.nix
            {networking.hostName = "microvm-${name}";}
          ]
          ++ modules;
      };

    # =========================================================================
    # mkVM - Create a libvirt VM configuration (for images)
    # =========================================================================
    # userProfiles: Optional path to user's profiles directory (e.g., ./profiles)
    #               User profiles are layered ON TOP of Hydrix base profiles
    # hostConfig:   Optional module with host settings VMs should inherit at build time
    mkVM = {
      system ? "x86_64-linux",
      profile,
      modules ? [],
      userProfiles ? null, # Path to user's profiles directory (overlays base profile)
      hostConfig ? {}, # Host settings VMs should inherit (font family, etc.)
      userColorschemesDir ? null,
      extraInputs ? {},
    }:
      mkSystem {
        inherit system extraInputs;
        modules = allInputs:
          [
            {nixpkgs.overlays = [overlay-lkl-memory];}
            {hydrix.userColorschemesDir = userColorschemesDir;}
            ../vm/libvirt/vm-base.nix # VM base configuration
            ../vm/profiles/${profile} # Hydrix base profile (always included)
            "${allInputs.nixpkgs}/nixos/modules/virtualisation/disk-image.nix"
            {
              image.efiSupport = false;
            }
            # hydrix.microvm.* option declarations (real schema, shared with
            # microvm-profile-base.nix) so profiles/<name>/default.nix's
            # lib.mkDefault/lib.mkForce-wrapped settings resolve correctly here too.
            # A plain freeform stub would leak the raw override wrapper through
            # instead of unwrapping it, breaking any mkIf that reads these values.
            # None of it is actually acted on by the libvirt/disk-image build.
            ../vm/microvm/infra/microvm-profile-options.nix
            ../vm/microvm/vm-hardening.nix
            ../vm/microvm/vm-kernel.nix
            ../vm/tor-hardening.nix
            ../host/vm-theme-sync.nix
            {hydrix.vmType = inputs.nixpkgs.lib.mkDefault profile;}
            # microvm.*: the real microvm-nix option tree (e.g. profiles/pentest's
            # microvm.qemu.extraArgs USB passthrough flags), only meaningful when
            # microvm.nixosModules.microvm (a live QEMU launch) is actually wired
            # in. No profile currently wraps this in mkDefault/mkForce, so a plain
            # ignored freeform stub is sufficient.
            {
              options.microvm = inputs.nixpkgs.lib.mkOption {
                type = inputs.nixpkgs.lib.types.attrs;
                default = {};
                description = "Ignored by libvirt image builds: real microvm-nix settings.";
              };
            }
          ]
          ++ modules
          # Host settings applied after base profile, before user overrides
          ++ inputs.nixpkgs.lib.optional (hostConfig != {}) hostConfig
          # Layer user's profile customizations on top (if provided)
          ++ userProfileModules userProfiles profile;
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
  }
