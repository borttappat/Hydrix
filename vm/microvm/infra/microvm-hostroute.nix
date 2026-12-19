# MicroVM Hostroute Module - Rootless, ephemeral host-to-router gateway
#
# Sits as an isolated Layer-3 middle layer between the host (br-host) and the
# router VM (br-mgmt):
#   Host (192.168.99.1) <-- br-host --> hostroute-vm (192.168.99.253 / 192.168.100.2)
#                       <-- br-mgmt --> router-vm / router-stable (192.168.100.253)
#
# Security properties:
#   - When DOWN (default at boot): br-host has zero peers and host has no IP on
#     br-mgmt, so no L2 or L3 path exists between host and router.
#   - Host-side rootless: QEMU runs as unprivileged `microvm:kvm`; `storeOnDisk = true`
#     with `shares = []` eliminates host-root `virtiofsd` completely.
#   - Guest-side rootless / zero-parser: no sudo, no SUID wrappers, locked root,
#     no interactive login shell, no Nix, no userspace DNS/proxy daemon — pure
#     kernel nftables stateful forwarding, anti-spoofing, NAT, MSS clamping, and
#     DNS DNAT directly to the router.
#   - Ephemeral: tmpfs root, zero persistent volumes; stopping kills all conntrack
#     state immediately.
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}: let
  netCfg = config.hydrix.networking;
  vmName = config.networking.hostName;

  hostBridgeIp = netCfg.hostBridgeIp; # 192.168.99.1 (host)
  hostGatewayIp = netCfg.hostGatewayIp; # 192.168.99.253 (hostroute downstream)
  upstreamIp = netCfg.hostrouteUpstreamIp; # 192.168.100.2 (hostroute upstream)
  routerIp = netCfg.routerIp; # 192.168.100.253 (router/router-stable)
  switchPort = netCfg.vsockPorts.switch;

  inTap = "mv-hostrt-in";
  outTap = "mv-hostrt-out";
  inMac = "02:00:00:02:da:01";
  outMac = "02:00:00:02:da:02";

  # Tiny read-only vsock status responder so `shard -s hostroute` detects boot
  # readiness in ~2s and protects the known-good generation without needing root
  # or a live-switch daemon inside the VM.
  statusResponder = pkgs.writeShellScript "hostroute-status-reply" ''
    read -r -t 2 cmd || exit 0
    case "$cmd" in
      STATUS)
        cur=$(${pkgs.coreutils}/bin/readlink -f /run/current-system 2>/dev/null || true)
        printf 'CURRENT %s\nBOOTED %s\nPROFILE hostroute\n' "$cur" "$cur"
        ;;
      *)
        printf 'ERR read-only\n'
        ;;
    esac
  '';
