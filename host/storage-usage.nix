# Disk use of the Hydrix parts of the host, for the bar's FS menu: the host store, the tier
# stores, store views, caches and each VM directory, as /run/hydrix-storage/usage.json.
# Measured as root at idle priority, 5 minutes after boot, hourly after that, and when the
# menu's REFRESH writes /run/hydrix-storage/refresh. One du over every path counts each
# hardlinked file once, under the first path that holds it.
{
  config,
  lib,
  pkgs,
  ...
}: let
  bar = config.hydrix.quickshell.bar;
  dir = "/run/hydrix-storage";

  measure = pkgs.writeShellApplication {
    name = "hydrix-storage-usage";
    runtimeInputs = [pkgs.coreutils pkgs.jq pkgs.findutils];
    text = ''
      stores=/var/lib/hydrix/stores
      parts=()
      labels=()
      add() { [ -d "$2" ] && { parts+=("$2"); labels+=("$1"); }; }
      add "host store" /nix/store
      add "profile tier" "$stores/profile"
      add "infra tier" "$stores/infra"
      add "store views" "$stores/views"
      add caches /var/lib/hydrix/caches
      mapfile -t vms < <(find /var/lib/microvms -mindepth 1 -maxdepth 1 -type d -printf '%P\n' 2>/dev/null | sort)

      declare -A size=()
      while IFS=$'\t' read -r bytes path; do
        size[$path]=$bytes
      done < <(du -sx -B1 -- "''${parts[@]}" "''${vms[@]/#//var/lib/microvms/}" 2>/dev/null || true)

      {
        for i in "''${!parts[@]}"; do
          printf 'part\t%s\t%s\n' "''${labels[$i]}" "''${size[''${parts[$i]}]:-0}"
        done
        for vm in "''${vms[@]}"; do
          d=/var/lib/microvms/$vm
          gens=$(find "$d/generations" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
          home=0
          [ -f "$d/home.luks" ] && home=$(( $(stat -c '%b * %B' "$d/home.luks") ))
          printf 'vm\t%s\t%s\t%s\t%s\n' "$vm" "''${size[$d]:-0}" "$gens" "$home"
        done
      } | jq -Rsc --argjson ts "$(date +%s)" \
          --argjson fs "$(df -B1 --output=size,used,avail /var/lib/microvms 2>/dev/null \
            | tail -1 | jq -Rc 'split(" ") | map(select(. != "") | tonumber) | {size: .[0], used: .[1], avail: .[2]}')" '
          [split("\n")[] | select(. != "") | split("\t")] as $rows
          | {ts: $ts, fs: $fs,
             parts: [$rows[] | select(.[0] == "part")
                     | {id: (.[1] | gsub(" "; "-")), label: .[1], bytes: (.[2] | tonumber)}],
             vms: [$rows[] | select(.[0] == "vm")
                   | {name: .[1], bytes: (.[2] | tonumber), gens: (.[3] | tonumber), home: (.[4] | tonumber)}]}
        ' > "${dir}/usage.json.tmp"
      chmod 0644 "${dir}/usage.json.tmp"
      mv "${dir}/usage.json.tmp" "${dir}/usage.json"
    '';
  };
in {
  config = lib.mkIf (config.hydrix.isHost && config.hydrix.microvmHost.enable && bar.enable && bar.menus.enable) {
    # The refresh file takes writes from the users group only: it can start a measurement,
    # nothing else.
    systemd.tmpfiles.rules = [
      "d ${dir} 0755 root root -"
      "f ${dir}/refresh 0620 root users -"
    ];

    systemd.services.hydrix-storage-usage = {
      description = "Measure Hydrix disk use for the bar";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${measure}/bin/hydrix-storage-usage";
        Nice = 19;
        IOSchedulingClass = "idle";
        CPUSchedulingPolicy = "idle";
        ProtectHome = true;
        PrivateNetwork = true;
        NoNewPrivileges = true;
      };
    };

    systemd.timers.hydrix-storage-usage = {
      wantedBy = ["timers.target"];
      timerConfig = {
        OnBootSec = "5min";
        OnUnitActiveSec = "1h";
      };
    };

    systemd.paths.hydrix-storage-usage = {
      wantedBy = ["multi-user.target"];
      pathConfig = {
        PathChanged = "${dir}/refresh";
        Unit = "hydrix-storage-usage.service";
      };
    };
  };
}
