# Tor VM, fail closed (options: vm/options.nix, hydrix.tor.hardening.*)
#
# Imported by microvm-profile-base.nix; inactive unless hydrix.tor.hardening.enable = true.
# Every packet a process sends to the network goes through Tor or is dropped:
#   - TCP is redirected to Tor's TransPort (9040), DNS (UDP 53) to its DNSPort (9053);
#   - an nftables output policy drops everything else (UDP, ICMP, QUIC, IPv6), except
#     loopback and Tor's own traffic (uid tor);
#   - the rules load before systemd-networkd, which requires them: no rules, no network.
# Browsers use the SOCKS port (socks5h, remote DNS) for stream isolation. vsock (waypipe,
# metrics, notifications) is not IP and is untouched.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.tor.hardening;
  staticIp = config.hydrix.microvm.staticIp or null;
  gateway =
    if staticIp == null
    then null
    else "${lib.concatStringsSep "." (lib.take 3 (lib.splitString "." staticIp))}.253";

  transports = {
    obfs4 = "obfs4 exec ${pkgs.obfs4}/bin/lyrebird";
    meek-azure = "meek_lite exec ${pkgs.obfs4}/bin/lyrebird";
    snowflake = "snowflake exec ${pkgs.snowflake}/bin/client";
  };

  # "Bridge <line>" or "<line>", one per line; comments and blank lines skipped.
  bridgeLines =
    map (l: lib.removePrefix "Bridge " (lib.trim l))
    (builtins.filter (l: lib.trim l != "" && !(lib.hasPrefix "#" (lib.trim l)))
      (lib.splitString "\n" cfg.customBridges));
  useBridges = bridgeLines != [];

  ruleset = pkgs.writeText "hydrix-tor.nft" ''
    table inet hydrix_tor
    delete table inet hydrix_tor
    table inet hydrix_tor {
      chain nat_out {
        type nat hook output priority -100; policy accept;
        meta skuid "tor" return
        oifname "lo" return
        meta nfproto ipv4 udp dport 53 redirect to :9053
        meta nfproto ipv4 meta l4proto tcp redirect to :9040
      }
      # oifname is the interface before nat_out rewrote the destination, so redirected
      # packets are accepted by their NAT state, not as loopback.
      chain filter_out {
        type filter hook output priority 0; policy drop;
        oifname "lo" accept
        ct status dnat accept
        meta skuid "tor" accept
      }
    }
  '';

  torStatus = pkgs.writeShellScriptBin "tor-status" ''
    if systemctl is-active --quiet tor; then
      echo "tor: running"
    else
      echo "tor: not running: no network in this VM (fail closed)"
    fi
    journalctl -u tor -o cat --no-pager 2>/dev/null | grep -o 'Bootstrapped [0-9]*%.*' | tail -n 1
    echo "exit check (check.torproject.org):"
    ${pkgs.curl}/bin/curl -s --max-time 30 https://check.torproject.org/api/ip || echo "  unreachable"
    echo
  '';
in {
  imports = [
    (lib.mkRemovedOptionModule ["hydrix" "tor" "hardening" "level"] ''
      It had no effect. A Tor VM now sends everything through Tor or drops it; remove the line.
    '')
  ];

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = staticIp != null;
        message = "hydrix.tor.hardening needs a static VM address (hydrix.microvm.staticIp): DHCP would be the one packet outside Tor, and the firewall drops it.";
      }
      {
        assertion = cfg.bridgeType == "none" || useBridges;
        message = "hydrix.tor.hardening.bridgeType = \"${cfg.bridgeType}\" needs bridge lines in hydrix.tor.hardening.customBridges (https://bridges.torproject.org/).";
      }
    ];

    # No-swap enforcement: sensitive Tor/browsing data should not live in compressed RAM,
    # and zram sizing at boot conflicts with elastic ballooning (hydrix.vmElastic).
    zramSwap.enable = lib.mkForce false;
    networking.enableIPv6 = lib.mkDefault false;

    services.tor = {
      enable = true;
      client = {
        enable = true;
        transparentProxy.enable = true;
        dns.enable = true;
      };
      settings =
        {
          # .onion names resolve to this range, which TransPort then carries.
          VirtualAddrNetworkIPv4 = "10.192.0.0/10";
        }
        // lib.optionalAttrs useBridges ({
            UseBridges = true;
            Bridge = bridgeLines;
          }
          // lib.optionalAttrs (cfg.bridgeType != "none") {
            ClientTransportPlugin = transports.${cfg.bridgeType};
          });
    };
    # Transports that resolve a front domain (meek, snowflake) ask the router directly: Tor's
    # own uid is outside the DNS redirect, and its namespace gets this resolv.conf.
    systemd.services.tor.serviceConfig.BindReadOnlyPaths = lib.mkIf (gateway != null) [
      "${pkgs.writeText "tor-resolv.conf" "nameserver ${gateway}\n"}:/etc/resolv.conf"
    ];

    # systemd-resolved asks Tor's DNSPort directly (a global server: per-link servers get a socket
    # bound to the interface, which the loopback redirect cannot reach). Programs that query a
    # server themselves are redirected to the DNSPort by the firewall.
    services.resolved.settings.Resolve = {
      DNS = ["127.0.0.1:9053"];
      FallbackDNS = lib.mkDefault [];
    };

    systemd.services.hydrix-tor-firewall = {
      description = "Tor VM: everything through Tor or dropped";
      wantedBy = ["sysinit.target"];
      before = ["network-pre.target"];
      wants = ["network-pre.target"];
      after = ["systemd-sysusers.service" "systemd-tmpfiles-setup.service"];
      unitConfig = {
        DefaultDependencies = false;
        RefuseManualStop = true;
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${pkgs.nftables}/bin/nft -f ${ruleset}";
      };
    };
    systemd.services.systemd-networkd = {
      requires = ["hydrix-tor-firewall.service"];
      after = ["hydrix-tor-firewall.service"];
    };

    environment.systemPackages = [
      torStatus
      pkgs.nftables # sudo nft list ruleset
      (pkgs.writeShellScriptBin "fetch-tor-bridges" ''
        echo "Get bridge lines from https://bridges.torproject.org/ (or email"
        echo "bridges@torproject.org from a Gmail or Riseup address, body: get transport obfs4)."
        echo "Put them in hydrix.tor.hardening.customBridges, set bridgeType, rebuild this VM."
      '')
    ];

    # Tor Browser uses this VM's Tor (SOCKS) instead of starting its own, which would run Tor
    # over Tor through the transparent proxy.
    environment.sessionVariables = {
      TOR_PROVIDER = "none";
      TOR_SKIP_LAUNCH = "1";
      TOR_SOCKS_HOST = "127.0.0.1";
      TOR_SOCKS_PORT = "9050";
    };

    # Firefox: SOCKS with remote DNS (stream isolation, no local lookups), WebRTC off.
    programs.firefox = lib.mkIf config.programs.firefox.enable {
      policies = {
        DisableTelemetry = lib.mkDefault true;
        DisableFirefoxScreenshots = lib.mkDefault true;
        Proxy = {
          Mode = "manual";
          SOCKSProxy = "127.0.0.1:9050";
          SOCKSVersion = 5;
          UseProxyForDNS = true;
          Locked = true;
        };
        Preferences."media.peerconnection.enabled" = {
          Value = false;
          Status = "locked";
        };
      };
    };
  };
}
