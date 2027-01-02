# MicroVM Host Module - Integrates microvm.nix with Hydrix host
#
# This module:
# - Imports the microvm host module (manages virtiofsd, TAP interfaces)
# - Configures TAP interface bridge attachment via systemd-networkd
# - Declares microVMs for autostart
# - Special handling for router microVM (multiple TAP interfaces)
#
# Usage:
#   1. Enable in your machine config: hydrix.microvmHost.enable = true;
#   2. Rebuild host: rebuild
#   3. Build microVM: shard -b surf
#   4. Start microVM: shard -s surf
#   5. Or enable autostart: hydrix.microvmHost.vms."microvm-surf".autostart = true;
#
# Coupled vs decoupled VMs:
#   Only "coupled" VMs are placed in config.microvm.vms, which builds the VM's
#   runner as part of the host's system.build.toplevel and relinks
#   /var/lib/microvms/<name>/current to it on every activation. Every VM is
#   decoupled by default: `rebuild` builds the host only, VMs are built with
#   `shard -b` (or `rebuild -a` for infra VMs) and autostarted through
#   hydrix-microvm-autostart-<name>. Couple every profile/task VM with
#   hydrix.microvmHost.coupleProfiles = true, or a single VM with
#   hydrix.microvmHost.vms.<name>.coupled = true (always wins). See
#   vmClass/isCoupled below.
#
{
  config,
  lib,
  pkgs,
  self,
  ...
} @ args: let
  machineName = args.machineName or "";
  cfg = config.hydrix.microvmHost;
  secretsCfg = config.hydrix.secrets;
  username = config.hydrix.username;

  # Per-machine router VM names (set in flake.nix so each machine gets its own
  # router nixosConfiguration with the correct wifiPciAddress baked in).
  routerVmName = cfg.vmNames.router;
  stableRouterVmName = cfg.vmNames.routerStable;

  # VMs that get the GitHub key automatically (hydrix.secrets.github.vms, the git VM by
  # default); host/repos.nix rejects "github" listed by hand.
  githubVms = lib.optionals (secretsCfg.githubSecretsFile != null) secretsCfg.github.vms;
  # VMs that get the vault key file automatically (hydrix.secrets.vault.vms, the vault VM).
  vaultKeyVms = lib.optionals (secretsCfg.vaultKeyFile != null) secretsCfg.vault.vms;

  # Merge: knownVms auto-enabled with defaults; explicit cfg.vms entries override.
  allVms =
    lib.mapAttrs (name: v:
      v
      // {
        # "mullvad" is the old name of the exit-node pool secret.
        secrets = lib.unique (map (s:
            if s == "mullvad"
            then "exit-nodes"
            else s) (v.secrets or [])
          ++ lib.optional (builtins.elem name githubVms) "github"
          ++ lib.optional (builtins.elem name vaultKeyVms) "vault");
      })
    ((lib.genAttrs cfg.knownVms (_: {
        enable = true;
        autostart = false;
        secrets = [];
      }))
      // cfg.vms);

  enabledVMs = lib.filterAttrs (_: v: v.enable) allVms;

  # Store tiers named in the registry (storeTier/buildsTier), see hydrix.supply.storeTier.
  storeTiers =
    lib.unique (lib.concatMap (v: lib.filter (t: t != null) [(v.storeTier or null) (v.buildsTier or null)])
      (lib.attrValues config.hydrix.networking.vmRegistry));

  # Coupled vs decoupled split (see header comment). Names absent from
  # vmClasses (router/router-stable/supply, wired outside knownVms) count
  # as "infra".
  vmClass = name: cfg.vmClasses.${name} or "infra";
  isCoupled = name: vmCfg:
  # allVms merges plain-attrset knownVms defaults with cfg.vms submodule
  # instances via `//`; names not explicitly declared in cfg.vms fall
  # through to the plain attrset and never gained a `coupled` key, hence
  # the `or null` rather than assuming the field is always present.
    if (vmCfg.coupled or null) != null
    then vmCfg.coupled
    else builtins.elem (vmClass name) ["profile" "task"] && cfg.coupleProfiles;
  coupledVMs = lib.filterAttrs isCoupled enabledVMs;
  decoupledVMs = lib.filterAttrs (name: vmCfg: !(isCoupled name vmCfg)) enabledVMs;
  decoupledAutostartVMs = lib.filterAttrs (_: v: v.autostart) decoupledVMs;
  infraVMs = lib.filterAttrs (name: _: vmClass name == "infra") enabledVMs;
  # VMs on a store tier (storeTier in meta.nix): their system is built by their tier supply VM
  # (shard -b), never by a Nix build on the host.
  tierVms = map (v: v.vmName) (lib.filter (v: (v.storeTier or null) != null) (lib.attrValues config.hydrix.networking.vmRegistry));
  # Built and linked once on a fresh install (hydrix-firstboot-vms, prebuilt by the installer).
  # Tier VMs are left out: a runner alone cannot boot them (shard -b once the tier supply VM is).
  firstbootVMs = lib.filterAttrs (name: _: !(lib.elem name tierVms)) (coupledVMs // infraVMs // decoupledAutostartVMs);

  # Filter VMs that have any secrets to provision
  vmsWithSecrets = lib.filterAttrs (_: v: v.enable && v.secrets != []) allVms;

  # sudo passwords for profile and task VMs (hydrix.vm.sudoPasswordFromHost), written at every
  # VM start into its secrets directory (root-only /mnt/vm-secrets/sudo/ in the VM), so a
  # host password change (followHost) or a rebuilt config reaches the VM at its next start:
  #   hash          this machine's vms.<vm>.sudoPassword (a hash, or followHost: the host
  #                 user's current hash); wins over the VM config's own
  #   default-hash  hydrix.microvmHost.sudoPasswordDefault, used only when the VM config sets
  #                 none (hydrix.user.hashedPassword)
  # Neither, and none in the VM config: the VM user stays locked (no sudo).
  registryKeyOf = lib.listToAttrs (lib.mapAttrsToList (key: v: lib.nameValuePair v.vmName key)
    (lib.filterAttrs (_: v: v.hasDisplay or false) config.hydrix.networking.vmRegistry));
  sudoVms = lib.filterAttrs (name: _: registryKeyOf ? ${name}) enabledVMs;
  vmSudoHash = pkgs.writeShellScript "hydrix-vm-sudo-hash" ''
    coreutils=${pkgs.coreutils}/bin
    vm="$1"
    dest="/run/hydrix-secrets/$vm/sudo"
    $coreutils/rm -rf "$dest"
    case "$vm" in
    ${lib.concatStrings (lib.mapAttrsToList (name: vmCfg: ''
        ${name}) explicit=${lib.escapeShellArg (vmCfg.sudoPassword or "")} ;;
      '')
      sudoVms)}
      *) exit 0 ;;
    esac
    default=${lib.escapeShellArg (cfg.sudoPasswordDefault or "")}
    host_hash() { ${pkgs.gawk}/bin/awk -F: -v u=${username} '$1 == u { print $2 }' /etc/shadow; }
    [ "$explicit" = followHost ] && explicit=$(host_hash)
    [ "$default" = followHost ] && default=$(host_hash)
    write() {
      case "$2" in
        '$'*) ;;
        *) return 1 ;;
      esac
      $coreutils/install -d -m 700 "$dest"
      (umask 077 && printf '%s\n' "$2" > "$dest/$1")
    }
    write hash "$explicit" || write default-hash "$default" || true
  '';

  # Check if router microVM is enabled
  routerEnabled =
    builtins.hasAttr routerVmName allVms && allVms.${routerVmName}.enable;

  stableRouterEnabled =
    builtins.hasAttr stableRouterVmName allVms && allVms.${stableRouterVmName}.enable;

  # A router on a store tier is built by its tier supply VM, which needs network first: at boot
  # the router's autostart starts router-stable (host store) when the router has no build yet
  # (a fresh install) or does not start (a broken build).
  routerFallback = name: name == routerVmName && stableRouterEnabled && lib.elem name tierVms;

  # Router TAP interface to bridge mapping
  # TAP names must be max 15 chars (Linux limit)
  # Framework infrastructure TAPs are hardcoded; profile TAPs are generated
  # from config.hydrix.networking.profileNetworks (populated by flake.nix from
  # profiles/*/meta.nix) so new profiles are covered without editing this file.
  routerTaps =
    # Infrastructure TAPs - always present, not user-configurable
    {
      "mv-router-mgmt" = "br-mgmt";
      "mv-router-bldr" = "br-supply";
    }
    # Profile TAPs - generated from discovered profileNetworks.
    # profileNetworks has { name, subnet, routerTap } for every profile.
    # The bridge comes from vmRegistry[name].bridge when available;
    # falls back to "br-<name>" for robustness during initial bootstrap.
    // lib.listToAttrs (map (pn: {
        name = pn.routerTap;
        value = (config.hydrix.networking.vmRegistry.${pn.name} or {}).bridge
              or "br-${pn.name}";
      })
      config.hydrix.networking.profileNetworks)
    # Extra user-defined networks (custom profiles not in the framework 5)
    // lib.listToAttrs (map (n: {
        name = n.routerTap;
        value = "br-${n.name}";
      })
      config.hydrix.networking.extraNetworks);

  # TAP → bridge mappings for infra VMs that use built-in subnets
  infraTapBridges = config.hydrix.networking.infraTapBridges;

  # Helper script for attaching TAP interfaces to bridges with retry
  # Handles race condition where bridge may not exist yet during early boot
  attachTapScript = pkgs.writeShellScript "attach-tap-to-bridge" ''
    set -euo pipefail
    TAP="$1"
    BRIDGE="$2"
    MAX_RETRIES=30
    RETRY_DELAY=0.5

    # Exit early if already attached to the correct bridge -
    # ip link set master fails with EBUSY on already-attached TAPs,
    # which would cause the retry loop to spin for 15s per TAP.
    current_master=$(${pkgs.iproute2}/bin/ip -o link show "$TAP" 2>/dev/null \
      | sed -n 's/.* master \([^ \\]*\).*/\1/p')
    [ "$current_master" = "$BRIDGE" ] && exit 0

    # Wait for bridge to exist
    for i in $(seq 1 $MAX_RETRIES); do
      if ${pkgs.iproute2}/bin/ip link show "$BRIDGE" &>/dev/null; then
        # Bridge exists, attach TAP and bring it up
        if ${pkgs.iproute2}/bin/ip link set "$TAP" master "$BRIDGE" 2>/dev/null; then
          ${pkgs.iproute2}/bin/ip link set "$TAP" up 2>/dev/null || true
          exit 0
        fi
      fi
      sleep $RETRY_DELAY
    done

    # Log failure (visible in journalctl)
    echo "Failed to attach $TAP to $BRIDGE after $MAX_RETRIES retries" >&2
    exit 1
  '';

  # Lookup the correct bridge for any mv-* TAP.
  # Generated at build time from all known mappings - exact matches first, then globs.
  # Returns empty string for unknown TAPs (no assignment).
  tapLookupScript = pkgs.writeShellScript "tap-bridge-lookup" ''
    case "$1" in
      # --- Framework infrastructure router TAPs (hardcoded, not user-configurable) ---
      mv-router-wan)  echo "br-wan" ;;
      mv-router-mgmt) echo "br-mgmt" ;;
      mv-router-bldr) echo "br-supply" ;;
      mv-rts-bldr)    echo "br-supply" ;;
      # Stable-router management TAP
      mv-rts-mgmt) echo "br-mgmt" ;;
      # --- Profile router TAPs - generated from profileNetworks ---
      # Each entry covers both the primary router (mv-router-*) and the
      # stable-router counterpart (mv-rts-*).
      ${lib.concatMapStrings (pn: let
        bridge = (config.hydrix.networking.vmRegistry.${pn.name} or {}).bridge
                 or "br-${pn.name}";
        sTap =
          if lib.hasPrefix "mv-router-" pn.routerTap
          then "mv-rts-" + lib.removePrefix "mv-router-" pn.routerTap
          else "mv-rts-${pn.name}";
      in ''
        ${pn.routerTap}) echo "${bridge}" ;;
        ${sTap}) echo "${bridge}" ;;
      '')
      config.hydrix.networking.profileNetworks}
      # --- Extra user-defined network router TAPs ---
      ${lib.concatMapStrings (n: let
        sTap =
          if lib.hasPrefix "mv-router-" n.routerTap
          then "mv-rts-" + lib.removePrefix "mv-router-" n.routerTap
          else "mv-rts-${n.name}";
      in ''
        ${n.routerTap}) echo "br-${n.name}" ;;
        ${sTap}) echo "br-${n.name}" ;;
      '')
      config.hydrix.networking.extraNetworks}
      # --- Infra VM TAPs (exact matches from tapBridges in meta.nix) ---
      ${lib.concatStringsSep "\n      " (lib.mapAttrsToList (tap: bridge: "${tap}) echo \"${bridge}\" ;;") infraTapBridges)}
      # --- Profile VM TAPs (glob patterns, covers tapId + per-task TAPs) ---
      # Derives the TAP prefix from the bridge name: "br-surf" → "mv-surf*".
      # This matches the tapId convention (tapId = "mv-<bridgeSuffix>") used by
      # both framework profiles and user-defined profiles, without needing tapId
      # to be exposed in profileNetworks or vmRegistry.
      ${lib.concatMapStrings (pn: let
        bridge = (config.hydrix.networking.vmRegistry.${pn.name} or {}).bridge
                 or "br-${pn.name}";
        tapPrefix = "mv-" + lib.removePrefix "br-" bridge;
      in ''
        ${tapPrefix}*) echo "${bridge}" ;;
      '')
      config.hydrix.networking.profileNetworks}
      # --- Extra network VM TAPs (glob patterns) ---
      ${lib.concatMapStrings (
        n: "mv-${n.name}*) echo \"br-${n.name}\" ;;\n      "
      )
      config.hydrix.networking.extraNetworks}
      # --- Legacy/fixed infra globs ---
      mv-gate-in)  echo "${config.hydrix.networking.hostBridge}" ;;
      mv-gate-out) echo "br-mgmt" ;;
      mv-supply*)    echo "br-supply" ;;
    esac
  '';

  # Assign a single TAP to its looked-up bridge (with retry on bridge not-yet-up)
  tapAssignScript = pkgs.writeShellScript "tap-assign" ''
    TAP="$1"
    BRIDGE=$(${tapLookupScript} "$TAP")
    [ -z "$BRIDGE" ] && exit 0
    ${attachTapScript} "$TAP" "$BRIDGE"
  '';

  # VM lifecycle CLI. Bound once here and referenced everywhere below instead
  # of each call site wrapping scripts/shard.nix independently.
  shardPkg = lib.hiPrio (pkgs.callPackage ../../scripts/shard.nix {});
