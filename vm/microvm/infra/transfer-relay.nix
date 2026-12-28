# Filesharing Relay Infra VM (hydrix.transfer.relay)
#
# Streams ciphertext from the source VM's port 8888 straight to the destination's:
# holds no key and stores nothing (tmpfs root, no volumes).
# Imported by microvm-infra-base.nix; inactive unless hydrix.transfer.relay.enable = true.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.transfer.relay;
  meta = cfg.meta;

  abbrev = n: builtins.substring 0 4 n;

  profileIfaceMap =
    if cfg.profilesDir == null || !builtins.pathExists cfg.profilesDir
    then {}
    else let
      profileNames = builtins.attrNames (builtins.readDir cfg.profilesDir);
      validProfiles =
        builtins.filter (
          n:
            builtins.pathExists (cfg.profilesDir + "/${n}/meta.nix")
            && (import (cfg.profilesDir + "/${n}/meta.nix")).transferAccess or true
        )
        profileNames;
    in
      builtins.listToAttrs (map (
          name: let
            pmeta = import (cfg.profilesDir + "/${name}/meta.nix");
            cidN = lib.fixedWidthString 2 "0" (toString (pmeta.vsockCid - 100));
          in
            lib.nameValuePair name {
              tap = "mv-xfer-${abbrev name}";
              mac = "02:00:00:02:${cidN}:01";
              subnet = pmeta.subnet;
            }
        )
        validProfiles);

  taskIfaceMap = builtins.listToAttrs (map (t:
    lib.nameValuePair t.name {
      tap = "mv-xfer-${t.name}";
      mac = "02:00:00:02:${toString (t.vsockCid - 100)}:01";
      inherit (t) subnet;
    })
  cfg.tasks);

  ifaceMap = profileIfaceMap // taskIfaceMap // cfg.extraInterfaces;

  extraInterfaces =
    lib.mapAttrsToList (_: i: {
      type = "tap";
      id = i.tap;
      mac = i.mac;
    })
    ifaceMap;

  xfer = config.hydrix.microvm.xfer;

  transferAgentScript = pkgs.writeShellScript "microvm-transfer-agent" ''
    set -euo pipefail
    X() { ${xfer} --state /run/microvm-transfer-agent "$@"; }
    read -r CMD A1 A2 _ || exit 0

    case "$CMD" in
      RELAY)
        X relay --src="$A1:8888" --dst="$A2:8888"
        ;;
      ABORT)
        X abort --root /run/microvm-transfer-agent
        ;;
      PING)
        echo "PONG"
        ;;
      SHUTDOWN)
        echo "OK"
        exit 0
        ;;
      *)
        echo "ERROR: unknown command: $CMD"
        exit 1
        ;;
    esac
  '';
in {
  options.hydrix.transfer.relay = {
    enable = lib.mkEnableOption "Hydrix encrypted inter-VM transfer relay agent (vsock:14505)";

    meta = lib.mkOption {
      type = lib.types.attrs;
      default = {};
      description = "Metadata attrset from infra/transfer/meta.nix (vsockCid, tapId, tapMac, subnet).";
    };

    profilesDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to user profiles/ directory for auto-discovering participating profile bridges.";
    };

    tasks = lib.mkOption {
      type = lib.types.listOf lib.types.attrs;
      default =
        if cfg.tasksFile != null && builtins.pathExists cfg.tasksFile
        then import cfg.tasksFile
        else [];
      defaultText = lib.literalExpression "import tasksFile, or []";
      description = "Task slots (name, vsockCid, subnet) the relay gets an interface on; set by hydrix.lib.mkFlake.";
    };

    tasksFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Path to a file evaluating to the task slot list (an old tasks/slots.nix); `tasks` supersedes it.";
    };

    extraInterfaces = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          tap = lib.mkOption {type = lib.types.str;};
          mac = lib.mkOption {type = lib.types.str;};
          subnet = lib.mkOption {type = lib.types.str;};
        };
      });
      default = {};
      description = "Additional infra VM bridge interfaces participating in file transfer (e.g. usb, inbox).";
    };

    memory = lib.mkOption {
      type = lib.types.int;
      default = 512;
      description = "Memory allocation in MB for the transfer relay VM.";
    };
  };

  config = lib.mkIf cfg.enable {
    microvm.vsock.cid = meta.vsockCid;
    microvm.interfaces =
      [
        {
          type = "tap";
          id = meta.tapId;
          mac = meta.tapMac;
        }
      ]
      ++ extraInterfaces;

    microvm.mem = lib.mkDefault cfg.memory;
    microvm.volumes = lib.mkForce [];

    boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;
    boot.kernelModules = ["vmw_vsock_virtio_transport"];

    networking.useDHCP = lib.mkForce false;

    systemd.network = {
      enable = true;
      networks =
        {
          "10-transfer-home" = {
            matchConfig.MACAddress = meta.tapMac;
            address = ["${meta.subnet}.10/24"];
            linkConfig.RequiredForOnline = "no";
          };
        }
        // lib.mapAttrs' (name: i:
          lib.nameValuePair "20-transfer-${name}" {
            matchConfig.MACAddress = i.mac;
            address = ["${i.subnet}.2/24"];
            linkConfig.RequiredForOnline = "no";
          })
        ifaceMap;
    };

    boot.kernel.sysctl."net.ipv4.ip_forward" = 0;

    networking.nftables = {
      enable = true;
      tables."transfer-vm" = {
        family = "inet";
        content = ''
          chain input {
            type filter hook input priority filter; policy drop;
            iif lo accept
            ct state established,related accept
            ct state invalid drop
            ip protocol icmp accept
          }
          chain forward {
            type filter hook forward priority filter; policy drop;
          }
        '';
      };
    };

    systemd.services.microvm-transfer-agent = {
      description = "Transfer VM vsock agent (port 14505)";
      wantedBy = ["multi-user.target"];
      after = ["local-fs.target"];
      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = "1s";
        User = "transfer";
        Group = "users";
        RuntimeDirectory = "microvm-transfer-agent";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = ["AF_INET" "AF_VSOCK" "AF_UNIX"];
        SystemCallFilter = ["@system-service" "~@privileged"];
        ExecStart = "${pkgs.socat}/bin/socat VSOCK-LISTEN:14505,reuseaddr,fork EXEC:${transferAgentScript}";
      };
    };

    environment.systemPackages = with pkgs; [
      iproute2
      htop
    ];

    users.users.transfer = {
      isNormalUser = true;
      extraGroups = [];
      password = "transfer";
      home = "/home/transfer";
    };
    services.getty.autologinUser = lib.mkDefault "transfer";
  };
}
