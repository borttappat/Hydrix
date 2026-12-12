# Hydrix User Configuration
#
# This flake manages ALL your Hydrix machines from a single location.
# Each machine has its own config file in machines/<serial>.nix
#
# Machine configs are named by HARDWARE SERIAL (not hostname) for:
#   - Automatic reinstall detection (same hardware = same config)
#   - No naming conflicts across machines
#   - Decoupled visual hostname (always "hydrix")
#
# Usage:
#   rebuild                    # Auto-detects machine by serial
#   rebuild administrative     # Switch to admin mode
#   rebuild fallback           # Switch to fallback mode
#
# Manual (if needed):
#   sudo nixos-rebuild switch --flake .#<serial>
#
# For MicroVMs:
#   nix build .#nixosConfigurations.microvm-browsing.config.microvm.declaredRunner
{
  description = "My Hydrix Machines";

  inputs = {
    # Hydrix framework
    # Fork support: change to git+https://github.com/<youruser>/Hydrix.git
    hydrix.url = "@HYDRIX_URL@";
    # Override Hydrix's default nixpkgs pins with your chosen versions.
    # Change nixpkgs.url to switch NixOS channel for all VMs and the host.
    hydrix.inputs.nixpkgs.follows = "nixpkgs";
    hydrix.inputs.nixpkgs-unstable.follows = "nixpkgs-unstable";

    # Your NixOS channel: change to nixos-unstable, nixos-24.11, etc.
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    # nixpkgs for the profile store tier (VMs with storeTier = "profile" in meta.nix).
    # Same URL as nixpkgs, so both lock to the same rev and tier builds share store paths
    # with the host cache. Canary: `nix flake update nixpkgs-profile` moves only this tier;
    # move nixpkgs to the same rev afterwards.
    nixpkgs-profile.url = "github:nixos/nixpkgs/nixos-26.05";

    # Unstable packages channel (optional, for latest versions)
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    # Optional framework inputs (user-controlled versions)
    # Stylix isn't declared by default (keeps flake.lock lean -- fonts, console
    # colors, and wallpaper are already handled natively; GTK/zathura/alacritty/
    # firefox/swaync/the bar are already wal-themed at runtime). Add it back if you
    # want Stylix's broader auto-theming reach for packages Hydrix doesn't
    # curate itself:
    #   stylix.url = "github:danth/stylix/release-26.05";
    #   stylix.inputs.nixpkgs.follows = "nixpkgs";
    #   hydrix.inputs.stylix.follows = "stylix";
    # then add `stylix` to extraInputs below (see nix-index-database/disko for
    # the pattern) and set hydrix.graphical.stylix.autoTheme = true; for full
    # auto-theming instead of Hydrix's curated target whitelist.
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";

    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";

    nix-index-database.url = "github:Mic92/nix-index-database";
    nix-index-database.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = {
    self,
    hydrix,
    nixpkgs,
    nixpkgs-unstable,
    ...
  } @ inputs: let
    inherit (nixpkgs) lib;

    # =========================================================================
    # HOST USERNAME (for builder VM)
    # =========================================================================
    # Set this to your username - used by builder VM to mount ~/hydrix-config
    hostUsername = "@USERNAME@";

    # =========================================================================
    # USER PROFILES
    # =========================================================================
    # Full VM profiles - edit these to customize your VMs
    # Each profile at ./profiles/<name>/ contains:
    #   - default.nix: Main config (colorscheme, settings)
    #   - packages.nix: Packages for this VM type
    #   - packages/: Custom packages added via vm-sync
    userProfiles = ./profiles;

    # =========================================================================
    # USER COLORSCHEMES
    # =========================================================================
    # Custom colorschemes in ./colorschemes/ (pywal JSON format)
    # These extend the framework's built-in "hydrix" colorscheme.
    # Your custom schemes take priority over framework ones with the same name.
    # Use them by name in profiles: hydrix.colorscheme = "my-custom-scheme";
    userColorschemesDir =
      if builtins.pathExists ./colorschemes
      then ./colorschemes
      else null;

    # =========================================================================
    # VM THEME SYNC MODULE
    # =========================================================================
    # Shares host's wal cache to VMs via virtiofs for instant color sync.
    # Imported by both host (mkHost) and each VM (mkMicroVM).
    vmThemeSyncModule = "${hydrix}/host/vm-theme-sync.nix";

    # =========================================================================
    # HOST CONFIG FOR VMS
    # =========================================================================
    # Settings inherited by all VMs at build time.
    #
    # IMPORTANT: Username must match hostUsername for 9p share paths to work.
    # Font family, colorscheme, etc. are also shared so VMs match the host.
    # Host colorscheme: VMs inherit this via vmColors for consistent theming
    hostColorscheme = let
      configs = builtins.attrValues machineConfigs;
      schemes = map (c: c.config.hydrix.colorscheme) configs;
    in
      builtins.head schemes;

    hostConfig = {...}: {
      imports = [
        ./modules/common.nix # Locale, timezone, scaling; shared with all VMs
        ./modules/user.nix # Username, colorscheme; shared with all VMs
        ./modules/fonts.nix
        ./modules/vim.nix # Vim and .vimrc
        ./modules/starship.nix # Starship prompt
        ./modules/fish.nix # Shell abbreviations + functions
        ./modules/alacritty.nix # Cursor, keyboard overrides
        ./modules/notifications.nix # Notification preferences
        ./modules/ranger.nix # File manager mappings + rifle rules
        ./modules/zathura.nix # PDF viewer settings
        ./modules/firefox.nix # Shared Firefox defaults (extensions, UA, UI prefs)
      ];
      hydrix.username = hostUsername; # Required: VMs use this for virtiofs share paths
      hydrix.vmColors.enable = true; # VMs inherit host colorscheme (reads wal cache at runtime)
      hydrix.vmColors.hostColorscheme = hostColorscheme; # Build-time colorscheme fallback
      # hydrix.colorschemeInheritance = "dynamic";  # DEFAULT: "dynamic"
      #   "full":    VMs use all host wal colors
      #   "dynamic": VMs use host background + their own text colors
      #   "none":    VMs use their own colorscheme independently
    };

    # =========================================================================
    # MACHINES
    # =========================================================================
    # Each .nix file in machines/ becomes a host configuration, named by hardware
    # serial (e.g., abc123def.nix); the rebuild script finds it by serial.
    # *-hardware.nix and *-grub-entries.nix are imported by the machine file.
    machineConfigs = let
      machinesDir = ./machines;
      machineFiles =
        builtins.filter (
          name:
            builtins.match ".*\\.nix" name
            != null
            && builtins.match ".*-hardware\\.nix" name == null
            && builtins.match ".*-grub-entries\\.nix" name == null
        )
        (builtins.attrNames (builtins.readDir machinesDir));
    in
      builtins.listToAttrs (map (file: let
          machineName = builtins.replaceStrings [".nix"] [""] file;
        in {
          name = machineName;
          value = hydrix.lib.mkHost {
            specialArgs = {inherit self hydrix machineName;};
            extraInputs = {inherit (inputs) disko sops-nix nix-index-database;};
            inherit userColorschemesDir;
            modules = [
              (machinesDir + "/${file}")
              ./modules/repos.nix # Git repos, declared once (host clones, git VM pushes, VM views)
              ./modules/vms.nix # Per-VM settings shared by every machine (hydrix.microvmHost.byName)
              ./modules/fonts.nix # Font packages and profiles
              ./modules/hyprland.nix # Hyprland keybindings + config (user-customizable)
              ./modules/quickshell.nix # QuickShell bar, launcher, notifications, popups, dashboard (user-customizable)
              ./modules/audio.nix # `audio` CLI (bar audio pills, volume keys, audio mixer)
              ./modules/grub-theme.nix # Hydrix-themed GRUB bootloader
              ./modules/plymouth.nix # Hydrix boot animation
              ./modules/sddm.nix # SDDM login manager (hyprlock-matched theme)
              ./modules/greetd.nix # greetd login manager, backup to SDDM (tuigreet/regreet)
              ./modules/glitch.nix # The glitch look (hydrix.glitch): splash, titles, indicator, notifications, menu
              vmThemeSyncModule # VM theme sync (host-side)
              {
                hydrix.vmThemeSync.enable = true;
                # Every VM in the registry (/etc/hydrix/vm-registry.json), the
                # networks the router serves, and which VMs exist and of what kind
                # (profile/task VMs are decoupled from the host build by default,
                # see Hydrix host/microvm/default.nix). All derived from vms below.
                hydrix.networking.vmRegistry = let
                  registry = builtins.listToAttrs (map (v: {
                    name = v.key;
                    value = registryEntry machineName v;
                  }) (builtins.filter (v: v.meta ? vsockCid) vms));
                in
                  registry
                  // {
                    router = registry.router // {vmName = "microvm-router-${machineName}";};
                    router-stable = registry.router-stable // {vmName = "microvm-router-stable-${machineName}";};
                  };
                hydrix.networking.profileNetworks = allProfileNetworks;
                hydrix.networking.extraNetworks = extraNetworks;
                hydrix.networking.infraTapBridges = infraTapBridges;
                hydrix.microvmHost.knownVms = map (nameOn machineName) (builtins.filter (
                    v: v.kind != "infra" || !(isBuiltin v) || v.meta ? buildsTier
                  )
                  vms);
                hydrix.microvmHost.vmClasses = builtins.listToAttrs (map (v: {
                  name = nameOn machineName v;
                  value = v.kind;
                }) (builtins.filter (v: !(isBuiltin v)) vms));
                # Every task slot gets the secrets declared in tasks/default.nix;
                # a machine config can still override per slot.
                hydrix.microvmHost.vms = builtins.listToAttrs (map (v: {
                  name = nameOn machineName v;
                  value.secrets = lib.mkDefault (taskCfg.secrets or []);
                }) (ofKind "task"));
                # Uncomment to build/rebuild ALL profile and task VMs together with the
                # host (pre-decoupling behavior: every `rebuild` also builds their full
                # toplevel). Off by default: profile/task VMs are built and managed only
                # via `shard -b/-s <name>`, keeping host rebuilds fast.
                # hydrix.microvmHost.coupleProfiles = true;
                # Per-machine router VM names: each machine gets its own router
                # nixosConfiguration with the correct wifiPciAddress baked in.
                hydrix.microvmHost.vmNames.router = "microvm-router-${machineName}";
                hydrix.microvmHost.vmNames.routerStable = "microvm-router-stable-${machineName}";
              }
              ./modules/common.nix # Locale + shared settings (all machines)
              ./modules/user.nix # Username, colorscheme; shared across machines
              ./modules/graphical.nix # UI preferences (opacity, bluelight, etc.)
              ./modules/fish.nix # Shell abbreviations + functions (user additions)
              ./modules/alacritty.nix # Terminal cursor, keyboard overrides
              ./modules/notifications.nix # Notification sound + size preferences
              ./modules/ranger.nix # File manager mappings + rifle rules
              ./modules/zathura.nix # PDF viewer settings
              ./modules/starship.nix # Starship prompt
              ./modules/vim.nix # Vim and .vimrc
              ./modules/helix.nix # Editor theme from pywal colors
              ./modules/firefox.nix # Host Firefox toggle + user-agent
            ];
          };
        })
        machineFiles);
    machineNames = builtins.attrNames machineConfigs;

    # =========================================================================
    # VM DISCOVERY
    # =========================================================================
    # Every profiles/<name> and infra/<name> with a meta.nix, and the task slots
    # generated from the single block in tasks/default.nix (expanded by
    # tasks/slots.nix). Engagements are bound to slots at runtime by
    # `shard pentest`, never here, so engagement names stay out of git and the store.
    discoveredMetas = let
      profileNames = builtins.attrNames (builtins.readDir userProfiles);
      hasMeta = p: builtins.pathExists (userProfiles + "/${p}/meta.nix");
    in
      map (p: import (userProfiles + "/${p}/meta.nix") // {_profileName = p;})
      (builtins.filter hasMeta profileNames);

    discoveredInfra = let
      infraDir = ./infra;
      infraNames =
        if builtins.pathExists infraDir
        then builtins.attrNames (builtins.readDir infraDir)
        else [];
      hasMeta = n: builtins.pathExists (infraDir + "/${n}/meta.nix");
    in
      map (n: import (infraDir + "/${n}/meta.nix") // {_infraName = n;})
      (builtins.filter hasMeta infraNames);

    taskCfg = import ./tasks;
    discoveredTasks = import ./tasks/slots.nix;

    # Every VM once: profiles, infra VMs, task slots, in this order (the router's
    # network list and knownVms follow it). key: registry name (browsing, files,
    # pentest-task1); net: network name; vmName: configuration name, with
    # -<machine> appended for per-machine VMs (profiles and task slots).
    vms =
      map (m: {
        kind = "profile";
        key = m._profileName;
        net = m._profileName;
        vmName = "microvm-${m._profileName}";
        meta = m;
      })
      discoveredMetas
      ++ map (m: {
        kind = "infra";
        key = m._infraName;
        net = m._infraName;
        vmName = "microvm-${m._infraName}";
        meta = m;
      })
      discoveredInfra
      ++ map (m: {
        kind = "task";
        key = "${taskCfg.profile}-${m.name}";
        net = m.name;
        vmName = "microvm-${taskCfg.profile}-${m.name}";
        meta = m;
      })
      discoveredTasks;

    ofKind = kind: builtins.filter (v: v.kind == kind) vms;
    # Builtin infra VMs (router, builder) use Hydrix's own builder functions.
    isBuiltin = v: v.meta.builtinVm or false;
    nameOn = machineName: v:
      if v.kind == "infra"
      then v.vmName
      else "${v.vmName}-${machineName}";

    # =========================================================================
    # NETWORKS
    # =========================================================================
    network = v: {
      name = v.net;
      inherit (v.meta) subnet routerTap;
    };

    # Built-in framework profiles (already have bridges/subnets in Hydrix)
    frameworkProfiles = ["browsing" "pentest" "dev" "comms" "lurking"];

    # Every profile network, passed to the router for its IP/DHCP config.
    allProfileNetworks = map network (ofKind "profile");

    # Router-served networks for standalone (libvirt) VMs, which get DHCP, DNS and
    # internet from the router like microVMs; the host never routes. Pair with
    # hydrix.libvirt.defaultBridge = "br-<name>" so deploy-vm uses it.
    standaloneNetworks = [
      # { name = "libvirt"; subnet = "192.168.130"; routerTap = "mv-router-libv"; }
    ];

    # Networks that need a new bridge and router subnet: your own profiles, infra VMs
    # with a routerTap, one isolated network per task slot, then standalone VM
    # networks. An infra VM's extra TAPs on other bridges come from its tapBridges.
    extraNetworks =
      map network (builtins.filter (
          v:
            if v.kind == "profile"
            then !(builtins.elem v.key frameworkProfiles)
            else if v.kind == "infra"
            then v.meta ? routerTap && !(isBuiltin v)
            else true
        )
        vms)
      ++ standaloneNetworks;

    # Builtin infra VMs' subnets: their TAPs are hardwired in the framework, the
    # subnets come from meta.nix. Passed to the router as infraLans so it can assign
    # IPs on those interfaces.
    infraLans =
      map (v: {
        tap = v.meta.routerTap;
        inherit (v.meta) subnet;
      })
      (builtins.filter (v: v.meta ? routerTap && isBuiltin v) (ofKind "infra"));

    infraTapBridges =
      builtins.foldl' (acc: v: acc // v.meta.tapBridges)
      {} (builtins.filter (v: v.meta ? tapBridges) (ofKind "infra"));

    # One /etc/hydrix/vm-registry.json entry (shard, the bar and the dashboard read these fields).
    registryEntry = machineName: v: let
      m = v.meta;
    in
      {
        vmName = nameOn machineName v;
        cid = m.vsockCid;
        bridge = m.bridge or null;
        subnet = m.subnet or null;
        workspace = m.workspace or null;
        label = m.label or v.key;
        hasDisplay = m.hasDisplay or (v.kind != "infra");
        notifyForward = m.notifyForward or false;
        usbPassthrough = m.usbPassthrough or false;
        usbDevices = m.usbDevices or [];
        storeTier = m.storeTier or null;
      }
      // (
        if v.kind == "infra"
        then {buildsTier = m.buildsTier or null;}
        else {
          focusBorder = m.focusBorder or null;
          audio = m.audio or false;
        }
      )
      // (
        if v.kind == "task"
        then {taskSlot = m.name;}
        else if v.kind == "profile"
        then {
          memCeilingMb = m.mem or null;
          vcpuCeiling = m.vcpu or null;
          memLowFloorMb = m.memLowFloorMb or null;
          memFloorMb = m.memFloorMb or null;
          cpuLowFloorPct = m.cpuLowFloorPct or null;
          cpuFloorPct = m.cpuFloorPct or null;
        }
        else {}
      );

    # =========================================================================
    # VM CONFIGURATIONS
    # =========================================================================
    # A store tier VM's store share: its own view of the tier store (shard
    # tier_view_sync), only its closure, never another tier VM's.
    tierView = name: {
      hydrix.microvm.storeSource = "/var/lib/hydrix/stores/views/${name}/nix/store";
    };

    # Opt-in only (modules/tier-kernels.nix, enable): one custom kernel per tier.
    # Off by default: all VMs run the stock, binary-cached kernel.
    tierKernels = import ./modules/tier-kernels.nix;

    # One nixosConfiguration per (machine, profile VM or task slot): each machine's own
    # stateVersion, profileOverrides and byName settings apply only to its own VMs.
    # A task slot is a VM of the tasks/default.nix profile, plus its network, the
    # shared module and its slot overrides; profileOverrides.tasks applies to every slot,
    # profileOverrides.<registry key> (pentest-task1) to one.
    vmConfigs = builtins.listToAttrs (builtins.concatMap (machineName: let
      mc = machineConfigs.${machineName}.config;
      overrides = mc.hydrix.microvmHost.profileOverrides;
    in
      map (v: let
        m = v.meta;
        name = nameOn machineName v;
        isTask = v.kind == "task";
        tier = m.storeTier or null;
        vmCfg = mc.hydrix.microvmHost.vms.${name} or {};
      in {
        inherit name;
        value = hydrix.lib.mkMicroVM {
          profile =
            if isTask
            then taskCfg.profile
            else v.key;
          hostname = name;
          # A tier VM evaluates its tier's nixpkgs (input nixpkgs-<tier>)
          nixpkgs =
            if tier != null
            then inputs."nixpkgs-${tier}" or nixpkgs
            else nixpkgs;
          extraInputs = {inherit (inputs) nix-index-database hydrix;};
          modules =
            [
              vmThemeSyncModule
              {hydrix.vmThemeSync.enable = true;}
              {system.stateVersion = mc.system.stateVersion;}
              {
                hydrix.microvm.usbPassthrough = {
                  enable = m.usbPassthrough or false;
                  devices = m.usbDevices or [];
                };
              }
              {hydrix.microvm.audio.enable = m.audio or false;}
            ]
            ++ lib.optionals isTask [
              {
                hydrix.microvm = {inherit (m) vsockCid bridge tapId;};
                hydrix.microvm.notifyForward.enable = m.notifyForward;
                hydrix.networking.vmSubnet = m.subnet;
              }
              (taskCfg.module or {})
              (taskCfg.overrides.${m.name} or {})
            ]
            ++ lib.optional (tier != null) (tierView name)
            ++ lib.optionals tierKernels.enable [
              ./modules/vm-kernel.nix
              tierKernels.profile
            ]
            ++ map (k: overrides.${k}) (builtins.filter (k: overrides ? ${k}) (lib.optional isTask "tasks" ++ [v.key]))
            ++ lib.optional (vmCfg.encryption or false) {hydrix.microvm.encryption.enable = true;}
            ++ lib.optional ((vmCfg.hostRepos or {}) != {}) {
              hydrix.microvm.hostRepos =
                builtins.mapAttrs (_: r: {
                  inherit (r) path;
                  readOnly = r.mode == "ro";
                })
                vmCfg.hostRepos;
            };
          inherit userProfiles hostConfig userColorschemesDir;
        };
      }) (builtins.filter (v: v.kind != "infra") vms))
    machineNames);

    # Non-builtin infra VMs (files, gitsync, hostsync, usb-sandbox, vault, ...)
    infraVMConfigs = builtins.listToAttrs (map (v: {
      name = v.vmName;
      value = hydrix.lib.mkInfraVm {
        name = v.key;
        modules =
          [
            {hydrix.username = hostUsername;}
            ./modules/ca-distrust.nix # common.nix is not imported here
            (./infra + "/${v.key}/default.nix")
            {
              hydrix.microvm.usbPassthrough = {
                enable = v.meta.usbPassthrough or false;
                devices = v.meta.usbDevices or [];
              };
            }
          ]
          ++ lib.optional (v.meta.filesAgent or false) "${hydrix}/vm/dev/files-agent.nix"
          ++ lib.optional (v.meta ? storeTier) (tierView v.vmName);
      };
    }) (builtins.filter (v: !(isBuiltin v)) (ofKind "infra")));

    # Router VMs, per machine: the router and router-stable. Each is a separate
    # nixosSystem, not a child of the host config: only values threaded through here
    # reach it (wifiPciAddress, hydrix.router.persistence, allowedAccessTo), each
    # re-read from that machine's own config.
    routerConfig = machineName: mk: name: roleModules: let
      mc = machineConfigs.${machineName}.config;
    in {
      inherit name;
      value = mk {
        hostname = name;
        wifiPciAddress = mc.hydrix.hardware.vfio.wifiPciAddress;
        inherit extraNetworks;
        profileNetworks = allProfileNetworks;
        modules =
          [
            {hydrix.router.microvm.infraLans = infraLans;}
            ./modules/common.nix
          ]
          ++ roleModules mc;
      };
    };

    routerConfigs = builtins.listToAttrs (builtins.concatMap (machineName: let
        router = "microvm-router-${machineName}";
      in [
        (routerConfig machineName hydrix.lib.mkMicrovmRouter router (mc:
          [
            "${hydrix}/vm/microvm/infra/router-lan-control.nix"
            ./infra/router/default.nix
          ]
          ++ lib.optional (builtins.pathExists ./vpn/mullvad.nix) {hydrix.router.vpn.mullvad = import ./vpn/mullvad.nix;}
          ++ [
            {hydrix.router.persistence = mc.hydrix.router.persistence;}
            {hydrix.router.microvm.firewall.allowedAccessTo = mc.hydrix.router.microvm.firewall.allowedAccessTo;}
          ]
          # storeTier in infra/router/meta.nix: the router boots from its own view of that
          # tier store. router-stable never does: it is the fallback that must boot from
          # the host store (the router's autostart starts it when the router has no build
          # yet or does not start).
          ++ lib.optional ((import ./infra/router/meta.nix) ? storeTier) (tierView router)))
        (routerConfig machineName hydrix.lib.mkMicrovmRouterStable "microvm-router-stable-${machineName}" (_: [
          ./infra/router-stable/default.nix
        ]))
      ])
      machineNames);

    # MicroVM builders: the host builder (lockdown mode builds, user settings in
    # infra/builder/default.nix) and the tier builders (meta.nix buildsTier:
    # builder-profile and builder-infra build their store tiers).
    builderConfigs = builtins.listToAttrs (map (v: {
      name = v.vmName;
      value = hydrix.lib.mkMicrovmBuilder ({
          inherit hostUsername;
          modules = [
            ./modules/common.nix
            (./infra + "/${v.key}/default.nix")
          ];
        }
        // lib.optionalAttrs (v.meta ? buildsTier) {
          name = v.vmName;
          cid = v.meta.vsockCid;
          inherit (v.meta) tapId tapMac;
          storeTier = v.meta.buildsTier;
        });
    }) (builtins.filter (v: v.key == "builder" || v.meta ? buildsTier) (ofKind "infra")));
  in {
    # =========================================================================
    # CONFIGURATIONS
    # =========================================================================
    # Machines from machines/*.nix, profile VMs and task slots per machine, infra
    # VMs, routers and builders, all discovered; nothing to wire by hand.
    nixosConfigurations = machineConfigs // vmConfigs // infraVMConfigs // routerConfigs // builderConfigs;

    # =========================================================================
    # VM IMAGES (libvirt) - disabled by default
    # =========================================================================
    # Uncomment to enable libvirt VM image outputs.
    # Requires hydrix.libvirt.enable = true on the host.
    # Use when you need multiple named instances (e.g., pentest-target1, pentest-target2);
    # for single-instance use cases, microvms are simpler.
    #
    # These are standalone desktop VMs: hydrix.vm.desktopEnvironment = "xfce" boots
    # to a real XFCE desktop viewable through virt-manager's SPICE console (unlike
    # microVMs, which are headless and waypipe-forwarded). XFCE is recommended over
    # "hyprland" here: it's a real X11 session manager, so spice-vdagent clipboard/
    # resize sync just works, no extra wiring needed.
    #
    # packages.x86_64-linux = let
    #   standaloneDesktop = {
    #     hydrix.vm.desktopEnvironment = "xfce";
    #   };
    # in {
    #   vm-browsing =
    #     (hydrix.lib.mkVM {
    #       profile = "browsing";
    #       inherit userProfiles hostConfig userColorschemesDir;
    #       modules = [ standaloneDesktop ];
    #     }).config.system.build.image;
    #   vm-pentest =
    #     (hydrix.lib.mkVM {
    #       profile = "pentest";
    #       inherit userProfiles hostConfig userColorschemesDir;
    #       modules = [ standaloneDesktop ];
    #     }).config.system.build.image;
    #   vm-dev =
    #     (hydrix.lib.mkVM {
    #       profile = "dev";
    #       inherit userProfiles hostConfig userColorschemesDir;
    #       modules = [ standaloneDesktop ];
    #     }).config.system.build.image;
    #   vm-comms =
    #     (hydrix.lib.mkVM {
    #       profile = "comms";
    #       inherit userProfiles hostConfig userColorschemesDir;
    #       modules = [ standaloneDesktop ];
    #     }).config.system.build.image;
    # };
  };
}
