# Router VM: your settings on top of Hydrix's built-in router (always built).
# DNS servers, firewall, extra packages; VPN config goes in vpn/mullvad.nix
#
# No timers on the router: WiFi state follows nl80211/NetworkManager events
# (router-netlink-poller), throughput and WireGuard are read per request by
# router-stats-server. hydrix.router.polling.{enableNetStats,enableWgStatus}
# turn either piece off.
{ pkgs, ... }: {
  # Run on the router for each Mullvad conf from secrets/mullvad.yaml (stdin to
  # stdout): Table = off for the per-network policy routing, IPv4 address only
  # (the router has no IPv6), no DNS (dnsmasq and the in-tunnel resolver).
  hydrix.router.vpn.mullvad.processScript = ''
    sed -e '/^\[Interface\]/a Table = off' -e '/^Address/s/,.*$//' -e '/^DNS/d'
  '';

  hydrix.router.microvm = {
    # Extra packages available inside the router VM
    # extraPackages = [ pkgs.tcpdump pkgs.mtr ];

    dnsmasq = {
      servers = [ "1.1.1.1" "8.8.8.8" ];
      enableDhcpLogging = false;
    };

    firewall = {
      # Subnets that can reach each other (cross-VM access)
      sharedSubnets = [];

      # Scoped cross-VM access exceptions (IP/CIDR based): allow a source
      # subnet to reach a specific destination IP on specific ports, without
      # opening full inter-VM access like sharedSubnets does. Can also be set
      # from machine config instead: routerConfigs in flake.nix re-threads
      # hydrix.router.microvm.firewall.allowedAccessTo from the host machine
      # config automatically.
      # VMs use the static address <subnet>.<CID>, e.g. 192.168.107.107.
      # allowedAccessTo = [
      #   { from = "192.168.103.0/24"; to = "192.168.107.107"; ports = [ 8096 ]; }
      # ];
    };
  };

  # Standing port forwards from the router uplink's LAN (the home/hotel
  # network) to a VM, e.g. a media server for a TV. Same mechanism as the
  # host's `pentest-lan forward add`: DNAT on the uplink, replies routed back
  # past the VM's VPN table, so the target may exit through Mullvad. VM
  # networks otherwise cannot reach that LAN, and it cannot reach them.
  # hydrix.router.lanControl.forwards = [
  #   { cid = 107; port = 8096; }   # -> 192.168.107.107:8096
  # ];
}
