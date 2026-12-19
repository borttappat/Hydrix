# Hydrix Flake Wiring Helper (`hydrix.lib.mkFlake`)
#
# Encapsulates all standard Hydrix discovery and configuration wiring so a user's
# hydrix-config/flake.nix stays small (~80-120 lines of pure inputs, module lists,
# and optional local hooks) and automatically receives new framework wiring on
# `nix flake update hydrix`.
{
  inputs,
  hydrixLib,
}: {root, ...} @ rawArgs: let
  callerInputs = rawArgs.inputs;
  hydrix = callerInputs.hydrix;
  nixpkgs = callerInputs.nixpkgs;
  inherit (nixpkgs) lib;

  system = rawArgs.system or "x86_64-linux";
  hostUsername = rawArgs.hostUsername;
  sharedModules = rawArgs.sharedModules or [];
  hostModules = rawArgs.hostModules or [];
  standaloneNetworks = rawArgs.standaloneNetworks or [];
  extraSpecialArgs = rawArgs.extraSpecialArgs or {};
  userExtraInputs = rawArgs.extraInputs or {};
  routerNameFor = rawArgs.routerNameFor or (machineName: _mc: "microvm-router-${machineName}");
  extraRouterConfigs = rawArgs.extraRouterConfigs or (_ctx: []);
  threadRouterPersistence = rawArgs.threadRouterPersistence or true;
  libvirtImages = rawArgs.libvirtImages or false;
  vmImages = rawArgs.vmImages or false;
  extraOutputs = rawArgs.extraOutputs or {};

  # Standard optional inputs pulled automatically from callerInputs when declared
  autoHostInputs = lib.filterAttrs (n: _: callerInputs ? ${n}) {
    disko = null;
    sops-nix = null;
    nix-index-database = null;
    stylix = null;
  };
  autoVmInputs = lib.filterAttrs (n: _: callerInputs ? ${n}) {
    nix-index-database = null;
    hydrix = null;
    stylix = null;
  };
  pickInputs = names: builtins.mapAttrs (n: _: callerInputs.${n}) names;
  hostExtraInputs = pickInputs autoHostInputs // userExtraInputs;
  vmExtraInputs = pickInputs autoVmInputs // userExtraInputs;

  userProfiles = root + "/profiles";
  machinesDir = root + "/machines";
  infraDir = root + "/infra";
  tasksDir = root + "/tasks";
  colorschemesDir = root + "/colorschemes";
  tierKernelsPath = root + "/modules/tier-kernels.nix";
  mullvadPath = root + "/vpn/mullvad.nix";
  commonModule = root + "/modules/common.nix";

  userColorschemesDir =
    if builtins.pathExists colorschemesDir
    then colorschemesDir
    else null;

  # Profiles the framework's router already defines built-in bridges for;
  # every other profile gets its own bridge/subnet via extraNetworks.
  frameworkProfiles = ["browsing" "pentest" "dev" "comms" "lurking"];

  # ── VM discovery (profiles/, infra/, tasks/) ───────────────────────────────
  discoveredMetas =
    if !builtins.pathExists userProfiles
    then []
    else let
      profileNames = builtins.attrNames (builtins.readDir userProfiles);
      hasMeta = p: builtins.pathExists (userProfiles + "/${p}/meta.nix");
    in
      map (p: import (userProfiles + "/${p}/meta.nix") // {_profileName = p;})
      (builtins.filter hasMeta profileNames);

  discoveredInfra =
    if !builtins.pathExists infraDir
    then []
    else let
      infraNames = builtins.attrNames (builtins.readDir infraDir);
      hasMeta = n: builtins.pathExists (infraDir + "/${n}/meta.nix");
    in
      map (n: import (infraDir + "/${n}/meta.nix") // {_infraName = n;})
      (builtins.filter hasMeta infraNames);

  hasTasks = builtins.pathExists (tasksDir + "/default.nix") && builtins.pathExists (tasksDir + "/slots.nix");
  taskCfg =
    if hasTasks
    then import tasksDir
    else {
      profile = "pentest";
      secrets = [];
    };
  discoveredTasks =
    if hasTasks
    then import (tasksDir + "/slots.nix")
    else [];
  taskVmName = m: "microvm-${taskCfg.profile}-${m.name}";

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
      vmName = taskVmName m;
      meta = m;
    })
    discoveredTasks;

  ofKind = kind: builtins.filter (v: v.kind == kind) vms;
  isBuiltin = v: v.meta.builtinVm or false;
  nameOn = machineName: v:
    if v.kind == "infra"
    then v.vmName
    else "${v.vmName}-${machineName}";

  # ── Networks & VM Registry ────────────────────────────────────────────────
  network = v: {
    name = v.net;
    inherit (v.meta) subnet routerTap;
  };

  allProfileNetworks = map network (ofKind "profile");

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

  infraLans =
    map (v: {
      tap = v.meta.routerTap;
      inherit (v.meta) subnet;
    })
    (builtins.filter (v: v.meta ? routerTap && isBuiltin v) (ofKind "infra"));

  infraTapBridges =
    builtins.foldl' (acc: v: acc // v.meta.tapBridges)
    {} (builtins.filter (v: v.meta ? tapBridges) (ofKind "infra"));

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

  # ── Machines (machines/<serial>.nix) ──────────────────────────────────────
  machineConfigs = let
    allNixFiles =
      if builtins.pathExists machinesDir
      then
        builtins.filter (name: builtins.match ".*\\.nix" name != null)
        (builtins.attrNames (builtins.readDir machinesDir))
      else [];
    machineFiles =
      builtins.filter (
        name:
          builtins.match ".*-hardware\\.nix" name
          == null
          && builtins.match ".*-grub-entries\\.nix" name == null
          && name != "installer.nix"
      )
      allNixFiles;
  in
    builtins.listToAttrs (map (file: let
        machineName = builtins.replaceStrings [".nix"] [""] file;
      in {
        name = machineName;
        value = hydrixLib.mkHost {
          inherit system userColorschemesDir;
          specialArgs =
            extraSpecialArgs
            // {
              inherit (callerInputs) self hydrix;
              inherit machineName;
            };
          extraInputs = hostExtraInputs;
          modules =
            [(machinesDir + "/${file}")]
            ++ sharedModules
            ++ hostModules
            ++ [
              ({config, ...}: let
                routerVmName = routerNameFor machineName config;
                registry = builtins.listToAttrs (map (v: {
                  name = v.key;
                  value = registryEntry machineName v;
                }) (builtins.filter (v: v.meta ? vsockCid) vms));
              in {
                hydrix.vmThemeSync.enable = lib.mkDefault true;
                hydrix.networking.vmRegistry =
                  registry
                  // lib.optionalAttrs (registry ? router) {
                    router = registry.router // {vmName = routerVmName;};
                  }
                  // lib.optionalAttrs (registry ? router-stable) {
                    router-stable = registry.router-stable // {vmName = "microvm-router-stable-${machineName}";};
                  };
                hydrix.networking.profileNetworks = allProfileNetworks;
                hydrix.networking.extraNetworks = extraNetworks;
                hydrix.networking.infraTapBridges = infraTapBridges;
                hydrix.microvmHost.knownVms = map (nameOn machineName) (builtins.filter (
                    v: v.kind != "infra" || !(isBuiltin v) || v.meta ? buildsTier
                  )
                  vms);
                hydrix.microvmHost.vms = builtins.listToAttrs (map (v: {
                  name = nameOn machineName v;
                  value.secrets = lib.mkDefault (taskCfg.secrets or []);
                }) (ofKind "task"));
                hydrix.microvmHost.vmClasses = builtins.listToAttrs (map (v: {
                  name = nameOn machineName v;
                  value = v.kind;
                }) (builtins.filter (v: !(isBuiltin v)) vms));
                hydrix.microvmHost.vmNames.router = routerVmName;
                hydrix.microvmHost.vmNames.routerStable = "microvm-router-stable-${machineName}";
              })
            ];
        };
      })
      machineFiles);

  machineNames = builtins.attrNames machineConfigs;

  hostColorscheme = let
    configs = builtins.attrValues machineConfigs;
  in
    if configs == []
    then "hydrix"
    else (builtins.head configs).config.hydrix.colorscheme;

  hostConfig = {...}: {
    imports = sharedModules;
    hydrix.username = hostUsername;
    hydrix.vmColors.enable = lib.mkDefault true;
    hydrix.vmColors.hostColorscheme = lib.mkDefault hostColorscheme;
  };

  tierView = name: {
    hydrix.microvm.storeSource = "/var/lib/hydrix/stores/views/${name}/nix/store";
  };

  tierKernels =
    if builtins.pathExists tierKernelsPath
    then import tierKernelsPath
    else {enable = false;};

  # ── Profile & task MicroVMs (per machine) ─────────────────────────────────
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
      value = hydrixLib.mkMicroVM {
        inherit system userProfiles hostConfig userColorschemesDir;
        profile =
          if isTask
          then taskCfg.profile
          else v.key;
        hostname = name;
        nixpkgs =
          if tier != null
          then callerInputs."nixpkgs-${tier}" or nixpkgs
          else nixpkgs;
        extraInputs = vmExtraInputs;
        modules =
          [
            {hydrix.vmThemeSync.enable = lib.mkDefault true;}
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
          ++ lib.optional (tierKernels.enable or false) tierKernels.profile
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
      };
    }) (builtins.filter (v: v.kind != "infra") vms))
  machineNames);

  # ── Non-builtin infra VMs ─────────────────────────────────────────────────
  infraVMConfigs = builtins.listToAttrs (map (v: {
    name = v.vmName;
    value = hydrixLib.mkInfraVm {
      inherit system;
      name = v.key;
      modules =
        [
          {hydrix.username = hostUsername;}
          (infraDir + "/${v.key}/default.nix")
          {
            hydrix.microvm.usbPassthrough = {
              enable = v.meta.usbPassthrough or false;
              devices = v.meta.usbDevices or [];
            };
          }
        ]
        ++ lib.optional (v.meta.filesAgent or false) {hydrix.files.agent.enable = lib.mkDefault true;}
        ++ lib.optional (v.meta ? storeTier) (tierView v.vmName);
    };
  }) (builtins.filter (v: !(isBuiltin v)) (ofKind "infra")));

  # ── Router VMs (per machine) ──────────────────────────────────────────────
  routerConfig = machineName: mk: name: roleModules: let
    mc = machineConfigs.${machineName}.config;
  in {
    inherit name;
    value = mk {
      inherit system extraNetworks;
      hostname = name;
      wifiPciAddress = mc.hydrix.hardware.vfio.wifiPciAddress;
      profileNetworks = allProfileNetworks;
      modules =
        [{hydrix.router.microvm.infraLans = infraLans;}]
        ++ lib.optional (builtins.pathExists commonModule) commonModule
        ++ roleModules mc;
    };
  };

  allowedAccess = mc: {
    hydrix.router.microvm.firewall.allowedAccessTo = mc.hydrix.router.microvm.firewall.allowedAccessTo;
  };

  routerMetaPath = infraDir + "/router/meta.nix";
  routerTier = name:
    lib.optional (builtins.pathExists routerMetaPath && (import routerMetaPath) ? storeTier) (tierView name);

  routerConfigs = builtins.listToAttrs (builtins.concatMap (machineName: let
    mc = machineConfigs.${machineName}.config;
    router = "microvm-router-${machineName}";
    routerDefault = infraDir + "/router/default.nix";
    routerStableDefault = infraDir + "/router-stable/default.nix";
  in
    [
      (routerConfig machineName hydrixLib.mkMicrovmRouter router (mc':
        ["${hydrix}/vm/microvm/infra/router-lan-control.nix"]
        ++ lib.optional (builtins.pathExists routerDefault) routerDefault
        ++ lib.optional (builtins.pathExists mullvadPath) {hydrix.router.vpn.mullvad = import mullvadPath;}
        ++ lib.optional threadRouterPersistence {hydrix.router.persistence = mc'.hydrix.router.persistence;}
        ++ [(allowedAccess mc')]
        ++ routerTier router))
      (routerConfig machineName hydrixLib.mkMicrovmRouterStable "microvm-router-stable-${machineName}" (_:
          lib.optional (builtins.pathExists routerStableDefault) routerStableDefault))
    ]
    ++ extraRouterConfigs {
      inherit machineName routerConfig tierView routerTier allowedAccess;
      machineConfig = mc;
      mkMicrovmRouter = hydrixLib.mkMicrovmRouter;
    })
  machineNames);

  # ── Standalone break-glass recovery systems (per machine) ────────────────
  breakglassModule = root + "/modules/breakglass.nix";
  breakglassConfigs = builtins.listToAttrs (map (machineName: let
    hwFile = machinesDir + "/${machineName}-hardware.nix";
  in {
    name = "breakglass-${machineName}";
    value = hydrixLib.mkBreakglass {
      inherit system;
      specialArgs =
        extraSpecialArgs
        // {
          inherit (callerInputs) self hydrix;
          inherit machineName;
        };
      extraInputs = hostExtraInputs;
      modules =
        [{hydrix.username = hostUsername;}]
        ++ lib.optional (builtins.pathExists hwFile) hwFile
        ++ lib.optional (builtins.pathExists commonModule) commonModule
        ++ lib.optional (builtins.pathExists breakglassModule) breakglassModule;
    };
  })
  machineNames);

  # ── Hostroute gateway VM (rootless host <-> router middle layer) ─────────
  hostrouteConfigs = builtins.listToAttrs (map (v: {
    name = v.vmName;
    value = hydrixLib.mkMicrovmHostroute {
      inherit system;
      name = v.vmName;
      cid = v.meta.vsockCid;
      modules = [(infraDir + "/${v.key}/default.nix")];
    };
  }) (builtins.filter (v: v.key == "hostroute") (ofKind "infra")));

  # ── Builder VMs (host builder + tier builders) ────────────────────────────
  builderConfigs = builtins.listToAttrs (map (v: {
    name = v.vmName;
    value = hydrixLib.mkMicrovmBuilder ({
        inherit system hostUsername;
        modules =
          lib.optional (builtins.pathExists commonModule) commonModule
          ++ [(infraDir + "/${v.key}/default.nix")];
      }
      // lib.optionalAttrs (v.meta ? buildsTier) {
        name = v.vmName;
        cid = v.meta.vsockCid;
        inherit (v.meta) tapId tapMac;
        storeTier = v.meta.buildsTier;
      });
  }) (builtins.filter (v: v.key == "builder" || v.meta ? buildsTier) (ofKind "infra")));

  # ── Optional libvirt/VM disk image packages ───────────────────────────────
  defaultImageProfiles = ["browsing" "pentest" "dev" "comms"];
  libvirtProfileList =
    if builtins.isList libvirtImages
    then libvirtImages
    else if libvirtImages == true
    then defaultImageProfiles
    else [];
  vmProfileList =
    if builtins.isList vmImages
    then vmImages
    else if vmImages == true
    then defaultImageProfiles
    else [];

  mkLibvirtImage = profile:
    (hydrixLib.mkVM {
      inherit system profile userProfiles hostConfig userColorschemesDir;
      extraInputs = vmExtraInputs;
      modules = [{hydrix.vm.desktopEnvironment = "xfce";}];
    }).config.system.build.image;

  mkVMImage = profile:
    (hydrixLib.mkVM {
      inherit system profile userProfiles hostConfig userColorschemesDir;
      extraInputs = vmExtraInputs;
      modules = [{hydrix.graphical.enable = true;}];
    }).config.system.build.image;

  generatedPackages = builtins.listToAttrs (
    map (p: {
      name = "base-${p}";
      value = mkLibvirtImage p;
    })
    libvirtProfileList
    ++ map (p: {
      name = "vm-${p}";
      value = mkVMImage p;
    })
    vmProfileList
  );

  baseOutputs =
    {
      nixosConfigurations = machineConfigs // breakglassConfigs // vmConfigs // infraVMConfigs // routerConfigs // hostrouteConfigs // builderConfigs;
    }
    // lib.optionalAttrs (generatedPackages != {}) {
      packages.${system} = generatedPackages;
    };
in
  lib.recursiveUpdate baseOutputs extraOutputs
