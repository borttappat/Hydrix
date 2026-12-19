# Host Networking - Bridges and routing for VM isolation
#
# Reads from hydrix.networking.*
{ config, lib, pkgs, ... }:

let
  cfg = config.hydrix;
  netCfg = cfg.networking;
  routerCfg = cfg.router;

  # Generate bridge config from built-in list, plus the host bridge when it is
  # renamed away from the default list (hydrix.networking.hostBridge)
  bridgeConfigs = lib.genAttrs
    (lib.unique (netCfg.bridges ++ lib.optional cfg.hostroute.enable netCfg.hostBridge))
    (br: { interfaces = []; });

  # Extra bridges from user-defined profiles (those with a new subnet + routerTap)
  extraBridgeConfigs = lib.genAttrs
    (map (n: "br-${n.name}") netCfg.extraNetworks)
    (_: { interfaces = []; });

  # Bridges from infra VM tapBridges — auto-discovers usb-sandbox, files, and any
  # future user infra VM without requiring changes to the default bridges list.
  infraBridgeConfigs = lib.genAttrs
    (lib.unique (lib.attrValues netCfg.infraTapBridges))
    (_: { interfaces = []; });

  # WAN bridge for ethernet WAN mode (macvtap): physical NIC is a member so
  # the router VM's mv-router-wan TAP shares the same L2 segment and can DHCP.
  ethernetWanEnabled =
    routerCfg.wan.mode == "macvtap" ||
    (routerCfg.wan.mode == "auto" && cfg.hardware.vfio.wifiPciAddress == "");
  wanBridgeConfig = lib.optionalAttrs ethernetWanEnabled {
    br-wan = {
      interfaces = lib.optional (routerCfg.wan.device != null) routerCfg.wan.device;
    };
  };

in {
  config = lib.mkIf (cfg.isHost && cfg.router.type != "none") {
    # Disable NetworkManager - router VM handles networking
    networking.networkmanager.enable = lib.mkForce false;
    networking.useDHCP = lib.mkForce false;

    # Create bridges (built-in + user-defined extra networks + infra VMs + WAN if ethernet mode)
    networking.bridges = bridgeConfigs // extraBridgeConfigs // infraBridgeConfigs // wanBridgeConfig;

    # Host IP, gateway and DNS live on br-host (routed through microvm-hostroute).
    # The host NEVER holds an IP on br-mgmt (router-vm's management bridge): when
    # microvm-hostroute is DOWN, br-host has zero peers and no L2/L3 path exists
    # between host and router. Starting hostroute (`hostnet on`) brings up host
    # internet without reconfiguring host networking or switching specialisations.
    networking.interfaces = lib.mapAttrs (_: _: { useDHCP = false; })
      (bridgeConfigs // extraBridgeConfigs // infraBridgeConfigs // wanBridgeConfig)
      // lib.optionalAttrs cfg.hostroute.enable {
        "${netCfg.hostBridge}" = {
          useDHCP = false;
          ipv4.addresses = [{
            address = netCfg.hostBridgeIp;
            prefixLength = 24;
          }];
        };
      }
      # Explicitly declare the WAN physical device so network-setup brings it up
      # and NixOS's scripted networking properly enslaves it to br-wan.
      // lib.optionalAttrs (ethernetWanEnabled && routerCfg.wan.device != null) {
        "${routerCfg.wan.device}".useDHCP = false;
      };

    networking.defaultGateway = lib.mkIf cfg.hostroute.enable {
      address = netCfg.hostGatewayIp;
      interface = netCfg.hostBridge;
    };

    networking.nameservers = lib.mkIf cfg.hostroute.enable [ netCfg.hostGatewayIp ];

    # NixOS's network-setup silently skips bridge member enslaving in some cases.
    # This service runs after network-setup and guarantees the WAN device is
    # enslaved to br-wan before any microVMs start.
    systemd.services.wan-bridge-member = lib.mkIf (ethernetWanEnabled && routerCfg.wan.device != null) {
      description = "Enslave ${routerCfg.wan.device} to br-wan";
      after = [ "network-setup.service" ];
      before = [ "microvm@.service" "network-online.target" ];
      wantedBy = [ "network-online.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [ pkgs.iproute2 ];
      script = ''
        ip link set ${routerCfg.wan.device} master br-wan 2>/dev/null || true
        ip link set ${routerCfg.wan.device} up
      '';
    };

    # NOTE: No default gateway in base config.
    # Base config = lockdown mode (host has no internet access).
    # The 'administrative' specialisation adds the default gateway.

    # Disable IPv6 link-local on all VM bridges — host has no IPv6 VM networking
    # and link-local addresses would otherwise make the host reachable at L3.
    boot.kernel.sysctl = lib.genAttrs
      (map (br: "net.ipv6.conf.${br}.disable_ipv6")
        (netCfg.bridges
         ++ lib.unique (lib.attrValues netCfg.infraTapBridges)
         ++ map (n: "br-${n.name}") netCfg.extraNetworks))
      (_: 1) // {
      # The host never routes: VM traffic goes through the router VM, and
      # standalone libvirt VMs attach to router-served bridges.
      "net.ipv4.ip_forward" = lib.mkDefault 0;
    };

    # No VM can open a connection to the host over a VM bridge. A chain of its
    # own ahead of the NixOS firewall, so a port opened there (allowedTCPPorts,
    # openFirewall) never reaches the bridges. Replies to host-initiated
    # connections (the gateway in administrative mode) pass.
    networking.nftables.tables.hydrix-vm-isolation = let
      allBridges = lib.unique (
        netCfg.bridges
        ++ [ netCfg.hostBridge ]
        ++ lib.attrValues netCfg.infraTapBridges
        ++ map (n: "br-${n.name}") netCfg.extraNetworks
        ++ lib.optionals ethernetWanEnabled [ "br-wan" ]);
    in {
      family = "inet";
      content = ''
        chain input {
          type filter hook input priority filter - 1; policy accept;
          ct state established,related accept
          iifname { ${lib.concatMapStringsSep ", " (br: ''"${br}"'') allBridges} } drop
        }
      '';
    };

  };
}
