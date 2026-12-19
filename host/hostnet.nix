# Host Network Gate (`hostroute` single-entry architecture)
#
# Architecture:
#   SINGLE BOOT ENTRY PER GENERATION
#     - Bridges active, VFIO active, router VM running
#     - Host IP/gw/DNS sit statically on br-host (192.168.99.1 -> 192.168.99.253)
#     - Host NEVER holds an IP on br-mgmt (router VM's management bridge)
#     - microvm-hostroute sits between br-host and br-mgmt and stays DOWN at boot:
#         * DOWN (default): no L2/L3 path between host and router (isolated)
#         * UP (`hostnet on` / `shard -s hostroute`): host internet via router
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
  cfg = config.hydrix;
  netCfg = cfg.networking;

  # Optional build tag for GRUB entries, set only when `rebuild -t <tag>` is used.
  buildTag = builtins.getEnv "HYDRIX_BUILD_TAG";
  labelTagSuffix = lib.optionalString (buildTag != "") "-${buildTag}";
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

      # Host network gate CLI (starts/stops rootless microvm-hostroute)
      (writeShellScriptBin "hostnet" ''
        set -euo pipefail

        RED='\033[0;31m'
        GREEN='\033[0;32m'
        YELLOW='\033[1;33m'
        BOLD='\033[1m'
        NC='\033[0m'

        UNIT="microvm@microvm-hostroute.service"
        HOST_BRIDGE="${netCfg.hostBridge}"
        GATEWAY_IP="${netCfg.hostGatewayIp}"

        is_up() {
          systemctl is-active --quiet "$UNIT" 2>/dev/null
        }

        cmd="''${1:-status}"
        shift || true

        case "$cmd" in
          on|up|start)
            if is_up; then
              echo -e "''${GREEN}Host network is already ON (hostroute running)''${NC}"
              exit 0
            fi
            if [[ "''${1:-}" != "-y" && "''${1:-}" != "--yes" && -t 0 ]]; then
              echo -e "''${BOLD}Enable host internet access?''${NC}"
              echo "  Starts rootless microvm-hostroute ($HOST_BRIDGE -> br-mgmt -> router)."
              echo "  Host processes can reach the internet until 'hostnet off'."
              read -rp "Proceed? [y/N] " -n 1 -r
              echo
              if [[ ! $REPLY =~ ^[Yy]$ ]]; then
                echo "Cancelled"
                exit 0
              fi
            fi
            shard -s hostroute
            echo -e "''${GREEN}Host network ON''${NC} (via hostroute -> router)"
            ;;

          off|down|stop)
            if ! is_up; then
              echo -e "''${GREEN}Host network is already OFF (host isolated)''${NC}"
              exit 0
            fi
            shard -S hostroute
            echo -e "''${GREEN}Host network OFF''${NC} (host isolated; VMs unaffected)"
            ;;

          toggle)
            if is_up; then
              exec "$0" off "$@"
            else
              exec "$0" on "$@"
            fi
            ;;

          status)
            if is_up; then
              echo -e "Host network: ''${YELLOW}ONLINE''${NC} (microvm-hostroute running)"
              echo "  Gateway:    $GATEWAY_IP on $HOST_BRIDGE"
              if systemctl is-active --quiet tailscaled.service 2>/dev/null; then
                echo "  Tailscale:  active"
              else
                echo "  Tailscale:  stopped (start manually: sudo systemctl start tailscaled)"
              fi
            else
              echo -e "Host network: ''${GREEN}ISOLATED''${NC} (microvm-hostroute stopped)"
              echo "  Host has no L2/L3 path to router-vm."
              echo "  Enable with: hostnet on"
            fi
            ;;

          -h|--help|help)
            echo "Usage: hostnet <on [-y] | off | toggle | status>"
            echo ""
            echo "Controls host internet access by starting/stopping the rootless"
            echo "microvm-hostroute gateway VM between $HOST_BRIDGE and br-mgmt."
            ;;

          *)
            echo -e "''${RED}Unknown hostnet subcommand: $cmd''${NC}" >&2
            echo "Usage: hostnet <on [-y] | off | toggle | status>" >&2
            exit 1
            ;;
        esac
      '')

      # Router & bridge status
      (writeShellScriptBin "router-status" ''
        echo "Router Status"
        echo "============="
        echo "Type: ${cfg.router.type}"
        ${if cfg.router.type == "microvm" then ''
          _router_vm=$(jq -r '.routerVmName // "microvm-router"' /etc/hydrix/host-config.json 2>/dev/null || echo "microvm-router")
          echo "Router VM:    $(systemctl is-active "microvm@$_router_vm" 2>/dev/null || echo 'inactive')"
          echo "Hostroute VM: $(systemctl is-active microvm@microvm-hostroute 2>/dev/null || echo 'inactive')"
        '' else ''
          echo "Libvirt: $(sudo virsh domstate router 2>/dev/null || echo 'not defined')"
        ''}
        echo ""
        echo "Bridges:"
        for br in ${lib.concatStringsSep " " (
          netCfg.bridges
          ++ lib.unique (lib.attrValues netCfg.infraTapBridges)
          ++ map (n: "br-${n.name}") netCfg.extraNetworks
        )}; do
          state=$(ip link show "$br" 2>/dev/null | grep -o 'state [A-Z]*' || echo 'NOT FOUND')
          echo "  $br: $state"
        done
        echo ""
        echo "Host gateway:"
        if hydrix-net-online; then
          ip route show default 2>/dev/null || echo "  None"
        else
          echo "  Isolated (hostroute stopped; ${netCfg.hostBridge} has no active gateway peer)"
        fi
      '')
    ];
  };
}
