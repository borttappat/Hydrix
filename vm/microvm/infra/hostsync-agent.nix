# Hostsync Infra VM Agent (hydrix.hostsync.agent)
#
# Receives encrypted file transfers through the files VM and decrypts them into
# a virtiofs-shared host inbox (~/vm-inbox on the host -> /mnt/host-inbox in VM).
# Imported by microvm-infra-base.nix; inactive unless hydrix.hostsync.agent.enable = true.
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.hostsync.agent;
  meta = cfg.meta;
  hostUsername = config.hydrix.username;
in {
  options.hydrix.hostsync.agent = {
    enable = lib.mkEnableOption "Hydrix hostsync secure host file inbox VM";

    meta = lib.mkOption {
      type = lib.types.attrs;
      default = {};
      description = "Metadata attrset from infra/hostsync/meta.nix (vsockCid, tapId, tapMac, subnet).";
    };

    hostDir = lib.mkOption {
      type = lib.types.str;
      default = "/home/${hostUsername}/vm-inbox";
      defaultText = lib.literalExpression ''"/home/''${config.hydrix.username}/vm-inbox"'';
      description = "Host directory shared into the hostsync VM via virtiofs.";
    };

    mountPoint = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/host-inbox";
      description = "Mount point for the host inbox inside the hostsync VM.";
    };

    memory = lib.mkOption {
      type = lib.types.int;
      default = 256;
      description = "Memory allocation in MB for the hostsync VM.";
    };
  };

  config = lib.mkIf cfg.enable {
    hydrix.files.agent = {
      enable = lib.mkDefault true;
      root = cfg.mountPoint;
      user = "hostsync";
      openFirewall = false;
    };
    hydrix.networking.vmSubnet = meta.subnet;

    microvm.vsock.cid = meta.vsockCid;
    microvm.interfaces = [
      {
        type = "tap";
        id = meta.tapId;
        mac = meta.tapMac;
      }
    ];
    microvm.mem = lib.mkDefault cfg.memory;

    microvm.shares = [
      {
        tag = "host-inbox";
        source = cfg.hostDir;
        mountPoint = cfg.mountPoint;
        proto = "virtiofs";
        posixAcl = false; # required by uid translation
        extraArgs = config.hydrix.microvm.ownedShareArgs;
      }
    ];

    boot.kernelModules = ["vmw_vsock_virtio_transport"];
    networking.useDHCP = lib.mkForce false;

    systemd.network = {
      enable = true;
      networks."10-hostsync" = {
        matchConfig.MACAddress = meta.tapMac;
        address = ["${meta.subnet}.${toString meta.vsockCid}/24"];
        linkConfig.RequiredForOnline = "no";
      };
    };

    # Only the files VM (.2 on this bridge) may reach port 8888.
    networking.nftables = {
      enable = true;
      tables."hostsync" = {
        family = "inet";
        content = ''
          chain input {
            type filter hook input priority filter; policy drop;
            iif lo accept
            ct state established,related accept
            ct state invalid drop
            ip protocol icmp accept
            ip saddr ${meta.subnet}.2 tcp dport 8888 accept
          }
          chain forward {
            type filter hook forward priority filter; policy drop;
          }
        '';
      };
    };

    users.users.hostsync = {
      uid = config.hydrix.microvm.hostOwner.uid;
      isNormalUser = true;
      extraGroups = [];
      password = "hostsync";
      home = "/home/hostsync";
    };
    services.getty.autologinUser = lib.mkDefault "hostsync";
  };
}
