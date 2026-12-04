# modules/eww.nix: eww widget daemon + left-half desktop dashboard
#
# One `dashboard` window per monitor (id `dashboard-<output>`), filling the
# left half of the screen below waybar, inset by the Hyprland gap so block
# edges line up with tiled windows. With dashboard.workspace set it is shown
# only on that workspace, on whichever monitor has it, and that workspace
# tiles into the right half. Two columns of
# blocks, each expanding to share its column's height:
#
#   VMS         running/stopped VMs (parses `shard status`)
#   EXIT NODES  WireGuard exit node per running VM; click a row to route that
#               VM direct or back through its tunnel (router VPNSET command)
#   NETWORK     SSID, unsaved count, WAN + per-VM bandwidth
#   TRAFFIC     2 minute graph of combined throughput across all bridges
#   GIT         working-tree state of hydrix-config, hydrix.repos.entries and
#               dashboard.git.extraRepos (local only, fine in lockdown mode)
#   TODO        todo.txt in the config repo (hydrix.paths.configDir);
#               click to tick, `todo` to edit
#   WEATHER     dashboard.weather.locations, fetched by the router VM since the
#               host has no internet in lockdown mode (router WEATHER command)
#   CPU         2 minute usage graph, load average
#
# TRAFFIC and CPU have the same fixed shape and close their columns, so the
# two graphs line up; the text blocks above them take the spare height.
#
# Router data comes from router-stats-server on vsock 200:14506. Colors come
# from ~/.cache/wal/colors.scss; fonts and geometry from hydrix.graphical.
#
# eww is patched (eww-reload-css.patch) with an `eww reload-css` command:
# it loads the stylesheet into the running daemon, so open windows are
# restyled in place. The eww-colors service runs it when colors.scss changes.
# A plain `eww reload` rebuilds every window and resets every variable.
#
# Optional wallpaper-layer window (hydrix.eww.wallpaperLayer): a full-monitor
# window stacked between swaybg/hyprpaper and normal apps. `image` is an
# absolute filesystem path (read at runtime, not copied into the Nix store,
# same convention as hydrix.greetd.background) to an alpha-cutout PNG:
# background erased to transparent, foreground element left in place. It's
# pinned at a fixed screen corner via `halign`/`valign`, independent of the
# backing wallpaper walrgb/randomwalrgb sets underneath.
#
# `title`/`caption` overlay two text labels on the cutout, each pinned at an
# absolute (x, y) in logical screen px from the top-left corner (`slurp -p`
# reads coordinates off the screen). The window is anchored "bottom left",
# not "top left": anchoring top would make Hyprland push it down below
# waybar's exclusive zone. screenWidth/screenHeight is the Hyprland logical
# resolution (physical size / scale), see `hyprctl layers` if unsure.
#
# The dashboards sit on the layer above windows (`:stacking "fg"`, waybar's),
# not below them. Hyprland gives the gaps around tiled windows to those
# windows for pointer input, and the dashboard's half of the screen is kept
# clear with a wide gaps_out, so a dashboard below windows never gets a click
# while any window is tiled on its workspace. Above windows it always does.
# Tiled windows stay out of that half anyway; a floating window moved into it
# slides under the dashboard. eww cannot make a window click-through, so the
# wallpaper layer, which stays below windows, takes input wherever nothing
# else covers the screen; being a layer lower, it can never cover a dashboard.
#
# Gated on hydrix.hyprland.enable: host-only, no VM usage.
#
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  # `eww reload-css`: loads the stylesheet into the running daemon without reopening
  # windows, so a colour change repaints the dashboard in place.
  ewwPkg = pkgs.eww.overrideAttrs (old: {
    patches = (old.patches or []) ++ [./eww-reload-css.patch];
  });
  ui = config.hydrix.graphical.ui;
  gaps = let
    v = ui.gaps or null;
  in
    if v != null
    then v
    else 10;
  # Matches gaps_in in modules/hyprland.nix: the inset toward a neighbouring
  # tiled window, as opposed to the full outer gap at the screen edge.
  gapsIn = (gaps + 1) / 2;
  blockShadow = ui.shadowFor {
    blur = 3;
    alpha = 0.8;
  };
  # Margin around the dashboard blocks so their box-shadow is not clipped at
  # the window edge. The window grows by it and .dash-root pads it back, so
  # block edges still line up with tiled windows.
  shadowRoom = blockShadow.room;
  shadowRoomBottom = blockShadow.roomBottom;
  fontFamily = config.hydrix.graphical.font.family or "Iosevka";
  fontSize = let
    base = config.hydrix.graphical.font.size or 10;
    relation = config.hydrix.graphical.font.relations.eww or 1.0;
  in
    builtins.floor (base * relation);

  cfg = config.hydrix.eww.wallpaperLayer;
  wlEnabled = cfg.enable && cfg.image != null;
  dash = config.hydrix.eww.dashboard;

  panelRadius = toString ui.panelRadius;
  panelOpacity = toString (ui.opacity.overlayOverrides.eww or ui.opacity.overlay);
  blockPadding = let
    p = ui.padding or 8;
  in "${toString (p + 6)}px ${toString (p + 10)}px";

  routerAllCache = "/tmp/hydrix-eww-router-all.json";
  vmStatusCache = "/tmp/hydrix-eww-vm-status.json";
  todoFile = "${config.hydrix.paths.configDir}/todo.txt";

  # name|path per line. hydrix-config first, then extras, then declared repos; a path
  # listed twice (hydrix-config is usually a declared repo too) shows once.
  dedupePaths = lib.foldl' (acc: r:
    if lib.any (a: a.path == r.path) acc
    then acc
    else acc ++ [r]) [];
  gitReposFile = pkgs.writeText "eww-git-repos" (lib.concatMapStrings (r: "${r.name}|${r.path}\n") (dedupePaths (
    [
      {
        name = baseNameOf config.hydrix.paths.configDir;
        path = config.hydrix.paths.configDir;
      }
    ]
    ++ lib.mapAttrsToList (name: path: {inherit name path;}) dash.git.extraRepos
    ++ lib.optionals (config.hydrix.repos.enable or false) (lib.mapAttrsToList (_: e: {
        name = baseNameOf e.path;
        inherit (e) path;
      })
      config.hydrix.repos.entries)
  )));

  weatherLocationsFile = pkgs.writeText "eww-weather-locations" (lib.concatMapStrings (
      l: "${l.name}|${toString l.latitude}|${toString l.longitude}\n"
    )
    dash.weather.locations);

  # Single-shot fetcher: one ALL connection to router-stats-server pulls
  # wifi+net+wg+vpn together and caches the combined result, so the exit-node
  # and network widgets reuse it instead of opening their own connections.
  ewwRouterStats = pkgs.writeShellApplication {
    name = "eww-router-stats";
    runtimeInputs = [pkgs.socat pkgs.jq];
    text = ''
      all=$(printf 'ALL\n' | socat -T3 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      if [ -z "$all" ]; then
        echo '{"current":"","connections":[],"pending":0}'
        exit 0
      fi
      printf '%s' "$all" > "${routerAllCache}.tmp" && mv "${routerAllCache}.tmp" "${routerAllCache}"
      pending=$(wifi-sync count "$all" 2>/dev/null || echo 0)
      echo "$all" | jq --argjson p "$pending" '.wifi + {"pending": $p}'
    '';
  };

  # Exit nodes for running VMs: one entry per VM with a wg-<vm> tunnel on the
  # router, plus whether the VM is currently routed through it ("vpn":
  # on/off/blocked, from vpn-assign's assignments). Reuses the ALL snapshot
  # and eww-mvm-status's running-VM cache, so it opens no connection of its
  # own while those are fresh.
  ewwWgStatus = pkgs.writeShellApplication {
    name = "eww-wg-status";
    runtimeInputs = [pkgs.socat pkgs.jq pkgs.coreutils];
    text = ''
      all=""
      if [ -f "${routerAllCache}" ] && [ $(( $(date +%s) - $(stat -c %Y "${routerAllCache}") )) -lt 15 ]; then
        all=$(cat "${routerAllCache}")
      fi
      [ -n "$all" ] || all=$(printf 'ALL\n' | socat -T3 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      [ -n "$all" ] || { echo "[]"; exit 0; }

      running=$(jq -c '[.running[].name]' "${vmStatusCache}" 2>/dev/null || echo '[]')

      jq -c --argjson running "$running" '
        def bytes: if . >= 1073741824 then "\(. / 1073741824 | floor)GB"
                   elif . >= 1048576 then "\(. / 1048576 | floor)MB"
                   elif . >= 1024 then "\(. / 1024 | floor)KB" else "\(.)B" end;
        def age: if . < 0 then "no hs" elif . < 60 then "\(.)s"
                 elif . < 3600 then "\(. / 60 | floor)m" else "\(. / 3600 | floor)h" end;
        (.vpn // {}) as $vpn
        | [.wg[]? | (.iface | ltrimstr("wg-")) as $vm | select($running | index($vm))
           | ($vpn[$vm] // "") as $a
           | {vm: $vm, endpoint, location: (if (.location // "") == "" then .endpoint else .location end),
              age: (.handshake | age), rx: (.rx | bytes), tx: (.tx | bytes),
              class: (if .handshake < 0 then "dead" elif .handshake < 180 then "active" else "stale" end),
              vpn: (if $a == "" or $a == .iface then "on" elif $a == "blocked" then "blocked" else "off" end)}]
      ' <<< "$all" 2>/dev/null || echo "[]"
    '';
  };

  # Exit-node row click: routes <vm> through its wg-<vm> tunnel (on) or
  # straight out the router's WAN (off), then refreshes the router snapshot
  # and the widget without waiting for the next poll.
  ewwVpnToggle = pkgs.writeShellApplication {
    name = "eww-vpn-toggle";
    runtimeInputs = [pkgs.socat pkgs.jq ewwPkg pkgs.libnotify ewwRouterStats ewwWgStatus];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      vm="$1" action="$2"
      resp=$(printf 'VPNSET\n%s %s\n' "$action" "$vm" | socat -t20 -T20 - VSOCK-CONNECT:200:14506 2>/dev/null || true)
      if ! jq -e '.ok' <<< "$resp" >/dev/null 2>&1; then
        err=$(jq -r '.error // "no response from router"' <<< "''${resp:-null}" 2>/dev/null)
        notify-send -a vpn -u critical "VPN $action failed: $vm" "$err"
      fi
      eww --no-daemonize update router_stats="$(eww-router-stats)" wg_nodes="$(eww-wg-status)"
    '';
  };

  # Running/stopped state of every registry VM, cached so eww-wg-status can
  # reuse the running-VM list. A unit is running while systemd keeps its
  # /run/systemd/units/invocation:<unit> entry, so no systemctl or D-Bus call
  # is needed. With --watch it prints again whenever a microvm@ unit starts
  # or stops (the vm_status deflisten); without, once (hyprlock-dashboard).
  ewwMvmStatus = pkgs.writeShellApplication {
    name = "eww-mvm-status";
    runtimeInputs = [pkgs.jq pkgs.inotify-tools];
    text = ''
      registry="/etc/hydrix/vm-registry.json"
      units_dir=/run/systemd/units
      if [ ! -f "$registry" ]; then
        echo '{"running":[],"stopped":[]}'
        exit 0
      fi

      mapfile -t units < <(jq -r 'to_entries | sort_by(.value.vmName)[] | "microvm@\(.value.vmName).service"' "$registry")

      emit() {
        local states="" unit
        for unit in "''${units[@]}"; do
          if [ -L "$units_dir/invocation:$unit" ]; then states+="active"$'\n'; else states+="inactive"$'\n'; fi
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
      inotifywait -mq -e create,delete --include 'invocation:microvm@' "$units_dir" \
        | while read -r _; do
          while read -rt 0.2 _; do :; done
          emit
        done
    '';
  };

  # Reads /tmp/hydrix-gc-status, refreshed every 30min by the
  # hydrix-gc-check user timer (host/microvm/default.nix); never runs
  # `nix eval` itself, matching the waybar gc-status module.
  ewwGcStatus = pkgs.writeShellApplication {
    name = "eww-gc-status";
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

  # Formats router NET stats (from the ALL snapshot when fresh), direction
  # normalised to the VM's perspective (router rx/tx -> VM up/down), plus
  # "total": combined throughput of every bridge row (each VM's down + up)
  # for the traffic graph.
  ewwNetStats = pkgs.writeShellApplication {
    name = "eww-net-stats";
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

      jq -c '
        def fmt:
          if . >= 1048576 then "\(. / 1048576 | floor)MB/s"
          elif . >= 1024 then "\(. / 1024 | floor)KB/s"
          else "\(.)B/s"
          end;
        ([.vms[] | .rx + .tx] | add // 0) as $total
        | {wan: {iface: .wan.iface, down: (.wan.rx | fmt), up: (.wan.tx | fmt)},
           vms: [.vms[] | {vm: .vm, down: (.tx | fmt), up: (.rx | fmt)}],
           total: $total, total_fmt: ($total | fmt)}
      ' <<< "$raw" 2>/dev/null || echo "$empty"
    '';
  };

  # Lockscreen copies of the VMS and NETWORK blocks (`hyprlock-dashboard
  # vms|net`), printed as pango markup for hydrix.hyprland.hyprlockBlocks:
  # the session lock hides every layer-shell surface, eww included. Reuses
  # the dashboard fetchers. Rows are padded to one width so the right-hand
  # columns line up. Only single-width glyphs: Iosevka draws arrows and large
  # circles double-width, which would break the padding.
  hyprlockDashboard = pkgs.writeShellApplication {
    name = "hyprlock-dashboard";
    runtimeInputs = [pkgs.jq ewwMvmStatus ewwRouterStats ewwNetStats];
    text = ''
      case "''${1:-}" in
        vms)
          data=$(eww-mvm-status 2>/dev/null) || data='{"running":[],"stopped":[]}' ;;
        net)
          router=$(eww-router-stats 2>/dev/null) || router='{"current":"","pending":0}'
          net=$(eww-net-stats 2>/dev/null) || net='{"wan":{"iface":"","down":"","up":""},"vms":[]}'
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

        (if $s == "vms" then
          if ($d.running + $d.stopped | length) > 0 then
            [ title("VMS"; "") ]
            + [ $d.running[] | .ip as $ip | ("• " | color($c.on)) + "<b>" + (.name | pad($w - 2 - ($ip | length)) | esc | color($c.fg)) + "</b>" + ($ip | color($c.dim)) ]
            + [ $d.stopped[] | "◦ " + (.name | pad($w - 2)) | esc | color($c.dim) ]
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

  # Working-tree summary per repo: staged/modified/untracked/conflicted
  # counts, ahead/behind upstream, commits ahead of the default branch when
  # on another branch, stashes. Purely local (upstream counts reflect the
  # last fetch). --no-optional-locks keeps polls from contending with git
  # commands run by hand.
  ewwGitStatus = pkgs.writeShellApplication {
    name = "eww-git-status";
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

          # Default branch: origin/HEAD if set, else whichever of main/master exists.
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
              ] | if length == 0 then "clean" else join(" · ") end)'
        }
      done < ${gitReposFile} | jq -sc '.'
    '';
  };

  # Current conditions + today/next two days per location. The host has no
  # internet in lockdown mode, so the router VM fetches the forecast
  # (WEATHER command); a direct request covers fallback mode, where no router
  # runs. Cached for 15 minutes; the last good result is shown (flagged
  # stale) when neither path works.
  ewwWeather = pkgs.writeShellApplication {
    name = "eww-weather";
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

      # Envelope {query, fetched, data} as cached; empty if missing or for other coordinates.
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
        # WMO weather code -> [glyph, short text, css class]
        def wmo(day):
          if   . == 0 then [(if day then "☀" else "☾" end), "clear", (if day then "sun" else "night" end)]
          elif . == 1 then [(if day then "☀" else "☾" end), "mostly clear", (if day then "sun" else "night" end)]
          elif . == 2 then ["☁", "partly cloudy", "cloud"]
          elif . == 3 then ["☁", "overcast", "cloud"]
          elif . <= 48 then ["≋", "fog", "fog"]
          elif . <= 57 then ["☂", "drizzle", "rain"]
          elif . <= 67 then ["☂", "rain", "rain"]
          elif . <= 77 then ["❄", "snow", "snow"]
          elif . <= 82 then ["☂", "showers", "rain"]
          elif . <= 86 then ["❄", "snow showers", "snow"]
          else ["⚡", "thunder", "storm"] end;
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

  # TODO list shared with the dashboard's todo block, kept in the config repo.
  # An item starts with "[ ] text" or "[x] text"; the lines after it until the
  # next item (indented notes, blank lines) belong to it and move with it.
  # Lines before the first item are a preamble, kept as-is. Item numbers are
  # 1-based and count items only.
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
      # awk prelude: k is the number of the item the current line belongs to (0: preamble).
      at='{ if ($0 ~ /^\[[ x]\] /) k++ }'

      count() { grep -c "$item" "$file" || true; }

      valid() {
        [[ "''${1:-}" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le "$(count)" ] \
          || { echo "todo: no item: ''${1:-}" >&2; exit 1; }
      }

      # Rewrite through a temp file + rename so readers never see a half-written list.
      apply() {
        local tmp="$file.tmp.$$"
        awk "$@" "$file" > "$tmp" && mv "$tmp" "$file"
      }

      usage() {
        cat <<USAGE
      usage: todo                 interactive editor
             todo ls              list items
             todo show N          item N with its notes
             todo add TEXT...     append an item
             todo toggle N        tick/untick item N
             todo edit N TEXT...  replace the text of item N (notes stay)
             todo rm N            delete item N and its notes
             todo mv N M          move item N to position M
             todo clear           delete all ticked items
             todo json            items as JSON (eww widget)
      USAGE
      }

      # fzf colours from the wal palette, the same mapping as fish's FZF_DEFAULT_OPTS
      # (Hydrix theming/programs/fish.nix); set here because floating TUIs start without fish.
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
        local help='type+enter add · enter tick · ctrl-r rename · ctrl-d delete
      shift-up/down move · ctrl-x clear done · ctrl-e $EDITOR · esc quit'
        "$self" _fzf | fzf \
          --disabled --no-sort --ansi --cycle --layout=reverse --border=rounded \
          --border-label=' todo ' --prompt='new> ' --info=hidden --pointer='>' \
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
          # Items with notes are separated by blank lines; keep that when the file uses it.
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
          # Blocks are reassembled without their trailing blank lines, then joined
          # with one blank line if any block had one.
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
          # fzf enter: add the typed query if there is one, else tick the cursor item.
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

  # deflisten source for the todo block: emits the list as JSON on start and
  # whenever the todo file is written or replaced (todo, the TUI, editors).
  ewwTodoListen = pkgs.writeShellApplication {
    name = "eww-todo-listen";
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

  # deflisten source for dash_on, written by eww-dashboard-watch.
  dashOnFile = "\${XDG_RUNTIME_DIR}/eww-dashboard/dash-on.json";
  ewwDashOnListen = pkgs.writeShellApplication {
    name = "eww-dash-on-listen";
    runtimeInputs = [pkgs.inotify-tools pkgs.coreutils];
    text = ''
      file="${dashOnFile}"
      mkdir -p "$(dirname "$file")"
      cat "$file" 2>/dev/null || echo '{}'
      inotifywait -m -q -e moved_to --format '%f' "$(dirname "$file")" \
        | while IFS= read -r f; do
            [ "$f" = "$(basename "$file")" ] && { cat "$file" 2>/dev/null || echo '{}'; }
          done
    '';
  };

  # History for the CPU and TRAFFIC graphs, kept outside the dashboard so a
  # reopened dashboard (monitor hotplug, eww reload) draws the last
  # graphRange seconds at once; eww's own graph widget keeps its samples
  # inside the widget and loses them on close. One sample per graphStep
  # seconds, emitted as bar heights in px, left-padded with zeros: CPU
  # against 100%, traffic against its own peak in the window, which is also
  # emitted formatted (net_peak) for the TRAFFIC title. Traffic comes from
  # eww-net-stats, which reads the router snapshot router_stats keeps fresh,
  # so it changes every 10s and holds in between.
  graphHeight = 90;
  graphStep = 2;
  graphRange = 120;
  ewwGraphHistory = pkgs.writeShellApplication {
    name = "eww-graph-history";
    runtimeInputs = [pkgs.jq pkgs.coreutils ewwNetStats];
    text = ''
      n=${toString (graphRange / graphStep)}
      cpu=()
      net=()
      prev_total=0
      prev_idle=0
      tick=0
      traffic=0
      while :; do
        read -r _ user nice sys idle iowait irq softirq steal _ < /proc/stat
        total=$(( user + nice + sys + idle + iowait + irq + softirq + steal ))
        idle_all=$(( idle + iowait ))
        if [ "$prev_total" -gt 0 ] && [ "$total" -gt "$prev_total" ]; then
          cpu+=("$(( 100 * (total - prev_total - idle_all + prev_idle) / (total - prev_total) ))")
          if [ $(( tick % 5 )) -eq 0 ]; then
            traffic=$(eww-net-stats 2>/dev/null | jq -r '.total // 0' 2>/dev/null) || traffic=0
          fi
          tick=$(( tick + 1 ))
          net+=("''${traffic:-0}")
          if [ "''${#cpu[@]}" -gt "$n" ]; then
            cpu=("''${cpu[@]:1}")
            net=("''${net[@]:1}")
          fi
          jq -nc --argjson n "$n" --argjson h ${toString graphHeight} \
            --argjson cpu "[$(IFS=,; echo "''${cpu[*]}")]" \
            --argjson net "[$(IFS=,; echo "''${net[*]}")]" '
            def pad: [range($n - length) | 0] + .;
            def fmt:
              if . >= 1048576 then "\(. / 1048576 | floor)MB/s"
              elif . >= 1024 then "\(. / 1024 | floor)KB/s"
              else "\(.)B/s"
              end;
            ($net | max // 0) as $m
            | {cpu: ($cpu | map([[. , 0] | max, 100] | min | . * $h / 100 | round) | pad),
               net: ($net | map(if $m > 0 then . * $h / $m | round else 0 end) | pad),
               net_peak: ($m | fmt)}'
        fi
        prev_total=$total
        prev_idle=$idle_all
        sleep ${toString graphStep}
      done
    '';
  };

  # Opens the wallpaper layer (if enabled) and then one dashboard per
  # monitor (or per internal panel, see dashboard.monitors), sized to the
  # left half of that monitor below its reserved zones. Re-syncs on monitor
  # hotplug and resizes when waybar's layer opens or closes, since its
  # exclusive zone is part of that size. Debounced like waybarMonitorWatch in
  # modules/hyprland.nix.
  #
  # With dashboard.workspace set, every monitor gets a dashboard, and only
  # the one on the monitor currently showing that workspace is shown (the
  # dash_on variable), so it follows the workspace between monitors. Hidden
  # dashboards stay open: nothing is rebuilt on a workspace switch. A
  # workspace rule per monitor widens that workspace's left gaps_out to the
  # dashboard's edge so tiled windows keep to the right half. It is applied
  # with `hyprctl keyword` and also written to ~/.config/hypr/eww-dashboard.conf
  # (sourced by modules/hyprland.nix), so the `hyprctl reload` of every colour
  # change keeps it instead of letting windows spread over the dashboard.
  #
  # dash_on goes through a file (a deflisten) rather than `eww update`:
  # a full `eww reload` (eww runs one itself when a monitor is added) resets
  # defvars to their initial value, and the reopened dashboards would stay
  # hidden.
  ewwDashboardWatch = pkgs.writeShellApplication {
    name = "eww-dashboard-watch";
    runtimeInputs = [ewwPkg pkgs.hyprland pkgs.jq pkgs.socat pkgs.gnugrep pkgs.coreutils];
    text = ''
      # dashboard.workspace, empty when the dashboards show on every workspace.
      _ws="${lib.optionalString (dash.workspace != null) (toString dash.workspace)}"
      # "<monitor> <width> <height>" per dashboard, written by sync_dashboards.
      _state="''${XDG_RUNTIME_DIR}/eww-dashboard-watch-monitors"
      _hyprconf="$HOME/.config/hypr/eww-dashboard.conf"

      # The daemon is eww.service. Any client call that cannot reach it (it
      # stops answering while reloading) otherwise starts a daemon of its own,
      # which takes over the IPC socket and leaves the real daemon's windows
      # stranded on screen, so no call here may start one.
      eww() { command eww --no-daemonize "$@"; }

      # Retries through a daemon reload instead of leaving the dashboard closed.
      open_dashboard() {
        for _ in 1 2 3 4 5 6; do
          eww open dashboard --id "dashboard-$1" --screen "$1" \
            --arg mon="$1" --arg width="$2" --arg height="$3" 2>/dev/null && return 0
          sleep 0.5
        done
      }

      # Opens any missing dashboard, then shows each one whose monitor shows
      # the pinned workspace (every one, when not pinned) and hides the rest.
      # Idempotent.
      update_visibility() {
        local mons open on
        mons=$(hyprctl monitors -j)
        open=$(eww active-windows 2>/dev/null || true)
        while read -r mon width height; do
          [ -n "$mon" ] || continue
          if ! grep -q "^dashboard-$mon:" <<< "$open"; then
            open_dashboard "$mon" "$width" "$height" || true
          fi
        done < "$_state"
        on=$(jq -c --arg ws "$_ws" '[.[] | select($ws == "" or (.activeWorkspace.id | tostring) == $ws) | {(.name): true}] | add // {}' <<< "$mons")
        if [ "$on" != "$(cat "${dashOnFile}" 2>/dev/null)" ]; then
          mkdir -p "$(dirname "${dashOnFile}")"
          echo "$on" > "${dashOnFile}.tmp" && mv "${dashOnFile}.tmp" "${dashOnFile}"
        fi
      }

      # With "if-changed", leaves open dashboards alone when no size changed.
      sync_dashboards() {
        local mons rows new
        mons=$(hyprctl monitors -j)
        rows=$(jq -r --arg ws "$_ws" '.[] ${lib.optionalString (dash.monitors == "internal") "| select($ws != \"\" or (.name | test(\"^(eDP|LVDS|DSI)-\"))) "}| "\(.name) \(.width / .scale | floor) \(.height / .scale | floor) \(.reserved[1]) \(.reserved[3])"' <<< "$mons")
        new=$(while read -r mon w h top bottom; do
          [ -n "$mon" ] || continue
          echo "$mon $(( w / 2 - ${toString gaps} - ${toString gapsIn} + ${toString (2 * shadowRoom)} )) $(( h - top - bottom - ${toString gaps} + ${toString (shadowRoom + shadowRoomBottom)} ))"
        done <<< "$rows")
        if [ "''${1:-}" = "if-changed" ] && [ "$new" = "$(cat "$_state" 2>/dev/null)" ]; then
          return 0
        fi
        eww active-windows 2>/dev/null | grep '^dashboard-' | while IFS=: read -r wid _; do
          eww close "$wid" 2>/dev/null || true
        done || true
        : > "$_state"
        if [ -n "$new" ]; then echo "$new" > "$_state"; fi
        : > "$_hyprconf.tmp"
        if [ -n "$_ws" ]; then
          read -r gt gr gb _ <<< "$(hyprctl getoption general:gaps_out -j | jq -r '.custom')"
          while read -r mon w _; do
            [ -n "$mon" ] || continue
            rule="r[$_ws-$_ws]m[$mon],gapsout:$gt $gr $gb $(( w / 2 + ${toString gapsIn} ))"
            echo "workspace = $rule" >> "$_hyprconf.tmp"
            hyprctl keyword workspace "$rule" > /dev/null
          done <<< "$rows"
        fi
        mv "$_hyprconf.tmp" "$_hyprconf"
        update_visibility
      }

      _sock="''${XDG_RUNTIME_DIR}/hypr/''${HYPRLAND_INSTANCE_SIGNATURE}/.socket2.sock"
      [ -S "$_sock" ] || exit 1
      _seq="''${XDG_RUNTIME_DIR}/eww-dashboard-watch-seq"
      echo 0 > "$_seq"
      # Set by any event in a debounce window that needs a full resync.
      _force="''${XDG_RUNTIME_DIR}/eww-dashboard-watch-force"
      rm -f "$_force"
      # Bursts of events collapse into one sync, 1s after the last.
      debounced_sync() {
        _n=$(( $(cat "$_seq") + 1 ))
        echo "$_n" > "$_seq"
        _my=$_n
        ( sleep 1
          [ "$(cat "$_seq" 2>/dev/null)" = "$_my" ] || exit 0
          if [ -e "$_force" ]; then
            rm -f "$_force"
            sync_dashboards
          else
            sync_dashboards if-changed
          fi
        ) &
      }

      # Subscribed before the first sync, so a waybar that comes up while it
      # runs still gets its openlayer event handled below.
      exec 3< <(socat -u "UNIX-CONNECT:$_sock" -)

      until eww ping >/dev/null 2>&1; do sleep 0.5; done
      eww close-all 2>/dev/null || true
      ${lib.optionalString wlEnabled ''eww open wallpaper-layer 2>/dev/null || true''}
      sync_dashboards

      while IFS= read -r line <&3; do
        case "$line" in
          monitoradded*|monitorremoved*)
            touch "$_force"
            debounced_sync
            ;;
          # waybar's exclusive zone sets the dashboard height. It may come up
          # after the first sync, and restarts on monitor and color changes.
          "openlayer>>waybar"|"closelayer>>waybar")
            debounced_sync
            ;;
          workspacev2*|focusedmonv2*|moveworkspacev2*)
            if [ -n "$_ws" ]; then update_visibility; fi
            ;;
        esac
      done
    '';
  };

  ewwYuck =
    ''
      (defpoll wg_nodes
        :interval "10s"
        :initial "[]"
        `eww-wg-status`)

      (deflisten vm_status
        :initial "{\"running\":[],\"stopped\":[]}"
        `eww-mvm-status --watch`)

      (defpoll router_stats
        :interval "10s"
        :initial "{\"current\":\"\",\"connections\":[],\"pending\":0}"
        `eww-router-stats`)

      (defpoll net_stats
        :interval "10s"
        :initial "{\"wan\":{\"iface\":\"\",\"down\":\"\",\"up\":\"\"},\"vms\":[],\"total\":0,\"total_fmt\":\"0B/s\"}"
        `eww-net-stats`)

      (defpoll gc_status
        :interval "10s"
        :initial "{\"count\":0,\"names\":[]}"
        `eww-gc-status`)

      (defpoll loadavg
        :interval "5s"
        :initial "0.00 0.00 0.00"
        `cut -d' ' -f1-3 /proc/loadavg`)

      (deflisten todos
        :initial "[]"
        `eww-todo-listen`)

      (defpoll git_repos
        :interval "30s"
        :initial "[]"
        `eww-git-status`)

      (deflisten graph_hist
        :initial "{\"cpu\":[],\"net\":[]}"
        `eww-graph-history`)

      (defpoll weather
        :interval "60s"
        :initial "{\"stale\":false,\"locations\":[]}"
        `eww-weather`)

      ;; Monitors whose dashboard is shown, as {"<monitor>": true}; set by
      ;; eww-dashboard-watch.
      (deflisten dash_on
        :initial "{}"
        `eww-dash-on-listen`)

      ;; One per monitor, opened by eww-dashboard-watch and kept open. Sized
      ;; by its content (width/height: left half, below waybar), so a hidden
      ;; dashboard shrinks the layer to a 1px column in the screen gap, which
      ;; covers nothing, while its widgets and their polls stay alive.
      (defwindow dashboard [mon width height]
        :monitor 0
        :geometry (geometry
          :x "${toString (gaps - shadowRoom)}px"
          :y "-${toString shadowRoom}px"
          :width "1px"
          :height "1px"
          :anchor "top left")
        :exclusive false
        :stacking "fg" ;; above windows, see the header of modules/eww.nix
        :namespace "eww-dashboard" ;; target of the layer blur rule in modules/hyprland.nix
        :focusable false
        (dashboard :mon mon :width width :height height))

      ;; Appears and disappears at once: a slide resizes the whole layer on
      ;; every frame.
      (defwidget dashboard [mon width height]
        (revealer
          :reveal {dash_on[mon] ?: false}
          :transition "none"
          (box
            :class "dash-root"
            :width width
            :height height
            :orientation "h"
            :space-evenly true
            :spacing ${toString gaps}
            (dash-column (vm-status-widget) (exit-nodes-widget) (router-widget) (traffic-widget))
            (dash-column (git-widget) (todo-widget) (weather-widget) (cpu-widget)))))

      (defwidget dash-column []
        (box
          :orientation "v"
          :space-evenly false
          :spacing ${toString gaps}
          (children)))

      (defwidget block-title [text ?aside]
        (box
          :orientation "h"
          :space-evenly false
          (label
            :class "title"
            :text text
            :hexpand true
            :halign "start")
          (label
            :class "title-aside"
            :visible {aside != ""}
            :text {aside ?: ""})))

      (defwidget vm-status-widget []
        (box
          :class "block"
          :vexpand true
          :orientation "v"
          :space-evenly false
          :visible {arraylength(vm_status.running) > 0 || gc_status.count > 0}
          (block-title :text "VMS")
          ;; Rows scroll inside the block instead of growing it past the screen.
          (scroll
            :vscroll true
            :hscroll false
            :vexpand true
            (box
              :orientation "v"
              :space-evenly false
              (label
                :class {gc_status.count > 0 ? "vs-pending unsaved" : "vs-pending"}
                :visible {gc_status.count > 0}
                :text {"+" + gc_status.count + " orphaned (shard gc)"}
                :halign "start")
              (for vm in {vm_status.running}
                (vm-row-running :vm vm))
              (for vm in {vm_status.stopped}
                (vm-row-stopped :vm vm))))))

      (defwidget vm-row-running [vm]
        (box
          :class "vm-row"
          :orientation "h"
          :space-evenly false
          :spacing 6
          (label
            :class "vm-dot running"
            :text "●")
          (label
            :class "vm-name"
            :text {vm.name}
            :hexpand true
            :halign "start")
          (label
            :class "vm-ip"
            :text {vm.ip})))

      (defwidget vm-row-stopped [vm]
        (box
          :class "vm-row stopped"
          :orientation "h"
          :space-evenly false
          :spacing 6
          (label
            :class "vm-dot stopped"
            :text "○")
          (label
            :class "vm-name stopped"
            :text {vm.name}
            :hexpand true
            :halign "start")))

      (defwidget exit-nodes-widget []
        (box
          :class "block"
          :vexpand true
          :orientation "v"
          :space-evenly false
          :visible {router_stats.current != "" || arraylength(vm_status.running) > 0 || gc_status.count > 0}
          (block-title :text "EXIT NODES")
          ;; Rows scroll inside the block instead of growing it past the screen.
          (scroll
            :vscroll true
            :hscroll false
            :vexpand true
            (box
              :orientation "v"
              :space-evenly false
              (label
                :class "node-meta"
                :visible {arraylength(wg_nodes) == 0}
                :text "none active"
                :halign "start")
              (for node in wg_nodes
                (node-row :node node))))))

      ;; Click toggles the VM between its exit node and direct WAN routing.
      (defwidget node-row [node]
        (eventbox
          :class "node-row"
          :cursor "pointer"
          :tooltip {node.vpn == "on" ? "click: route ''${node.vm} direct (VPN off)" : "click: route ''${node.vm} through its exit node"}
          :onclick "eww-vpn-toggle ''${node.vm} ''${node.vpn == 'on' ? 'off' : 'on'} &"
          (box
            :orientation "v"
            :space-evenly false
            (box
              :orientation "h"
              :space-evenly false
              :spacing 6
              (label
                :class "node-dot ''${node.vpn == 'on' ? node.class : node.vpn}"
                :text {node.vpn == "on" && node.class == "active" ? "●" : "○"})
              (label
                :class "node-vm ''${node.vpn}"
                :text {node.vm}
                :hexpand true
                :halign "start")
              (label
                :class "node-ep ''${node.vpn == 'on' ? node.class : node.vpn}"
                :text {node.vpn == "on" ? node.location : node.vpn == "blocked" ? "blocked" : "vpn off · direct"}))
            (label
              :class "node-meta"
              :text {(node.location == node.endpoint ? "" : node.endpoint + "   ") + node.age + "   " + node.rx + "↓  " + node.tx + "↑  total"}
              :halign "start"))))

      (defwidget router-widget []
        (box
          :class "block"
          :vexpand true
          :orientation "v"
          :space-evenly false
          :visible {router_stats.current != ""}
          (block-title
            :text "NETWORK"
            :aside {router_stats.current})
          ;; Rows scroll inside the block instead of growing it past the screen.
          (scroll
            :vscroll true
            :hscroll false
            :vexpand true
            (box
              :orientation "v"
              :space-evenly false
              (label
                :class {router_stats.pending > 0 ? "rs-pending unsaved" : "rs-pending"}
                :visible {router_stats.pending > 0}
                :text {"+" + router_stats.pending + " unsaved"}
                :halign "start")
              (net-wan-row :stats {net_stats.wan})
              (for vm in {net_stats.vms}
                (net-vm-row :vm vm))))))

      (defwidget net-wan-row [stats]
        (box
          :class "net-row wan-row"
          :orientation "h"
          :space-evenly false
          :spacing 6
          (label
            :class "net-iface"
            :text {stats.iface}
            :hexpand true
            :halign "start")
          (label
            :class "net-down"
            :text {stats.down + "↓"})
          (label
            :class "net-up"
            :text {stats.up + "↑"})))

      (defwidget net-vm-row [vm]
        (box
          :class "net-row"
          :orientation "h"
          :space-evenly false
          :spacing 6
          (label
            :class "net-vm"
            :text {vm.vm}
            :hexpand true
            :halign "start")
          (label
            :class "net-down"
            :text {vm.down + "↓"})
          (label
            :class "net-up"
            :text {vm.up + "↑"})))

      ;; Combined throughput of every bridge in the NETWORK block, auto-scaled
      ;; to its own recent peak. Same shape as cpu-widget so the graphs line up.
      (defwidget traffic-widget []
        (box
          :class "block"
          :orientation "v"
          :space-evenly false
          :visible {net_stats.wan.iface != ""}
          (block-title
            :text "TRAFFIC"
            :aside {"all " + arraylength(net_stats.vms) + " bridges, down + up · " + net_stats.total_fmt + " · peak " + (graph_hist.net_peak ?: "0B/s")})
          (history-graph :class "net-graph" :values {graph_hist.net})))

      ;; One bar per graph_hist sample (eww-graph-history), oldest on the left.
      ;; Drawn from that list rather than eww's graph widget, so the history
      ;; survives the dashboard being reopened.
      (defwidget history-graph [class values]
        (box
          :class "graph ''${class}"
          :height ${toString graphHeight}
          :spacing 1
          (for h in values
            (box :class {h > 0 ? "graph-bar" : "graph-bar empty"} :valign "end" :hexpand true :height h))))

      (defwidget cpu-widget []
        (box
          :class "block"
          :orientation "v"
          :space-evenly false
          (block-title
            :text "CPU"
            :aside {"load " + loadavg + " · " + arraylength(EWW_CPU.cores) + " threads · " + round(EWW_CPU.avg, 0) + "%"})
          (history-graph :class "cpu-graph" :values {graph_hist.cpu})))

      (defwidget git-widget []
        (box
          :class "block"
          :vexpand true
          :orientation "v"
          :space-evenly false
          :visible {arraylength(git_repos) > 0}
          (block-title
            :text "GIT"
            :aside {jq(git_repos, "map(select(.state != \"clean\")) | length") + " need attention"})
          ;; Rows scroll inside the block instead of growing it past the screen.
          (scroll
            :vscroll true
            :hscroll false
            :vexpand true
            (box
              :orientation "v"
              :space-evenly false
              (for repo in git_repos
                (box
                  :class "git-repo"
                  :orientation "v"
                  :space-evenly false
                  (box
                    :orientation "h"
                    :space-evenly false
                    :spacing 6
                    (label
                      :class "git-dot ''${repo.state}"
                      :text {repo.state == "clean" ? "●" : repo.state == "missing" ? "○" : "◆"})
                    (label
                      :class "git-name ''${repo.state}"
                      :text {repo.name}
                      :hexpand true
                      :halign "start")
                    (label
                      :class "git-branch"
                      :text {repo.branch}))
                  (label
                    :class "git-summary ''${repo.state}"
                    :halign "start"
                    :xalign 0
                    :wrap true
                    :text {repo.summary})))))))

      (defwidget todo-widget []
        (box
          :class "block"
          :vexpand true
          :orientation "v"
          :space-evenly false
          (block-title
            :text "TODO"
            :aside {arraylength(todos) == 0 ? "" : jq(todos, "map(select(.done | not)) | length") + " open"})
          ;; Rows scroll inside the block instead of growing it past the screen.
          (scroll
            :vscroll true
            :hscroll false
            :vexpand true
            (box
              :orientation "v"
              :space-evenly false
              (label
                :class "todo-empty"
                :visible {arraylength(todos) == 0}
                :halign "start"
                :text "nothing to do")
              (for item in todos
                (eventbox
                  :class "todo-item"
                  :cursor "pointer"
                  :onclick "todo toggle ''${item.i}"
                  (box
                    :orientation "h"
                    :space-evenly false
                    :spacing 6
                    (label
                      :class "todo-box ''${item.done ? 'done' : '''}"
                      :valign "start"
                      :text {item.done ? "●" : "○"})
                    (label
                      :class "todo-text ''${item.done ? 'done' : '''}"
                      :halign "start"
                      :hexpand true
                      :xalign 0
                      :wrap true
                      :text {item.text}))))))))

      (defwidget weather-widget []
        (box
          :class "block"
          :vexpand true
          :orientation "v"
          :space-evenly false
          :visible {arraylength(weather.locations) > 0}
          (block-title
            :text "WEATHER"
            :aside {weather.stale ? "offline" : ""})
          ;; Rows scroll inside the block instead of growing it past the screen.
          (scroll
            :vscroll true
            :hscroll false
            :vexpand true
            (box
              :orientation "v"
              :space-evenly false
              (for loc in {weather.locations}
                (box
                  :class "wx-loc"
                  :orientation "v"
                  :space-evenly false
                  (box
                    :orientation "h"
                    :space-evenly false
                    :spacing 6
                    (label
                      :class "wx-name"
                      :text {loc.name}
                      :hexpand true
                      :halign "start")
                    (label
                      :class "wx-desc"
                      :text {loc.desc})
                    (label
                      :class "wx-icon ''${loc.class}"
                      :text {loc.icon})
                    (label
                      :class "wx-temp"
                      :text {loc.temp}))
                  (box
                    :class "wx-days"
                    :orientation "h"
                    :space-evenly true
                    (for day in {loc.days}
                      (box
                        :orientation "v"
                        :space-evenly false
                        :halign {day.align}
                        (label
                          :class "wx-day"
                          :halign {day.align}
                          :text {day.day})
                        (box
                          :orientation "h"
                          :space-evenly false
                          :halign {day.align}
                          :spacing 4
                          (label
                            :class "wx-icon ''${day.class}"
                            :text {day.icon})
                          (label
                            :class "wx-range"
                            :text {day.hi + "/" + day.lo})))))))))))
    ''
    + lib.optionalString wlEnabled ''

      (defwindow wallpaper-layer
        :monitor 0
        :geometry (geometry
          :x "0px"
          :y "0px"
          :width "${toString cfg.screenWidth}px"
          :height "${toString cfg.screenHeight}px"
          :anchor "bottom left")
        :exclusive false
        :stacking "bottom"
        :focusable false
        (wallpaper-layer-content))

      (defwidget wallpaper-layer-content []
        (overlay
          (image
            :path "${cfg.image}"
            :image-width ${toString cfg.imageWidth}
            :image-height ${toString cfg.imageHeight}
            :halign "${cfg.halign}"
            :valign "${cfg.valign}")
    ''
    + lib.optionalString (wlEnabled && cfg.title.text != "") ''
      (label
        :class "wl-title"
        :halign "start"
        :valign "start"
        :text "${cfg.title.text}")
    ''
    + lib.optionalString (wlEnabled && cfg.caption.text != "") ''
      (label
        :class "wl-caption"
        :halign "start"
        :valign "start"
        :justify "left"
        :text "${cfg.caption.text}")
    ''
    + lib.optionalString wlEnabled ''
      ))
    '';

  ewwScss =
    ''
      @import "/home/${username}/.cache/wal/colors.scss";

      window {
        background-color: transparent;
      }

      * {
        font-family: "${fontFamily}", monospace;
        font-size: ${toString fontSize}pt;
        color: $foreground;
        background-color: transparent;
      }

      .block {
        background-color: rgba($color0, ${panelOpacity});
        border-radius: ${panelRadius}px;
        padding: ${blockPadding};
        box-shadow: ${blockShadow.css};
      }

      .dash-root {
        padding: ${toString shadowRoom}px ${toString shadowRoom}px ${toString shadowRoomBottom}px ${toString shadowRoom}px;
      }

      .title {
        font-weight: bold;
        color: $color4;
        letter-spacing: 0.06em;
        margin-bottom: 4px;
      }

      .title-aside {
        font-weight: bold;
        color: $foreground;
        margin-bottom: 4px;
      }

      /* vms */

      .vs-pending.unsaved {
        color: $color1;
      }

      .vm-row {
        margin-top: 3px;
      }

      .vm-dot {
        min-width: 14px;
      }
      .vm-dot.running { color: $color2; }
      .vm-dot.stopped { color: $color8; }

      .vm-name {
        font-weight: bold;
        color: $foreground;
      }
      .vm-name.stopped {
        color: $color8;
        font-weight: normal;
      }

      .vm-ip {
        color: $color8;
      }

      /* exit nodes */

      .node-row {
        margin-top: 4px;
      }

      .node-dot {
        min-width: 14px;
      }
      .node-dot.active,
      .node-ep.active    { color: $color2; }
      .node-dot.stale,
      .node-ep.stale     { color: $color3; }
      .node-dot.dead,
      .node-ep.dead      { color: $color1; }
      .node-dot.off,
      .node-ep.off       { color: $color8; }
      .node-dot.blocked,
      .node-ep.blocked   { color: $color1; }

      .node-vm {
        font-weight: bold;
        color: $foreground;
      }
      .node-vm.off {
        color: $color8;
      }
      .node-row:hover .node-vm {
        color: $color4;
      }

      .node-meta {
        color: $color8;
        margin-top: 1px;
      }

      /* network */

      .rs-pending.unsaved {
        color: $color1;
      }

      .net-row {
        margin-top: 3px;
      }

      .wan-row {
        margin-top: 4px;
      }

      .net-iface {
        font-weight: bold;
        color: $foreground;
      }

      .net-vm {
        color: $foreground;
      }

      .net-down {
        color: $color8;
        min-width: 70px;
      }

      .net-up {
        color: $color8;
      }

      /* cpu + traffic graphs */

      .graph {
        margin-top: 4px;
      }
      .graph-bar {
        background-color: $color4;
      }
      /* GTK draws a 0px bar 1px tall */
      .graph-bar.empty {
        background-color: transparent;
      }


      /* git */

      .git-repo {
        margin-top: 4px;
      }
      .git-dot {
        min-width: 14px;
      }
      .git-dot.clean    { color: $color2; }
      .git-dot.diverged { color: $color4; }
      .git-dot.dirty    { color: $color3; }
      .git-dot.conflict { color: $color1; }
      .git-dot.missing  { color: $color8; }
      .git-name {
        font-weight: bold;
      }
      .git-name.missing {
        font-weight: normal;
        color: $color8;
      }
      .git-branch,
      .git-summary {
        color: $color8;
      }
      .git-summary {
        margin-left: 20px;
      }
      .git-summary.conflict {
        color: $color1;
      }

      /* todo */

      .todo-item {
        margin-top: 3px;
      }
      .todo-box {
        min-width: 14px;
        color: $color4;
      }
      .todo-box.done {
        color: $color8;
      }
      .todo-text.done {
        color: $color8;
        text-decoration-line: line-through;
      }
      .todo-item:hover .todo-text {
        color: $color4;
      }
      .todo-empty {
        color: $color8;
      }

      /* weather */

      .wx-loc {
        margin-top: 6px;
      }
      .wx-name {
        font-weight: bold;
      }
      .wx-desc,
      .wx-day,
      .wx-range {
        color: $color8;
      }
      .wx-temp {
        font-weight: bold;
      }
      .wx-days {
        margin-top: 2px;
      }
      .wx-icon.sun   { color: $color3; }
      .wx-icon.night { color: $color7; }
      .wx-icon.cloud { color: $foreground; }
      .wx-icon.fog   { color: $color8; }
      .wx-icon.rain  { color: $color4; }
      .wx-icon.snow  { color: $color7; }
      .wx-icon.storm { color: $color5; }
    ''
    + lib.optionalString wlEnabled ''

      .wl-title {
        font-family: "Iosevka Thin Extended";
        font-size: ${toString (fontSize * 4.4)}pt;
        color: $color4;
        letter-spacing: 0.06em;
        margin-left: ${toString cfg.title.x}px;
        margin-top: ${toString cfg.title.y}px;
      }

      .wl-caption {
        font-size: ${toString fontSize}pt;
        color: $foreground;
        margin-left: ${toString cfg.caption.x}px;
        margin-top: ${toString cfg.caption.y}px;
      }
    '';

  ewwYuckFile = pkgs.writeText "eww.yuck" ewwYuck;
  ewwScssFile = pkgs.writeText "eww.scss" ewwScss;
in {
  options.hydrix.eww = {
    dashboard = {
      weather.locations = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Label shown in the weather block.";
            };
            latitude = lib.mkOption {
              type = lib.types.float;
              description = "Latitude in decimal degrees.";
            };
            longitude = lib.mkOption {
              type = lib.types.float;
              description = "Longitude in decimal degrees.";
            };
          };
        });
        default = [];
        example = [
          {
            name = "Stockholm";
            latitude = 59.33;
            longitude = 18.07;
          }
        ];
        description = ''
          Locations for the dashboard's weather block (Open-Meteo, fetched
          through the router VM so it works in lockdown mode). The block is
          hidden when empty. Keep it to about ten locations: the router caps
          the coordinate list it accepts at 255 characters.
        '';
      };
      monitors = lib.mkOption {
        type = lib.types.enum ["all" "internal"];
        default = "internal";
        description = ''
          Which monitors get a dashboard: every connected output, or only
          internal panels (outputs named eDP-*, LVDS-* or DSI-*). Ignored
          while dashboard.workspace is set.
        '';
      };
      workspace = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        example = 1;
        description = ''
          Show the dashboard only on this workspace, on whichever monitor
          currently has it, and keep tiled windows on that workspace out of
          the dashboard's half. null shows the dashboards on every workspace,
          behind windows, with nothing reserved.
        '';
      };
      lockscreen = {
        enable = lib.mkEnableOption ''
          the VMS and NETWORK blocks on the hyprlock lockscreen, left and right
          of the clock on every monitor. Anyone at the locked machine can read
          them: VM names, IPs, SSID and per-bridge rates'';
        fontSize = lib.mkOption {
          type = lib.types.ints.positive;
          default = fontSize * 3 / 2;
          defaultText = lib.literalExpression "eww font size * 1.5";
          description = "Font size of the lockscreen blocks, in hyprlock's logical px.";
        };
        opacity = lib.mkOption {
          type = lib.types.numbers.between 0 1;
          default = 0.6;
          description = ''
            Opacity of the blocks' color0 background. Lower than the eww
            panels' overlay opacity because hyprlock already dims its blurred
            backdrop to half brightness.
          '';
        };
      };
      git.extraRepos = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        example = {Hydrix = "/home/user/Hydrix";};
        description = ''
          Extra repositories (label -> absolute path) for the dashboard's git
          block, on top of hydrix.paths.configDir and hydrix.repos.entries.
        '';
      };
    };

    wallpaperLayer = {
      enable = lib.mkEnableOption "wallpaper foreground-cutout overlay in eww";
      image = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Absolute filesystem path to an alpha-cutout PNG (background erased
          to transparent), read at runtime, not copied into the Nix store, so
          replacing the file doesn't require a rebuild. Same convention as
          hydrix.greetd.background.
        '';
      };
      halign = lib.mkOption {
        type = lib.types.enum ["start" "center" "end" "fill"];
        default = "end";
        description = "Horizontal anchor for the cutout within the monitor.";
      };
      valign = lib.mkOption {
        type = lib.types.enum ["start" "center" "end" "fill"];
        default = "end";
        description = "Vertical anchor for the cutout within the monitor.";
      };
      screenWidth = lib.mkOption {
        type = lib.types.int;
        default = 1920;
        description = "Hyprland logical screen width (physical panel width / hyprInternalScale).";
      };
      screenHeight = lib.mkOption {
        type = lib.types.int;
        default = 1200;
        description = "Hyprland logical screen height (physical panel height / hyprInternalScale).";
      };
      imageWidth = lib.mkOption {
        type = lib.types.int;
        default = 1697;
        description = "Rendered width of the cutout in logical px (keep the source PNG's aspect ratio).";
      };
      imageHeight = lib.mkOption {
        type = lib.types.int;
        default = 1200;
        description = "Rendered height of the cutout in logical px (keep the source PNG's aspect ratio).";
      };
      title = {
        text = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "Large bold title label overlaid on the cutout (empty disables it). Rendered at 4x the base font size.";
        };
        x = lib.mkOption {
          type = lib.types.int;
          default = 0;
          description = "Horizontal position in logical px from the window's left edge (use `slurp -p` to pick a point).";
        };
        y = lib.mkOption {
          type = lib.types.int;
          default = 0;
          description = "Vertical position in logical px from the window's top edge (use `slurp -p` to pick a point).";
        };
      };
      caption = {
        text = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "Secondary caption label overlaid on the cutout (empty disables it). Rendered at the base font size.";
        };
        x = lib.mkOption {
          type = lib.types.int;
          default = 0;
          description = "Horizontal position in logical px from the window's left edge (use `slurp -p` to pick a point).";
        };
        y = lib.mkOption {
          type = lib.types.int;
          default = 0;
          description = "Vertical position in logical px from the window's top edge (use `slurp -p` to pick a point).";
        };
      };
    };
  };

  config = lib.mkIf config.hydrix.hyprland.enable {
    # Centered in the left and right halves, one size for both.
    hydrix.hyprland.hyprlockBlocks = lib.mkIf dash.lockscreen.enable (lib.mapAttrs (arg: x: {
        command = "${hyprlockDashboard}/bin/hyprlock-dashboard ${arg}";
        inherit x;
        group = "dashboard";
        inherit (dash.lockscreen) fontSize opacity;
      }) {
        vms = "-25%";
        net = "25%";
      });

    home-manager.users.${username} = {lib, ...}: {
      home.packages = [
        ewwPkg
        ewwRouterStats
        ewwWgStatus
        ewwVpnToggle
        ewwMvmStatus
        ewwGcStatus
        ewwNetStats
        ewwGitStatus
        ewwWeather
        todo
        ewwTodoListen
        ewwDashOnListen
        ewwGraphHistory
        ewwDashboardWatch
      ];

      # Only rewritten when the content changed: eww live-reloads on any write,
      # and a reload racing the watcher is what leaves stacked windows. A real
      # change restarts eww.service instead (the watcher follows via PartOf),
      # so every window is reopened by one clean daemon.
      home.activation.ewwConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/eww"
        _changed=0
        mkdir -p "$_dir"
        for _f in eww.yuck:${ewwYuckFile} eww.scss:${ewwScssFile}; do
          _dst="$_dir/''${_f%%:*}"; _src="''${_f#*:}"
          [ -L "$_dst" ] && rm "$_dst"
          if ! ${pkgs.diffutils}/bin/cmp -s "$_src" "$_dst"; then
            cp "$_src" "$_dst" && chmod 644 "$_dst"
            _changed=1
          fi
        done
        if [ "$_changed" = 1 ]; then
          ${pkgs.systemd}/bin/systemctl --user try-restart eww.service 2>/dev/null || true
        fi
      '';

      systemd.user.paths.eww-colors = {
        Unit.Description = "Watch pywal SCSS for eww color reload";
        Path.PathChanged = "%h/.cache/wal/colors.scss";
        Install.WantedBy = ["hyprland-session.target"];
      };

      systemd.user.services.eww-colors = {
        Unit = {
          Description = "Reload eww on pywal color change";
          After = ["hyprland-session.target"];
        };
        Service = {
          Type = "oneshot";
          # No daemon, nothing to reload (and the client must not start one).
          ExecStart = "-${ewwPkg}/bin/eww --no-daemonize reload-css";
        };
      };

      systemd.user.services.eww = {
        Unit = {
          Description = "eww daemon";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${ewwPkg}/bin/eww daemon --no-daemonize";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };

      systemd.user.services.eww-dashboard-watch = {
        Unit = {
          Description = "eww dashboard watcher";
          # Restarted along with the daemon, so it reopens every window.
          Requires = ["eww.service"];
          After = ["hyprland-session.target" "eww.service"];
          PartOf = ["hyprland-session.target" "eww.service"];
        };
        Service = {
          Type = "simple";
          ExecStart = "${ewwDashboardWatch}/bin/eww-dashboard-watch";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };
    };
  };
}