in {
  # Note: microvm.nixosModules.host is imported by mkHost in lib/default.nix
  # Options for hydrix.microvmHost are declared in modules/options.nix

  imports = [./vm-elastic.nix ./store-view.nix ./rename-state.nix];

  config = lib.mkMerge [
    {hydrix.microvmHost.firstbootVms = lib.attrNames firstbootVMs;}

    # byName.<registry name> applies to this machine's VM of that name.
    (let
      registry = config.hydrix.networking.vmRegistry;
      unknown = lib.filter (n: !(registry ? ${n})) (lib.attrNames cfg.byName);
    in {
      hydrix.microvmHost.vms = lib.mapAttrs' (n: m: lib.nameValuePair registry.${n}.vmName {imports = [m];}) (lib.filterAttrs (n: _: registry ? ${n}) cfg.byName);
      assertions = [
        {
          assertion = unknown == [];
          message = "hydrix.microvmHost.byName: no VM named ${lib.concatStringsSep ", " unknown} in the registry (known: ${lib.concatStringsSep ", " (lib.attrNames registry)})";
        }
      ];
    })

    # The host bridge and br-mgmt belong to gate (and the routers' fixed TAPs).
    # Any other VM there could answer as the host's gateway or as the router.
    (let
      netCfg = config.hydrix.networking;
      hostBridge = netCfg.hostBridge;
      reserved = br: br == hostBridge || br == "br-mgmt";
      allowedTaps = br:
        lib.optional (br == hostBridge) "mv-gate-in"
        ++ lib.optional (br == "br-mgmt") "mv-gate-out";
      infraIntruders = lib.filter (tap: let
        br = infraTapBridges.${tap};
      in
        reserved br && !(lib.elem tap (allowedTaps br)))
      (lib.attrNames infraTapBridges);
      networkBridges =
        map (pn: (netCfg.vmRegistry.${pn.name} or {}).bridge or "br-${pn.name}") netCfg.profileNetworks
        ++ map (n: "br-${n.name}") netCfg.extraNetworks;
      networkIntruders = lib.filter reserved networkBridges;
    in
      lib.mkIf (config.hydrix.gate.enable && config.hydrix.router.type != "none") {
        assertions = [
          {
            assertion = hostBridge != "br-mgmt";
            message = "hydrix.networking.hostBridge must not be br-mgmt (the router's management bridge)";
          }
          {
            assertion = (infraTapBridges."mv-gate-in" or null) == hostBridge;
            message = "infra/gate/meta.nix: tapBridges.\"mv-gate-in\" must equal hydrix.networking.hostBridge (${hostBridge})";
          }
          {
            assertion = infraIntruders == [];
            message = "TAPs on the host bridge or br-mgmt (reserved for gate): ${lib.concatMapStringsSep ", " (t: "${t} -> ${infraTapBridges.${t}}") infraIntruders}";
          }
          {
            assertion = networkIntruders == [];
            message = "VM networks using the host bridge or br-mgmt (reserved for gate): ${lib.concatStringsSep ", " networkIntruders}";
          }
        ];
      })

    # A tier VM's system is built by its tier supply VM (shard -b), never by the host build: a
    # coupled one would get a runner whose system the host never built.
    (let
      coupledTier = lib.filter (n: coupledVMs ? ${n}) tierVms;
    in {
      assertions = [
        {
          assertion = coupledTier == [];
          message = "${lib.concatStringsSep ", " coupledTier}: a VM on a store tier (storeTier in meta.nix) cannot be coupled; build it with shard -b (unset coupled, or hydrix.microvmHost.coupleProfiles).";
        }
      ];
    })

    # Exit-node confs reach the router only as a secret (hydrix.secrets.exitNodesFile).
    (let
      mullvad = config.hydrix.router.vpn.mullvad;
      assigned = lib.unique (lib.attrNames mullvad.assign ++ mullvad.networks);
      routerSecrets = allVms.${routerVmName}.secrets or [];
      oldName = lib.attrNames (lib.filterAttrs (_: v: lib.elem "mullvad" (v.secrets or [])) cfg.vms);
    in
      lib.mkIf cfg.enable {
        warnings =
          lib.optional (oldName != [])
          "hydrix.microvmHost.byName.<vm>.secrets: \"mullvad\" is now \"exit-nodes\" (${lib.concatStringsSep ", " oldName}); rename it, the old name stops working in a later release."
          ++ lib.optionals (mullvad.enable && assigned != []) (
            lib.optional (!(secretsCfg.enable && secretsCfg.exitNodesFile != null))
            "hydrix.router.vpn.mullvad routes ${lib.concatStringsSep ", " assigned} through exit nodes, but hydrix.secrets.exitNodesFile is not set: the router gets no WireGuard confs and they stay blocked."
            ++ lib.optional (!(lib.elem "exit-nodes" routerSecrets))
            "hydrix.router.vpn.mullvad routes ${lib.concatStringsSep ", " assigned} through exit nodes, but the router's secrets lack \"exit-nodes\" (hydrix.microvmHost.byName.router.secrets): they stay blocked."
          );
      })

    # Always available - fallback mode and fresh installs need these to manage VMs
    {
      environment.systemPackages = [shardPkg];

      # Machine identity for scripts - present on every host build, break-glass included,
      # so 'shard build router' resolves the correct per-machine VM name everywhere.
      environment.etc."hydrix/host-config.json" = {
        text = builtins.toJSON {
          inherit machineName;
          hostIp = config.hydrix.networking.hostIp;
          hostBridge = config.hydrix.networking.hostBridge;
          hostBridgeIp = config.hydrix.networking.hostBridgeIp;
          hostGatewayIp = config.hydrix.networking.hostGatewayIp;
          gateEnabled = config.hydrix.gate.enable && config.hydrix.router.type != "none";
          hostPrefix = 24;
          routerVmName = routerVmName;
          stableRouterVmName = stableRouterVmName;
          # Built by `rebuild -a` (those already built once on this machine).
          infraVms = lib.attrNames infraVMs;
          # shard: generations each VM keeps (hydrix.microvmHost.keepGenerations)
          keepGenerations = cfg.keepGenerations;
          # shard: VM start stages (hydrix.microvmHost.statusCommand)
          statusCommand = cfg.statusCommand;
          # shard: a starting VM's console (hydrix.microvmHost.consoleCommand)
          consoleCommand = cfg.consoleCommand;
        };
        mode = "0644";
      };
    }

    # Default: enable microvm-router, microvm-router-stable, and microvm-gate
    # Note: autostart for router is controlled by router.nix; gate stays OFF at boot
    (lib.mkIf cfg.enable {
      hydrix.microvmHost.vms =
        {
          "${routerVmName}" = {
            enable = lib.mkDefault true;
          };
          # Stable router: always declared, never autostarts - manual "break glass" fallback only
          "${stableRouterVmName}" = {
            enable = lib.mkDefault true;
            autostart = lib.mkDefault false;
          };
        }
        // lib.optionalAttrs (config.hydrix.gate.enable && config.hydrix.router.type != "none") {
          "microvm-gate" = {
            enable = lib.mkDefault true;
            autostart = lib.mkDefault false;
          };
        };
    })

    (lib.mkIf cfg.enable {
      # KVM busy-polls each vCPU thread for up to halt_poll_ns before parking it on
      # HLT, betting another interrupt is imminent. That time is charged to the vCPU
      # thread's host-side utime even though the guest never executes an instruction
      # during it, so it's invisible to guest-side monitoring entirely. Confirmed via
      # /sys/kernel/debug/kvm/<pid>-<vmid>/halt_poll_fail_ns showing mostly-wasted
      # polling; zeroing it dropped one idle 3-vCPU profile VM from 47-87% host CPU
      # to ~12-14%. Disabling polling entirely trades a sub-ms interrupt-response
      # latency bump for that CPU back, generally imperceptible for waypipe/audio.
      boot.extraModprobeConfig = ''
        options kvm halt_poll_ns=0
      '';

      # DON'T enable systemd-networkd - Hydrix uses NetworkManager
      # Instead, use a udev rule to attach TAP interfaces to bridges

      # Single catch-all udev rule: assign every mv-* TAP to its bridge at creation time.
      # tapAssignScript looks up the correct bridge from tapLookupScript (generated at build
      # time from all known router/infra/profile/extra-network mappings) and attaches with
      # retry. Covers new profiles automatically - no per-interface rules to maintain.
      # Encrypted VM homes reach QEMU (user microvm, group kvm) as
      # /dev/mapper/vm-<vm>-home: grant kvm exactly those mapper devices, rather
      # than putting microvm in the disk group, which exposes every block device.
      services.udev.extraRules = ''
        ACTION=="add", SUBSYSTEM=="net", KERNEL=="mv-*", RUN+="${tapAssignScript} %k"
        SUBSYSTEM=="vfio", MODE="0666"
        SUBSYSTEM=="block", ENV{DM_NAME}=="vm-*-home", GROUP="kvm", MODE="0660"
      '';

      # Trust microVM TAP interfaces in firewall
      networking.firewall.trustedInterfaces = ["mv-+"];

      # VM registry: written at activation, read by scripts and the bar at runtime
      # Populated by flake.nix from discovered profile meta.nix files
      environment.etc."hydrix/vm-registry.json" = let
        combined =
          config.hydrix.networking.vmRegistry
          // config.hydrix.networking.infraVmRegistry;
      in
        lib.mkIf (combined != {}) {
          text = builtins.toJSON combined;
          mode = "0644";
        };

      # TAP to bridge lookup (router, infra, profile and extra-network TAPs), for shard's
      # TAP reattachment after activation; off PATH.
      environment.etc."hydrix/libexec/microvm-tap-lookup".source = tapLookupScript;

      # vsock port assignments - scripts read from here instead of hardcoding
      environment.etc."hydrix/ports.json" = {
        text = builtins.toJSON config.hydrix.networking.vsockPorts;
        mode = "0644";
      };

      # Ensure virtiofsd is available
      # Install shard with high priority to override any upstream binary
      environment.systemPackages = [
        pkgs.virtiofsd
        pkgs.socat # For microvm-router console access
        pkgs.openssl # For shard transfer passphrase generation
        # vsock-cmd: reliable AF_VSOCK client with proper SHUT_WR half-close.
        # socat closes the whole connection on stdin EOF, racing slow handlers.
        # Usage: echo "CMD args" | vsock-cmd <cid> <port> [timeout_secs]
        (pkgs.writeScriptBin "vsock-cmd" ''
          #!${pkgs.python3}/bin/python3
          import socket, sys

          cid          = int(sys.argv[1])
          port         = int(sys.argv[2])
          connect_timeout = float(sys.argv[3]) if len(sys.argv) > 3 else 10.0

          msg = sys.stdin.buffer.read()
          if not msg.endswith(b"\n"):
              msg += b"\n"

          sock = socket.socket(socket.AF_VSOCK, socket.SOCK_STREAM)
          sock.settimeout(connect_timeout)
          sock.connect((cid, port))
          sock.settimeout(None)   # block until handler closes its end
          sock.sendall(msg)
          # No SHUT_WR: the handler uses `read` which stops at newline, not EOF.
          # Sending SHUT_WR causes socat on the VM to close the whole vsock
          # connection before the handler can write back.
          # We just read until the handler exits and socat closes its side.
          while True:
              chunk = sock.recv(4096)
              if not chunk:
                  break
              sys.stdout.buffer.write(chunk)
              sys.stdout.buffer.flush()
          sock.close()
        '')
        # shard has built-in flake detection that checks:
        # 1. HYDRIX_FLAKE_DIR env var
        # 2. ~/hydrix-config/flake.nix
        # 3. ~/Hydrix/flake.nix
        shardPkg
      ];

      # Allow wheel users to start/stop/restart microvm@ units without a password
      security.polkit.extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id === "org.freedesktop.systemd1.manage-units" &&
              action.lookup("unit").startsWith("microvm@") &&
              subject.isInGroup("wheel")) {
            return polkit.Result.YES;
          }
        });
      '';

      # Ensure home directory is traversable after every activation
      # tmpfiles only runs at boot, so we need an activation script too
      system.activationScripts.microvmPermissions = lib.stringAfter ["users"] ''
        chmod 711 /home/${username}
      '';

      # Reattach existing mv-* TAPs to their correct bridges after every rebuild.
      # The udev rule only fires on TAP creation - VMs that were already running
      # during a host rebuild keep their old (possibly wrong) bridge assignment.
      # This activation script re-runs tapAssignScript for every live mv-* interface
      # so TAP→bridge mapping stays correct without restarting VMs.
      system.activationScripts.retapBridges = lib.stringAfter ["specialfs"] ''
        ${pkgs.iproute2}/bin/ip -o link show 2>/dev/null \
          | while read -r _idx name _rest; do
              name="''${name%%@*}"
              name="''${name%%:*}"
              case "$name" in
                mv-*) ${tapAssignScript} "$name" 2>/dev/null || true ;;
              esac
            done
      '';

      # Create config directories for microVMs
      # tmpfiles handles home directory mode declaratively (no activation script needed)
      systemd.tmpfiles.rules =
        [
          "d /var/lib/microvms 0755 root root -"
          # Mode 0711 = rwx--x--x: owner full access, others can traverse (needed for 9p mounts)
          "z /home/${username} 0711 ${username} users -"

          # Runtime settings (glitch.conf) and the wal colors libvirt VMs mount read-only
          "d /home/${username}/.config/hydrix 0755 ${username} users -"
        ]
        # inbox virtiofs source - virtiofsd crashes if source path is missing at start.
        # Create unconditionally when inbox VM is enabled so first boot always works.
        ++ lib.optionals (cfg.vms ? "microvm-inbox" && cfg.vms."microvm-inbox".enable) [
          "d /home/${username}/vm-inbox 0755 ${username} users -"
        ]
        # /var/lib/microvms/<name> is created by `shard -b`, hydrix-firstboot-vms
        # or install-microvm-<name>, never by tmpfiles, so an existing directory
        # always comes with its config/ subdirectory set up.
        # Re-asserts microvm:kvm ownership of /var/lib/microvms/<name> itself on
        # every activation. `z` (non-recursive, existing-path-only) so it can't
        # create the directory and can't touch config/ underneath, which must
        # stay root:root.
        ++ (lib.mapAttrsToList (name: _: "z /var/lib/microvms/${name} 0755 microvm kvm -")
          enabledVMs)
        # Tier stores and the host's export cache (hydrix.supply.storeTier, shard cache).
        # Store directories take mode and owner only on creation (":"): the tier supply VM's
        # Nix sets its own, and the store share must exist before virtiofsd starts.
        ++ lib.optionals (storeTiers != []) ([
            "d /var/lib/hydrix 0755 root root -"
            "d /var/lib/hydrix/stores 0755 root root -"
            # Per-VM store views (shard tier_view_sync): each tier VM's store share.
            "d /var/lib/hydrix/stores/views 0755 root root -"
            "d /var/lib/hydrix/caches 0755 root root -"
            "d /var/lib/hydrix/caches/host 0755 root root -"
            # Rewritten on activation: WantMassQuery lets Nix plan substitutions with it,
            # Priority 30 puts it ahead of cache.nixos.org (40).
            "f+ /var/lib/hydrix/caches/host/nix-cache-info 0644 root root - StoreDir: /nix/store\\nWantMassQuery: 1\\nPriority: 30\\n"
            # Nix creates these when it opens a file:// cache; a tier supply VM mounts the cache
            # read-only, so a missing one makes its Nix drop the cache with only a warning.
            "d /var/lib/hydrix/caches/host/nar 0755 root root -"
            "d /var/lib/hydrix/caches/host/realisations 0755 root root -"
            "d /var/lib/hydrix/caches/host/log 0755 root root -"
            "d /var/lib/hydrix/cache-keys 0700 root root -"
          ]
          ++ lib.concatMap (t: [
            "d /var/lib/hydrix/stores/${t} :0755 :root :root -"
            "d /var/lib/hydrix/stores/${t}/nix :0755 :root :root -"
            "d /var/lib/hydrix/stores/${t}/nix/store :0755 :root :root -"
          ])
          storeTiers)
        # GC roots for every VM's runners. `shard -b` roots `current` through its out-link,
        # but nothing rooted `booted`: once a running VM was rebuilt, a garbage collection
        # could delete the runner it still runs from (and its microvm-shutdown). Nix follows
        # one symlink from a root, so these keep both alive. tier-host (tier VMs only) keeps
        # the kernel outputs the host built for the tier, so a GC never forces a recompile.
        ++ ["d /nix/var/nix/gcroots/microvm 0755 root root -"]
        ++ lib.concatLists (lib.mapAttrsToList (name: _: [
            "L+ /nix/var/nix/gcroots/microvm/${name} - - - - /var/lib/microvms/${name}/current"
            "L+ /nix/var/nix/gcroots/microvm/booted-${name} - - - - /var/lib/microvms/${name}/booted"
            "L+ /nix/var/nix/gcroots/microvm/tier-host-${name} - - - - /var/lib/microvms/${name}/tier-host"
          ])
          enabledVMs)
        # Parent dir per enabled VM - virtiofsd needs this path to exist at start.
        ++ (lib.mapAttrsToList (name: _: "d /run/hydrix-secrets/${name} 0700 root root -")
          (lib.filterAttrs (_: v: v.enable) cfg.vms))
        # Subdir per (vm, secretType) pair - provisioning target for each secret.
        ++ (lib.concatLists (lib.mapAttrsToList (
            name: vmCfg:
              map (secretName: let
                vmDir = (secretsCfg.files.${secretName} or {}).vmDir or secretName;
              in "d /run/hydrix-secrets/${name}/${vmDir} 0700 root root -")
              vmCfg.secrets
          )
          enabledVMs))
        # Decryption output dir per configured file (used by hydrix-sops-decrypt-<name>).
        ++ (lib.mapAttrsToList (name: _: "d /run/secrets/${name} 0700 root root -")
          (lib.filterAttrs (_: f: f.enable && f.file != null) secretsCfg.files));

      # Declare microVMs from hydrix.microvmHost.vms
      # VM names must match nixosConfigurations in the Hydrix flake
      # Only coupled VMs: this is what makes upstream microvm.nix build a VM's
      # toplevel as part of the host's own system.build.toplevel. Decoupled
      # VMs (profile/task, by default) are managed exclusively via the
      # `shard` CLI, see header comment.
      # No updateFlake: upstream then runs install-microvm-<name> on every
      # rebuild instead of first install only, which keeps `current` on the
      # runner this host build produced.
      microvm.vms =
        lib.mapAttrs (name: vmCfg: {
          inherit (vmCfg) autostart;
          flake = self;
        })
        coupledVMs;

      # ===== Systemd Services =====
      # Combines router TAP setup and secrets provisioning
      systemd.services = lib.mkMerge [
        # Upstream's install-microvm-<name> is a plain oneshot: inactive once
        # it has run, so switch-to-configuration never restarts it when the
        # runner changes. RemainAfterExit keeps it active, so a changed unit
        # is restarted on activation and relinks `current`.
        (lib.mapAttrs' (name: _:
          lib.nameValuePair "install-microvm-${name}" {
            serviceConfig.RemainAfterExit = true;
          })
        coupledVMs)

        # Create config directories for coupled microVMs after install-microvm-*
        # has run (decoupled VMs get theirs from `shard -b`).
        (lib.listToAttrs (lib.mapAttrsToList (name: _:
          lib.nameValuePair "hydrix-microvm-config-dir-${name}" {
            description = "Create config directory for ${name}";
            after = ["install-microvm-${name}.service"];
            before = ["microvm@${name}.service"];
            wantedBy = ["microvms.target"];
            serviceConfig.Type = "oneshot";
            script = ''
              mkdir -p /var/lib/microvms/${name}/config
              chmod 755 /var/lib/microvms/${name}/config
            '';
          }) (lib.filterAttrs (_: v: v.enable) cfg.vms)))

        # A VM that powers itself off stays off: QEMU runs with -no-reboot and exits 0 on a
        # guest poweroff (and reboot), which upstream's Restart=always turned into a restart
        # 5 seconds later. A crash (non-zero exit) still restarts it. Restart a VM with
        # `shard -R`.
        # "-": a stop command that cannot run (no booted runner) must not count as a failure;
        # systemd then sends QEMU SIGTERM, and after a guest poweroff QEMU has already exited.
        {
          # Stopped after microvm@ (ordered before it), when the ExecStopPost below has
          # already removed booted: a plain rm would fail the unit.
          "microvm-set-booted@".serviceConfig.ExecStop = lib.mkForce "${pkgs.coreutils}/bin/rm -f booted";
          "microvm@".serviceConfig = {
            Restart = lib.mkForce "on-failure";
            ExecStop = lib.mkForce "-/var/lib/microvms/%i/booted/bin/microvm-shutdown";
            # booted is upstream's microvm-set-booted@, which links it once and removes it only
            # when stopped itself. That is partOf this unit, so only an explicit stop reaches it:
            # after a poweroff inside the VM the unit stayed active, booted kept the old runner
            # rooted, and the next start (dependency already active) never relinked it. Link it
            # at every QEMU start and drop it after a clean stop instead.
            # The GC root links below (gcroots/microvm/{,booted-,tier-host-}<vm>) dangle while
            # their target is missing, and nh clean deletes dangling roots. Recreate them at each
            # start, so a running VM's runner is rooted again before anything collects.
            ExecStartPre = [
              "${pkgs.writeShellScript "microvm-link-booted" ''
                ${pkgs.coreutils}/bin/ln -Tsfn "$(${pkgs.coreutils}/bin/readlink current)" booted
              ''}"
              "+${pkgs.systemd}/bin/systemd-tmpfiles --create --prefix=/nix/var/nix/gcroots/microvm"
              # The VM's sudo password, fresh at every start (vmSudoHash above)
              "+${vmSudoHash} %i"
            ];
            # Lock the VM's encrypted home once it stopped cleanly: shard -S does so itself, a
            # poweroff or reboot inside the VM did not, leaving it unlocked on the host. Not
            # after a crash: systemd restarts the VM then, which needs the volume open.
            # A stopped VM roots nothing through booted. Kept after a crash, which restarts it.
            ExecStopPost = [
              "+${pkgs.writeShellScript "microvm-lock-home" ''
                [ "''${SERVICE_RESULT:-}" = success ] || exit 0
                m="vm-$1-home"
                [ -b "/dev/mapper/$m" ] || exit 0
                ${pkgs.cryptsetup}/bin/cryptsetup close "$m" || echo "Could not lock $m" >&2
              ''} %i"
              "+${pkgs.writeShellScript "microvm-drop-booted" ''
                [ "''${SERVICE_RESULT:-}" = success ] || exit 0
                ${pkgs.coreutils}/bin/rm -f "/var/lib/microvms/$1/booted"
              ''} %i"
            ];
          };
        }
        # The interface units stop after microvm@, whose ExecStopPost above has already
        # removed booted, so upstream's booted/bin/<x>-down could not run and the unit failed
        # at every clean stop. Take the booted runner's script, else current's (the same
        # interface names unless the VM's networking changed since it booted).
        (lib.listToAttrs (map (kind:
          lib.nameValuePair "microvm-${kind}-interfaces@" {
            serviceConfig.ExecStop = lib.mkForce "${pkgs.writeShellScript "microvm-${kind}-down" ''
              for r in booted current; do
                s="/var/lib/microvms/$1/$r/bin/${kind}-down"
                [ -x "$s" ] && exec "$s"
              done
              exit 0
            ''} %i";
          }) ["tap" "macvtap"]))

        # Flush stale neighbor entries on br-host as soon as gate stops so
        # host sockets fail fast with EHOSTUNREACH instead of waiting for ARP timeout.
        (lib.mkIf (config.hydrix.gate.enable && config.hydrix.router.type != "none") {
          "microvm@microvm-gate" = {
            overrideStrategy = "asDropin";
            serviceConfig.ExecStopPost = [
              "+${pkgs.iproute2}/bin/ip neigh flush dev ${config.hydrix.networking.hostBridge}"
            ];
          };
        })

        # Router MicroVM needs to run as root for VFIO PCI passthrough.
        # asDropin: these extend upstream's microvm@.service template; as full
        # units they would shadow it and have no ExecStart.
        (lib.mkIf routerEnabled {
          "microvm@${routerVmName}" = {
            overrideStrategy = "asDropin";
            serviceConfig = {
              User = lib.mkForce "root";
              Group = lib.mkForce "root";
            };
          };
        })

        # Stable router: root for VFIO, conflicts with main router (can't share WiFi card).
        # Never auto-starts - launch manually with: shard start router-stable
        (lib.mkIf stableRouterEnabled {
          "microvm@${stableRouterVmName}" = {
            overrideStrategy = "asDropin";
            serviceConfig = {
              User = lib.mkForce "root";
              Group = lib.mkForce "root";
            };
            unitConfig = {
              Conflicts = "microvm@${routerVmName}.service";
              After = lib.mkForce ["microvm-router-stable-taps.service"];
            };
          };
        })

        # Router MicroVM TAP ordering hook.
        # TAPs are now created on-demand by QEMU via TUNSETIFF and bridged by
        # tapBridgeScript (called after TUNSETIFF, post-fd-open). This service
        # exists solely to ensure network.target (bridges up) is reached before
        # microvm@microvm-router.service starts. No TAP pre-creation needed.
        (lib.mkIf routerEnabled {
          microvm-router-taps = {
            description = "Ensure bridges are ready before router microVM starts";
            requiredBy = ["microvm@${routerVmName}.service"];
            before = ["microvm@${routerVmName}.service"];
            after = ["network.target"];

            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${pkgs.coreutils}/bin/true";
            };
          };
        })

        # Stable router MicroVM TAP ordering hook.
        # TAPs are created on-demand by QEMU via TUNSETIFF and bridged by
        # tapBridgeScript (called after TUNSETIFF, post-fd-open) - same
        # pattern as the main router. This service exists solely to ensure
        # network.target (bridges up) is reached before
        # microvm@microvm-router-stable.service starts. No TAP pre-creation
        # needed.
        (lib.mkIf stableRouterEnabled {
          microvm-router-stable-taps = {
            description = "Ensure bridges are ready before stable router microVM starts";
            requiredBy = ["microvm@${stableRouterVmName}.service"];
            before = ["microvm@${stableRouterVmName}.service"];
            after = ["network.target"];

            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${pkgs.coreutils}/bin/true";
            };
          };
        })

        # Repair service: re-attach all existing mv-* TAPs to correct bridges.
        # Primary assignment happens via the udev catch-all rule at TAP creation time.
        # This service is a safety net for TAPs that already existed on the wrong bridge
        # (e.g. after a rebuild with VMs still running, or after bridge recreation).
        (lib.mkIf routerEnabled {
          microvm-tap-bridges = {
            description = "Ensure microVM TAP interfaces are attached to bridges";
            wantedBy = ["multi-user.target"];
            # A switch does not start the netdev unit of a bridge that is new (a renamed or
            # added VM); this unit restarts on every switch, so it brings each bridge up.
            wants = map (br: "${br}-netdev.service") (lib.attrNames config.networking.bridges);
            after =
              ["network.target" "microvm-router-taps.service" "microvm-router-stable-taps.service"]
              ++ map (br: "network-addresses-${br}.service") (lib.attrNames config.networking.bridges);
            # Re-run on every activation to fix TAPs detached by bridge recreation
            restartIfChanged = true;
            partOf = ["network.target"];

            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };

            script = ''
              echo "Ensuring TAP-to-bridge attachments..."
              for tap in $(${pkgs.iproute2}/bin/ip -o link show 2>/dev/null \
                  | grep -oP 'mv-[a-z0-9-]+(?=[@:])' | sort -u); do
                ${tapAssignScript} "$tap" || true
              done
              echo "TAP-to-bridge attachments verified"
            '';
          };
        })

        # Secrets Provisioning for MicroVMs
        # Generated for ALL enabled VMs, not just those with secrets.
        # This guarantees /run/hydrix-secrets/<name>/ssh exists before virtiofsd
        # starts - virtiofsd crashes if its source path is missing and tmpfiles
        # has no strict ordering guarantee relative to virtiofsd.
        # For VMs with secrets: also copies decrypted keys.
        # For VMs without secrets: mkdir only - VM starts cleanly, just no SSH keys.
        # Key copy is guarded per-file, so machines without sops configured are safe.
        (lib.mapAttrs' (name: vmCfg:
          lib.nameValuePair "hydrix-secrets-${name}" {
            description = "Pre-create secrets dir and provision secrets for microVM ${name}";
            wantedBy = ["microvm-virtiofsd@${name}.service" "microvm@${name}.service"];
            before = ["microvm-virtiofsd@${name}.service" "microvm@${name}.service"];
            wants = map (s: "hydrix-sops-decrypt-${s}.service") vmCfg.secrets;
            after =
              ["local-fs.target"]
              ++ map (s: "hydrix-sops-decrypt-${s}.service") vmCfg.secrets;
            # PartOf (not just Wants/After): restarting the upstream decrypt
            # service (key rotation, manual fix, future refresh) must re-trigger
            # this copy too. After/Wants only orders initial activation; it
            # doesn't propagate a later restart to an already-succeeded
            # RemainAfterExit oneshot.
            partOf = map (s: "hydrix-sops-decrypt-${s}.service") vmCfg.secrets;

            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };

            script = ''
              # Ensure parent dir exists for virtiofsd (safe even with no secrets)
              mkdir -p "/run/hydrix-secrets/${name}"
              chmod 700 "/run/hydrix-secrets/${name}"
              # Start empty: a secret removed from vms.<name>.secrets must not linger.
              find "/run/hydrix-secrets/${name}" -mindepth 1 -delete

              ${lib.concatMapStrings (
                  secretName: let
                    fileCfg = secretsCfg.files.${secretName} or null;
                    wholeFile = fileCfg != null && fileCfg.keys == {};
                  in
                    if fileCfg == null
                    then ''
                      echo "Warning: unknown secret type '${secretName}' - not in hydrix.secrets.files"
                    ''
                    else if wholeFile
                    then ''
                      # Whole-file mode: mirror entire /run/secrets/<name>/ into vmDir
                      DEST="/run/hydrix-secrets/${name}/${fileCfg.vmDir}"
                      mkdir -p "$DEST"
                      chmod 700 "$DEST"
                      SRC="/run/secrets/${secretName}"
                      [ -d "$SRC" ] && cp -r "$SRC/." "$DEST/" && chmod -R go-rwx "$DEST/" || true
                    ''
                    else ''
                      # Per-key mode: copy specific named files
                      DEST="/run/hydrix-secrets/${name}/${fileCfg.vmDir}"
                      mkdir -p "$DEST"
                      chmod 700 "$DEST"
                      SRC="/run/secrets/${secretName}"
                      ${lib.concatStringsSep "" (lib.mapAttrsToList (_keyName: keyCfg: ''
                          [ -f "$SRC/${keyCfg.outFile}" ] \
                            && cp "$SRC/${keyCfg.outFile}" "$DEST/" \
                            && chmod ${keyCfg.mode} "$DEST/${keyCfg.outFile}" \
                            || true
                        '')
                        fileCfg.keys)}
                    ''
                )
                vmCfg.secrets}

              echo "Secrets dir ready for ${name}"
            '';
          })
        enabledVMs)

        # Host repo views for microvmHost.vms.<name>.repos. Each view is a private
        # bind of the working tree, read-only here on the host as a whole ("ro") or
        # in hydrix.repos.readOnlyPaths ("rw"), so virtiofsd serves them read-only
        # no matter what the guest does. --make-private keeps the read-only submounts
        # from propagating back onto the real working tree.
        (lib.mapAttrs' (name: vmCfg: let
          base = "/run/hydrix-repos/${name}";
          util = "${pkgs.util-linux}/bin";
        in
          lib.nameValuePair "hydrix-repos-${name}" {
            description = "Host repo views for microVM ${name}";
            wantedBy = ["microvm-virtiofsd@${name}.service" "microvm@${name}.service"];
            before = ["microvm-virtiofsd@${name}.service" "microvm@${name}.service"];
            after = ["local-fs.target"];
            # Lives and dies with the VM: a stop unmounts the views, the next start binds
            # the working tree as it is then. Kept up across VM stops, the views pinned
            # a repo directory that had since been moved or replaced, and the VM got
            # the old tree back on its next start.
            partOf = ["microvm@${name}.service"];
            # Tearing views down under a running virtiofsd would leave the guest
            # on stale mounts; changes apply on the next VM start instead.
            restartIfChanged = false;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStop = pkgs.writeShellScript "hydrix-repos-${name}-stop" ''
                ${util}/umount -R ${base}/* 2>/dev/null || true
              '';
            };
            path = [pkgs.coreutils];
            script = ''
              set -eu
              mkdir -p ${base}
              chmod 755 ${base}
              ${lib.concatStrings (lib.mapAttrsToList (repo: r: ''
                  view=${base}/${repo}
                  ${util}/mountpoint -q "$view" && ${util}/umount -R "$view"
                  mkdir -p "$view"
                  if [ ! -d ${lib.escapeShellArg r.path} ]; then
                    echo "Warning: ${r.path} missing, ${repo} is shared as an empty directory"
                  else
                    ${util}/mount --bind ${lib.escapeShellArg r.path} "$view"
                    ${
                    if r.mode == "ro"
                    then ''
                      ${util}/mount -o remount,bind,ro,nosuid,nodev "$view"
                      ${util}/mount --make-private "$view"
                    ''
                    else ''
                      # The VM writes here: setuid bits and device nodes stay inert.
                      ${util}/mount -o remount,bind,nosuid,nodev "$view"
                      ${util}/mount --make-private "$view"
                      ${lib.concatMapStrings (p: ''
                          t="$view/"${lib.escapeShellArg p}
                          # A bind follows a symlink out of the tree: refuse to start the VM.
                          if [ -L "$t" ]; then
                            echo "Error: ${r.path}/${p} is a symlink, not sharing ${repo}" >&2
                            exit 1
                          fi
                          if [ ! -e "$t" ]; then
                            mkdir -p "$t"
                            chown --reference=${lib.escapeShellArg r.path} "$t"
                          fi
                          ${util}/mount --bind "$t" "$t"
                          ${util}/mount -o remount,bind,ro "$t"
                        '')
                        config.hydrix.repos.readOnlyPaths}
                    ''
                  }
                    # Hidden: an empty, read-only stand-in over each (hydrix.repos.hiddenPaths)
                    ${lib.concatMapStrings (p: ''
                      t="$view/"${lib.escapeShellArg p}
                      if [ -d "$t" ] && [ ! -L "$t" ]; then
                        ${util}/mount -t tmpfs -o ro,nosuid,nodev,noexec,size=4k,mode=0755 hidden "$t"
                      elif [ -f "$t" ] && [ ! -L "$t" ]; then
                        ${util}/mount --bind ${pkgs.emptyFile} "$t"
                        ${util}/mount -o remount,bind,ro,nosuid,nodev "$t"
                      fi
                    '')
                    config.hydrix.repos.hiddenPaths}
                  fi
                '')
                vmCfg.hostRepos)}
            '';
          })
        (lib.filterAttrs (_: v: (v.hostRepos or {}) != {}) enabledVMs))

        # First-boot VM supply: builds every infra VM, coupled VM and autostart
        # VM, and links /var/lib/microvms/<name>/current for the Hydrix CLI.
        # Other profile/task VMs (e.g. microvm-pentest by default) are left
        # unbuilt until an explicit `shard -b <name>`.
        # Runs once per install, gated by /var/lib/hydrix/.firstboot-vms-done.
        {
          hydrix-firstboot-vms = {
            description = "Build and start microVMs on first boot";
            wantedBy = ["multi-user.target"];
            after = ["nix-daemon.socket" "local-fs.target"];

            unitConfig.ConditionPathExists = "!/var/lib/hydrix/.firstboot-vms-done";

            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };

            # shard calls sudo; root needs the setuid wrapper on PATH too.
            path = [pkgs.nix pkgs.git pkgs.coreutils pkgs.systemd "/run/wrappers"];
            # detect_flake_dir() in scripts/shard.nix has no user to go by in a root service.
            environment.HYDRIX_FLAKE_DIR = config.hydrix.paths.configDir;

            script = let
              configDir = config.hydrix.paths.configDir;
            in ''
              echo "First boot: building and starting microVMs..."

              # Tier VMs the installer prebuilt (the router): put their build in place before
              # any autostart, so they boot their own build, not a fallback.
              ${lib.concatMapStrings (name: ''
                  if [ -f "/var/lib/microvms/${name}/tier-prebuilt" ]; then
                    echo "Putting the prebuilt ${name} in place..."
                    ${shardPkg}/bin/shard tier-adopt "${name}" || echo "WARN: ${name}: prebuilt build not adopted"
                  fi
                '')
                (lib.filter (name: enabledVMs ? ${name}) tierVms)}

              ${lib.concatStringsSep "\n" (lib.mapAttrsToList (name: vmCfg: ''
                  # Build and link if runner symlink doesn't exist yet
                  if [ ! -e "/var/lib/microvms/${name}/current/bin/microvm-run" ]; then
                    echo "Building ${name}..."
                    out_link="/tmp/firstboot-${name}"
                    if nix build "path:${configDir}#nixosConfigurations.${name}.config.microvm.declaredRunner" \
                        -o "$out_link" --print-build-logs 2>&1; then
                      # Create symlink (same as shard build CLI)
                      store_path=$(readlink -f "$out_link")
                      mkdir -p "/var/lib/microvms/${name}/config"
                      chown microvm:kvm "/var/lib/microvms/${name}"
                      chown root:root "/var/lib/microvms/${name}/config"
                      chmod 755 "/var/lib/microvms/${name}" "/var/lib/microvms/${name}/config"
                      ln -sfn "$store_path" "/var/lib/microvms/${name}/current"
                      rm -f "$out_link"
                      echo "${name} built and linked: $store_path"
                    else
                      echo "WARN: ${name} build failed"
                    fi
                  fi

                  ${lib.optionalString vmCfg.autostart ''
                    # Start if autostart and runner exists
                    if [ -e "/var/lib/microvms/${name}/current/bin/microvm-run" ]; then
                      if ! systemctl is-active --quiet "microvm@${name}.service"; then
                        echo "Starting ${name}..."
                        systemctl reset-failed "microvm@${name}.service" 2>/dev/null || true
                        systemctl start "microvm@${name}.service" || echo "WARN: ${name} start failed"
                      fi
                    fi
                  ''}
                '')
                firstbootVMs)}

              mkdir -p /var/lib/hydrix
              touch /var/lib/hydrix/.firstboot-vms-done
              echo "First-boot VM setup complete"
            '';
          };
        }

        # Autostart replacement for decoupled VMs (profile/task by default).
        # These are excluded from config.microvm.vms, so upstream's
        # microvm.autostart -> systemd.targets.microvms.wants mechanism never
        # sees them (it's built only from config.microvm.vms names). One
        # concrete oneshot service per decoupled+autostart VM, gated on the
        # runner already having been built at least once (via `shard build
        # <name>`, or hydrix-firstboot-vms above on a fresh install), skips
        # cleanly via ConditionPathExists if not, rather than failing boot.
        (lib.mapAttrs' (name: _:
          lib.nameValuePair "hydrix-microvm-autostart-${name}" {
            description = "Autostart decoupled microVM ${name}";
            wantedBy = ["multi-user.target"];
            # After hydrix-firstboot-vms: on a fresh install it puts prebuilt tier builds in place.
            after = ["network.target" "microvms.target" "hydrix-firstboot-vms.service"];
            # The router may fall back to router-stable (below), so either build will do.
            unitConfig.ConditionPathExists =
              if routerFallback name
              then ["|/var/lib/microvms/${name}/current" "|/var/lib/microvms/${stableRouterVmName}/current"]
              else "/var/lib/microvms/${name}/current";
            # shard calls sudo; root needs the setuid wrapper on PATH too.
            path = [pkgs.systemd "/run/wrappers"];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              # detect_flake_dir() in scripts/shard.nix falls back to
              # $SUDO_USER/$USER, neither of which exist for a root systemd
              # service with no login session, set it explicitly.
              Environment = "HYDRIX_FLAKE_DIR=${config.hydrix.paths.configDir}";
              ExecStart = "${pkgs.writeShellScript "hydrix-microvm-autostart-${name}" (
                if routerFallback name
                then ''
                  systemctl is-active --quiet "microvm@${name}.service" && exit 0
                  systemctl is-active --quiet "microvm@${stableRouterVmName}.service" && exit 0
                  if [ -e "/var/lib/microvms/${name}/current" ] && ${shardPkg}/bin/shard start "${name}"; then
                    exit 0
                  fi
                  echo "${name} is not built or did not start: starting ${stableRouterVmName} instead" >&2
                  systemctl stop "microvm@${name}.service" 2>/dev/null || true
                  exec ${shardPkg}/bin/shard start "${stableRouterVmName}"
                ''
                else ''
                  set -e
                  systemctl is-active --quiet "microvm@${name}.service" && exit 0
                  exec ${shardPkg}/bin/shard start "${name}"
                ''
              )}";
            };
          })
        decoupledAutostartVMs)
      ];
    })

    # Periodic virtio-balloon trim: free-page-reporting only reports genuinely-free
    # guest pages, never reclaimable page cache, so network/filesystem-heavy VMs
    # drift up toward ~100% resident and stay there indefinitely (see balloonTrim
    # option doc). This calls each running VM's own `microvm-balloon` (QMP balloon
    # request, from upstream microvm.nix's setBalloonScript) to ask it to shrink to
    # a percentage of its configured mem. deflate-on-oom means the balloon grows
    # back automatically the moment the guest actually needs the memory.
    # VMs write into shares under /home (vault, inbox, git repos)
    # through a virtiofsd running as host root. Mount /home nosuid,nodev before
    # any VM or user session starts, so nothing a guest writes there can carry
    # a working setuid bit or device node on the host.
    (lib.mkIf cfg.enable {
      systemd.services.hydrix-home-nosuid = {
        description = "Mount /home nosuid,nodev (VM-writable shares live there)";
        wantedBy = ["multi-user.target"];
        after = ["local-fs.target"];
        before = ["systemd-user-sessions.service" "microvms.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [pkgs.util-linux pkgs.gnugrep];
        script = ''
          opts=$(findmnt -no OPTIONS --target /home)
          if grep -qw nosuid <<< "$opts" && grep -qw nodev <<< "$opts"; then
            exit 0
          fi
          if mountpoint -q /home; then
            mount -o remount,nosuid,nodev /home
          else
            mount --bind /home /home
            mount -o remount,bind,nosuid,nodev /home
          fi
        '';
      };
    })

    # Tier supply VMs write /var/lib/hydrix/stores/<tier> the same way, through a virtiofsd
    # running as host root, and that directory is on the root filesystem. Bind it nosuid,nodev
    # before any VM starts. shard also refuses to start a tier supply VM without it.
    (lib.mkIf (cfg.enable && storeTiers != []) {
      systemd.services.hydrix-tier-stores-nosuid = {
        description = "Mount the VM store tiers nosuid,nodev (tier supply VMs write there)";
        wantedBy = ["multi-user.target"];
        after = ["local-fs.target" "systemd-tmpfiles-setup.service"];
        before = ["microvms.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [pkgs.util-linux pkgs.coreutils];
        script = ''
          dir=/var/lib/hydrix/stores
          mkdir -p "$dir"
          mountpoint -q "$dir" || mount --bind "$dir" "$dir"
          mount -o remount,bind,nosuid,nodev "$dir"
        '';
      };
    })

    (lib.mkIf (cfg.enable && cfg.balloonTrim.enable) {
      systemd.services.hydrix-microvm-balloon-trim = {
        description = "Request idle microVMs shrink via virtio-balloon";
        serviceConfig.Type = "oneshot";
        path = [pkgs.systemd pkgs.gawk pkgs.gnugrep pkgs.coreutils];
        script = ''
          for unit in $(systemctl list-units 'microvm@*.service' --state=running --no-legend --plain 2>/dev/null | awk '{print $1}'); do
            name="''${unit#microvm@}"
            name="''${name%.service}"
            balloon_bin="/var/lib/microvms/$name/current/bin/microvm-balloon"
            [ -x "$balloon_bin" ] || continue

            pid=$(systemctl show "$unit" -p MainPID --value)
            [ -n "$pid" ] && [ "$pid" != "0" ] || continue

            mem_mb=$(tr '\0' '\n' < "/proc/$pid/cmdline" 2>/dev/null \
              | awk '/^-m$/{getline; print; exit}' \
              | sed -E 's/^([0-9]+)M.*/\1/')
            echo "$mem_mb" | grep -qE '^[0-9]+$' || continue

            target=$(( mem_mb * ${toString cfg.balloonTrim.targetPercent} / 100 ))
            [ "$target" -lt 128 ] && target=128

            echo "Trimming $name balloon to ''${target}MB (of ''${mem_mb}MB configured)"
            # microvm-balloon (upstream microvm.nix) hardcodes a relative QMP
            # socket path, resolved against the real microvm@<name>.service's
            # WorkingDirectory (/var/lib/microvms/<name>). Match that here.
            (cd "/var/lib/microvms/$name" && "$balloon_bin" "$target") \
              || echo "WARN: balloon trim failed for $name"
          done
        '';
      };

      systemd.timers.hydrix-microvm-balloon-trim = {
        description = "Periodic microVM balloon trim";
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "10min";
          OnUnitActiveSec = "${toString cfg.balloonTrim.intervalMinutes}min";
        };
      };
    })

    # Periodically refreshes /tmp/hydrix-gc-status (orphaned VM directory count)
    # for the bar/dashboard to read cheaply. `shard gc` itself always checks live -
    # this cache exists purely because a fresh `nix eval` on every 10-30s UI
    # poll would be wasteful; orphans don't appear or disappear that often.
    # User-level (not system) service: runs as the logged-in user so
    # detect_flake_dir()'s $USER/$HOME fallback in scripts/shard.nix resolves
    # naturally, and shares /tmp with the bar/dashboard processes reading the cache.
    (lib.mkIf cfg.enable {
      systemd.user.services.hydrix-gc-check = {
        description = "Refresh orphaned microVM directory cache";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${shardPkg}/bin/shard gc-check";
        };
      };

      systemd.user.timers.hydrix-gc-check = {
        description = "Periodic orphaned microVM directory check";
        wantedBy = ["timers.target"];
        timerConfig = {
          OnStartupSec = "30s";
          OnUnitActiveSec = "30min";
        };
      };
    })
  ];
}
