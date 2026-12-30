# App launcher (hydrix-apps, vm-launch), workspace-aware:
# - Host workspace: host desktop applications
# - VM workspace (VM running): the VM's desktop applications
# - VM workspace (VM stopped): prompts to start the VM
# - --host: host applications on any workspace; --run: host PATH programs
#
# VM apps are listed from the VM's nix store profile, which is accessible from
# the host without SSH. The selected app is launched inside the VM via
# hypr-ws-app (shard run).
#
# Every menu goes through hydrix-menu (menu.nix), the program in
# hydrix.graphical.ui.launcher.menu.
#
# Gated on hydrix.hyprland.enable.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  menuPkg = import ./menu.nix {inherit config lib pkgs;};
  menu = "${menuPkg}/bin/hydrix-menu";
  launcherCmd = pkgs.writeShellScript "hydrix-launcher" ''
    [ $# -eq 0 ] && set -- drun
    exec ${menu} "$@"
  '';
  wsApp = config.hydrix.hyprland.scripts.wsApp or "shard run";

  appsLauncher = pkgs.writeShellScriptBin "hydrix-apps" ''
    set -euo pipefail

    readonly MICROVM_SCRIPT="shard"
    readonly VM_REGISTRY="/etc/hydrix/vm-registry.json"
    readonly ENGAGEMENTS_FILE="''${HOME}/.local/share/hydrix/engagements.json"

    # A VM's display label for notification headlines: <profile>-<engagement> for a
    # bound task slot, else its registry label (e.g. HÄX), else its name.
    vm_label_of() {
        local vm="$1" key="" slot="" label="" eng="" cand
        if [[ -f "$VM_REGISTRY" ]]; then
            IFS='|' read -r key slot label < <(${pkgs.jq}/bin/jq -r --arg v "$vm" \
                '[to_entries[] | select(.value.vmName == $v)][0] // empty | "\(.key)|\(.value.taskSlot // "")|\(.value.label // "")"' \
                "$VM_REGISTRY" 2>/dev/null) || true
        fi
        if [[ -n "$key" && -n "$slot" && -f "$ENGAGEMENTS_FILE" ]]; then
            eng=$(${pkgs.jq}/bin/jq -r --arg v "$vm" '.slots[$v] // empty' "$ENGAGEMENTS_FILE" 2>/dev/null || true)
            if [[ "$eng" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
                cand="''${key%-"$slot"}-$eng"
                if ! ${pkgs.jq}/bin/jq -e --arg k "$cand" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
                    printf '%s\n' "$cand"
                    return
                fi
            fi
        fi
        printf '%s\n' "''${label:-$vm}"
    }

    # Display name for launcher menus and prompts: "microvm-<label>" where <label> is
    # the registry key or <profile>-<engagement> for a bound task slot (never exposes
    # the -[machine-name] suffix).
    vm_display_name() {
        local vm="$1" key="" slot="" eng="" cand
        if [[ -f "$VM_REGISTRY" ]]; then
            IFS='|' read -r key slot < <(${pkgs.jq}/bin/jq -r --arg v "$vm" \
                '[to_entries[] | select(.value.vmName == $v)][0] // empty | "\(.key)|\(.value.taskSlot // "")"' \
                "$VM_REGISTRY" 2>/dev/null) || true
        fi
        if [[ -n "$key" ]]; then
            if [[ -n "$slot" && -f "$ENGAGEMENTS_FILE" ]]; then
                eng=$(${pkgs.jq}/bin/jq -r --arg v "$vm" '.slots[$v] // empty' "$ENGAGEMENTS_FILE" 2>/dev/null || true)
                if [[ "$eng" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
                    cand="''${key%-"$slot"}-$eng"
                    if ! ${pkgs.jq}/bin/jq -e --arg k "$cand" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
                        key="$cand"
                    fi
                fi
            fi
            printf 'microvm-%s\n' "$key"
            return
        fi
        printf '%s\n' "$vm"
    }

    # ── Workspace Detection ────────────────────────────────────────────────

    get_current_workspace() {
        ${pkgs.hyprland}/bin/hyprctl activeworkspace -j 2>/dev/null \
            | ${pkgs.jq}/bin/jq -r '.id' \
            || echo "1"
    }

    ws_to_vm_type() {
        local ws="$1"

        if [[ -f "$VM_REGISTRY" ]]; then
            local profile
            profile=$(${pkgs.jq}/bin/jq -r --argjson w "$ws" \
                'to_entries[] | select(.value.workspace == $w) | .key' \
                "$VM_REGISTRY" 2>/dev/null | head -1)
            if [[ -n "$profile" && "$profile" != "null" ]]; then
                echo "$profile"
                return
            fi
        fi
        echo "host"
    }

    # ── VM Detection ───────────────────────────────────────────────────────

    get_running_microvms() {
        ${pkgs.systemd}/bin/systemctl list-units --type=service --state=running --no-legend 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep -oP 'microvm@\Kmicrovm-[a-z]+(-[a-z0-9-]+)?(?=\.service)' \
            | ${pkgs.gnugrep}/bin/grep -v '^$' || true
    }

    find_vms_by_type() {
        local vm_type="$1"
        local running
        running=$(get_running_microvms)
        {
            echo "$running" | ${pkgs.gnugrep}/bin/grep "^microvm-''${vm_type}$" || true
            echo "$running" | ${pkgs.gnugrep}/bin/grep "^microvm-''${vm_type}-" || true
        } | ${pkgs.gnugrep}/bin/grep -v '^$' | ${pkgs.coreutils}/bin/sort -u || true
    }

    is_vm_running() {
        local vm_type="$1"
        [[ -n "$(find_vms_by_type "$vm_type")" ]]
    }

    get_vm_system_path() {
        local vm_name="$1"
        local runner vm_system

        runner=""
        for p in \
            "/var/lib/microvms/''${vm_name}/current" \
            "/var/lib/microvms/''${vm_name}/booted"; do
            [[ -L "$p" ]] && { runner=$(readlink -f "$p"); break; }
        done

        [[ -z "$runner" ]] && return 1

        vm_system=$(${pkgs.gnugrep}/bin/grep -oP '/nix/store/\S+-nixos-system-\S+' \
            "''${runner}/bin/microvm-run" 2>/dev/null \
            | head -1 | ${pkgs.gnused}/bin/sed 's|/[^/]*$||')

        [[ -n "$vm_system" && -d "''${vm_system}/sw/bin" ]] \
            && echo "$vm_system" || return 1
    }

    # Lists real GUI apps from a VM's .desktop entries rather than every raw
    # executable in bin/ (which includes CLI noise like coreutils' own "[").
    # Both sw/share/applications (systemPackages) and the user's home-manager
    # profile (etc/profiles/per-user/<user>/share/applications, statically
    # part of the same system closure when useUserPackages is set) --
    # packages installed only via home-manager (e.g. programs.burp) ship
    # their .desktop file in the latter, not sw/share. Outputs "Name<TAB>exec"
    # pairs; exec is the bare command hypr-ws-app resolves via the VM's PATH.
    # A tier VM's system is not in the host store; shard writes its app list at build time
    # (/var/lib/microvms/<vm>/apps.tsv, from scripts/lib/tier-apps.py).
    vm_app_list() {
        local list="/var/lib/microvms/$1/apps.tsv" vm_system
        if [[ -f "$list" ]]; then
            ${pkgs.coreutils}/bin/cat "$list"
            return 0
        fi
        vm_system=$(get_vm_system_path "$1") || return 1
        list_vm_apps "$vm_system"
    }

    list_vm_apps() {
        local vm_system="$1" dir f name exec_line bin
        for dir in \
            "''${vm_system}/etc/profiles/per-user/${username}/share/applications" \
            "''${vm_system}/sw/share/applications"; do
            [[ -d "$dir" ]] || continue
            for f in "''${dir}"/*.desktop; do
                [[ -f "$f" ]] || continue
                # Terminal=true apps (htop, joshuto, etc.) need a terminal
                # emulator wrapped around them -- hypr-ws-app just execs the
                # bare command with no tty, so nothing visibly happens.
                ${pkgs.gnugrep}/bin/grep -qE '^(NoDisplay|Hidden|Terminal)=true' "$f" 2>/dev/null && continue
                name=$(${pkgs.gnugrep}/bin/grep -m1 '^Name=' "$f" 2>/dev/null | ${pkgs.coreutils}/bin/cut -d= -f2-)
                exec_line=$(${pkgs.gnugrep}/bin/grep -m1 '^Exec=' "$f" 2>/dev/null | ${pkgs.coreutils}/bin/cut -d= -f2-)
                # First token of Exec=, field codes (%f/%U/etc.) and any path stripped.
                bin=$(echo "$exec_line" | ${pkgs.gawk}/bin/awk '{print $1}' | ${pkgs.gnused}/bin/sed 's#.*/##')
                [[ -n "$name" && -n "$bin" ]] && printf '%s\t%s\n' "$name" "$bin"
            done
        done | ${pkgs.coreutils}/bin/sort -u -t $'\t' -k1,1
    }

    # ── Encrypted Volume Unlock ────────────────────────────────────────────
    # Mirrors the LUKS unlock in scripts/shard.nix cmd_start, but captures the
    # passphrase with the menu's --password mode instead of requiring a terminal. sudo is passwordless
    # for the interactive host user (security.sudo.wheelNeedsPassword = false),
    # so only the LUKS passphrase itself needs to be collected here.

    unlock_encrypted_volume() {
        local vm_name="$1"
        local luks_path="/var/lib/microvms/''${vm_name}/home.luks"
        local mapper_name="vm-''${vm_name}-home"

        [[ -f "$luks_path" ]] || return 0
        [[ -b "/dev/mapper/''${mapper_name}" ]] && return 0

        local display_name
        display_name=$(vm_display_name "$vm_name")

        # --lines 1 with an empty list sizes the menu to just the input row.
        local password
        password=$(${menu} dmenu --password --prompt "Unlock ''${display_name}" \
            --lines 1 < /dev/null) || true

        if [[ -z "$password" ]]; then
            ${pkgs.libnotify}/bin/notify-send -a launcher -t 3000 "Unlock cancelled: $(vm_label_of "$vm_name")" "''${display_name} stays stopped"
            return 1
        fi

        if ! printf '%s' "$password" | sudo ${pkgs.cryptsetup}/bin/cryptsetup luksOpen --key-file=- "$luks_path" "$mapper_name"; then
            ${pkgs.libnotify}/bin/notify-send -a launcher -t 3000 -u critical "Unlock failed: $(vm_label_of "$vm_name")" "Wrong passphrase for ''${display_name}?"
            return 1
        fi

        return 0
    }

    # ── VM Start Prompt ────────────────────────────────────────────────────

    show_vm_prompt() {
        local vm_type="$1"

        local vm_list=""
        local microvm_base="microvm-''${vm_type}"

        if [[ -d "/var/lib/microvms/''${microvm_base}" ]]; then
            vm_list+="''${microvm_base}"$'\n'
        fi

        for d in /var/lib/microvms/microvm-''${vm_type}-*/; do
            [[ -d "$d" ]] || continue
            local vname
            vname=$(${pkgs.coreutils}/bin/basename "$d")
            vm_list+="''${vname}"$'\n'
        done

        if [[ -f "$VM_REGISTRY" ]]; then
            local registered_vm
            registered_vm=$(${pkgs.jq}/bin/jq -r --arg p "$vm_type" '.[$p].vmName // empty' "$VM_REGISTRY" 2>/dev/null)
            if [[ -n "$registered_vm" && "$registered_vm" != "null" ]]; then
                if ! echo "$vm_list" | ${pkgs.gnugrep}/bin/grep -qxF "$registered_vm"; then
                    vm_list+="''${registered_vm}"$'\n'
                fi
            fi
        fi

        # Only built VMs can start; a declared one without a build gets a notification instead.
        local vm_map="" display_list="" vname dname unbuilt=""
        while IFS= read -r vname; do
            [[ -n "$vname" ]] || continue
            if [[ ! -e "/var/lib/microvms/''${vname}/current" ]]; then
                unbuilt="$vname"
                continue
            fi
            dname=$(vm_display_name "$vname")
            vm_map+="''${dname}"$'\t'"''${vname}"$'\n'
            display_list+="''${dname}"$'\n'
        done <<< "$vm_list"

        if [[ -z "$display_list" ]]; then
            if [[ -n "$unbuilt" ]]; then
                ${pkgs.libnotify}/bin/notify-send -a launcher -t 5000 \
                    "$(vm_label_of "$unbuilt") VM not built yet" "Build it: shard -b ''${vm_type}"
            else
                ${pkgs.libnotify}/bin/notify-send -a launcher -t 3000 "No ''${vm_type} VMs available" "None declared"
            fi
            return
        fi

        display_list+="cancel"

        local entry_count
        entry_count=$(echo -n "$display_list" | ${pkgs.gnugrep}/bin/grep -c .)

        local picked selection
        picked=$(echo -n "$display_list" \
            | ${menu} dmenu --prompt "Start ''${vm_type} VM" --lines "$entry_count") || true

        [[ -z "$picked" || "$picked" == "cancel" ]] && return

        selection=$(printf '%s' "$vm_map" \
            | ${pkgs.gawk}/bin/awk -F'\t' -v n="$picked" '$1==n{print $2; exit}')
        [[ -n "$selection" ]] || selection="$picked"

        unlock_encrypted_volume "$selection" || return

        # History only (hydrix-log) when shard shows the start stages itself.
        local category=hydrix-host
        if [[ -n "$(${pkgs.jq}/bin/jq -r '.statusCommand // empty' /etc/hydrix/host-config.json 2>/dev/null)" ]]; then
          category=hydrix-log
        fi
        ${pkgs.libnotify}/bin/notify-send -a launcher -t 2000 --category="$category" \
          "Starting $(vm_label_of "$selection") VM" "shard start ''${picked}" 2>/dev/null || true
        "$MICROVM_SCRIPT" start "$selection" &
        disown 2>/dev/null || true
    }

    # ── VM App Launcher ────────────────────────────────────────────────────
    # Lists executables from the VM's nix store profile (sw/bin/), accessible
    # from the host since /nix/store is shared. Shows them in the menu.
    # On selection, launches the command in the VM via hypr-ws-app.

    show_vm_app_launcher() {
        local vm_type="$1"
        local running_vms vm_count selected

        running_vms=$(find_vms_by_type "$vm_type")
        vm_count=$(echo "$running_vms" | ${pkgs.gnugrep}/bin/grep -c . 2>/dev/null || echo 0)

        if [[ "$vm_count" -eq 1 ]]; then
            selected=$(echo "$running_vms" | head -1)
        else
            local vm_map="" display_list="" vname dname picked
            while IFS= read -r vname; do
                [[ -n "$vname" ]] || continue
                dname=$(vm_display_name "$vname")
                vm_map+="''${dname}"$'\t'"''${vname}"$'\n'
                display_list+="''${dname}"$'\n'
            done <<< "$running_vms"

            picked=$(echo -n "$display_list" \
                | ${menu} dmenu --prompt "Select VM" --lines "$vm_count") || true

            [[ -z "$picked" ]] && return
            selected=$(printf '%s' "$vm_map" \
                | ${pkgs.gawk}/bin/awk -F'\t' -v n="$picked" '$1==n{print $2; exit}')
            [[ -n "$selected" ]] || selected="$picked"
        fi

        local display_name
        display_name=$(vm_display_name "$selected")

        # List VM apps from .desktop entries (host-accessible via /nix/store) --
        # see list_vm_apps for why, not a raw bin/ listing.
        local app_list selected_name selected_app
        if app_list=$(vm_app_list "$selected"); then
            selected_name=$(echo "$app_list" | ${pkgs.coreutils}/bin/cut -f1 \
                | ${menu} dmenu --prompt "''${display_name}") || true
            selected_app=$(echo "$app_list" \
                | ${pkgs.gawk}/bin/awk -F'\t' -v n="$selected_name" '$1==n{print $2; exit}')

            if [[ -n "$selected_app" ]]; then
                if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
                    ${wsApp} "$selected_app" &
                else
                    shard app "''${selected}" "$selected_app" &
                fi
                disown 2>/dev/null || true
            fi
        else
            # Fallback: VM runner not found, notify user
            ${pkgs.libnotify}/bin/notify-send -a launcher -t 4000 "No app list: $(vm_label_of "$selected")" \
                "Could not read ''${display_name}'s app list. Is the VM built?"
        fi
    }

    # ── Host App Launcher (drun: desktop applications) ─────────────────────

    show_host_launcher() {
        ${menu} drun || true
    }

    # ── Host Run Launcher (run: typed commands) ──────

    show_host_run_launcher() {
        ${menu} run || true
    }

    # ── Main Entry Point ───────────────────────────────────────────────────

    main() {
        # Host menus regardless of workspace: --host lists desktop applications,
        # --run every program on PATH.
        case "''${1:-}" in
            --host) show_host_launcher; return ;;
            --run) show_host_run_launcher; return ;;
        esac

        local ws vm_type
        ws=$(get_current_workspace)
        vm_type=$(ws_to_vm_type "$ws")

        if [[ "$vm_type" == "host" ]]; then
            show_host_launcher
        elif is_vm_running "$vm_type"; then
            show_vm_app_launcher "$vm_type"
        else
            show_vm_prompt "$vm_type"
        fi
    }

    main "$@"
  '';

  # Cross-VM launcher: lists all running display VMs (not workspace-scoped),
  # lets user pick one then pick an app from that VM's sw/bin/.
  # Uses the same menu as hydrix-apps.
  vmLaunch = pkgs.writeShellScriptBin "vm-launch" ''
    set -euo pipefail

    readonly VM_REGISTRY="/etc/hydrix/vm-registry.json"
    readonly ENGAGEMENTS_FILE="''${HOME}/.local/share/hydrix/engagements.json"

    # A VM's display label for notification headlines: <profile>-<engagement> for a
    # bound task slot, else its registry label, else its name.
    vm_label_of() {
        local vm="$1" key="" slot="" label="" eng="" cand
        if [[ -f "$VM_REGISTRY" ]]; then
            IFS='|' read -r key slot label < <(${pkgs.jq}/bin/jq -r --arg v "$vm" \
                '[to_entries[] | select(.value.vmName == $v)][0] // empty | "\(.key)|\(.value.taskSlot // "")|\(.value.label // "")"' \
                "$VM_REGISTRY" 2>/dev/null) || true
        fi
        if [[ -n "$key" && -n "$slot" && -f "$ENGAGEMENTS_FILE" ]]; then
            eng=$(${pkgs.jq}/bin/jq -r --arg v "$vm" '.slots[$v] // empty' "$ENGAGEMENTS_FILE" 2>/dev/null || true)
            if [[ "$eng" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
                cand="''${key%-"$slot"}-$eng"
                if ! ${pkgs.jq}/bin/jq -e --arg k "$cand" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
                    printf '%s\n' "$cand"
                    return
                fi
            fi
        fi
        printf '%s\n' "''${label:-$vm}"
    }

    # Display name for launcher menus and prompts: "microvm-<label>" without -[machine-name].
    vm_display_name() {
        local vm="$1" key="" slot="" eng="" cand
        if [[ -f "$VM_REGISTRY" ]]; then
            IFS='|' read -r key slot < <(${pkgs.jq}/bin/jq -r --arg v "$vm" \
                '[to_entries[] | select(.value.vmName == $v)][0] // empty | "\(.key)|\(.value.taskSlot // "")"' \
                "$VM_REGISTRY" 2>/dev/null) || true
        fi
        if [[ -n "$key" ]]; then
            if [[ -n "$slot" && -f "$ENGAGEMENTS_FILE" ]]; then
                eng=$(${pkgs.jq}/bin/jq -r --arg v "$vm" '.slots[$v] // empty' "$ENGAGEMENTS_FILE" 2>/dev/null || true)
                if [[ "$eng" =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; then
                    cand="''${key%-"$slot"}-$eng"
                    if ! ${pkgs.jq}/bin/jq -e --arg k "$cand" 'has($k)' "$VM_REGISTRY" >/dev/null 2>&1; then
                        key="$cand"
                    fi
                fi
            fi
            printf 'microvm-%s\n' "$key"
            return
        fi
        printf '%s\n' "$vm"
    }

    menu_pick() {
        ${menu} dmenu --prompt "$1" || true
    }

    # ── VM discovery ──────────────────────────────────────────────────────────
    # Lists all running microvms that have hasDisplay != false in the registry.
    # Infra VMs (router, supply, git, etc.) have hasDisplay: false and are excluded.

    get_running_display_vms() {
        ${pkgs.systemd}/bin/systemctl list-units --type=service --state=running --no-legend 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep -oP 'microvm@\Kmicrovm-[a-z]+(-[a-z0-9-]+)?(?=\.service)' \
            | ${pkgs.gnugrep}/bin/grep -v '^$' \
            | while IFS= read -r vm; do
                local profile="''${vm#microvm-}"
                if [[ -f "$VM_REGISTRY" ]]; then
                    local has_display
                    has_display=$(${pkgs.jq}/bin/jq -r --arg p "$profile" \
                        '.[$p].hasDisplay // true' "$VM_REGISTRY" 2>/dev/null)
                    [[ "$has_display" == "false" ]] && continue
                fi
                echo "$vm"
              done || true
    }

    get_vm_system_path() {
        local vm_name="$1"
        local runner vm_system

        runner=""
        for p in \
            "/var/lib/microvms/''${vm_name}/current" \
            "/var/lib/microvms/''${vm_name}/booted"; do
            [[ -L "$p" ]] && { runner=$(readlink -f "$p"); break; }
        done

        [[ -z "$runner" ]] && return 1

        vm_system=$(${pkgs.gnugrep}/bin/grep -oP '/nix/store/\S+-nixos-system-\S+' \
            "''${runner}/bin/microvm-run" 2>/dev/null \
            | head -1 | ${pkgs.gnused}/bin/sed 's|/[^/]*$||')

        [[ -n "$vm_system" && -d "''${vm_system}/sw/bin" ]] \
            && echo "$vm_system" || return 1
    }

    # Lists real GUI apps from a VM's .desktop entries rather than every raw
    # executable in bin/ (which includes CLI noise like coreutils' own "[").
    # Both sw/share/applications (systemPackages) and the user's home-manager
    # profile (etc/profiles/per-user/<user>/share/applications, statically
    # part of the same system closure when useUserPackages is set) --
    # packages installed only via home-manager (e.g. programs.burp) ship
    # their .desktop file in the latter, not sw/share. Outputs "Name<TAB>exec"
    # pairs; exec is the bare command hypr-ws-app resolves via the VM's PATH.
    # A tier VM's system is not in the host store; shard writes its app list at build time
    # (/var/lib/microvms/<vm>/apps.tsv, from scripts/lib/tier-apps.py).
    vm_app_list() {
        local list="/var/lib/microvms/$1/apps.tsv" vm_system
        if [[ -f "$list" ]]; then
            ${pkgs.coreutils}/bin/cat "$list"
            return 0
        fi
        vm_system=$(get_vm_system_path "$1") || return 1
        list_vm_apps "$vm_system"
    }

    list_vm_apps() {
        local vm_system="$1" dir f name exec_line bin
        for dir in \
            "''${vm_system}/etc/profiles/per-user/${username}/share/applications" \
            "''${vm_system}/sw/share/applications"; do
            [[ -d "$dir" ]] || continue
            for f in "''${dir}"/*.desktop; do
                [[ -f "$f" ]] || continue
                # Terminal=true apps (htop, joshuto, etc.) need a terminal
                # emulator wrapped around them -- hypr-ws-app just execs the
                # bare command with no tty, so nothing visibly happens.
                ${pkgs.gnugrep}/bin/grep -qE '^(NoDisplay|Hidden|Terminal)=true' "$f" 2>/dev/null && continue
                name=$(${pkgs.gnugrep}/bin/grep -m1 '^Name=' "$f" 2>/dev/null | ${pkgs.coreutils}/bin/cut -d= -f2-)
                exec_line=$(${pkgs.gnugrep}/bin/grep -m1 '^Exec=' "$f" 2>/dev/null | ${pkgs.coreutils}/bin/cut -d= -f2-)
                # First token of Exec=, field codes (%f/%U/etc.) and any path stripped.
                bin=$(echo "$exec_line" | ${pkgs.gawk}/bin/awk '{print $1}' | ${pkgs.gnused}/bin/sed 's#.*/##')
                [[ -n "$name" && -n "$bin" ]] && printf '%s\t%s\n' "$name" "$bin"
            done
        done | ${pkgs.coreutils}/bin/sort -u -t $'\t' -k1,1
    }

    main() {
        local running_vms selected_vm selected_app

        running_vms=$(get_running_display_vms)
        if [[ -z "$running_vms" ]]; then
            ${pkgs.libnotify}/bin/notify-send -a vm-launch -t 3000 "No VMs running" "Start one first (shard -s <vm>)"
            exit 0
        fi

        local vm_count
        vm_count=$(echo "$running_vms" | ${pkgs.gnugrep}/bin/grep -c . 2>/dev/null || echo 0)

        if [[ "$vm_count" -eq 1 ]]; then
            selected_vm=$(echo "$running_vms" | head -1)
        else
            local vm_map="" display_list="" vname dname picked
            while IFS= read -r vname; do
                [[ -n "$vname" ]] || continue
                dname=$(vm_display_name "$vname")
                vm_map+="''${dname}"$'\t'"''${vname}"$'\n'
                display_list+="''${dname}"$'\n'
            done <<< "$running_vms"

            picked=$(echo -n "$display_list" | menu_pick "VM")
            [[ -z "$picked" ]] && exit 0
            selected_vm=$(printf '%s' "$vm_map" \
                | ${pkgs.gawk}/bin/awk -F'\t' -v n="$picked" '$1==n{print $2; exit}')
            [[ -n "$selected_vm" ]] || selected_vm="$picked"
        fi

        local display_name
        display_name=$(vm_display_name "$selected_vm")

        local app_list selected_name
        if app_list=$(vm_app_list "$selected_vm"); then
            selected_name=$(echo "$app_list" | ${pkgs.coreutils}/bin/cut -f1 | menu_pick "''${display_name}")
            [[ -z "$selected_name" ]] && exit 0
            selected_app=$(echo "$app_list" \
                | ${pkgs.gawk}/bin/awk -F'\t' -v n="$selected_name" '$1==n{print $2; exit}')
            [[ -z "$selected_app" ]] && exit 0

            if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
                ${wsApp} "$selected_app" &
            fi
            disown 2>/dev/null || true
        else
            ${pkgs.libnotify}/bin/notify-send -a vm-launch -t 4000 "No app list: $(vm_label_of "$selected_vm")" \
                "Could not read ''${display_name}'s app list. Is the VM built?"
        fi
    }

    main "$@"
  '';
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable) {
    assertions = [
      {
        assertion = config.hydrix.graphical.ui.launcher.menu != null;
        message = "hydrix.graphical.ui.launcher.menu is null: enable hydrix.quickshell.launcher, or set the option to your own menu.";
      }
    ];
    # hydrix-apps is off PATH: the apps and hostApps actions run it by store path.
    hydrix.hyprland.scripts.apps = "${appsLauncher}/bin/hydrix-apps";
    environment.systemPackages = [vmLaunch];

    # hydrix-menu is off PATH too: the pickers call it by store path, a person runs this.
    hydrix.cli.commands.launcher = {
      run = "${launcherCmd}";
      description = "the launcher or a menu (hydrix.graphical.ui.launcher.menu)";
      usage = ''
        launcher [drun]           pick an application and start it
        launcher run              pick a program on PATH and start it
        launcher dmenu [--prompt P] [--lines N] [--width W] [--password]
                                  lines on stdin, prints the choice (for scripts)
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 launcher' -a 'drun run dmenu'
      '';
    };
  };
}