in {
  imports = [
    ../../options.nix
    (modulesPath + "/profiles/qemu-guest.nix")
  ];

  config = {
    networking.hostName = lib.mkDefault "microvm-hostroute";
    system.stateVersion = lib.mkDefault "25.05";
    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

    microvm = {
      hypervisor = "qemu";
      qemu.machine = "microvm";
      qemu.serialConsole = false;
      vcpu = lib.mkDefault 1;
      mem = lib.mkDefault 192;
      balloon = lib.mkDefault true;
      deflateOnOOM = lib.mkDefault true;
      graphics.enable = false;

      # Self-contained read-only squashfs store disk: eliminates host-root virtiofsd
      # completely and exposes zero host filesystems to the guest.
      storeOnDisk = true;
      storeDiskType = "squashfs";
      shares = [];
      volumes = [];

      vsock.cid = lib.mkDefault 218;

      interfaces = [
        {
          type = "tap";
          id = inTap;
          mac = inMac;
        }
        {
          type = "tap";
          id = outTap;
          mac = outMac;
        }
      ];

      # Output-only serial console to host journal/console.sock (no interactive getty)
      qemu.extraArgs = [
        "-vga"
        "none"
        "-display"
        "none"
        "-chardev"
        "socket,id=console,path=/var/lib/microvms/${vmName}/console.sock,server=on,wait=off"
        "-serial"
        "chardev:console"
      ];
    };

    boot.initrd.availableKernelModules = [
      "virtio_balloon"
      "virtio_blk"
      "virtio_pci"
      "virtio_ring"
      "virtio_net"
      "squashfs"
      "loop"
    ];
    boot.kernelParams = [
      "8250.nr_uarts=1"
      "console=ttyS0,115200n8"
      "edd=off"
      "quiet"
    ];

    # Zero interactive login, zero sudo, zero SUID wrappers, zero Nix
    nix.enable = false;
    security.sudo.enable = false;
    security.polkit.enable = false;
    security.wrappers = lib.mkForce {};
    users.mutableUsers = false;
    users.allowNoPasswordLogin = true;
    users.users.root.hashedPassword = "!";
    systemd.services."serial-getty@ttyS0".enable = false;
    systemd.services."getty@tty1".enable = false;
    systemd.services."autovt@".enable = false;

    # Keep closure minimal
    documentation.enable = false;
    services.qemuGuest.enable = false;

    # No NTP: the guest clock comes from kvm-clock, and the output chain drops it anyway
    services.timesyncd.enable = false;

    # Deterministic interface naming + static IPs (no DHCP client needed)
    networking = {
      useDHCP = false;
      enableIPv6 = false;
      networkmanager.enable = false;
      firewall.enable = false; # Handled directly by strict nftables table below
      nftables = {
        enable = true;
        tables.hostroute = {
          family = "inet";
          content = ''
            chain prerouting {
              type nat hook prerouting priority dstnat; policy accept;
              # Forward host DNS directly to router-vm in kernel (no userspace DNS daemon)
              iifname "${inTap}" ip saddr ${hostBridgeIp} ip daddr ${hostGatewayIp} \
                meta l4proto { tcp, udp } th dport 53 dnat ip to ${routerIp}:53
            }

            chain input {
              type filter hook input priority filter; policy drop;
              iif lo accept
              ct state established,related accept
              ct state invalid drop
              # Allow host to ping its gateway for diagnostics/health checks
              iifname "${inTap}" ip saddr ${hostBridgeIp} ip protocol icmp limit rate 10/second accept
            }

            # hostroute originates nothing: only replies (pings from the host) and
            # ICMP errors for forwarded traffic, both tracked by conntrack
            chain output {
              type filter hook output priority filter; policy drop;
              oif lo accept
              ct state established,related accept
            }

            chain forward {
              type filter hook forward priority filter; policy drop;
              ct state established,related accept
              ct state invalid drop

              # Strict anti-spoof: only the declared host IP may originate traffic on br-host
              iifname "${inTap}" ip saddr != ${hostBridgeIp} drop

              # Clamp TCP MSS to egress MTU to prevent PMTU blackholes
              iifname "${inTap}" oifname "${outTap}" \
                tcp flags syn tcp option maxseg size set rt mtu

              # Allow host-initiated egress to router-vm only; all unsolicited upstream->host is dropped
              iifname "${inTap}" oifname "${outTap}" accept
            }

            chain postrouting {
              type nat hook postrouting priority srcnat; policy accept;
              # Masquerade host traffic onto br-mgmt so router-vm's anti-spoof rules hold untouched
              oifname "${outTap}" masquerade
            }
          '';
        };
      };
    };

    systemd.network = {
      enable = true;
      links = {
        "10-${inTap}" = {
          matchConfig.MACAddress = inMac;
          linkConfig.Name = inTap;
        };
        "10-${outTap}" = {
          matchConfig.MACAddress = outMac;
          linkConfig.Name = outTap;
        };
      };
      networks = {
        "20-${inTap}" = {
          matchConfig.Name = inTap;
          networkConfig = {
            Address = "${hostGatewayIp}/24";
            ConfigureWithoutCarrier = true;
          };
        };
        "20-${outTap}" = {
          matchConfig.Name = outTap;
          networkConfig = {
            Address = "${upstreamIp}/24";
            Gateway = routerIp;
            ConfigureWithoutCarrier = true;
          };
        };
      };
    };

    # Kernel forwarding + network stack hardening
    boot.kernel.sysctl = {
      "net.ipv4.ip_forward" = 1;
      "net.ipv4.conf.all.forwarding" = 1;
      "net.ipv4.conf.all.rp_filter" = 1;
      "net.ipv4.conf.default.rp_filter" = 1;
      "net.ipv4.conf.all.accept_redirects" = 0;
      "net.ipv4.conf.default.accept_redirects" = 0;
      "net.ipv4.conf.all.send_redirects" = 0;
      "net.ipv4.conf.default.send_redirects" = 0;
      "net.ipv4.conf.all.accept_source_route" = 0;
      "net.ipv4.conf.default.accept_source_route" = 0;
      "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
      "net.ipv4.icmp_ignore_bogus_error_responses" = 1;
      "net.ipv4.tcp_syncookies" = 1;
      "net.ipv4.tcp_rfc1337" = 1;
      "net.ipv6.conf.all.disable_ipv6" = 1;
      "net.ipv6.conf.default.disable_ipv6" = 1;
    };

    # Unprivileged, zero-capability read-only vsock STATUS responder
    systemd.services.hostroute-status = {
      description = "Unprivileged read-only vsock status responder for hostroute";
      wantedBy = ["multi-user.target"];
      after = ["nftables.service" "systemd-networkd.service"];
      serviceConfig = {
        ExecStart = "${pkgs.socat}/bin/socat VSOCK-LISTEN:${toString switchPort},reuseaddr,fork EXEC:${statusResponder}";
        Restart = "always";
        RestartSec = "1s";
        DynamicUser = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = ["AF_VSOCK"];
        SystemCallFilter = ["@system-service" "~@privileged"];
      };
    };
  };
}
