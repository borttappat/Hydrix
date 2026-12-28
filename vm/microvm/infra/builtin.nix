# Hydrix's built-in infra VMs: identity (CID, TAPs, subnets, store tier) and wiring.
#
# hydrix.lib.mkFlake builds every `core` VM, and each optional one that some machine turns on
# with hydrix.infra.<name>.enable. A hydrix-config's infra/<name>/default.nix is added on top
# of a built-in VM's own module (extra packages, local settings); an infra/<name>/meta.nix is
# merged over its meta. CIDs 200-218 stay reserved whether or not a VM is built.
#
#   profiles     profile name -> meta.nix attrset (profiles/*/meta.nix)
#   profilesDir  the hydrix-config's profiles/ (the transfer relay reads it), or null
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
  transferProfiles = lib.filterAttrs (_: m: m.transferAccess or true) profiles;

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

    # Rootless host <-> router gate (br-host <-> gate <-> br-mgmt); host store, storeOnDisk
    gate = {
      vsockCid = 218;
      label = "GATE";
      hasDisplay = false;
      builtinVm = true;
      tapBridges = {
        "mv-gate-in" = "br-host";
        "mv-gate-out" = "br-mgmt";
      };
    };

    # Builds for the isolated host; network shared with the git VM and the tier supply VMs
    supply = {
      vsockCid = 210;
      label = "SUPPLY";
      hasDisplay = false;
      builtinVm = true;
      routerTap = "mv-router-bldr";
      subnet = "192.168.210";
    };

    # Builds the infra store tier (/var/lib/hydrix/stores/infra)
    supply-infra = {
      vsockCid = 217;
      label = "SUPPLY-INFRA";
      hasDisplay = false;
      builtinVm = true;
      buildsTier = "infra";
      bridge = "br-supply";
      tapId = "mv-supply-infra";
      tapMac = "02:00:00:02:17:01";
      subnet = "192.168.210";
    };

    # Builds the profile store tier (/var/lib/hydrix/stores/profile)
    supply-profile = {
      vsockCid = 216;
      label = "SUPPLY-PROFILE";
      hasDisplay = false;
      builtinVm = true;
      buildsTier = "profile";
      bridge = "br-supply";
      tapId = "mv-supply-prof";
      tapMac = "02:00:00:02:16:01";
      subnet = "192.168.210";
    };

    # Encrypted inter-VM file transfer relay: a TAP on every profile and task bridge
    transfer = {
      vsockCid = 212;
      storeTier = "infra";
      hasDisplay = false;
      subnet = "192.168.212";
      tapId = "mv-xfer";
      tapMac = "02:00:00:02:00:01";
      routerTap = "mv-router-xfer";
      tapBridges =
        {"mv-xfer" = "br-transfer";}
        // lib.mapAttrs' (n: m: lib.nameValuePair "mv-xfer-${abbrev4 n}" m.bridge) transferProfiles
        // builtins.listToAttrs (map (t: lib.nameValuePair "mv-xfer-${t.name}" t.bridge) taskSlots)
        // lib.optionalAttrs (present "usb") {"mv-xfer-usb" = "br-usb";}
        // lib.optionalAttrs (present "inbox") {"mv-xfer-inbox" = "br-inbox";};
    };

    # Pushes and pulls the host's clones (the only VM with the GitHub key)
    git = {
      vsockCid = 211;
      storeTier = "infra";
      hasDisplay = false;
      bridge = "br-supply";
      tapId = "mv-git";
      tapMac = "02:00:00:02:11:01";
      subnet = "192.168.210";
      label = "GIT";
      tapBridges = {"mv-git" = "br-supply";};
    };

    # Host file inbox: decrypts transfers from the transfer relay into ~/vm-inbox; no internet
    inbox = {
      vsockCid = 214;
      storeTier = "infra";
      hasDisplay = false;
      subnet = "192.168.214";
      tapId = "mv-inbox";
      tapMac = "02:00:00:02:d6:01";
      label = "INBOX";
      transferAgent = true;
      tapBridges = {"mv-inbox" = "br-inbox";};
    };

    # Ephemeral VM for USB storage (usb attach <busid> usb); reachable by the transfer relay only
    usb = {
      vsockCid = 209;
      storeTier = "infra";
      hasDisplay = false;
      transferAgent = true;
      usbPassthrough = true;
      bridge = "br-usb";
      tapId = "mv-usb";
      tapMac = "02:00:00:02:6d:01";
      subnet = "192.168.209";
      label = "USB";
      description = "Ephemeral VM for safe USB storage device handling";
      tapBridges = {"mv-usb" = "br-usb";};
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
    transfer = {
      hydrix.transfer.relay = {
        enable = true;
        meta = meta.transfer;
        inherit profilesDir;
        tasks = taskSlots;
        extraInterfaces =
          lib.optionalAttrs (present "usb") {
            "usb" = {
              tap = "mv-xfer-usb";
              mac = "02:00:00:02:6d:02";
              inherit (meta.usb) subnet;
            };
          }
          // lib.optionalAttrs (present "inbox") {
            "inbox" = {
              tap = "mv-xfer-inbox";
              mac = "02:00:00:02:d6:02";
              inherit (meta.inbox) subnet;
            };
          };
      };
    };

    git = {
      imports =
        if reposModule != null
        then [reposModule]
        else [{hydrix.repos.entries = lib.mapAttrs (_: lib.mkDefault) repos;}];
      microvm.vsock.cid = meta.git.vsockCid;
      microvm.interfaces = [
        {
          type = "tap";
          id = meta.git.tapId;
          mac = meta.git.tapMac;
        }
      ];
      hydrix.git.agent.enable = true;
    };

    inbox.hydrix.inbox.agent = {
      enable = true;
      meta = meta.inbox;
    };

    usb.hydrix.usb = {
      enable = true;
      meta = meta.usb;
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
  core = ["router" "router-stable" "gate" "supply" "supply-infra" "supply-profile"];
  optional = ["transfer" "git" "inbox" "usb" "vault"];
  inherit meta module;
}
