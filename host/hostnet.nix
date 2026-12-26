# Host Network Gate (`hostroute` single-entry architecture)
#
# Architecture:
#   SINGLE BOOT ENTRY PER GENERATION
#     - Bridges active, VFIO active, router VM running
#     - Host IP/gw/DNS sit statically on br-host (192.168.99.1 -> 192.168.99.253)
#     - Host NEVER holds an IP on br-mgmt (router VM's management bridge)
#     - microvm-hostroute sits between br-host and br-mgmt and stays DOWN at boot:
#         * DOWN (default): no L2/L3 path between host and router (isolated)
#         * UP (`hydrix isolate off` / `shard -s hostroute`): host internet via router
#     - Standalone break-glass recovery lives in its own pinned boot entry
#       (`hydrix-breakglass update`), never rebuilt by regular `rebuild`.
#
#   Users who want custom NixOS `specialisation.<name>` entries can declare
#   them freely in their machine config; the framework defines none by default.
{
  config,
  lib,
  pkgs,
  ...
}: let
  help = import ../scripts/lib/help.nix {inherit pkgs;};
  cfg = config.hydrix;
  netCfg = cfg.networking;

  # Optional build tag for GRUB entries, set only when `rebuild -t <tag>` is used.
  buildTag = builtins.getEnv "HYDRIX_BUILD_TAG";
  labelTagSuffix = lib.optionalString (buildTag != "") "-${buildTag}";

  # hydrix isolate [on|off|toggle|status]: the host network gate. Isolated (on) means
  # microvm-hostroute is stopped, so the host has no path to the router; off starts it.
  # shard -s/-S hostroute does the same without asking.
  isolate = pkgs.writeShellScript "hydrix-isolate" ''
    set -euo pipefail
    GREEN='\033[0;32m'
    YELLOW='\033[1;33m'
    BOLD='\033[1m'
    NC='\033[0m'
    UNIT="microvm@microvm-hostroute.service"
    HOST_BRIDGE="${netCfg.hostBridge}"
    GATEWAY_IP="${netCfg.hostGatewayIp}"
    usage() {
      ${help} <<'EOF'
    Usage: hydrix isolate [on | off [-y] | toggle | status]

    Commands:
      on        stop microvm-hostroute: the host has no network (VMs unaffected)
      off [-y]  start it: host internet through the router (asks; -y does not)
      toggle    the other one (the default)
      status    the host network and Tailscale state
    EOF
    }
    online() { systemctl is-active --quiet "$UNIT" 2>/dev/null; }
    cmd="''${1:-toggle}"
    shift || true
    if [ "$cmd" = toggle ]; then
      if online; then cmd=on; else cmd=off; fi
    fi
    case "$cmd" in
      on)
        if ! online; then
          echo -e "''${GREEN}Host already isolated''${NC} (hostroute stopped)"
          exit 0
        fi
        shard -S hostroute
        echo -e "''${GREEN}Host isolated''${NC} (no host network; VMs unaffected)"
        ;;
      off)
        if online; then
          echo -e "''${YELLOW}Host already online''${NC} (hostroute running)"
          exit 0
        fi
        if [[ "''${1:-}" != "-y" && "''${1:-}" != "--yes" && -t 0 ]]; then
          echo -e "''${BOLD}Give the host internet access?''${NC}"
          echo "  Starts microvm-hostroute ($HOST_BRIDGE -> br-mgmt -> router) until hydrix isolate on."
          read -rp "Proceed? [y/N] " -n 1 -r
          echo
          [[ $REPLY =~ ^[Yy]$ ]] || { echo "Cancelled"; exit 0; }
        fi
        shard -s hostroute
        echo -e "''${YELLOW}Host online''${NC} (via hostroute -> router)"
        ;;
      status)
        if online; then
          echo -e "Host: ''${YELLOW}online''${NC} (microvm-hostroute running)"
          echo "  Gateway:    $GATEWAY_IP on $HOST_BRIDGE"
          if systemctl is-active --quiet tailscaled.service 2>/dev/null; then
            echo "  Tailscale:  active"
          else
            echo "  Tailscale:  stopped (start it: sudo systemctl start tailscaled)"
          fi
        else
          echo -e "Host: ''${GREEN}isolated''${NC} (microvm-hostroute stopped)"
          echo "  Go online with: hydrix isolate off"
        fi
        ;;
      -h|--help|help) usage ;;
      *) usage >&2; exit 2 ;;
    esac
  '';
in {
  config = lib.mkIf (cfg.isHost && cfg.router.type != "none") {
    system.nixos.label = lib.mkOverride 90 "hydrix${labelTagSuffix}";

    environment.etc."HYDRIX_MODE".text = lib.mkDefault ''
      MODE=hydrix
      TOPOLOGY=${if cfg.hostroute.enable then "hostroute" else "direct"}
      VMS=enabled
    '';

    # Builder VM for isolated host nix fetches/builds when hostroute is down
    hydrix.builder.enable = lib.mkDefault true;

    hydrix.cli.commands.isolate = {
      run = "${isolate}";
      description = "Host offline (on) or online (off)";
      usage = ''
        isolate [on|off [-y]|toggle|status]
                                  the host network: on stops microvm-hostroute (no host
                                  network), off starts it; no argument toggles
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 isolate' -a 'on off toggle status'
        complete -c hydrix -n '__hydrix_at 2 isolate off' -s y -l yes -d 'Do not ask'
      '';
    };

    environment.systemPackages = with pkgs; [
      # Machine-readable check: exits 0 iff host currently has network egress
      (writeShellScriptBin "hydrix-net-online" ''
        if [[ -f /etc/HYDRIX_MODE ]] && grep -q '^MODE=breakglass$' /etc/HYDRIX_MODE 2>/dev/null; then
          exit 0
        fi
        ${if cfg.hostroute.enable then ''
          systemctl is-active --quiet microvm@microvm-hostroute.service 2>/dev/null
        '' else ''
          ip route show default 2>/dev/null | grep -q .
        ''}
      '')

      # Old name for one release: hostnet on/off is hydrix isolate off/on.
      (writeShellScriptBin "hostnet" ''
        case "''${1:-status}" in
          on|up|start) new=off ;;
          off|down|stop) new=on ;;
          *) new="''${1:-status}" ;;
        esac
        echo "hostnet is now hydrix isolate (isolate on = no host network): hydrix isolate $new" >&2
        shift || true
        exec ${isolate} "$new" "$@"
      '')

      # Old name for one release.
      (writeShellScriptBin "router-status" ''
        echo "router-status is now shard router status" >&2
        exec shard router status
      '')
    ];
  };
}
