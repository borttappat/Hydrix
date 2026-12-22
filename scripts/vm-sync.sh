#!/usr/bin/env bash
# vm-sync - Host-side package sync for microVMs
#
# Queries running VMs via vsock to list and pull staged packages.
# Packages are staged via: vm-sync push --name <pkg> (inside VM)
#
# Usage:
#   vm-sync list                              # List staged packages from all VMs
#   vm-sync pull <pkg> [--from <vm>]          # Pull package to profile(s)
#   vm-sync status                            # Show installed packages per profile
#
set -euo pipefail

# Auto-detect flake location (user config takes priority)
if [[ -n "${HYDRIX_FLAKE_DIR:-}" && -f "$HYDRIX_FLAKE_DIR/flake.nix" ]]; then
  PROJECT_DIR="$HYDRIX_FLAKE_DIR"
elif [[ -f "$HOME/hydrix-config/flake.nix" ]]; then
  PROJECT_DIR="$HOME/hydrix-config"
else
  echo "Error: No Hydrix config found at ~/hydrix-config" >&2
  exit 1
fi

# User packages go in user's profiles directory
readonly PROFILES_DIR="$PROJECT_DIR/profiles"
readonly STAGING_PORT="${HYDRIX_STAGING_PORT:-14502}"

# VM types: profile keys from the registry (i.e. those with a profiles/<key> dir),
# excluding infra/task VMs which never have packages to sync. Falls back to
# defaults when the registry doesn't exist yet (pre-activation).
VM_REGISTRY="/etc/hydrix/vm-registry.json"
if [[ -f "$VM_REGISTRY" ]]; then
    readarray -t VM_TYPES < <(jq -r 'keys[]' "$VM_REGISTRY" 2>/dev/null | while IFS= read -r k; do
        [[ -d "$PROFILES_DIR/$k" ]] && echo "$k"
    done)
else
    VM_TYPES=("browsing" "pentest" "dev" "comms" "lurking")
fi
readonly VM_TYPES

# Colors
readonly RED=$'\e[31m'
readonly GREEN=$'\e[32m'
readonly YELLOW=$'\e[33m'
readonly CYAN=$'\e[36m'
readonly MAGENTA=$'\e[35m'
readonly NC=$'\e[0m'
readonly BOLD=$'\e[1m'
readonly DIM=$'\e[38;5;8m'

log() { echo -e "$*"; }
error() { echo -e "${RED}Error: $*${NC}" >&2; exit 1; }
success() { echo -e "${GREEN}$*${NC}"; }

# Get vsock CID: registry key (dev), key with prefix (microvm-dev) or full
# VM name (microvm-dev-<serial>); falls back to nix eval
get_cid() {
    local vm_name="$1"
    if [[ -f "$VM_REGISTRY" ]]; then
        local cid
        cid=$(jq -r --arg n "$vm_name" --arg p "${vm_name#microvm-}" \
            '(.[$n].cid // .[$p].cid // ([.[] | select(.vmName == $n) | .cid] | first)) // empty' \
            "$VM_REGISTRY" 2>/dev/null || echo "")
        [[ -n "$cid" ]] && echo "$cid" && return
    fi
    nix eval --json "$PROJECT_DIR#nixosConfigurations.${vm_name}.config.hydrix.microvm.vsockCid" 2>/dev/null || echo ""
}

# Check if VM is running
is_running() {
    local vm_name="$1"
    systemctl is-active --quiet "microvm@${vm_name}.service" 2>/dev/null
}

# Query VM staging server
query_vm() {
    local cid="$1"
    local cmd="$2"
    # Text replies only (package archives use fetch_package): drop control
    # characters so VM-sent text cannot drive the terminal.
    echo "$cmd" | socat -t5 - "VSOCK-CONNECT:${cid}:${STAGING_PORT}" 2>/dev/null \
        | LC_ALL=C tr -d '\000-\010\013-\037\177' || echo ""
}

# Package names come from the user and the VM: plain names only.
valid_pkg_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._+-]{0,99}$ ]]; }

