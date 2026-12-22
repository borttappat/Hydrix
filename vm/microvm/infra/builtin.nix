# Hydrix's built-in infra VMs: identity (CID, TAPs, subnets, store tier) and wiring.
#
# hydrix.lib.mkFlake builds every `core` VM, and each optional one that some machine turns on
# with hydrix.infra.<name>.enable. A hydrix-config's infra/<name>/default.nix is added on top
# of a built-in VM's own module (extra packages, local settings); an infra/<name>/meta.nix is
# merged over its meta. CIDs 200-218 stay reserved whether or not a VM is built.
#
#   profiles     profile name -> meta.nix attrset (profiles/*/meta.nix)
#   profilesDir  the hydrix-config's profiles/ (the files relay reads it), or null
#   taskSlots    expanded task slots (lib/task-slots.nix)
#   present      name -> bool: whether that infra VM is built
#   reposModule  the hydrix-config's modules/repos.nix (the git VM's repos), or null
#   repos        without that file: the machines' hydrix.repos.entries, merged
{
  lib,
  profiles,
  profilesDir,
  taskSlots,
  present,
  reposModule,
  repos ? {},
}: let
  abbrev4 = n: builtins.substring 0 4 n;
  filesProfiles = lib.filterAttrs (_: m: m.filesAccess or true) profiles;

  meta = {
    # WiFi VFIO passthrough router (mkMicrovmRouter, one per machine)
    router = {
      vsockCid = 200;
      storeTier = "infra";
      workspace = 10;
      label = "ROUTER";
      hasDisplay = false;
      builtinVm = true;
      # Management network, host <-> router
      routerTap = "mv-router-mgmt";
      subnet = "192.168.100";
    };

    # Immutable fallback router; stays on the host store
    router-stable = {
      vsockCid = 201;
      workspace = 10;
      label = "ROUTER";
      hasDisplay = false;
      builtinVm = true;
    };

    # Rootless host <-> router gate (br-host <-> hostroute <-> br-mgmt); host store, storeOnDisk
    hostroute = {
      vsockCid = 218;
      label = "HOSTROUTE";
      hasDisplay = false;
      builtinVm = true;
      tapBridges = {
        "mv-hostrt-in" = "br-host";
        "mv-hostrt-out" = "br-mgmt";
      };
    };

    # Builds for the isolated host; network shared with the git VM and the tier builders
    builder = {
      vsockCid = 210;
      label = "BUILDER";
      hasDisplay = false;
      builtinVm = true;
      routerTap = "mv-router-bldr";
      subnet = "192.168.210";
    };

    # Builds the infra store tier (/var/lib/hydrix/stores/infra)
    builder-infra = {
      vsockCid = 217;
      label = "BUILDER-INFRA";
      hasDisplay = false;
      builtinVm = true;
      buildsTier = "infra";
      bridge = "br-builder";
      tapId = "mv-build-infra";
      tapMac = "02:00:00:02:17:01";
      subnet = "192.168.210";
    };

    # Builds the profile store tier (/var/lib/hydrix/stores/profile)
    builder-profile = {
      vsockCid = 216;
      label = "BUILDER-PROFILE";
      hasDisplay = false;
      builtinVm = true;
      buildsTier = "profile";
      bridge = "br-builder";
      tapId = "mv-build-prof";
      tapMac = "02:00:00:02:16:01";
      subnet = "192.168.210";
    };

    # Encrypted inter-VM file transfer relay: a TAP on every profile and task bridge
    files = {
      vsockCid = 212;
      storeTier = "infra";
      hasDisplay = false;
      subnet = "192.168.212";
      tapId = "mv-files";
      tapMac = "02:00:00:02:00:01";
      routerTap = "mv-router-file";
      tapBridges =
        {"mv-files" = "br-files";}
        // lib.mapAttrs' (n: m: lib.nameValuePair "mv-files-${abbrev4 n}" m.bridge) filesProfiles
        // builtins.listToAttrs (map (t: lib.nameValuePair "mv-files-${t.name}" t.bridge) taskSlots)
        // lib.optionalAttrs (present "usb-sandbox") {"mv-files-usb" = "br-usb-sandbox";}
        // lib.optionalAttrs (present "hostsync") {"mv-files-hsy" = "br-hostsync";};
    };

    # Pushes and pulls the host's clones (the only VM with the GitHub key)
    gitsync = {
      vsockCid = 211;
      storeTier = "infra";
      hasDisplay = false;
      bridge = "br-builder";
      tapId = "mv-gitsync";
      tapMac = "02:00:00:02:11:01";
      subnet = "192.168.210";
      label = "GITSYNC";
      tapBridges = {"mv-gitsync" = "br-builder";};
    };

    # Host file inbox: decrypts transfers from the files relay into ~/vm-inbox; no internet
    hostsync = {
      vsockCid = 214;
      storeTier = "infra";
      hasDisplay = false;
      subnet = "192.168.214";
      tapId = "mv-hostsync";
      tapMac = "02:00:00:02:d6:01";
      label = "HOSTSYNC";
      filesAgent = true;
      tapBridges = {"mv-hostsync" = "br-hostsync";};
    };

    # Ephemeral VM for USB storage (usb attach <busid> usb-sandbox); reachable by the files relay only
    usb-sandbox = {
      vsockCid = 209;
      storeTier = "infra";
      hasDisplay = false;
      filesAgent = true;
      usbPassthrough = true;
      bridge = "br-usb-sandbox";
      tapId = "mv-usb-sandbox";
      tapMac = "02:00:00:02:6d:01";
      subnet = "192.168.209";
      label = "USB SANDBOX";
      description = "Ephemeral VM for safe USB storage device handling";
      tapBridges = {"mv-usb-sandbox" = "br-usb-sandbox";};
    };

    # Offline KeePassXC database (vsock 14514); no network interface
    vault = {
      vsockCid = 213;
      storeTier = "infra";
      hasDisplay = false;
      subnet = "192.168.213"; # registry lookup only, no TAP
      label = "VAULT";
    };
  };

  module = {
    files = {
      hydrix.files.relay = {
        enable = true;
        meta = meta.files;
        inherit profilesDir;
        tasks = taskSlots;
        extraInterfaces =
          lib.optionalAttrs (present "usb-sandbox") {
            "usb-sandbox" = {
              tap = "mv-files-usb";
              mac = "02:00:00:02:6d:02";
              inherit (meta.usb-sandbox) subnet;
            };
          }
          // lib.optionalAttrs (present "hostsync") {
            "hostsync" = {
              tap = "mv-files-hsy";
              mac = "02:00:00:02:d6:02";
              inherit (meta.hostsync) subnet;
            };
          };
      };
    };

    gitsync = {
      imports =
        if reposModule != null
        then [reposModule]
        else [{hydrix.repos.entries = lib.mapAttrs (_: lib.mkDefault) repos;}];
      microvm.vsock.cid = meta.gitsync.vsockCid;
      microvm.interfaces = [
        {
          type = "tap";
          id = meta.gitsync.tapId;
          mac = meta.gitsync.tapMac;
        }
      ];
      hydrix.gitsync.agent.enable = true;
    };

    hostsync.hydrix.hostsync.agent = {
      enable = true;
      meta = meta.hostsync;
    };

    usb-sandbox.hydrix.usbSandbox = {
      enable = true;
      meta = meta.usb-sandbox;
    };

    # The database lives in ~/vault on the host, shared as /var/lib/vault (virtiofs, uid-squashed
    # to the host user). Set hydrix.vault.agent.keyFile in infra/vault/default.nix when the host
    # delivers a key file (hydrix.secrets.vaultKeyFile).
    vault = {
      config,
      lib,
      pkgs,
      ...
    }: let
      vaultDir = "/var/lib/vault";
    in {
      microvm.vsock.cid = meta.vault.vsockCid;
      # No network interface: the vault stays fully offline
      microvm.interfaces = lib.mkForce [];
      networking.useDHCP = lib.mkForce false;
      networking.firewall.enable = lib.mkForce false;
      # Nothing to do without interfaces; timesyncd would retry unreachable servers every
      # ~30s (periodic vCPU spikes). Guest time follows the host through kvm-clock.
      networking.useNetworkd = lib.mkForce false;
      systemd.network.enable = lib.mkForce false;
      services.resolved.enable = lib.mkForce false;
      services.timesyncd.enable = lib.mkForce false;

      microvm.mem = lib.mkForce 512;

      microvm.shares = [
        {
          tag = "vault-data";
          source = "/home/${config.hydrix.username}/vault";
          mountPoint = vaultDir;
          proto = "virtiofs";
          posixAcl = false; # required by uid translation
          extraArgs = config.hydrix.microvm.ownedShareArgs;
        }
      ];

      boot.kernelModules = ["vmw_vsock_virtio_transport"];

      hydrix.vault.agent = {
        enable = true;
        database = "${vaultDir}/Passwords.kdbx";
      };

      users.users.vault = {
        # Same uid as the host owner of its writable share (uid translation)
        uid = config.hydrix.microvm.hostOwner.uid;
        isSystemUser = true;
        group = "vault";
        home = vaultDir;
      };
      users.groups.vault = {};

      services.getty.autologinUser = "root";

      environment.systemPackages = with pkgs; [socat keepassxc coreutils gnugrep gnused];

      users.motd = ''

        +-------------------------------------------------+
        |  HYDRIX VAULT VM                                |
        +-------------------------------------------------+
        |  KeePassXC database, offline, vsock 14514       |
        |                                                 |
        |  From the host:                                 |
        |    vault          TUI: list, copy, add, edit    |
        |    vault status   Locked or unlocked            |
        |    Mod+P          Quick picker                  |
        +-------------------------------------------------+

      '';
    };
  };
in {
  core = ["router" "router-stable" "hostroute" "builder" "builder-infra" "builder-profile"];
  optional = ["files" "gitsync" "hostsync" "usb-sandbox" "vault"];
  inherit meta module;
}
