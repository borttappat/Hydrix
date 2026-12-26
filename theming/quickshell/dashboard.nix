# theming/quickshell/dashboard.nix: standalone QuickShell desktop dashboard
# (left-half dashboard, todo CLI, lockscreen VMS/NETWORK blocks, bar-matched
# per-row update glitches). Requires no eww package or modules/eww.nix import.
#
# Testing side-by-side (even if modules/eww.nix is also imported):
#   hydrix.quickshell.dashboard.preview = true;
#   hydrix preview dashboard            # floating window (g: test glitch, Esc: quit)
#   hydrix preview dashboard --swap     # live on WS1 (stops eww if running, restores on exit)
#   hydrix preview dashboard --no-glitch
#   hydrix preview dashboard --live ~/hydrix-config/local/quickshell
#
# Production:
#   hydrix.quickshell.dashboard.enable = true;
{
  config,
  lib,
  pkgs,
  options,
  ...
}: let
  help = import ../../scripts/lib/help.nix {inherit pkgs;};
  cfg = config.hydrix.quickshell.dashboard;
  popupsOn = config.hydrix.quickshell.popups.enable or false;
  installed = cfg.enable || cfg.preview;
  todoInstalled = installed || popupsOn;
  overrideDir = config.hydrix.quickshell.overrideDir;
  username = config.hydrix.username;
  # Unsaved router networks (hydrix wifi count); 0 on a system without it.
  wifiCmd = config.hydrix.cli.commands.wifi.run or "false";

  hyprlandPkg = pkgs.hyprland;

  ui = config.hydrix.graphical.ui;
  gl = config.hydrix.glitch;

  gaps = let
    v = ui.gaps or null;
  in
    if v != null
    then v
    else 10;
  gapsIn = (gaps + 1) / 2;
  gapsMid = gaps - gapsIn;

  blockShadow = ui.shadowFor {
    blur = 3;
    alpha = 0.8;
  };
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;
  shadowAlpha = lib.min 1.0 (0.8 * ui.shadow.strength);

  fontFamily = config.hydrix.graphical.font.family or "Iosevka";
  fontSize = config.hydrix.graphical.font.pxFor "quickshell";
  fontSizePx = lib.max 11 fontSize;

  blockPad = ui.padding or 8;
  panelOpacity =
    ui.opacity.overlayOverrides.quickshell
    or ui.opacity.overlayOverrides.eww
    or ui.opacity.overlay;

  # Shared router snapshot cache (the bar reads this path too).
  routerAllCache = "/tmp/hydrix-eww-router-all.json";
  vmStatusCache = "/tmp/hydrix-dash-vm-status.json";
  todoFile = "${config.hydrix.paths.configDir}/todo.txt";

  graphHeight = cfg.graphs.height;
  graphStep = 2;
  graphRange = 120;

  vmRegistry = config.hydrix.networking.vmRegistry or {};
  focusCfg = config.hydrix.vmThemeSync.focusDaemon;
  vmBorders = lib.mapAttrs (_: v: v.focusBorder) (
    lib.filterAttrs (_: v: (v.focusBorder or null) != null) vmRegistry
  );
  # Map router TAP suffixes (e.g. "brow" from "mv-router-brow", "task1" from "mv-router-task1")
  # back to canonical VM registry keys ("browsing", "pentest-task1", ...).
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

  dedupePaths = lib.foldl' (acc: r:
    if lib.any (a: a.path == r.path) acc
    then acc
    else acc ++ [r]) [];
  gitReposFile = pkgs.writeText "hydrix-dash-git-repos" (lib.concatMapStrings (r: "${r.name}|${r.path}\n") (dedupePaths (
    [
      {
        name = baseNameOf config.hydrix.paths.configDir;
        path = config.hydrix.paths.configDir;
      }
    ]
    ++ lib.mapAttrsToList (name: path: {inherit name path;}) cfg.git.extraRepos
    ++ lib.optionals (config.hydrix.repos.enable or false) (lib.mapAttrsToList (_: e: {
        name = baseNameOf e.path;
        inherit (e) path;
      })
      config.hydrix.repos.entries)
  )));

  weatherLocationsFile = pkgs.writeText "hydrix-dash-weather-locations" (lib.concatMapStrings (
      l: "${l.name}|${toString l.latitude}|${toString l.longitude}\n"
    )
    cfg.weather.locations);

  # ── Standalone data fetchers (zero eww dependency) ─────────────────────────

  dashRouterStats = pkgs.writeShellApplication {
    name = "hydrix-dash-router-stats";
    runtimeInputs = [pkgs.socat pkgs.jq];
    text = ''
      all=$(printf 'ALL\n' | socat -T3 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      if [ -z "$all" ]; then
        echo '{"current":"","connections":[],"pending":0}'
        exit 0
      fi
      printf '%s' "$all" > "${routerAllCache}.tmp" && mv "${routerAllCache}.tmp" "${routerAllCache}"
      pending=$(${wifiCmd} count "$all" 2>/dev/null || echo 0)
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

  dashGcStatus = pkgs.writeShellApplication {
    name = "hydrix-dash-gc-status";
    runtimeInputs = [pkgs.coreutils];
    text = ''
      cache="/tmp/hydrix-gc-status"
      if [ -f "$cache" ]; then
        cat "$cache"
      else
        echo '{"count":0,"names":[]}'
      fi
    '';
  };

  dashNetStats = pkgs.writeShellApplication {
    name = "hydrix-dash-net-stats";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.coreutils];
    text = ''
      empty='{"wan":{"iface":"","down":"","up":""},"vms":[],"total":0,"total_fmt":"0B/s"}'

      raw=""
      if [ -f "${routerAllCache}" ]; then
        age=$(( $(date +%s) - $(stat -c %Y "${routerAllCache}" 2>/dev/null || echo 0) ))
        [ "$age" -lt 15 ] && raw=$(jq -c '.net' "${routerAllCache}" 2>/dev/null || true)
      fi
      [ -n "$raw" ] || raw=$(printf 'NET\n' | socat -T4 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      [ -n "$raw" ] || { echo "$empty"; exit 0; }

      jq -c --argjson tapMap ${lib.escapeShellArg tapToVmJson} '
        def fmt:
          if . >= 1048576 then "\(. / 1048576 | floor)MB/s"
          elif . >= 1024 then "\(. / 1024 | floor)KB/s"
          else "\(.)B/s"
          end;
        ([.vms[] | .rx + .tx] | add // 0) as $total
        | {wan: {iface: .wan.iface, down: (.wan.rx | fmt), up: (.wan.tx | fmt)},
           vms: [.vms[] | ($tapMap[.vm] // .vm) as $k
                 | {vm: $k, key: $k, down: (.tx | fmt), up: (.rx | fmt), rate: (.rx + .tx)}],
           total: $total, total_fmt: ($total | fmt)}
      ' <<< "$raw" 2>/dev/null || echo "$empty"
    '';
  };

  hyprlockDashboard = pkgs.writeShellApplication {
    name = "hyprlock-dashboard";
    runtimeInputs = [pkgs.jq pkgs.coreutils dashMvmStatus dashVmUsage dashGcStatus dashRouterStats dashNetStats];
    text = ''
      case "''${1:-}" in
        vms)
          # Same rows as the dashboard's VMS block: CPU is the cgroup's CPU time since
          # the previous run (kept in $XDG_RUNTIME_DIR), a share of one host core.
          status=$(hydrix-dash-mvm-status 2>/dev/null) || status='{"running":[],"stopped":[]}'
          usage=$(hydrix-dash-vm-usage 2>/dev/null) || usage='{"nowUs":0,"vms":{}}'
          gc=$(hydrix-dash-gc-status 2>/dev/null | jq -c . 2>/dev/null) || gc='{"count":0}'
          state="''${XDG_RUNTIME_DIR:-/tmp}/hyprlock-dashboard-vm-usage.json"
          prev=$(jq -c . "$state" 2>/dev/null) || prev='{"nowUs":0,"vms":{}}'
          printf '%s' "$usage" > "$state.tmp" && mv "$state.tmp" "$state"
          data=$(jq -nc --argjson s "$status" --argjson u "$usage" --argjson p "$prev" --argjson g "$gc" '
            def fmtmem: if . == null then "" else (. / 1048576) as $m
              | if $m >= 1024 then ($m / 1024 * 10 | round) as $t | "\($t / 10 | floor).\($t % 10)G"
                else "\($m | round)M" end end;
            def fmtup: if . == null or . < 0 then "" else
              (. / 86400 | floor) as $d | (. % 86400 / 3600 | floor) as $h | (. % 3600 / 60 | floor) as $m
              | if $d > 0 then "\($d)d\($h)h" elif $h > 0 then "\($h)h\($m)m" else "\($m)m" end end;
            (($u.nowUs - ($p.nowUs // 0)) * 1000) as $dt
            | {gc: ($g.count // 0), stopped: ($s.stopped // []),
               running: [($s.running // [])[] | .name as $n
                 | ($u.vms[$n] // null) as $v | (($p.vms // {})[$n] // null) as $q
                 | (if $v != null and $q != null and $dt > 0 and $dt <= 30e9
                       and $v.cpuNs != null and $q.cpuNs != null and $v.since == $q.since
                    then ([0, ($v.cpuNs - $q.cpuNs) / $dt * 100] | max) else null end) as $pct
                 | {name: $n,
                    cpu: (if $pct == null then "" else "\($pct | round)%" end),
                    hot: ($pct != null and $pct >= 80),
                    mem: ($v.memB // null | fmtmem),
                    up: (if $v == null or $v.since == null then null
                         else ($u.nowUs / 1000000 | floor) - $v.since end | fmtup)}]}') \
            || data='{"gc":0,"running":[],"stopped":[]}' ;;
        net)
          router=$(hydrix-dash-router-stats 2>/dev/null) || router='{"current":"","pending":0}'
          net=$(hydrix-dash-net-stats 2>/dev/null) || net='{"wan":{"iface":"","down":"","up":""},"vms":[]}'
          data=$(jq -nc --argjson r "$router" --argjson n "$net" '{router: $r, net: $n}') ;;
        *)
          echo "usage: hyprlock-dashboard vms|net" >&2
          exit 1 ;;
      esac
      colors=$(jq -c '{fg: .special.foreground, title: .colors.color4,
                       on: .colors.color2, dim: .colors.color8, warn: .colors.color1}' "$HOME/.cache/wal/colors.json" 2>/dev/null) \
        || colors='{"fg":"#dfdfdf","title":"#7aa2f7","on":"#9ece6a","dim":"#808080","warn":"#f7768e"}'

      jq -rn --arg s "$1" --argjson d "$data" --argjson c "$colors" --argjson w 32 '
        def esc: gsub("&"; "&amp;") | gsub("<"; "&lt;") | gsub(">"; "&gt;");
        def pad($n): if length < $n then . + (" " * ($n - length)) else . end;
        def lpad($n): if length < $n then (" " * ($n - length)) + . else . end;
        def color($col): "<span color=\"\($col)\">\(.)</span>";
        def title($t; $aside):
          "<b>" + ($t | color($c.title))
          + (" " * ([$w - ($t | length) - ($aside | length), 1] | max)) + ($aside | esc | color($c.fg))
          + "</b>";
        def rates: (.down | lpad(9)) + " " + (.up | lpad(9));
        def netrow($name): ($name | pad($w - 19) | esc | color($c.fg)) + (rates | color($c.dim));
        def trunc($n): if length > $n then .[0:$n - 1] + "…" else . end;

        (if $s == "vms" then
          if ($d.running | length) > 0 or $d.gc > 0 then
            [ title("VMS"; "") ]
            + (if $d.gc > 0 then [ "+\($d.gc) orphaned (shard gc)" | trunc($w) | pad($w) | esc | color($c.warn) ] else [] end)
            + [ $d.running[] | (if .hot then $c.warn else $c.dim end) as $cpuc
                | "<b>" + (.name | trunc($w - 18) | pad($w - 18) | esc | color($c.fg)) + "</b>"
                  + (.cpu | lpad(5) | color($cpuc))
                  + (.mem | lpad(6) | color($c.dim))
                  + (.up | lpad(7) | color($c.dim)) ]
            + [ $d.stopped[] | (.name | trunc($w) | pad($w)) | esc | color($c.dim) ]
          else [] end
        else
          if ($d.router.current // "") != "" then
            [ title("NETWORK"; $d.router.current) ]
            + (if ($d.router.pending // 0) > 0 then [ "+\($d.router.pending) unsaved" | pad($w) | color($c.warn) ] else [] end)
            + [ {down: "down", up: "up"} | netrow("") ]
            + [ "<b>" + ($d.net.wan | netrow(.iface)) + "</b>" ]
            + [ $d.net.vms[] | netrow(.vm) ]
          else [] end
        end) | join("\n")'
    '';
  };

  dashGitStatus = pkgs.writeShellApplication {
    name = "hydrix-dash-git-status";
    runtimeInputs = [pkgs.git pkgs.jq pkgs.gawk];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      git_() { git --no-optional-locks -C "$path" "$@" 2>/dev/null; }

      while IFS='|' read -r name path; do
        case "$name" in ""|"#"*) continue ;; esac
        path="''${path/#\~/$HOME}"
        if ! git_ rev-parse --git-dir >/dev/null; then
          jq -nc --arg n "$name" '{name: $n, missing: true, branch: "", state: "missing", summary: "not cloned"}'
          continue
        fi

        git_ status --porcelain=v2 --branch | awk -v name="$name" '
          /^# branch.head /     { head = $3 }
          /^# branch.upstream / { upstream = $3 }
          /^# branch.ab /       { ahead = substr($3, 2) + 0; behind = substr($4, 2) + 0 }
          /^[12] / { x = substr($2, 1, 1); y = substr($2, 2, 1)
                     if (x != ".") staged++
                     if (y != ".") modified++ }
          /^u /    { conflicts++ }
          /^\? /   { untracked++ }
          END {
            printf "%s\037%s\037%s\037%d\037%d\037%d\037%d\037%d\037%d\n", name, head, upstream,
              staged, modified, untracked, conflicts, ahead, behind
          }' | {
          IFS=$'\037' read -r n head upstream staged modified untracked conflicts ahead behind

          def=$(git_ symbolic-ref --short refs/remotes/origin/HEAD)
          def="''${def#origin/}"
          if [ -z "$def" ]; then
            for b in main master; do
              git_ show-ref --verify --quiet "refs/heads/$b" && { def=$b; break; }
            done
          fi
          ahead_main=0
          if [ -n "$def" ] && [ "$head" != "$def" ] && [ "$head" != "(detached)" ]; then
            ahead_main=$(git_ rev-list --count "$def..HEAD" || echo 0)
          fi
          stashes=$(git_ rev-list --walk-reflogs --count refs/stash || echo 0)

          jq -nc --arg name "$n" --arg branch "$head" --arg def "$def" \
            --argjson upstream "$([ -n "$upstream" ] && echo true || echo false)" \
            --argjson staged "$staged" --argjson modified "$modified" \
            --argjson untracked "$untracked" --argjson conflicts "$conflicts" \
            --argjson ahead "$ahead" --argjson behind "$behind" \
            --argjson ahead_main "''${ahead_main:-0}" --argjson stashes "''${stashes:-0}" '
            {name: $name, missing: false, branch: $branch, default: $def, upstream: $upstream,
             staged: $staged, modified: $modified, untracked: $untracked, conflicts: $conflicts,
             ahead: $ahead, behind: $behind, ahead_main: $ahead_main, stashes: $stashes}
            | .dirty = (.staged + .modified + .untracked + .conflicts > 0)
            | .state = (if .conflicts > 0 then "conflict" elif .dirty then "dirty"
                        elif .ahead > 0 or .behind > 0 then "diverged" else "clean" end)
            | .summary = ([
                (if .conflicts > 0 then "\(.conflicts) conflicted" else empty end),
                (if .staged > 0 then "\(.staged) staged" else empty end),
                (if .modified > 0 then "\(.modified) modified" else empty end),
                (if .untracked > 0 then "\(.untracked) untracked" else empty end),
                (if .ahead > 0 then "\(.ahead) ahead" else empty end),
                (if .behind > 0 then "\(.behind) behind" else empty end),
                (if .ahead_main > 0 then "\(.ahead_main) ahead of \(.default)" else empty end),
                (if .stashes > 0 then "\(.stashes) stashed" else empty end)
              ] | if length == 0 then "clean" else join(", ") end)'
        }
      done < ${gitReposFile} | jq -sc '.'
    '';
  };

  dashWeather = pkgs.writeShellApplication {
    name = "hydrix-dash-weather";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.curl pkgs.coreutils];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      cache="''${XDG_CACHE_HOME:-$HOME/.cache}/hydrix/eww-weather-raw.json"
      mkdir -p "$(dirname "$cache")"
      ttl=900

      names=() lats=() lons=()
      while IFS='|' read -r name lat lon; do
        names+=("$name"); lats+=("$lat"); lons+=("$lon")
      done < ${weatherLocationsFile}
      [ ''${#names[@]} -gt 0 ] || { echo '{"stale":false,"locations":[]}'; exit 0; }

      join() { local IFS=,; echo "$*"; }
      query="$(join "''${lats[@]}") $(join "''${lons[@]}")"
      now=$(date +%s)

      cached() { jq -ce --arg q "$query" 'select(.query == $q and .data != null)' "$cache" 2>/dev/null; }
      fetched_at() { local t; t=$(jq -r '.fetched // 0' <<< "$1" 2>/dev/null); echo "''${t:-0}"; }
      save() { printf '%s' "$1" > "$cache.tmp" && mv "$cache.tmp" "$cache"; }

      env=$(cached || true)
      if [ -z "$env" ] || [ $(( now - $(fetched_at "$env") )) -ge $ttl ]; then
        resp=$(printf 'WEATHER\n%s\n' "$query" | socat -T3 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
        if jq -e --arg q "$query" '.query == $q and .data != null' <<< "$resp" >/dev/null 2>&1 \
           && [ "$(fetched_at "$resp")" -gt "$(fetched_at "$env")" ]; then
          save "$resp"
        else
          data=$(curl -sf -m 5 "https://api.open-meteo.com/v1/forecast?latitude=''${query% *}&longitude=''${query#* }&current=temperature_2m,weather_code,is_day&daily=weather_code,temperature_2m_max,temperature_2m_min&forecast_days=3&timezone=auto" || true)
          [ -n "$data" ] && save "$(jq -c --arg q "$query" --argjson t "$now" '{query: $q, fetched: $t, data: .}' <<< "$data")"
        fi
        env=$(cached || true)
      fi

      [ -n "$env" ] || { echo '{"stale":true,"locations":[]}'; exit 0; }

      jq -c --argjson names "$(printf '%s\n' "''${names[@]}" | jq -Rn '[inputs]')" --argjson now "$now" --argjson ttl "$ttl" '
        def wmo(day):
          if   . == 0 then ["", "clear", (if day then "sun" else "night" end)]
          elif . == 1 then ["", "mostly clear", (if day then "sun" else "night" end)]
          elif . == 2 then ["", "partly cloudy", "cloud"]
          elif . == 3 then ["", "overcast", "cloud"]
          elif . <= 48 then ["", "fog", "fog"]
          elif . <= 57 then ["", "drizzle", "rain"]
          elif . <= 67 then ["", "rain", "rain"]
          elif . <= 77 then ["", "snow", "snow"]
          elif . <= 82 then ["", "showers", "rain"]
          elif . <= 86 then ["", "snow showers", "snow"]
          else ["", "thunder", "storm"] end;
        def deg: round | (if . == 0 then 0 else . end) | tostring + "°";
        .fetched as $t
        | (.data | if type == "array" then . else [.] end) as $all
        | {stale: (($now - $t) > 3 * $ttl),
           locations: [range(0; $all | length) as $i | $all[$i] as $l
            | ($l.current.weather_code | wmo($l.current.is_day == 1)) as $c
            | {name: $names[$i], temp: ($l.current.temperature_2m | deg),
               icon: $c[0], desc: $c[1], class: $c[2],
               days: [range(0; 3) as $d
                 | ($l.daily.weather_code[$d] | wmo(true)) as $w
                 | {day: (if $d == 0 then "today"
                          else $l.daily.time[$d] | strptime("%Y-%m-%d") | strftime("%a") | ascii_downcase end),
                    align: (["start", "center", "end"][$d]),
                    icon: $w[0], class: $w[2],
                    hi: ($l.daily.temperature_2m_max[$d] | deg),
                    lo: ($l.daily.temperature_2m_min[$d] | deg)}]}]}
      ' <<< "$env"
    '';
  };

  # hydrix.quickshell.dashboard.blocks: every block's command, collected into one
  # { <name>: <its JSON object> } (a block that fails, times out or prints anything
  # else is left out, which hides it).
  dashBlocks = pkgs.writeShellApplication {
    name = "hydrix-dash-blocks";
    runtimeInputs = [pkgs.jq pkgs.coreutils pkgs.bash];
    text =
      if cfg.blocks == []
      then "echo '{}'"
      else
        ''
          result='{}'
          add() {
            local out
            out=$(timeout 5 bash -c "$2" 2>/dev/null) || return 0
            jq -e 'type == "object"' >/dev/null 2>&1 <<< "$out" || return 0
            result=$(jq -c --arg n "$1" --argjson v "$out" '. + {($n): $v}' <<< "$result")
          }
        ''
        + lib.concatMapStrings (b: "add ${lib.escapeShellArg b.name} ${lib.escapeShellArg b.command}\n") cfg.blocks
        + ''
          echo "$result"
        '';
  };

  todo = pkgs.writeShellApplication {
    name = "todo";
    runtimeInputs = [pkgs.fzf pkgs.jq pkgs.gawk pkgs.coreutils pkgs.gnugrep pkgs.bash];
    excludeShellChecks = ["SC2016"];
    text = ''
      file="${todoFile}"
      mkdir -p "$(dirname "$file")"
      [ -f "$file" ] || : > "$file"
      self=$(readlink -f "$0")
      item='^\[[ x]\] '
      at='{ if ($0 ~ /^\[[ x]\] /) k++ }'

      count() { grep -c "$item" "$file" || true; }

      valid() {
        [[ "''${1:-}" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le "$(count)" ] \
          || { echo "hydrix todo: no item: ''${1:-}" >&2; exit 1; }
      }

      apply() {
        local tmp="$file.tmp.$$"
        awk "$@" "$file" > "$tmp" && mv "$tmp" "$file"
      }

      usage() {
        ${help} <<USAGE
      Usage: hydrix todo [command]

      Commands:
        (none)          interactive editor
        ls              list items
        show N          item N with its notes
        add TEXT...     append an item
        toggle N        tick/untick item N
        edit N TEXT...  replace the text of item N (notes stay)
        rm N            delete item N and its notes
        mv N M          move item N to position M
        clear           delete all ticked items
        json            items as JSON (dashboard widget)
      USAGE
      }

      wal_fzf_colors() {
        [ -n "''${FZF_DEFAULT_OPTS:-}" ] && return 0
        local c="$HOME/.cache/wal/colors.json"
        [ -r "$c" ] || return 0
        FZF_DEFAULT_OPTS=$(jq -r '.colors | "--color=fg:\(.color7),bg:-1,hl:\(.color4),fg+:\(.color7),bg+:\(.color8),hl+:\(.color4),info:\(.color6),prompt:\(.color4),pointer:\(.color5),marker:\(.color3),spinner:\(.color6),header:\(.color8),border:\(.color8),label:\(.color4)"' "$c" 2>/dev/null) || FZF_DEFAULT_OPTS=""
        export FZF_DEFAULT_OPTS
      }

      tui() {
        wal_fzf_colors
        SHELL=$(command -v bash)
        export SHELL
        local help='type+enter add  enter tick  ctrl-r rename  ctrl-d delete
      shift-up/down move  ctrl-x clear done  ctrl-e $EDITOR  esc quit'
        "$self" _fzf | fzf \
          --disabled --no-sort --ansi --cycle --layout=reverse --border=rounded \
          --border-label=' todo ' --prompt='new: ' --info=hidden --pointer=' ' \
          --header="$help" --header-first \
          --preview "$self show \$(({n}+1))" --preview-window='down,40%,wrap,border-top' \
          --bind "enter:execute-silent($self _enter {q} {n})+clear-query+reload($self _fzf)" \
          --bind "ctrl-r:execute-silent([ -n {q} ] && $self edit \$(({n}+1)) {q})+clear-query+reload($self _fzf)" \
          --bind "ctrl-d:execute-silent($self rm \$(({n}+1)))+reload($self _fzf)" \
          --bind "shift-up:execute-silent($self mv \$(({n}+1)) {n})+reload($self _fzf)+up" \
          --bind "shift-down:execute-silent($self mv \$(({n}+1)) \$(({n}+2)))+reload($self _fzf)+down" \
          --bind "ctrl-x:execute-silent($self clear)+reload($self _fzf)" \
          --bind "ctrl-e:execute(\''${EDITOR:-vi} $file)+reload($self _fzf)" \
          --bind 'esc:abort,ctrl-c:abort' \
          >/dev/null || true
      }

      cmd="''${1:-}"; [ $# -gt 0 ] && shift
      case "$cmd" in
        "") tui ;;
        ls)
          grep "$item" "$file" | awk '{ printf "%3d %s\n", NR, $0 }' ;;
        show)
          valid "''${1:-}"
          awk -v n="$1" "$at"' k == n' "$file" ;;
        add)
          [ $# -gt 0 ] || { usage >&2; exit 1; }
          if [ -s "$file" ] && grep -q '^$' "$file" && [ -n "$(tail -n1 "$file")" ]; then
            echo >> "$file"
          fi
          printf '[ ] %s\n' "$*" >> "$file" ;;
        toggle)
          valid "''${1:-}"
          apply -v n="$1" "$at"' k == n && /^\[[ x]\] / { if (sub(/^\[x\]/, "[ ]") == 0) sub(/^\[ \]/, "[x]") } 1' ;;
        edit)
          valid "''${1:-}"; n=$1; shift
          [ $# -gt 0 ] || { usage >&2; exit 1; }
          TODO_TEXT="$*" apply -v n="$n" "$at"' k == n && /^\[[ x]\] / { $0 = substr($0, 1, 4) ENVIRON["TODO_TEXT"] } 1' ;;
        rm)
          valid "''${1:-}"
          apply -v n="$1" "$at"' k != n' ;;
        mv)
          valid "''${1:-}"; from=$1; to=''${2:-}
          [[ "$to" =~ ^[0-9]+$ ]] || exit 0
          total=$(count); [ "$to" -lt 1 ] && to=1; [ "$to" -gt "$total" ] && to=$total
          apply -v f="$from" -v t="$to" "$at"'
            k == 0 { pre = pre $0 "\n"; next }
            { b[k] = b[k] $0 "\n" }
            END {
              for (i = 1; i <= k; i++) { if (b[i] ~ /\n\n+$/) sep = "\n"; sub(/\n+$/, "\n", b[i]) }
              j = 0
              for (i = 1; i <= k; i++) { if (i == f) continue; o[++j] = b[i] }
              printf "%s", pre
              m = 0
              for (i = 1; i <= k; i++) {
                if (i == t) s = b[f]; else s = o[++m]
                printf "%s%s", s, (i < k ? sep : "")
              }
            }' ;;
        clear)
          apply '{ if ($0 ~ /^\[[ x]\] /) d = ($0 ~ /^\[x\]/) } !d' ;;
        json)
          grep "$item" "$file" | jq -Rnc '[inputs] | to_entries
            | map({i: (.key + 1), done: (.value | startswith("[x]")), text: .value[4:]})' ;;
        _enter)
          if [ -n "''${1:-}" ]; then "$self" add "$1"
          elif [ -n "''${2:-}" ]; then "$self" toggle "$(( $2 + 1 ))"
          fi ;;
        _fzf)
          grep "$item" "$file" | awk '{
            done = ($0 ~ /^\[x\]/); t = substr($0, 5)
            if (done) printf "\033[2m[x] %s\033[0m\n", t
            else      printf "[ ] %s\n", t
          }' ;;
        -h|--help|help) usage ;;
        *) usage >&2; exit 1 ;;
      esac
    '';
  };

  dashTodoListen = pkgs.writeShellApplication {
    name = "hydrix-dash-todo-listen";
    runtimeInputs = [pkgs.inotify-tools pkgs.coreutils todo];
    text = ''
      file="${todoFile}"
      dir=$(dirname "$file")
      mkdir -p "$dir"
      todo json
      inotifywait -m -q -e close_write,moved_to,create,delete --format '%f' "$dir" \
        | while IFS= read -r f; do
            [ "$f" = "$(basename "$file")" ] && { todo json 2>/dev/null || echo '[]'; }
          done
    '';
  };

  dashFocusListen = pkgs.writeShellApplication {
    name = "hydrix-dash-focus-listen";
    runtimeInputs = [pkgs.inotify-tools pkgs.coreutils];
    text = ''
      dir="$HOME/.cache/hydrix"
      marker="$dir/focus-override-active"
      mkdir -p "$dir"
      emit() {
        if [ -f "$marker" ]; then echo "1"; else echo "0"; fi
      }
      emit
      inotifywait -m -q -e create,delete,moved_to,moved_from,attrib --format '%f' "$dir" \
        | while IFS= read -r f; do
            [ "$f" = "focus-override-active" ] && emit
          done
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
      exec python3 ${./dash-graph-history.py}
    '';
  };

  # ── QuickShell config + QML bundle ─────────────────────────────────────────

  configJson = pkgs.writeText "quickshell-dashboard-config.json" (builtins.toJSON {
    inherit fontFamily fontSize fontSizePx gaps gapsIn gapsMid panelOpacity graphHeight vmBorders;
    focusColors = {
      dynamicMap = focusCfg.dynamicColorMap;
      baseColor = focusCfg.baseColor;
      hostColor = focusCfg.hostColor;
    };
    panelRadius = ui.panelRadius;
    blockPadV = blockPad + 6;
    blockPadH = blockPad + 10;
    shadowRoom = blockShadow.room;
    shadowRoomBottom = blockShadow.roomBottom;
    shadowEnabled = shadowOn;
    shadowBlur = 0.35;
    inherit shadowAlpha;
    shadowOffsetY = 1;
    blocks = map (b: {inherit (b) name title;}) cfg.blocks;
    workspace = cfg.workspace;
    monitors = cfg.monitors;
    launcher = {
      terminal = config.hydrix.terminal;
      openFrames = config.hydrix.glitch.launcher.openFrames or config.hydrix.glitch.frames or 6;
      closeFrames = config.hydrix.glitch.launcher.closeFrames or 5;
      strength = config.hydrix.glitch.launcher.strength or 0.5;
    };
    glitch = {
      enable = cfg.glitch.enable;
      bursts = cfg.glitch.bursts;
      frames = cfg.glitch.frames;
      frameMs = cfg.glitch.frameMs;
      speed = gl.speed or 1.0;
      strength = cfg.glitch.strength;
    };
  });

  qmlDir = pkgs.runCommand "hydrix-quickshell-dashboard" {} ''
    mkdir -p "$out"
    cp ${./qml}/shell.qml "$out/"
    cp ${./qml}/Theme.qml "$out/"
    cp ${./qml}/DataStore.qml "$out/"
    cp ${./qml}/RowGlitch.qml "$out/"
    cp ${./qml}/PanelGlitch.qml "$out/"
    cp ${./qml}/DashBlock.qml "$out/"
    cp ${./qml}/HistoryGraph.qml "$out/"
    cp ${./qml}/DashboardView.qml "$out/"
    cp ${./qml}/todo.qml "$out/"
    ${lib.optionalString (overrideDir != null) ''
      for f in shell.qml Theme.qml DataStore.qml RowGlitch.qml PanelGlitch.qml DashBlock.qml HistoryGraph.qml DashboardView.qml todo.qml; do
        [ -f "${overrideDir}/$f" ] && cp -f "${overrideDir}/$f" "$out/$f"
      done
    ''}
    cp ${configJson} "$out/config.json"
  '';

  # Writes ~/.config/hypr/eww-dashboard.lua (loaded by modules/hyprland.nix)
  # and applies the WS1 left gaps_out rule so tiled windows keep to the right half.
  syncGaps = pkgs.writeShellApplication {
    name = "quickshell-dashboard-sync-gaps";
    runtimeInputs = [hyprlandPkg pkgs.jq pkgs.coreutils];
    text = ''
      _ws="${lib.optionalString (cfg.workspace != null) (toString cfg.workspace)}"
      _hyprconf="$HOME/.config/hypr/eww-dashboard.lua"
      mkdir -p "$(dirname "$_hyprconf")"
      : > "$_hyprconf.tmp"
      if [ -n "$_ws" ]; then
        mons=$(hyprctl monitors -j)
        rows=$(jq -r '.[] | "\(.name) \(.width / .scale | floor)"' <<< "$mons")
        read -r gt gr gb _ <<< "$(hyprctl getoption general:gaps_out -j | jq -r '.css // .custom')"
        while read -r mon w; do
          [ -n "$mon" ] || continue
          rule="hl.workspace_rule({ workspace = \"r[$_ws-$_ws]m[$mon]\", gaps_out = { top = $gt, right = $gr, bottom = $gb, left = $(( w / 2 + ${toString gapsIn} )) } })"
          echo "$rule" >> "$_hyprconf.tmp"
          hyprctl eval "$rule" > /dev/null
        done <<< "$rows"
      fi
      mv "$_hyprconf.tmp" "$_hyprconf"
    '';
  };

  # Unset QT_SCALE_FACTOR (set to 1.5 globally in modules/common.nix): Qt on
  # Wayland already receives Hyprland's fractional output scale, so leaving it
  # at 1.5 would double-scale the dashboard.
  runDaemon = pkgs.writeShellApplication {
    name = "quickshell-dashboard";
    runtimeInputs = [pkgs.quickshell syncGaps];
    text = ''
      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_MODE=layer
      export HYDRIX_QS_MANAGE_GAPS=1
      export HYDRIX_QS_CONFIG="${qmlDir}/config.json"
      exec quickshell -p "${qmlDir}"
    '';
  };

  previewCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-dashboard-preview";
    runtimeInputs = [pkgs.quickshell pkgs.jq pkgs.coreutils pkgs.systemd];
    text = ''
      mode="window"
      swap=0
      no_glitch=0
      qml_path="${qmlDir}"
      cfg_file="${qmlDir}/config.json"

      usage() {
        cat <<'EOF'
      usage: hydrix preview dashboard [--swap] [--no-glitch] [--live DIR]
        (default)    floating preview window (g: test row glitch, Esc/q: quit)
        --swap       temporarily stop eww/quickshell service, show QuickShell
                     live on WS1, and restore the stopped service on exit (Ctrl+C)
        --no-glitch  run with row glitch effects disabled
        --live DIR   load QML from DIR (e.g. ~/hydrix-config/local/quickshell)
      EOF
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          --swap) swap=1; mode="layer"; shift ;;
          --no-glitch) no_glitch=1; shift ;;
          --live) qml_path="$2"; shift 2 ;;
          -h|--help) usage; exit 0 ;;
          *) echo "unknown arg: $1" >&2; usage >&2; exit 1 ;;
        esac
      done

      tmp_cfg=""
      stopped_svc=""
      cleanup() {
        [ -n "$tmp_cfg" ] && rm -f "$tmp_cfg"
        if [ -n "$stopped_svc" ]; then
          systemctl --user start "$stopped_svc" 2>/dev/null || true
        fi
      }
      trap cleanup EXIT INT TERM

      if [ "$no_glitch" = 1 ]; then
        tmp_cfg=$(mktemp /tmp/hydrix-qs-cfg.XXXXXX.json)
        jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
        cfg_file="$tmp_cfg"
      fi

      if [ "$swap" = 1 ]; then
        for svc in quickshell-dashboard.service eww.service; do
          if systemctl --user is-active --quiet "$svc" 2>/dev/null; then
            stopped_svc="$svc"
            systemctl --user stop "$svc"
            break
          fi
        done
      fi

      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_MODE="$mode"
      export HYDRIX_QS_MANAGE_GAPS=0
      export HYDRIX_QS_CONFIG="$cfg_file"
      quickshell -p "$qml_path"
    '';
  };

  todoPopupCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-todo";
    runtimeInputs = [pkgs.quickshell pkgs.jq pkgs.coreutils todo];
    text = ''
      no_glitch=0
      qml_path="${qmlDir}/todo.qml"
      cfg_file="${qmlDir}/config.json"

      while [ $# -gt 0 ]; do
        case "$1" in
          --no-glitch) no_glitch=1; shift ;;
          --live) qml_path="$2"; shift 2 ;;
          -h|--help)
            cat <<'EOF'
      usage: hydrix-qs-todo [--no-glitch] [--live PATH]
        --no-glitch  run with open/close glitch bursts disabled (clean fade)
        --live PATH  load QML from DIR or todo.qml (e.g. ~/hydrix-config/local/quickshell)
      EOF
            exit 0 ;;
          *) echo "unknown arg: $1" >&2; exit 1 ;;
        esac
      done
      [ -d "$qml_path" ] && qml_path="$qml_path/todo.qml"

      tmp_cfg=""
      # shellcheck disable=SC2329
      cleanup() { [ -n "$tmp_cfg" ] && rm -f "$tmp_cfg"; }
      trap cleanup EXIT INT TERM

      if [ "$no_glitch" = 1 ]; then
        tmp_cfg=$(mktemp /tmp/hydrix-qs-todo-cfg.XXXXXX.json)
        jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
        cfg_file="$tmp_cfg"
      fi

      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_CONFIG="$cfg_file"
      export HYDRIX_QS_TODO_FILE="${todoFile}"
      export HYDRIX_QS_TODO_CMD="${todo}/bin/todo"
      quickshell -p "$qml_path"
    '';
  };

  hasEwwModule = options ? hydrix && options.hydrix ? eww;
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable && todoInstalled) (
    {
      warnings =
        lib.optional (options.hydrix.quickshell.dashboard.phone.height.highestPrio < 1500)
        "hydrix.quickshell.dashboard.phone.height was removed (the PHONE block left Hydrix; add your own with hydrix.quickshell.dashboard.blocks): delete the setting.";

      hydrix.hyprland.hyprlockBlocks = lib.mkIf (installed && cfg.lockscreen.enable) (lib.mapAttrs (arg: x: {
          command = "${hyprlockDashboard}/bin/hyprlock-dashboard ${arg}";
          inherit x;
          group = "dashboard";
          inherit (cfg.lockscreen) fontSize opacity;
        }) {
          vms = "-25%";
          net = "25%";
        });

      # Load the workspace gaps rule syncGaps writes, so a config reload keeps it.
      hydrix.hyprland.config.preamble = lib.mkIf cfg.enable ''
        pcall(require, "eww-dashboard")
      '';

      hydrix.cli.previews = lib.optionalAttrs installed {
        dashboard = {
          run = "${previewCmd}/bin/hydrix-qs-dashboard-preview";
          description = "the QuickShell dashboard in a window, or live on WS1 (--swap)";
        };
      };

      hydrix.cli.commands = lib.optionalAttrs (!hasEwwModule) {
        todo = {
          run = "${todo}/bin/todo";
          description = "The todo list";
          usage = ''
            todo [ls|show|add|toggle|edit|rm|mv|clear|json]
                                      the dashboard's todo list (~/hydrix-config/todo.txt);
                                      an editor without arguments (hydrix todo help)
          '';
          completion = ''
            complete -c hydrix -n '__hydrix_at 1 todo' -a 'ls show add toggle edit rm mv clear json'
          '';
        };
      };

      home-manager.users.${username} = {
        home.packages =
          [
            pkgs.quickshell
            todoPopupCmd
          ]
          ++ lib.optionals installed [
            dashRouterStats
            dashWgStatus
            dashVpnToggle
            dashMvmStatus
            dashVmUsage
            dashGcStatus
            dashNetStats
            dashGitStatus
            dashWeather
            dashBlocks
            dashTodoListen
            dashFocusListen
            dashGraphHistory
          ]
          ++ lib.optionals cfg.enable [
            syncGaps
            runDaemon
          ];

        systemd.user.services.quickshell-dashboard = lib.mkIf cfg.enable {
          Unit = {
            Description = "QuickShell desktop dashboard";
            After = ["hyprland-session.target"];
            PartOf = ["hyprland-session.target"];
          };
          Service = {
            Type = "simple";
            ExecStart = "${runDaemon}/bin/quickshell-dashboard";
            Restart = "on-failure";
            RestartSec = 2;
          };
          Install.WantedBy = ["hyprland-session.target"];
        };
      };
    }
    // lib.optionalAttrs hasEwwModule {
      hydrix.eww.dashboard.enable = lib.mkIf cfg.enable (lib.mkDefault false);
    }
  );
}