# Fetch a staged package from a VM into dest (an empty temp dir). The archive
# is VM-authored, so it is checked before extraction: every member must be a
# regular file or directory under <pkg>/ (no links, devices, absolute paths or
# ".."), and it is extracted without owners or permissions.
fetch_package() {
    local cid="$1" pkg="$2" dest="$3"
    local archive="$dest/.archive.tar"
    valid_pkg_name "$pkg" || return 1
    echo "get $pkg" | socat -t5 - "VSOCK-CONNECT:${cid}:${STAGING_PORT}" 2>/dev/null \
        | head -c 10485760 > "$archive"
    [[ -s "$archive" ]] || return 1
    local types names
    types=$(tar -tvf "$archive" 2>/dev/null | cut -c1) || return 1
    names=$(tar -tf "$archive" 2>/dev/null) || return 1
    if grep -qv '^[-d]$' <<< "$types"; then
        log "${RED}Refusing package: archive contains links or special files${NC}" >&2
        return 1
    fi
    while IFS= read -r n; do
        case "$n" in
            "$pkg" | "$pkg/" | "$pkg"/*) ;;
            *) log "${RED}Refusing package: unexpected member '$n'${NC}" >&2; return 1 ;;
        esac
        case "/$n/" in
            */../*) log "${RED}Refusing package: '..' in member path${NC}" >&2; return 1 ;;
        esac
    done <<< "$names"
    tar --no-same-owner --no-same-permissions -xf "$archive" -C "$dest" 2>/dev/null || return 1
    rm -f "$archive"
    [[ -f "$dest/$pkg/package.nix" && ! -L "$dest/$pkg/package.nix" ]]
}

# Print VM-authored text without terminal control characters.
show_untrusted() { LC_ALL=C tr -d '\000-\010\013-\037\177' < "$1"; }

# A pulled file starts with this marker and the sha256 of the rest, so a
# later pull can tell an untouched file from one edited by hand.
readonly PULL_MARKER="# hydrix-package: pulled"
body_sha() { sha256sum | cut -d' ' -f1; }

# 0 when $1 does not exist or is exactly what an earlier pull wrote.
untouched_since_pull() {
    local f="$1" first
    [[ -e "$f" ]] || return 0
    first=$(head -n1 "$f")
    [[ "$first" == "$PULL_MARKER "* ]] || return 1
    [[ "${first#"$PULL_MARKER "}" == "$(tail -n +2 "$f" | body_sha)" ]]
}

# Write a pulled package.nix ($1) to $2 with the marker line.
write_pulled() {
    { echo "$PULL_MARKER $(body_sha < "$1")"; cat "$1"; } > "$2"
}

# Get list of running microVMs
get_running_vms() {
    local declared
    declared=$(nix eval "$PROJECT_DIR#nixosConfigurations" --apply 'builtins.attrNames' --json 2>/dev/null | jq -r '.[]' | grep '^microvm-' | grep -v 'router' || true)

    local running=()
    while IFS= read -r vm; do
        [[ -z "$vm" ]] && continue
        if is_running "$vm"; then
            running+=("$vm")
        fi
    done <<< "$declared"

    printf '%s\n' "${running[@]}"
}

# List staged packages from all running VMs
cmd_list() {
    log "${BOLD}Querying running VMs for staged packages...${NC}"
    echo ""

    local found=false
    local running_vms
    readarray -t running_vms < <(get_running_vms)

    if [[ ${#running_vms[@]} -eq 0 ]]; then
        log "  ${DIM}No VMs running${NC}"
        echo ""
        log "Start a VM with: shard start <vm>"
        return
    fi

    for vm in "${running_vms[@]}"; do
        [[ -z "$vm" ]] && continue
        local cid
        cid=$(get_cid "$vm")
        [[ -z "$cid" ]] && continue

        local response
        response=$(query_vm "$cid" "list")
        [[ -z "$response" ]] && continue

        # Parse JSON response
        local packages vm_type
        packages=$(echo "$response" | jq -r '.packages[]?' 2>/dev/null || true)
        vm_type=$(echo "$response" | jq -r '.type // "unknown"' 2>/dev/null || echo "unknown")

        if [[ -n "$packages" ]]; then
            log "  ${CYAN}${vm}${NC} (${vm_type}):"
            while IFS= read -r pkg; do
                [[ -n "$pkg" ]] && log "    ${YELLOW}$pkg${NC}" && found=true
            done <<< "$packages"
        fi
    done

    if [[ "$found" == "false" ]]; then
        log "  ${DIM}No staged packages found${NC}"
        echo ""
        log "Stage packages from inside a VM:"
        log "  vm-dev build <github-url>"
        log "  vm-dev run <name>"
        log "  vm-sync push --name <name>"
    fi
}

# Show dev packages (not yet staged)
cmd_dev() {
    log "${BOLD}Development packages in running VMs:${NC}"
    echo ""

    local running_vms
    readarray -t running_vms < <(get_running_vms)

    if [[ ${#running_vms[@]} -eq 0 ]]; then
        log "  ${DIM}No VMs running${NC}"
        return
    fi

    for vm in "${running_vms[@]}"; do
        [[ -z "$vm" ]] && continue
        local cid
        cid=$(get_cid "$vm")
        [[ -z "$cid" ]] && continue

        local response
        response=$(query_vm "$cid" "dev")
        [[ -z "$response" ]] && continue

        local packages vm_type
        packages=$(echo "$response" | jq -r '.packages[]?' 2>/dev/null || true)
        vm_type=$(echo "$response" | jq -r '.type // "unknown"' 2>/dev/null || echo "unknown")

        if [[ -n "$packages" ]]; then
            log "  ${CYAN}${vm}${NC} (${vm_type}):"
            echo "$response" | jq -r '.packages[] | "    \(.name) \(if .staged then "[staged]" else "" end)"' 2>/dev/null || true
        fi
    done
}

# Show installed packages per profile
cmd_status() {
    log "${BOLD}User packages ($PROFILES_DIR):${NC}"

    for vm_type in "${VM_TYPES[@]}"; do
        local packages_dir="$PROFILES_DIR/$vm_type/packages"
        log ""
        log "${CYAN}$vm_type${NC}:"

        if [[ -d "$packages_dir" ]]; then
            local found=false
            for pkg_file in "$packages_dir"/*.nix; do
                [[ ! -f "$pkg_file" ]] && continue
                [[ "$(basename "$pkg_file")" == "default.nix" ]] && continue
                log "  $(basename "$pkg_file" .nix)"
                found=true
            done
            [[ "$found" == "false" ]] && log "  ${DIM}(none)${NC}"
        else
            log "  ${DIM}(none)${NC}"
        fi
    done
}

# Find VM with staged package
find_vm_with_package() {
    local pkg_name="$1"
    local running_vms
    readarray -t running_vms < <(get_running_vms)

    for vm in "${running_vms[@]}"; do
        [[ -z "$vm" ]] && continue
        local cid
        cid=$(get_cid "$vm")
        [[ -z "$cid" ]] && continue

        local response
        response=$(query_vm "$cid" "info $pkg_name")
        if [[ -n "$response" ]] && ! echo "$response" | jq -e '.error' >/dev/null 2>&1; then
            echo "$vm"
            return 0
        fi
    done
    return 1
}

# Pull package from VM
cmd_pull() {
    local pkg_name=""
    local from_vm=""
    local force=false
    local targets=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --from|-f)
                [[ $# -ge 2 ]] || error "--from needs a VM name"
                from_vm="$2"
                shift 2
                ;;
            --force)
                force=true
                shift
                ;;
            --target|-t)
                shift
                while [[ $# -gt 0 && ! "$1" =~ ^- ]]; do
                    targets+=("$1")
                    shift
                done
                ;;
            *)
                [[ -z "$pkg_name" ]] && pkg_name="$1"
                shift
                ;;
        esac
    done

    [[ -z "$pkg_name" ]] && error "Usage: vm-sync pull <pkg> [--from <vm>] [--target <type>...] [--force]"
    valid_pkg_name "$pkg_name" || error "Invalid package name: $pkg_name"

    # Find VM with package
    if [[ -z "$from_vm" ]]; then
        if ! from_vm=$(find_vm_with_package "$pkg_name"); then
            error "Package '$pkg_name' not found in any running VM"
        fi
        log "Found ${BOLD}$pkg_name${NC} in ${CYAN}$from_vm${NC}"
    fi

    # Get CID
    local cid
    cid=$(get_cid "$from_vm")
    [[ -z "$cid" ]] && error "Cannot get CID for $from_vm"

    # Get package info for target suggestion
    local info
    info=$(query_vm "$cid" "info $pkg_name")
    local vm_type
    vm_type=$(echo "$info" | jq -r '.type // "browsing"' 2>/dev/null)

    # If no targets specified, use the VM's type
    if [[ ${#targets[@]} -eq 0 ]]; then
        log "Target profile(s)? (default: $vm_type)"
        log "Available: ${VM_TYPES[*]}"
        read -p "> " -a targets
        [[ ${#targets[@]} -eq 0 ]] && targets=("$vm_type")
    fi

    # Pull via vsock
    log "Pulling ${BOLD}$pkg_name${NC} from ${from_vm}..."
    local temp_dir
    temp_dir=$(mktemp -d)

    if ! fetch_package "$cid" "$pkg_name" "$temp_dir"; then
        rm -rf "$temp_dir"
        error "Failed to pull package from VM (missing, or failed the archive checks)"
    fi

    # Refuse to replace a package file edited by hand since it was pulled
    # (or written by hand), unless --force.
    local new="$temp_dir/$pkg_name/package.nix" target edited=() existing=""
    for target in "${targets[@]}"; do
        local f="$PROFILES_DIR/$target/packages/${pkg_name}.nix"
        [[ -e "$f" && -z "$existing" ]] && existing="$f"
        untouched_since_pull "$f" || edited+=("profiles/$target/packages/${pkg_name}.nix")
    done
    if [[ ${#edited[@]} -gt 0 && "$force" != true ]]; then
        rm -rf "$temp_dir"
        error "Edited since the last pull (or written by hand): ${edited[*]}. Pass --force to replace."
    fi

    # The package is built on the host: show it and confirm before it enters the repo.
    log ""
    if [[ -n "$existing" ]]; then
        log "${BOLD}Changes from $from_vm against ${existing#"$PROJECT_DIR"/}:${NC}"
        diff -u <(sed "1{/^$PULL_MARKER /d}" "$existing") <(show_untrusted "$new") \
            --label current --label "$from_vm" || true
    else
        log "${BOLD}package.nix from $from_vm:${NC}"
        show_untrusted "$new"
    fi
    log ""
    local answer
    read -rp "Add this package to ${targets[*]}? [y/N] " answer
    if [[ "$answer" != [yY] && "$answer" != yes ]]; then
        rm -rf "$temp_dir"
        error "Cancelled"
    fi

    # Copy to user's profile packages directory
    for target in "${targets[@]}"; do
        # Validate target
        local valid=false
        for vt in "${VM_TYPES[@]}"; do
            [[ "$target" == "$vt" ]] && valid=true && break
        done
        [[ "$valid" == "false" ]] && { log "${YELLOW}Skipping invalid target: $target${NC}"; continue; }

        local packages_dir="$PROFILES_DIR/$target/packages"
        mkdir -p "$packages_dir"

        if [[ -f "$new" && ! -L "$new" ]]; then
            rm -f "$packages_dir/${pkg_name}.nix"
            write_pulled "$new" "$packages_dir/${pkg_name}.nix"
            log "  Copied to ${CYAN}profiles/$target/packages/${pkg_name}.nix${NC}"
            # Track in git so Nix flake can see it
            git -C "$PROJECT_DIR" add "$packages_dir/${pkg_name}.nix" 2>/dev/null || true
        else
            log "  ${YELLOW}No package.nix found for $pkg_name${NC}"
        fi
    done

    rm -rf "$temp_dir"

    # Tell the VM to remove the package from its staging area
    query_vm "$cid" "unstage $pkg_name" >/dev/null

    success "Pulled $pkg_name to: ${targets[*]}"
    log ""
    log "Rebuild to apply:"
    log "  shard -r ${targets[0]}"
}

# Remove package from user's profile packages
cmd_remove() {
    local pkg_name=""
    local targets=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --target|-t)
                shift
                while [[ $# -gt 0 && ! "$1" =~ ^- ]]; do
                    targets+=("$1")
                    shift
                done
                ;;
            *)
                [[ -z "$pkg_name" ]] && pkg_name="$1"
                shift
                ;;
        esac
    done

    [[ -z "$pkg_name" ]] && error "Usage: vm-sync remove <pkg> --target <type>"
    [[ ${#targets[@]} -eq 0 ]] && error "Must specify --target"

    for target in "${targets[@]}"; do
        local pkg_file="$PROFILES_DIR/$target/packages/${pkg_name}.nix"
        if [[ -f "$pkg_file" ]]; then
            rm "$pkg_file"
            log "Removed from profiles/$target/packages"
            # Update git tracking
            git -C "$PROJECT_DIR" rm --cached "$pkg_file" 2>/dev/null || true
        else
            log "$pkg_name not in profiles/$target/packages"
        fi
    done
}

# Show staged package content
cmd_show() {
    local pkg_name="" from_vm=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --from|-f)
                [[ $# -ge 2 ]] || error "--from needs a VM name"
                from_vm="$2"
                shift 2
                ;;
            *)
                [[ -z "$pkg_name" ]] && pkg_name="$1"
                shift
                ;;
        esac
    done
    [[ -z "$pkg_name" ]] && error "Usage: vm-sync show <pkg> [--from <vm>]"
    valid_pkg_name "$pkg_name" || error "Invalid package name: $pkg_name"

    # Find VM with package
    if [[ -z "$from_vm" ]]; then
        if ! from_vm=$(find_vm_with_package "$pkg_name"); then
            error "Package '$pkg_name' not found in any running VM"
        fi
    fi

    local cid
    cid=$(get_cid "$from_vm")
    [[ -z "$cid" ]] && error "Cannot get CID for $from_vm"

    log "${BOLD}$pkg_name${NC} (from $from_vm)"
    log ""

    # Pull and display
    local temp_dir
    temp_dir=$(mktemp -d)
    if fetch_package "$cid" "$pkg_name" "$temp_dir"; then
        show_untrusted "$temp_dir/$pkg_name/package.nix"
    else
        rm -rf "$temp_dir"
        error "Failed to fetch package (missing, or failed the archive checks)"
    fi
    rm -rf "$temp_dir"
}

print_usage() {
    cat << 'EOF'
vm-sync - Package sync for microVMs (vsock-based)

Commands:
  list                          List staged packages from running VMs
  dev                           List dev packages (not yet staged)
  pull <pkg> [--from <vm>]      Pull package from VM to profile(s)
      [--target <types>]          (y/N after a diff against the current file)
      [--force]                   Replace a file edited since the last pull
  remove <pkg> --target <types> Remove from profile(s)
  status                        Show installed packages per profile
  show <pkg> [--from <vm>]      Show staged package content

Workflow (in VM):
  vm-dev build https://github.com/owner/repo
  vm-dev run repo
  vm-sync push --name repo

Workflow (on host):
  vm-sync list
  vm-sync pull repo --target browsing
  shard -r browsing

EOF
}

main() {
    case "${1:-}" in
        list|ls)       cmd_list ;;
        dev)           cmd_dev ;;
        pull)          shift; cmd_pull "$@" ;;
        remove|rm)     shift; cmd_remove "$@" ;;
        status)        cmd_status ;;
        show)          shift; cmd_show "$@" ;;
        -h|--help|"")  print_usage ;;
        *)             error "Unknown: $1" ;;
    esac
}

main "$@"
