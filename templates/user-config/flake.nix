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
    # firefox/swaync/waybar are already wal-themed at runtime). Add it back if you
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
    # (Runtime scaling, DPI and pixel sizes, comes from scaling.json automatically)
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
    # HELPER: Import all machine configs from machines/ directory
    # =========================================================================
    # Each .nix file in machines/ becomes a host configuration.
    # Files are named by hardware serial (e.g., abc123def.nix).
    # The rebuild script auto-detects the serial and finds the right config.
    machineConfigs = let
      machinesDir = ./machines;
      allNixFiles =
        builtins.filter
        (name: builtins.match ".*\\.nix" name != null)
        (builtins.attrNames (builtins.readDir machinesDir));
      # Filter out hardware configs and generated helper files (not standalone machines)
      machineFiles =
        builtins.filter
        (
          name:
            builtins.match ".*-hardware\\.nix" name
            == null
            && builtins.match ".*-grub-entries\\.nix" name == null
        )
        allNixFiles;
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
              ./modules/waybar.nix # Waybar layout and modules (user-customizable)
              ./modules/audio.nix # `audio` CLI (waybar audio pills, volume keys)
              ./modules/grub-theme.nix # Hydrix-themed GRUB bootloader
              ./modules/plymouth.nix # Hydrix boot animation
              ./modules/sddm.nix # SDDM login manager (hyprlock-matched theme)
              ./modules/greetd.nix # greetd login manager, backup to SDDM (tuigreet/regreet)
              ./modules/glitch.nix # The glitch look (hydrix.glitch): splash, titles, indicator, notifications, menu
              vmThemeSyncModule # VM theme sync (host-side)
              {
                hydrix.vmThemeSync.enable = true;
                # Every profile VM and task VM is its own per-machine nixosConfiguration
                # (like router already is), so the registry's vmName for each needs the
                # same per-machine suffix override router/router-stable already use --
                # extended here to every profile/task key instead of just those two.
                # Infra VMs (files/gitsync/hostsync/usb-sandbox/vault/builder) stay
                # unsuffixed: they're shared, ephemeral, and out of scope for this.
                hydrix.networking.vmRegistry = let
                  perMachineKeys =
                    map (m: m._profileName) discoveredMetas
                    ++ map (m: "${taskCfg.profile}-${m.name}") discoveredTasks;
                  base =
                    vmRegistry
                    // {
                      router = vmRegistry.router // {vmName = "microvm-router-${machineName}";};
                      router-stable = vmRegistry.router-stable // {vmName = "microvm-router-stable-${machineName}";};
                    };
                in
                  builtins.mapAttrs (
                    k: v:
                      if builtins.elem k perMachineKeys
                      then v // {vmName = "${v.vmName}-${machineName}";}
                      else v
                  )
                  base;
                hydrix.networking.profileNetworks = allProfileNetworks;
                hydrix.networking.extraNetworks = extraNetworks;
                hydrix.networking.infraTapBridges = infraTapBridges;
                hydrix.microvmHost.knownVms =
                  map (m: "microvm-${m._profileName}-${machineName}") discoveredMetas
                  ++ map (m: "microvm-${m._infraName}") (builtins.filter (m: !(m.builtinVm or false) || m ? buildsTier) discoveredInfra)
                  ++ map (m: "${taskVmName m}-${machineName}") discoveredTasks;
                # Every task slot gets the secrets declared in tasks/default.nix;
                # a machine config can still override per slot.
                hydrix.microvmHost.vms = builtins.listToAttrs (map (m: {
                    name = "${taskVmName m}-${machineName}";
                    value.secrets = nixpkgs.lib.mkDefault (taskCfg.secrets or []);
                  })
                  discoveredTasks);
                # Tags each known VM with its category (infra/profile/task) so
                # the host module can decouple profile/task VMs from the host
                # build closure by default (see host/microvm/default.nix).
                hydrix.microvmHost.vmClasses =
                  builtins.listToAttrs (map (m: {
                      name = "microvm-${m._profileName}-${machineName}";
                      value = "profile";
                    })
                    discoveredMetas)
                  // builtins.listToAttrs (map (m: {
                      name = "microvm-${m._infraName}";
                      value = "infra";
                    })
                    (builtins.filter (m: !(m.builtinVm or false)) discoveredInfra))
                  // builtins.listToAttrs (map (m: {
                      name = "${taskVmName m}-${machineName}";
                      value = "task";
                    })
                    discoveredTasks);
                # Uncomment to build/rebuild ALL profile and task VMs together with the
                # host (pre-decoupling behavior: every `rebuild` also builds their full
                # toplevel). Off by default: profile/task VMs are built and managed only
                # via `shard build/start <name>`, keeping host rebuilds fast.
                # hydrix.microvmHost.coupleProfiles = true;
                # Per-machine router VM names: each machine gets its own router
                # nixosConfiguration with the correct wifiPciAddress baked in.
                hydrix.microvmHost.vmNames.router = "microvm-router-${machineName}";
                hydrix.microvmHost.vmNames.routerStable = "microvm-router-stable-${machineName}";
              }
              ./modules/common.nix # Locale + shared settings (all machines)
              ./modules/user.nix # Username, colorscheme; shared across machines
              ./modules/graphical.nix # UI preferences (opacity, bluelight, etc.)
              ./modules/waybar.nix # Waybar module
              ./modules/audio.nix # `audio` CLI (waybar audio pills, volume keys)
              ./modules/fish.nix # Shell abbreviations + functions (user additions)
              ./modules/alacritty.nix # Terminal cursor, keyboard overrides
              ./modules/notifications.nix # Notification sound + size preferences
              ./modules/ranger.nix # File manager mappings + rifle rules
              ./modules/zathura.nix # PDF viewer settings
              ./modules/starship.nix # Starship prompt
              ./modules/vim.nix # Vim and .vimrc
              ./modules/helix.nix
              ./modules/firefox.nix # Host Firefox toggle + user-agent
            ];
          };
        })
        machineFiles);

    # =========================================================================
    # PROFILE AUTO-DISCOVERY
    # =========================================================================
    # Reads meta.nix from every profiles/<name>/ directory.
    # Each meta.nix drives: vmRegistry, bridge setup, router subnets, waybar workspace labels.
    # To add a new VM type: create profiles/<name>/meta.nix + profiles/<name>/default.nix
    # and rebuild; everything else auto-wires.
    discoveredMetas = let
      profileNames = builtins.attrNames (builtins.readDir userProfiles);
      hasMeta = p: builtins.pathExists (userProfiles + "/${p}/meta.nix");
    in
      map (p: import (userProfiles + "/${p}/meta.nix") // {_profileName = p;})
      (builtins.filter hasMeta profileNames);

    # Built-in framework profiles (already have bridges/subnets in Hydrix)
    frameworkProfiles = ["browsing" "pentest" "dev" "comms" "lurking"];

    # All profile networks: passed to router for declarative IP/DHCP config
    allProfileNetworks =
      map (m: {
        name = m._profileName;
        inherit (m) subnet routerTap;
      })
      discoveredMetas;

    # Extra networks: user-defined profiles + infra VMs with new subnets (routerTap declared)
    profileExtraNetworks =
      map (m: {
        name = m._profileName;
        inherit (m) subnet routerTap;
      })
      (builtins.filter (m: !(builtins.elem m._profileName frameworkProfiles))
        discoveredMetas);

    # -------------------------------------------------------------------------
    # Task slots, generated from the single block in tasks/default.nix (expanded
    # by tasks/slots.nix). Engagements are bound to slots at runtime by
    # `shard pentest`, never here, so engagement names stay out of git and the store.
    # -------------------------------------------------------------------------
    taskCfg = import ./tasks;
    discoveredTasks = import ./tasks/slots.nix;
    taskVmName = m: "microvm-${taskCfg.profile}-${m.name}";

    # Each slot is its own network: bridge br-taskN, router TAP, subnet, DHCP.
    taskNetworks = map (m: {inherit (m) name subnet routerTap;}) discoveredTasks;

    # One nixosConfiguration per (machine, task slot) pair -- task VMs always carry
    # real (encrypted) engagement data, so they're always per-machine, same as the
    # persistent profile VMs below.
    taskConfigs = builtins.listToAttrs (builtins.concatMap (
      machineName: let
        mc = builtins.getAttr machineName machineConfigs;
      in
        map (m: let
          vmName = "${taskVmName m}-${machineName}";
          # Per-machine overrides, as for profile VMs: profileOverrides.tasks for every slot,
          # then profileOverrides.<registry key> (pentest-task1) for one slot.
          overrides = mc.config.hydrix.microvmHost.profileOverrides;
          slotKey = "${taskCfg.profile}-${m.name}";
        in {
          name = vmName;
          value = hydrix.lib.mkMicroVM {
            inherit (taskCfg) profile;
            hostname = vmName;
            # Same as profile VMs: a tier slot evaluates its tier's nixpkgs
            nixpkgs =
              if m.storeTier != null
              then inputs."nixpkgs-${m.storeTier}" or nixpkgs
              else nixpkgs;
            extraInputs = {inherit (inputs) nix-index-database hydrix;};
            modules =
              [
                {
                  hydrix.microvm = {inherit (m) vsockCid bridge tapId;};
                  hydrix.networking.vmSubnet = m.subnet;
                }
                (taskCfg.module or {})
                (taskCfg.overrides.${m.name} or {})
              ]
              ++ nixpkgs.lib.optional (overrides ? tasks) overrides.tasks
              ++ nixpkgs.lib.optional (overrides ? ${slotKey}) overrides.${slotKey}
              # A tier slot's store share is its own view of the tier store, as for profile VMs
              ++ nixpkgs.lib.optional (m.storeTier != null) {
                hydrix.microvm.storeSource = "/var/lib/hydrix/stores/views/${vmName}/nix/store";
              }
              # Opt-in only (modules/tier-kernels.nix, enable): one custom kernel per tier
              ++ nixpkgs.lib.optionals (import ./modules/tier-kernels.nix).enable [
                ./modules/vm-kernel.nix
                (import ./modules/tier-kernels.nix).profile
              ]
              ++ [
                vmThemeSyncModule
                {hydrix.vmThemeSync.enable = true;}
                {system.stateVersion = mc.config.system.stateVersion;}
                {hydrix.microvm.notifyForward.enable = m.notifyForward;}
                {
                  hydrix.microvm.usbPassthrough = {
                    enable = m.usbPassthrough or false;
                    devices = m.usbDevices or [];
                  };
                }
                {hydrix.microvm.audio.enable = m.audio or false;}
              ];
            inherit userProfiles hostConfig userColorschemesDir;
          };
        })
        discoveredTasks
    ) (builtins.attrNames machineConfigs));

    # -------------------------------------------------------------------------
    # Infra VM auto-discovery
    # Scans infra/ for directories containing meta.nix and builds:
    #   discoveredInfra:  list of meta attrsets (one per infra VM)
    #   infraNetworks:    extraNetworks entries (only VMs with routerTap, new subnets only)
    #   infraTapBridges:  merged TAP->bridge map from all infra VM tapBridges fields
    #   infraVMConfigs:   nixosConfigurations entries using mkInfraVm
    #
    # VMs with builtinVm = true (router, builder) are excluded from infraVMConfigs
    # because they use specialized builder functions declared explicitly below.
    # -------------------------------------------------------------------------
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

    infraNetworks =
      map (m: {
        name = m._infraName;
        inherit (m) subnet routerTap;
      })
      (builtins.filter (m: m ? routerTap && !(m.builtinVm or false)) discoveredInfra);

    # Builtin infra VMs (builtinVm = true) with routerTap+subnet: TAPs are hardwired in
    # the framework, but subnets come from meta.nix. Passed to router as infraLans so it
    # can assign IPs on those interfaces (e.g. 192.168.100.253 on mv-router-mgmt).
    infraLans =
      map (m: {
        tap = m.routerTap;
        inherit (m) subnet;
      })
      (builtins.filter (m: m ? routerTap && (m.builtinVm or false)) discoveredInfra);

    infraTapBridges =
      builtins.foldl' (acc: m: acc // m.tapBridges)
      {} (builtins.filter (m: m ? tapBridges) discoveredInfra);

    # Router-served networks for standalone (libvirt) VMs, which get DHCP, DNS and
    # internet from the router like microVMs; the host never routes. Pair with
    # hydrix.libvirt.defaultBridge = "br-<name>" so deploy-vm uses it.
    standaloneNetworks = [
      # { name = "libvirt"; subnet = "192.168.130"; routerTap = "mv-router-libv"; }
    ];

    # One isolated network per task slot, after profile and infra networks
    extraNetworks = profileExtraNetworks ++ infraNetworks ++ taskNetworks ++ standaloneNetworks;

    # Only non-builtin infra VMs: router/builder use specialized mk functions below
    infraVMConfigs = builtins.listToAttrs (map (m: {
      name = "microvm-${m._infraName}";
      value = hydrix.lib.mkInfraVm {
        name = m._infraName;
        modules =
          [
            ./modules/ca-distrust.nix # common.nix is not imported here
            (./infra + "/${m._infraName}/default.nix")
            {
              hydrix.microvm.usbPassthrough = {
                enable = m.usbPassthrough or false;
                devices = m.usbDevices or [];
              };
            }
          ]
          ++ nixpkgs.lib.optional (m.filesAgent or false) "${hydrix}/vm/dev/files-agent.nix"
          # storeTier in meta.nix: the VM's store is its own view of that tier store, as for
          # profile VMs (infra tier, built by builder-infra).
          ++ nixpkgs.lib.optional (m ? storeTier) {
            hydrix.microvm.storeSource = "/var/lib/hydrix/stores/views/microvm-${m._infraName}/nix/store";
          };
      };
    }) (builtins.filter (m: !(m.builtinVm or false)) discoveredInfra));

    # Registry written to /etc/hydrix/vm-registry.json at activation
    vmRegistry =
      builtins.listToAttrs (map (m: {
          name = m._profileName;
          value = {
            vmName = "microvm-${m._profileName}";
            cid = m.vsockCid;
            bridge = m.bridge;
            subnet = m.subnet;
            workspace = m.workspace or null;
            label = m.label or m._profileName;
            hasDisplay = m.hasDisplay or true;
            focusBorder = m.focusBorder or null;
            notifyForward = m.notifyForward or false;
            usbPassthrough = m.usbPassthrough or false;
            usbDevices = m.usbDevices or [];
            audio = m.audio or false;
            storeTier = m.storeTier or null;
          };
        })
        discoveredMetas)
      // builtins.listToAttrs (map (m: {
        name = m._infraName;
        value = {
          vmName = "microvm-${m._infraName}";
          cid = m.vsockCid;
          bridge = m.bridge or null;
          subnet = m.subnet or null;
          workspace = m.workspace or null;
          label = m.label or m._infraName;
          hasDisplay = m.hasDisplay or false;
          usbPassthrough = m.usbPassthrough or false;
          usbDevices = m.usbDevices or [];
          storeTier = m.storeTier or null;
          buildsTier = m.buildsTier or null;
        };
      }) (builtins.filter (m: m ? vsockCid) discoveredInfra))
      // builtins.listToAttrs (map (m: {
          name = "${taskCfg.profile}-${m.name}";
          value = {
            vmName = taskVmName m;
            cid = m.vsockCid;
            inherit (m) bridge subnet workspace label focusBorder notifyForward;
            audio = m.audio or false;
            usbPassthrough = m.usbPassthrough or false;
            usbDevices = m.usbDevices or [];
            hasDisplay = true;
            taskSlot = m.name;
            inherit (m) storeTier;
          };
        })
        discoveredTasks);

    # Per-machine router configs: each reads wifiPciAddress from that machine's own config.
    # Avoids cross-machine pollution of a single shared wifiPciAddress, and ensures
    # multiple machines in the same flake each get their own router nixosConfiguration.
    routerModules =
      [
        {hydrix.router.microvm.infraLans = infraLans;}
        ./modules/common.nix
        "${hydrix}/vm/microvm/infra/router-lan-control.nix"
        ./infra/router/default.nix
      ]
      ++ (
        if builtins.pathExists ./vpn/mullvad.nix
        then [{hydrix.router.vpn.mullvad = import ./vpn/mullvad.nix;}]
        else []
      );

    stableRouterModules = [
      {hydrix.router.microvm.infraLans = infraLans;}
      ./modules/common.nix
      ./infra/router-stable/default.nix
    ];

    # storeTier in infra/router/meta.nix: the router boots from its own view of that tier
    # store, like the other infra VMs. router-stable never does: it is the fallback that must
    # boot from the host store (and the router's autostart starts it when the router has no
    # build yet or does not start).
    routerTierModule = vmName:
      nixpkgs.lib.optional ((import ./infra/router/meta.nix) ? storeTier) {
        hydrix.microvm.storeSource = "/var/lib/hydrix/stores/views/${vmName}/nix/store";
      };

    perMachineRouterConfigs = builtins.listToAttrs (map (machineName: let
      mc = builtins.getAttr machineName machineConfigs;
    in {
      name = "microvm-router-${machineName}";
      value = hydrix.lib.mkMicrovmRouter {
        hostname = "microvm-router-${machineName}";
        wifiPciAddress = mc.config.hydrix.hardware.vfio.wifiPciAddress;
        inherit extraNetworks;
        profileNetworks = allProfileNetworks;
        # The router VM is a separate nixosSystem build, not a child of the host
        # config -- only values explicitly threaded through here reach it.
        # hydrix.router.persistence set on the host machine config (e.g.
        # machines/<serial>.nix) is re-read from that machine's own evaluated
        # config and re-applied here, same pattern as wifiPciAddress above.
        # hydrix.router.microvm.firewall.allowedAccessTo follows the same
        # pattern so scoped VM-to-VM access rules live in machine config.
        modules =
          routerModules
          ++ [
            {hydrix.router.persistence = mc.config.hydrix.router.persistence;}
            {hydrix.router.microvm.firewall.allowedAccessTo = mc.config.hydrix.router.microvm.firewall.allowedAccessTo;}
          ]
          ++ routerTierModule "microvm-router-${machineName}";
      };
    }) (builtins.attrNames machineConfigs));

    perMachineStableRouterConfigs = builtins.listToAttrs (map (machineName: {
      name = "microvm-router-stable-${machineName}";
      value = hydrix.lib.mkMicrovmRouterStable {
        hostname = "microvm-router-stable-${machineName}";
        wifiPciAddress = (builtins.getAttr machineName machineConfigs).config.hydrix.hardware.vfio.wifiPciAddress;
        inherit extraNetworks;
        profileNetworks = allProfileNetworks;
        modules = stableRouterModules;
      };
    }) (builtins.attrNames machineConfigs));

    # One nixosConfiguration per (machine, profile) pair -- each machine's own
    # stateVersion, profileOverrides, and encryption setting apply directly to its
    # own VM build; no merging across machines (replaces the old cross-machine
    # getProfileModules merge, which leaked one machine's overrides -- e.g.
    # webcamPassthrough's USB VID/PID -- into every machine's shared VM build).
    autoVMConfigsWithOverrides = builtins.listToAttrs (builtins.concatMap (
      machineName: let
        mc = builtins.getAttr machineName machineConfigs;
      in
        map (m: let
          name = "microvm-${m._profileName}-${machineName}";
          vmCfg = mc.config.hydrix.microvmHost.vms.${name} or {};
          overrides = mc.config.hydrix.microvmHost.profileOverrides;
        in {
          inherit name;
          value = hydrix.lib.mkMicroVM {
            profile = m._profileName;
            hostname = name;
            # Tier VMs evaluate their tier's nixpkgs (input nixpkgs-<tier>)
            nixpkgs =
              if m ? storeTier
              then inputs."nixpkgs-${m.storeTier}" or nixpkgs
              else nixpkgs;
            extraInputs = {inherit (inputs) nix-index-database hydrix;};
            modules =
              [
                vmThemeSyncModule
                {hydrix.vmThemeSync.enable = true;}
                {system.stateVersion = mc.config.system.stateVersion;}
                {
                  hydrix.microvm.usbPassthrough = {
                    enable = m.usbPassthrough or false;
                    devices = m.usbDevices or [];
                  };
                }
                {hydrix.microvm.audio.enable = m.audio or false;}
              ]
              # A tier VM's store share is its own view of the tier store (shard
              # tier_view_sync): only its closure, never another tier VM's.
              ++ nixpkgs.lib.optional (m ? storeTier) {
                hydrix.microvm.storeSource = "/var/lib/hydrix/stores/views/${name}/nix/store";
              }
              # Opt-in only (modules/tier-kernels.nix, enable): one custom kernel for every
              # profile VM. Off by default: all VMs run the stock, binary-cached kernel.
              ++ nixpkgs.lib.optionals (import ./modules/tier-kernels.nix).enable [
                ./modules/vm-kernel.nix
                (import ./modules/tier-kernels.nix).profile
              ]
              ++ nixpkgs.lib.optional (overrides ? ${m._profileName}) overrides.${m._profileName}
              ++ nixpkgs.lib.optional (vmCfg.encryption or false) {hydrix.microvm.encryption.enable = true;}
              ++ nixpkgs.lib.optional ((vmCfg.hostRepos or {}) != {}) {
                hydrix.microvm.hostRepos = builtins.mapAttrs (_: r: r.path) vmCfg.hostRepos;
              };
            inherit userProfiles hostConfig userColorschemesDir;
          };
        })
        discoveredMetas
    ) (builtins.attrNames machineConfigs));
  in {
    # =========================================================================
    # HOST CONFIGURATIONS
    # =========================================================================
    # Machines are auto-discovered from machines/*.nix
    nixosConfigurations =
      machineConfigs
      // taskConfigs
      // autoVMConfigsWithOverrides
      // infraVMConfigs
      // perMachineRouterConfigs
      // perMachineStableRouterConfigs
      // {
        # MicroVM Builder (for lockdown mode rebuilds)
        # User settings: edit infra/builder/default.nix
        "microvm-builder" = hydrix.lib.mkMicrovmBuilder {
          inherit hostUsername;
          modules = [
            ./modules/common.nix
            ./infra/builder/default.nix
          ];
        };
      }
      # Tier builders: infra/<name>/meta.nix with buildsTier (builder-profile and
      # builder-infra build their store tiers; the host builder above keeps the host store)
      // builtins.listToAttrs (map (m: {
        name = "microvm-${m._infraName}";
        value = hydrix.lib.mkMicrovmBuilder {
          inherit hostUsername;
          name = "microvm-${m._infraName}";
          cid = m.vsockCid;
          inherit (m) tapId tapMac;
          storeTier = m.buildsTier;
          modules = [
            ./modules/common.nix
            (./infra + "/${m._infraName}/default.nix")
          ];
        };
      }) (builtins.filter (m: m ? buildsTier) discoveredInfra));
    # Infra VMs (files, gitsync, hostsync, usb-sandbox, etc.) are auto-discovered
    # from infra/*/meta.nix; see infraVMConfigs above.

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
