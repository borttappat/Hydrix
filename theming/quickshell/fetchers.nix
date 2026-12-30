# Data fetchers shared by the dashboard and the bar's dropdown menus. Both import this
# file with the same arguments, so each fetcher is one store path whoever installs it.
{
  config,
  lib,
  pkgs,
}: let
  cfg = config.hydrix.quickshell.dashboard;
  # Unsaved router networks (hydrix wifi count); 0 on a system without it.
  wifiCmd = config.hydrix.cli.commands.wifi.run or "false";

  # Shared router snapshot cache (the bar reads this path too).
  routerAllCache = "/tmp/hydrix-router-all.json";
  vmStatusCache = "/tmp/hydrix-dash-vm-status.json";

  graphHeight = cfg.graphs.height;
  graphStep = 2;
  graphRange = 120;

  vmRegistry = config.hydrix.networking.vmRegistry or {};

  # Map router TAP suffixes (e.g. "surf" from "mv-router-surf", "task1" from "mv-router-task1")
  # back to canonical VM registry keys ("surf", "pentest-task1", ...).
  taskSlotToKey = lib.listToAttrs (lib.concatLists (
    lib.mapAttrsToList (key: v:
      lib.optional ((v.taskSlot or null) != null) {
        name = v.taskSlot;
        value = key;
      })
    vmRegistry
  ));
  taskSlotToKeyJson = builtins.toJSON taskSlotToKey;
  allRouterNets =
    (config.hydrix.networking.profileNetworks or [])
    ++ (config.hydrix.networking.extraNetworks or []);
  tapToVm = lib.listToAttrs (map (n: let
      suffix = lib.removePrefix "mv-router-" n.routerTap;
    in {
      name = suffix;
      value = taskSlotToKey.${n.name} or n.name;
    })
    allRouterNets);
  tapToVmJson = builtins.toJSON tapToVm;

  dashRouterStats = pkgs.writeShellApplication {
    name = "hydrix-dash-router-stats";
    runtimeInputs = [pkgs.socat pkgs.jq];
    text = ''
      all=$(printf 'ALL\n' | socat -T3 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      # A router from before PSKS still sends passwords in ALL: never cache or show them.
      all=$(printf '%s' "$all" | jq -c '(.wifi.connections // empty) |= map(del(.psk))' 2>/dev/null || true)
      if [ -z "$all" ]; then
        echo '{"current":"","connections":[],"pending":0}'
        exit 0
      fi
      (umask 077 && printf '%s' "$all" > "${routerAllCache}.tmp") && mv "${routerAllCache}.tmp" "${routerAllCache}"
      pending=$(printf '%s' "$all" | ${wifiCmd} count - 2>/dev/null || echo 0)
      echo "$all" | jq --argjson p "$pending" '.wifi + {"pending": $p, "corp": (.corp // null)}'
    '';
  };

  dashWgStatus = pkgs.writeShellApplication {
    name = "hydrix-dash-wg-status";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.coreutils];
    text = ''
      all=""
      if [ -f "${routerAllCache}" ] && [ $(( $(date +%s) - $(stat -c %Y "${routerAllCache}") )) -lt 15 ]; then
        all=$(cat "${routerAllCache}")
      fi
      [ -n "$all" ] || all=$(printf 'ALL\n' | socat -T3 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      [ -n "$all" ] || { echo "[]"; exit 0; }

      running=$(jq -c '[.running[].name]' "${vmStatusCache}" 2>/dev/null || echo '[]')

      jq -c --argjson running "$running" --argjson slotMap ${lib.escapeShellArg taskSlotToKeyJson} '
        def bytes: if . >= 1073741824 then "\(. / 1073741824 | floor)GB"
                   elif . >= 1048576 then "\(. / 1048576 | floor)MB"
                   elif . >= 1024 then "\(. / 1024 | floor)KB" else "\(.)B" end;
        def age: if . < 0 then "no hs" elif . < 60 then "\(.)s"
                 elif . < 3600 then "\(. / 60 | floor)m" else "\(. / 3600 | floor)h" end;
        (.vpn // {}) as $vpn
        | ([.wg[]?
            | (.iface | ltrimstr("wg-")) as $net
            | ($slotMap[$net] // $net) as $vm
            | select($running | index($vm))
            | ($vpn[$net] // "") as $a
            | {vm: $vm, net: $net, endpoint,
               location: (if (.location // "") == "" then .endpoint else .location end),
               age: (.handshake | age), rx: (.rx | bytes), tx: (.tx | bytes),
               class: (if .handshake < 0 then "dead" elif .handshake < 180 then "active" else "stale" end),
               vpn: (if $a == "" or $a == .iface then "on" elif $a == "blocked" then "blocked" else "off" end)}]) as $up
        | ($up | map(.net)) as $seen
        | $up + [$vpn | to_entries[]
                 | .key as $net | .value as $a
                 | select(($seen | index($net)) | not)
                 | select($a == "blocked" or ($a | startswith("wg-")))
                 | ($slotMap[$net] // $net) as $vm
                 | select($running | index($vm))
                 | {vm: $vm, net: $net, endpoint: "",
                    location: (if $a == "blocked" then "" else $a end),
                    age: "down", rx: "0B", tx: "0B", class: "dead",
                    vpn: (if $a == "blocked" then "blocked" else "on" end)}]
      ' <<< "$all" 2>/dev/null || echo "[]"
    '';
  };

  dashVpnToggle = pkgs.writeShellApplication {
    name = "hydrix-dash-vpn-toggle";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.libnotify dashRouterStats];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      vm="$1" action="$2"
      resp=$(printf 'VPNSET\n%s %s\n' "$vm" "$action" | socat -t20 -T20 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      if ! jq -e '.ok' <<< "$resp" >/dev/null 2>&1; then
        err=$(jq -r '.error // "no response from router"' <<< "''${resp:-null}" 2>/dev/null || echo "no response from router")
        notify-send -a vpn -u critical "VPN $action failed: $vm" "$err"
      fi
      hydrix-dash-router-stats >/dev/null || true
    '';
  };

  dashMvmStatus = pkgs.writeShellApplication {
    name = "hydrix-dash-mvm-status";
    runtimeInputs = [pkgs.jq pkgs.inotify-tools];
    text = ''
      registry="/etc/hydrix/vm-registry.json"
      vms_dir=/var/lib/microvms
      if [ ! -f "$registry" ]; then
        echo '{"running":[],"stopped":[]}'
        exit 0
      fi

      mapfile -t vms < <(jq -r 'to_entries | sort_by(.value.vmName)[] | .value.vmName' "$registry")

      emit() {
        local states="" vm
        for vm in "''${vms[@]}"; do
          if [ -L "$vms_dir/$vm/booted" ]; then states+="active"$'\n'; else states+="inactive"$'\n'; fi
        done

        result=$(jq -c --arg states "$states" '
          ($states | split("\n")) as $s
          | [to_entries | sort_by(.value.vmName) | to_entries[]
             | {name: .value.key, cid: .value.value.cid, active: ($s[.key] == "active")}]
          | {running: [.[] | select(.active) | {name, ip: "192.168.\(.cid).2"}],
             stopped: [.[] | select(.active | not) | {name}]}
        ' "$registry")
        printf '%s' "$result" > "${vmStatusCache}.tmp" && mv "${vmStatusCache}.tmp" "${vmStatusCache}"
        echo "$result"
      }

      emit
      [ "''${1:-}" = --watch ] || exit 0
      while true; do
        mapfile -t dirs < <(for vm in "''${vms[@]}"; do [ -d "$vms_dir/$vm" ] && echo "$vms_dir/$vm"; done)
        coproc WATCH { inotifywait -mq -e create,delete,moved_to,moved_from --format '%w%f' "$vms_dir" "''${dirs[@]}"; }
        while read -r path <&"''${WATCH[0]}"; do
          case "$path" in
            */booted)
              while read -rt 0.2 _ <&"''${WATCH[0]}"; do :; done
              emit
              ;;
            *)
              if [ "$(dirname "$path")" = "$vms_dir" ]; then
                kill "$WATCH_PID" 2>/dev/null || true
                break
              fi
              ;;
          esac
        done
        wait "$WATCH_PID" 2>/dev/null || true
        emit
      done
    '';
  };

  # Host-side usage of each running VM, from its microvm@ unit's cgroup (no VM input):
  # CPU time and memory counters plus start time; the dashboard turns them into rates.
  dashVmUsage = pkgs.writeShellApplication {
    name = "hydrix-dash-vm-usage";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.systemd];
    text = ''
      registry="/etc/hydrix/vm-registry.json"
      empty='{"nowUs":0,"vms":{}}'
      [ -f "$registry" ] || { echo "$empty"; exit 0; }
      names=$(jq -c 'with_entries({key: .value.vmName, value: .key})' "$registry")
      units=()
      while IFS= read -r vm; do
        [ -L "/var/lib/microvms/$vm/booted" ] && units+=("microvm@$vm.service")
      done < <(jq -r 'keys[]' <<< "$names")
      [ "''${#units[@]}" -gt 0 ] || { echo "$empty"; exit 0; }
      now_us=$(date +%s%6N)
      systemctl show "''${units[@]}" --timestamp=unix \
        -p Id,ActiveState,CPUUsageNSec,MemoryCurrent,ActiveEnterTimestamp 2>/dev/null \
        | jq -Rsc --argjson names "$names" --argjson now "$now_us" '
            def num: if test("^[0-9]+$") then tonumber else null end;
            [split("\n\n")[]
             | [split("\n")[] | capture("^(?<key>[^=]+)=(?<value>.*)$")] | from_entries
             | select(.ActiveState == "active")
             | {key: $names[.Id | ltrimstr("microvm@") | rtrimstr(".service")],
                value: {cpuNs: (.CPUUsageNSec | num),
                        memB: (.MemoryCurrent | num),
                        since: (.ActiveEnterTimestamp | ltrimstr("@") | num)}}
             | select(.key != null)]
            | {nowUs: $now, vms: from_entries}'
    '';
  };

  dashGraphHistory = pkgs.writeShellApplication {
    name = "hydrix-dash-graph-history";
    runtimeInputs = [pkgs.python3 pkgs.systemd];
    text = ''
      export HYDRIX_GRAPH_SAMPLES=${toString (graphRange / graphStep)}
      export HYDRIX_GRAPH_HEIGHT=${toString graphHeight}
      export HYDRIX_GRAPH_STEP=${toString graphStep}
      export HYDRIX_CPU_THRESH=${toString cfg.graphs.cpuThresholdPct}
      export HYDRIX_RAM_THRESH_MB=${toString cfg.graphs.ramThresholdMb}
      export HYDRIX_NET_THRESH_B=${toString cfg.graphs.trafficThresholdBytes}
      export HYDRIX_ROUTER_CACHE=${lib.escapeShellArg routerAllCache}
      export HYDRIX_TAP_MAP=${lib.escapeShellArg tapToVmJson}
      # Latest frame for the bar's CPU/RAM menus; set it empty to write none.
      : "''${HYDRIX_GRAPH_OUT=''${XDG_RUNTIME_DIR:-/tmp}/hydrix-graph-history.json}"
      export HYDRIX_GRAPH_OUT
      exec python3 ${./dash-graph-history.py}
    '';
  };
in {
  inherit routerAllCache tapToVmJson;
  inherit dashRouterStats dashWgStatus dashVpnToggle dashMvmStatus dashVmUsage dashGraphHistory;
}
