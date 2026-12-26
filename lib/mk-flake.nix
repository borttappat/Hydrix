# Hydrix Flake Wiring Helper (`hydrix.lib.mkFlake`)
#
# Encapsulates all standard Hydrix discovery and configuration wiring so a user's
# hydrix-config/flake.nix stays small (~80-120 lines of pure inputs, module lists,
# and optional local hooks) and automatically receives new framework wiring on
# `nix flake update hydrix`.
{
  inputs,
  hydrixLib,
}: rawArgs: let
  callerInputs = rawArgs.inputs;
  # The config's directories (machines/, profiles/, infra/, tasks/, ...); each one is optional.
  # Without root (a flake that only passes hosts) none are read: every lookup below goes
  # through pathExists, and this path never exists. (The caller's self can't be the default:
  # it is built from these outputs.)
  root = rawArgs.root or (./. + "/no-config-root");
  hydrix = callerInputs.hydrix;
  nixpkgs = callerInputs.nixpkgs or inputs.nixpkgs;
  nixpkgsUnstable = callerInputs.nixpkgs-unstable or inputs.nixpkgs-unstable;
  inherit (nixpkgs) lib;

  system = rawArgs.system or "x86_64-linux";
  # Defaults to the first host's hydrix.username
  hostUsername = rawArgs.hostUsername or (builtins.head (builtins.attrValues machineConfigs)).config.hydrix.username;
  sharedModules = rawArgs.sharedModules or [];
  hostModules = rawArgs.hostModules or [];
  standaloneNetworks = rawArgs.standaloneNetworks or [];
  extraSpecialArgs = rawArgs.extraSpecialArgs or {};
  userExtraInputs = rawArgs.extraInputs or {};
  routerNameFor = rawArgs.routerNameFor or (machineName: _mc: "microvm-router-${machineName}");
  extraRouterConfigs = rawArgs.extraRouterConfigs or (_ctx: []);
  threadRouterPersistence = rawArgs.threadRouterPersistence or true;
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

  # Layers (layers/<name>.nix, each optional): settings for a group of systems.
  #   base    every system: host, profile and task VMs, infra VMs, routers, builders, break-glass
  #   common  host and profile/task VMs
  #   hosts   every machine
  #   guests  every profile and task VM
  layer = n: let
    p = root + "/layers/${n}.nix";
  in
    lib.optional (builtins.pathExists p) p;
  # Configs from before layers/ have modules/common.nix, which reaches the routers, builders
  # and break-glass as base does.
  infraBase = layer "base" ++ lib.optional (builtins.pathExists commonModule) commonModule;

  # Forked components (`hydrix fork <name>`): local/<name>/ replaces Hydrix's copy, by the
  # directory's existence (an option cannot choose an import). Other names under local/ are
  # the config's own; a .bak copy (unfork, restore) is ignored.
  components = import ./components.nix;
  localDir = root + "/local";
  localComponents =
    lib.mapAttrsToList (name: c:
      c.use or (dir: {
        disabledModules = [c.path];
        imports = [dir];
      }) (localDir + "/${name}"))
    (lib.filterAttrs (name: c:
      builtins.pathExists (localDir + "/${name}")
      && (c ? use || builtins.pathExists (localDir + "/${name}/default.nix")))
    components);

  # Apps' config files forked with `hydrix fork <app>` (local/files/<app>/<path>), for the host and the
  # profile/task VMs (theming/programs/config-files.nix).
  localFiles = lib.optional (builtins.pathExists (localDir + "/files")) {
    hydrix.configFiles.localDir = localDir + "/files";
  };

  # Its own store path: a path inside root would make every system that reads a colorscheme
  # (each profile VM) depend on the whole config source, so any edit rebuilt them all.
  userColorschemesDir =
    if builtins.pathExists colorschemesDir
    then
      builtins.path {
        path = colorschemesDir;
        name = "hydrix-user-colorschemes";
      }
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

  profileMetaByName = builtins.listToAttrs (map (m: lib.nameValuePair m._profileName m) discoveredMetas);

  # Task slots, expanded by Hydrix from tasks/default.nix (an old tasks/slots.nix is unused).
  hasTasks = builtins.pathExists (tasksDir + "/default.nix");
  taskCfg =
    if hasTasks
    then import tasksDir
    else {
      profile = "pentest";
      secrets = [];
    };
  taskBaseMeta =
    profileMetaByName.${taskCfg.profile}
    or (throw "tasks/default.nix: profile \"${taskCfg.profile}\" has no profiles/${taskCfg.profile}/meta.nix");
  discoveredTasks =
    if hasTasks
    then
      import ./task-slots.nix {
        cfg = taskCfg;
        base = taskBaseMeta;
      }
    else [];

  # Infra VMs: Hydrix's built-in ones (vm/microvm/infra/builtin.nix: the core set always, an
  # optional one when some machine sets hydrix.infra.<name>.enable), plus custom ones the
  # hydrix-config declares with infra/<name>/meta.nix. infra/<name>/default.nix is added to a
  # VM's modules after Hydrix's own; infra/<name>/meta.nix is merged over a built-in meta.
  userInfraNames =
    if builtins.pathExists infraDir
    then builtins.attrNames (lib.filterAttrs (_: t: t == "directory") (builtins.readDir infraDir))
    else [];
  userInfraMeta = n: let
    p = infraDir + "/${n}/meta.nix";
  in
    if builtins.pathExists p
    then import p
    else null;
  userInfraModule = n: lib.optional (builtins.pathExists (infraDir + "/${n}/default.nix")) (infraDir + "/${n}/default.nix");

  builtinInfra = import ../vm/microvm/infra/builtin.nix {
    inherit lib;
    profiles = profileMetaByName;
    profilesDir =
      if builtins.pathExists userProfiles
      then userProfiles
      else null;
    taskSlots = discoveredTasks;
    present = infraPresent;
    reposModule =
      if builtins.pathExists (root + "/modules/repos.nix")
      then root + "/modules/repos.nix"
      else null;
    # Repos declared anywhere else (layers/hosts.nix): what the machines evaluate, so the git
    # VM, which is not built per machine, shares the same entries.
    repos = lib.foldl' (a: b: a // b) {} (map (host: (mkMachine host (_: [])).config.hydrix.repos.entries) hosts);
  };
  isOptionalInfra = n: builtins.elem n builtinInfra.optional;
  # An old hydrix-config that still declares a built-in VM itself (infra/<name>/meta.nix):
  # built exactly as before from its own files, with a warning (see the end of this file).
  legacyInfra = n: builtinInfra.meta ? ${n} && userInfraMeta n != null;
  legacyInfraNames = builtins.filter legacyInfra userInfraNames;
  infraPresent = n:
    builtins.elem n builtinInfra.core
    || legacyInfra n
    || (isOptionalInfra n && lib.any (sw: sw.${n}.enable) (builtins.attrValues machineSwitches));

  infraVm = n: meta: {
    kind = "infra";
    key = n;
    net = n;
    vmName = "microvm-${n}";
    inherit meta;
    modules = lib.optional (builtinInfra.module ? ${n} && !(legacyInfra n)) builtinInfra.module.${n} ++ userInfraModule n;
  };
  infraVms = lib.sort (a: b: a.key < b.key) (
    map (n: infraVm n (builtinInfra.meta.${n} // (lib.optionalAttrs (userInfraMeta n != null) (userInfraMeta n))))
    (builtins.filter infraPresent (builtinInfra.core ++ builtinInfra.optional))
    ++ map (n: infraVm n (userInfraMeta n))
    (builtins.filter (n: !(builtinInfra.meta ? ${n}) && userInfraMeta n != null) userInfraNames)
  );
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
    ++ infraVms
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
      packageSource = m.packageSource or false;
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

  # ── Machines (machines/<serial>.nix, and hosts.<name> from flake.nix) ──────
  machineFiles = let
    allNixFiles =
      if builtins.pathExists machinesDir
      then
        builtins.filter (name: builtins.match ".*\\.nix" name != null)
        (builtins.attrNames (builtins.readDir machinesDir))
      else [];
  in
    builtins.filter (
      name:
        builtins.match ".*-hardware\\.nix" name
        == null
        && builtins.match ".*-grub-entries\\.nix" name == null
        && name != "installer.nix"
    )
    allNixFiles;

  # Every host: name, its own modules, and the hardware file break-glass recovery boots with.
  # hosts.<name> = { modules = [...]; hardware = ./hardware-configuration.nix; } brings in an
  # existing system (its configuration.nix, or the module list of its own flake) without
  # the machines/ layout.
  hostArgs = rawArgs.hosts or {};
  machineHosts =
    map (file: let
      name = builtins.replaceStrings [".nix"] [""] file;
      hw = machinesDir + "/${name}-hardware.nix";
    in {
      inherit name;
      modules = [(machinesDir + "/${file}")];
      hardware =
        if builtins.pathExists hw
        then hw
        else null;
    })
    machineFiles;
  argHosts =
    lib.mapAttrsToList (name: h: let
      hardware = h.hardware or null;
    in {
      inherit name hardware;
      modules = lib.optional (hardware != null) hardware ++ h.modules or [];
    })
    hostArgs;
  duplicateHosts = builtins.filter (h: hostArgs ? ${h.name}) machineHosts;
  hosts =
    if duplicateHosts != []
    then throw "hydrix.lib.mkFlake: ${lib.concatMapStringsSep ", " (h: h.name) duplicateHosts} is both machines/<name>.nix and hosts.<name>; keep one."
    else machineHosts ++ argHosts;

  # A machine's system; registryModules carry what mkFlake derives from the VM list.
  mkMachine = host: registryModules: let
    machineName = host.name;
  in
    hydrixLib.mkHost {
      inherit system nixpkgs nixpkgsUnstable userColorschemesDir;
      specialArgs =
        extraSpecialArgs
        // {
          inherit (callerInputs) self hydrix;
          inherit machineName;
        };
      extraInputs = hostExtraInputs;
      modules =
        # hostUsername names the host's user too; a machine's own hydrix.username still wins.
        lib.optional (rawArgs ? hostUsername) {hydrix.username = lib.mkOverride 1100 rawArgs.hostUsername;}
        ++ host.modules
        ++ layer "base"
        ++ layer "common"
        ++ localFiles
        ++ layer "hosts"
        ++ localComponents
        ++ sharedModules
        ++ hostModules
        ++ registryModules machineName;
    };

  # Which optional infra VMs a machine turns on, read from the machine without the registry
  # module: the VM list depends on these switches, so they must not depend on the list.
  machineSwitches = builtins.listToAttrs (map (host: {
      inherit (host) name;
      value = (mkMachine host (_: [])).config.hydrix.infra;
    })
    hosts);

  machineConfigs = builtins.listToAttrs (map (host: {
      inherit (host) name;
      value = mkMachine host (machineName: [
        ({config, ...}: let
          routerVmName = routerNameFor machineName config;
          # Optional built-in infra VMs only where this machine turns them on
          vms' = builtins.filter (v: !(v.kind == "infra" && isOptionalInfra v.key) || config.hydrix.infra.${v.key}.enable || legacyInfra v.key) vms;
          registry = builtins.listToAttrs (map (v: {
            name = v.key;
            value = registryEntry machineName v;
          }) (builtins.filter (v: v.meta ? vsockCid) vms'));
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
            vms');
          hydrix.microvmHost.vms = builtins.listToAttrs (map (v: {
            name = nameOn machineName v;
            value.secrets = lib.mkDefault (taskCfg.secrets or []);
          }) (ofKind "task"));
          hydrix.microvmHost.vmClasses = builtins.listToAttrs (map (v: {
            name = nameOn machineName v;
            value = v.kind;
          }) (builtins.filter (v: !(isBuiltin v)) vms'));
          hydrix.microvmHost.vmNames.router = routerVmName;
          hydrix.microvmHost.vmNames.routerStable = "microvm-router-stable-${machineName}";
        })
      ]);
    })
    hosts);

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
  # A VM on a tier sees its view of the tier store, any other one its view of the host store
  # (vm/microvm/store.nix): no VM shares the whole host store except the host builder.
  storeView = name: tier:
    if tier != null
    then tierView name
    else {hydrix.microvm.hostStoreView = name;};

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
        inherit system nixpkgsUnstable userProfiles hostConfig userColorschemesDir;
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
            {hydrix.package.source.enable = m.packageSource or false;}
          ]
          # meta.nix: identity as set there (the host reads the same values from the
          # registry, so the VM must agree), resources as defaults the profile may change. A
          # task slot has its own identity and its base profile's resources.
          ++ [
            {
              hydrix.microvm =
                builtins.intersectAttrs {
                  vsockCid = null;
                  bridge = null;
                  tapId = null;
                }
                m
                // lib.mapAttrs (_: lib.mkDefault) (builtins.intersectAttrs {
                    mem = null;
                    vcpu = null;
                    memLowFloorMb = null;
                    memFloorMb = null;
                    cpuLowFloorPct = null;
                    cpuFloorPct = null;
                  } (
                    if isTask
                    then taskBaseMeta
                    else m
                  ))
                // lib.optionalAttrs (m ? notifyForward) {notifyForward.enable = m.notifyForward;};
              hydrix.networking = lib.optionalAttrs (m ? subnet) {vmSubnet = m.subnet;};
            }
          ]
          ++ lib.optionals isTask [
            (taskCfg.module or {})
            (taskCfg.overrides.${m.name} or {})
          ]
          ++ [(storeView name tier)]
          ++ lib.optional (tierKernels.enable or false) tierKernels.profile
          ++ map (k: overrides.${k}) (builtins.filter (k: overrides ? ${k}) (lib.optional isTask "tasks" ++ [v.key]))
          ++ layer "base"
          ++ layer "common"
          ++ localFiles
          ++ layer "guests"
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
      inherit system nixpkgs nixpkgsUnstable;
      name = v.key;
      modules =
        [
          {hydrix.username = hostUsername;}
        ]
        ++ layer "base"
        ++ v.modules
        ++ [
          {
            hydrix.microvm.usbPassthrough = {
              enable = v.meta.usbPassthrough or false;
              devices = v.meta.usbDevices or [];
            };
          }
        ]
        ++ lib.optional (v.meta.filesAgent or false) {hydrix.files.agent.enable = lib.mkDefault true;}
        ++ [(storeView v.vmName (v.meta.storeTier or null))];
    };
  }) (builtins.filter (v: !(isBuiltin v)) (ofKind "infra")));

  # ── Router VMs (per machine) ──────────────────────────────────────────────
  routerConfig = machineName: mk: name: roleModules: let
    mc = machineConfigs.${machineName}.config;
  in {
    inherit name;
    value = mk {
      inherit system nixpkgs nixpkgsUnstable extraNetworks;
      hostname = name;
      wifiPciAddress = mc.hydrix.hardware.vfio.wifiPciAddress;
      profileNetworks = allProfileNetworks;
      modules =
        [{hydrix.router.microvm.infraLans = infraLans;}]
        ++ infraBase
        ++ roleModules mc;
    };
  };

  allowedAccess = mc: {
    hydrix.router.microvm.firewall.allowedAccessTo = mc.hydrix.router.microvm.firewall.allowedAccessTo;
  };

  routerMeta = (lib.findFirst (v: v.key == "router") {meta = {};} (ofKind "infra")).meta;
  routerTier = name: [(storeView name (routerMeta.storeTier or null))];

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
        lib.optional (builtins.pathExists routerStableDefault) routerStableDefault
        ++ [(storeView "microvm-router-stable-${machineName}" null)]))
    ]
    ++ extraRouterConfigs {
      inherit machineName routerConfig tierView routerTier allowedAccess;
      machineConfig = mc;
      mkMicrovmRouter = hydrixLib.mkMicrovmRouter;
    })
  machineNames);

  # ── Standalone break-glass recovery systems (per machine) ────────────────
  breakglassModule = root + "/modules/breakglass.nix";
  breakglassConfigs = builtins.listToAttrs (map (host: let
      machineName = host.name;
    in {
      name = "breakglass-${machineName}";
      value = hydrixLib.mkBreakglass {
        inherit system nixpkgs nixpkgsUnstable;
        specialArgs =
          extraSpecialArgs
          // {
            inherit (callerInputs) self hydrix;
            inherit machineName;
          };
        extraInputs = hostExtraInputs;
        modules =
          [{hydrix.username = hostUsername;}]
          ++ lib.optional (host.hardware != null) host.hardware
          ++ infraBase
          ++ lib.optional (builtins.pathExists breakglassModule) breakglassModule;
      };
    })
    hosts);

  # ── Hostroute gateway VM (rootless host <-> router middle layer) ─────────
  hostrouteConfigs = builtins.listToAttrs (map (v: {
    name = v.vmName;
    value = hydrixLib.mkMicrovmHostroute {
      inherit system nixpkgs nixpkgsUnstable;
      name = v.vmName;
      cid = v.meta.vsockCid;
      modules = layer "base" ++ v.modules;
    };
  }) (builtins.filter (v: v.key == "hostroute") (ofKind "infra")));

  # ── Builder VMs (host builder + tier builders) ────────────────────────────
  builderConfigs = builtins.listToAttrs (map (v: {
    name = v.vmName;
    value = hydrixLib.mkMicrovmBuilder ({
        inherit system nixpkgs nixpkgsUnstable hostUsername;
        modules = infraBase ++ v.modules;
      }
      // lib.optionalAttrs (v.meta ? buildsTier) {
        name = v.vmName;
        cid = v.meta.vsockCid;
        inherit (v.meta) tapId tapMac;
        storeTier = v.meta.buildsTier;
      });
  }) (builtins.filter (v: v.key == "builder" || v.meta ? buildsTier) (ofKind "infra")));

  baseOutputs = {
    nixosConfigurations = machineConfigs // breakglassConfigs // vmConfigs // infraVMConfigs // routerConfigs // hostrouteConfigs // builderConfigs;
  };

  # Warn if the config declares its own nixpkgs/nixpkgs-unstable/home-manager without pointing
  # Hydrix at it: without follows, Hydrix (and home-manager) keeps its own copy alongside it.
  unfollowedInputs =
    lib.optional (callerInputs ? nixpkgs && (callerInputs.nixpkgs.outPath or null) != (inputs.nixpkgs.outPath or null)) "nixpkgs"
    ++ lib.optional (callerInputs ? nixpkgs-unstable && (callerInputs.nixpkgs-unstable.outPath or null) != (inputs.nixpkgs-unstable.outPath or null)) "nixpkgs-unstable"
    ++ lib.optional (callerInputs ? home-manager && (callerInputs.home-manager.outPath or null) != (inputs.home-manager.outPath or null)) "home-manager";
  unfollowedHint = lib.concatMapStringsSep ", " (n: "hydrix.inputs.${n}.follows = \"${n}\"") unfollowedInputs;

  # libvirtImages/vmImages built predefined base-*/vm-* disk images; removed. libvirt itself
  # stays (hydrix.libvirt.enable: libvirtd, virt-manager, hydrix libvirt windows, hydrix libvirt tune).
  removedArgs = builtins.filter (a: rawArgs ? ${a}) ["libvirtImages" "vmImages"];
in
  lib.warnIf (unfollowedInputs != [])
  "hydrix.lib.mkFlake: flake.nix declares ${lib.concatStringsSep ", " unfollowedInputs} without following it in Hydrix; add ${unfollowedHint} so Hydrix and home-manager share your pin."
  (lib.warnIf (removedArgs != [])
    "hydrix.lib.mkFlake: ${lib.concatStringsSep " and " removedArgs} no longer exist (predefined libvirt images were removed) and are ignored; delete them from flake.nix."
    (lib.warnIf (legacyInfraNames != [])
      "hydrix.lib.mkFlake: Hydrix now ships the infra VMs ${lib.concatStringsSep ", " legacyInfraNames}; they are still built from your infra/<name>/ files. To move over: set hydrix.infra.<name>.enable = true for the optional ones (files, gitsync, hostsync, usb-sandbox, vault), delete infra/<name>/meta.nix, and keep in infra/<name>/default.nix only your own settings (see the Hydrix template)."
      (lib.recursiveUpdate baseOutputs extraOutputs)))
