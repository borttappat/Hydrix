#!/usr/bin/env bash
# hydrix vpn - The WireGuard exit-node pool in secrets/exit-nodes.yaml (sops)
#
# Each key of secrets/exit-nodes.yaml is an exit node: its name ([a-z0-9-], at
# most 12 characters, so wg-<node> fits an interface name) and the conf text as
# its value. The router gets every node and brings one up while a network is
# routed through it (shard router vpn <network> <node>, or a boot route in
# hydrix.router.vpn.mullvad.assign).
#
# Conf text never goes into argv, a log or a plaintext file: it moves through
# pipes into sops set --value-stdin. Keep downloaded confs in RAM
# ($XDG_RUNTIME_DIR, not /tmp or ~/Downloads); import offers to shred them.
#
# Prereqs: master key unlocked (hydrix secrets unlock), secrets/.sops.yaml.
set -euo pipefail

if [[ -n "${HYDRIX_FLAKE_DIR:-}" && -f "$HYDRIX_FLAKE_DIR/flake.nix" ]]; then
  CONFIG_DIR="$HYDRIX_FLAKE_DIR"
elif [[ -f "$HOME/hydrix-config/flake.nix" ]]; then
  CONFIG_DIR="$HOME/hydrix-config"
else
  echo "Error: hydrix-config not found" >&2
  exit 1
fi

NODES_YAML="$CONFIG_DIR/secrets/exit-nodes.yaml"
OLD_YAML="$CONFIG_DIR/secrets/mullvad.yaml"
SOPS_CONFIG="$CONFIG_DIR/secrets/.sops.yaml"
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
# Boot routes (network -> node) of this machine's config, set by the wrapper.
BOOT_ROUTES="${HYDRIX_VPN_BOOT_ROUTES:-}"
[[ -n "$BOOT_ROUTES" ]] || BOOT_ROUTES='{}'
ROUTER_PORT=14506
VM_REGISTRY="/etc/hydrix/vm-registry.json"
NAME_RE='^[a-z0-9][a-z0-9-]{0,11}$'

RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; NC=$'\e[0m'
error() { echo -e "${RED}Error: $*${NC}" >&2; exit 1; }
warn() { echo -e "${YELLOW}$*${NC}" >&2; }
success() { echo -e "${GREEN}$*${NC}"; }

usage() {
  cat <<'EOF'
Usage: hydrix vpn <command>

The WireGuard exit-node pool, secrets/exit-nodes.yaml (sops). A node is one
conf, named after its file (se-sto-wg-001.conf -> se-sto-001).

Commands:
  list                       nodes: server, endpoint, shared keys, what uses them
  import <dir|file...> [--replace]
                             add every *.conf (a directory) or the files named;
                             then offers to shred them
  add <name> [file] [--replace]
                             add one node; without a file, paste the conf, Ctrl+D
  remove <name>              drop a node (not while a boot route uses it)
  rename <old> <new>         rename a node

Then: git -C ~/hydrix-config add secrets/exit-nodes.yaml, rebuild, shard -R router.
Route a VM live with shard router vpn <vm> <node>; test a node with
shard router vpn test <node>. Boot routes: hydrix.router.vpn.mullvad.assign.

Keep downloaded confs in RAM ($XDG_RUNTIME_DIR), never in the repo.
EOF
}

need_file() {
  if [[ ! -f "$NODES_YAML" ]]; then
    if [[ -f "$OLD_YAML" ]]; then
      error "secrets/exit-nodes.yaml not found, secrets/mullvad.yaml is its old name:
  git -C $CONFIG_DIR mv secrets/mullvad.yaml secrets/exit-nodes.yaml
  then set hydrix.secrets.exitNodesFile = ../secrets/exit-nodes.yaml;"
    fi
    error "No exit nodes yet ($NODES_YAML). Add one: hydrix vpn import <dir>"
  fi
}

need_sops_stdin() {
  sops set --help 2>&1 | grep -q -- '--value-stdin' \
    || error "this sops cannot read a value from stdin (needs sops 3.10 or later)"
}

# Node names in the file, one per line.
node_names() {
  [[ -f "$NODES_YAML" ]] || return 0
  sops --decrypt --output-type json "$NODES_YAML" | jq -r 'keys[]'
}

# grep without -q reads everything: an early exit would fail the pipe (pipefail).
has_node() {
  node_names | grep -xF -- "$1" >/dev/null
}

# A node name from a conf file name: lower case, [a-z0-9-] only, and Mullvad's
# "-wg-" infix dropped when the name is too long (se-sto-wg-001 -> se-sto-001).
derive_name() {
  local n
  n=$(basename "$1" .conf | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | tr -s '-')
  n=${n#-}
  n=${n%-}
  if (( ${#n} > 12 )); then n=${n//-wg-/-}; fi
  printf '%s' "$n"
}

ask_name() {
  local suggested="$1" name
  [[ -t 0 ]] || error "'$suggested' is not a valid node name ([a-z0-9-], at most 12 characters)"
  while :; do
    read -rp "Name for $suggested ([a-z0-9-], at most 12 characters): " name
    [[ "$name" =~ $NAME_RE ]] && { printf '%s' "$name"; return; }
    warn "Not a valid name"
  done
}

# Reads a conf on stdin, checks it is one WireGuard client conf. Prints nothing.
check_conf() {
  awk '
    /^[[:space:]]*\[Interface\][[:space:]]*$/ { sec = "i"; ni++; next }
    /^[[:space:]]*\[Peer\][[:space:]]*$/ { sec = "p"; np++; next }
    /^[[:space:]]*\[/ { bad = 1 }
    sec == "i" && /^[[:space:]]*PrivateKey[[:space:]]*=/ { pk++ }
    sec == "i" && /^[[:space:]]*Address[[:space:]]*=/ { ad++ }
    sec == "p" && /^[[:space:]]*PublicKey[[:space:]]*=/ { pub++ }
    sec == "p" && /^[[:space:]]*Endpoint[[:space:]]*=/ { ep++ }
    sec == "p" && /^[[:space:]]*AllowedIPs[[:space:]]*=/ { al++ }
    END {
      if (bad) { print "an unknown [section]"; exit 1 }
      if (ni != 1) { print "needs exactly one [Interface]"; exit 1 }
      if (np != 1) { print "needs exactly one [Peer]"; exit 1 }
      if (pk != 1 || ad < 1) { print "[Interface] needs PrivateKey and Address"; exit 1 }
      if (pub != 1 || ep != 1 || al < 1) { print "[Peer] needs PublicKey, Endpoint and AllowedIPs"; exit 1 }
    }
  ' >&2
}

# write_node <name> <label> <replace 0|1>: the conf on stdin becomes node <name>,
# with a "# Server: <label>" line when it has none. Creates the file for the
# first node.
write_node() {
  local name="$1" label="$2" replace="$3" conf
  conf=$(cat)
  printf '%s\n' "$conf" | check_conf || error "$name: not a WireGuard client conf"
  label=$(printf '%s' "$label" | tr -cd 'A-Za-z0-9 ._,()-')
  if [[ -f "$NODES_YAML" ]] && has_node "$name" && [[ "$replace" != 1 ]]; then
    error "$name exists (--replace overwrites it)"
  fi
  if [[ ! -f "$NODES_YAML" ]]; then
    [[ -f "$OLD_YAML" ]] && need_file
    [[ -f "$SOPS_CONFIG" ]] || error "No $SOPS_CONFIG. Set up sops first (hydrix secrets)."
    with_label "$conf" "$label" | jq -Rs --arg n "$name" '{($n): .}' \
      | sops --config "$SOPS_CONFIG" --encrypt --filename-override "$NODES_YAML" \
          --input-type json --output-type yaml /dev/stdin > "$NODES_YAML.tmp" \
      || { rm -f "$NODES_YAML.tmp"; error "could not create $NODES_YAML"; }
    mv "$NODES_YAML.tmp" "$NODES_YAML"
    success "Created $NODES_YAML with $name"
    return
  fi
  with_label "$conf" "$label" | jq -Rs . \
    | sops set --value-stdin "$NODES_YAML" "[\"$name\"]" \
    || error "could not write $name"
  success "Added $name"
}

with_label() {
  local conf="$1" label="$2"
  if ! printf '%s\n' "$conf" | grep -q '^# Server: ' && [[ -n "$label" ]]; then
    printf '# Server: %s\n' "$label"
  fi
  printf '%s\n' "$conf"
}

cmd_add() {
  local name="" file="" replace=0 arg label
  for arg in "$@"; do
    case "$arg" in
      --replace) replace=1 ;;
      *) if [[ -z "$name" ]]; then name="$arg"; else file="$arg"; fi ;;
    esac
  done
  [[ "$name" =~ $NAME_RE ]] || error "Usage: hydrix vpn add <name> [file] ([a-z0-9-], at most 12 characters)"
  need_sops_stdin
  if [[ -n "$file" ]]; then
    [[ -f "$file" ]] || error "$file not found"
    label=$(basename "$file" .conf)
    write_node "$name" "$label" "$replace" < "$file"
  else
    [[ -t 0 ]] && echo "Paste the conf, then Ctrl+D:" >&2
    write_node "$name" "$name" "$replace"
  fi
  next_steps
}

cmd_import() {
  local replace=0 arg files=() f name label added=() n
  for arg in "$@"; do
    case "$arg" in
      --replace) replace=1 ;;
      *)
        if [[ -d "$arg" ]]; then
          for f in "$arg"/*.conf; do [[ -f "$f" ]] && files+=("$f"); done
        elif [[ -f "$arg" ]]; then
          files+=("$arg")
        else
          error "$arg not found"
        fi
        ;;
    esac
  done
  (( ${#files[@]} )) || error "Usage: hydrix vpn import <dir|file...> [--replace] (no .conf files found)"
  need_sops_stdin
  for f in "${files[@]}"; do
    name=$(derive_name "$f")
    [[ "$name" =~ $NAME_RE ]] || name=$(ask_name "$name")
    label=$(basename "$f" .conf)
    write_node "$name" "$label" "$replace" < "$f"
    added+=("$f")
  done
  if [[ -t 0 ]]; then
    read -rp "Shred the ${#added[@]} source file(s) now? [y/N] " n
    if [[ "$n" == y || "$n" == Y ]]; then
      shred -u -- "${added[@]}"
      success "Shredded"
    fi
  fi
  next_steps
}

# Live use from the router (NODES), when it answers.
router_nodes() {
  local cid
  cid=$(jq -r 'to_entries[] | select(.value.vmName == "microvm-router") | .value.cid' \
    "$VM_REGISTRY" 2>/dev/null | head -1)
  printf 'NODES\n' | timeout 5 socat -t5 - "VSOCK-CONNECT:${cid:-200}:${ROUTER_PORT}" 2>/dev/null \
    | jq -c 'if type == "array" then . else [] end' 2>/dev/null || echo '[]'
}

cmd_list() {
  need_file
  local live
  live=$(router_nodes)
  # The private key only groups nodes inside jq; it is never printed.
  sops --decrypt --output-type json "$NODES_YAML" \
    | jq -r --argjson boot "$BOOT_ROUTES" --argjson live "$live" '
        def field($k): [splits("\n") | select(test("^\\s*" + $k + "\\s*="))]
          | first // "" | sub("^[^=]*=\\s*"; "");
        def server: [splits("\n") | select(startswith("# Server: "))] | first // "# Server: -"
          | sub("^# Server: "; "");
        to_entries
        | (map(.value | field("PrivateKey")) | unique) as $keys
        | .[]
        | .key as $n
        | ($live | map(select(.node == $n)) | first // null) as $l
        | (.value | field("PrivateKey")) as $pk
        | [
            $n,
            (.value | server),
            (.value | field("Endpoint")),
            ("key " + ([65 + ($keys | index($pk))] | implode)),
            ([$boot | to_entries[] | select(.value == $n) | .key] | if length > 0 then "boot: " + join(" ") else "" end),
            (if $l == null then "" elif $l.up then "up: " + ($l.networks | join(" ")) else "down" end)
          ]
        | @tsv' \
    | { printf 'NODE\tSERVER\tENDPOINT\tKEY\tBOOT\tROUTER\n'; cat; } | column -t -s $'\t'
  echo ""
  echo "Nodes with the same key letter share a Mullvad device key: revoking it takes all of them down."
}

boot_users() {
  jq -r --arg n "$1" 'to_entries[] | select(.value == $n) | .key' <<<"$BOOT_ROUTES" | paste -sd' '
}

cmd_remove() {
  local name="${1:-}" users
  [[ "$name" =~ $NAME_RE ]] || error "Usage: hydrix vpn remove <name>"
  need_file
  has_node "$name" || error "No exit node named $name"
  users=$(boot_users "$name")
  [[ -z "$users" ]] || error "$name is the boot route of $users (hydrix.router.vpn.mullvad.assign): change that first"
  sops unset "$NODES_YAML" "[\"$name\"]" || error "could not remove $name"
  success "Removed $name"
  next_steps
}

cmd_rename() {
  local old="${1:-}" new="${2:-}" users
  [[ "$old" =~ $NAME_RE && "$new" =~ $NAME_RE ]] || error "Usage: hydrix vpn rename <old> <new>"
  need_file
  need_sops_stdin
  has_node "$old" || error "No exit node named $old"
  has_node "$new" && error "$new exists"
  sops --decrypt --extract "[\"$old\"]" "$NODES_YAML" | jq -Rs . \
    | sops set --value-stdin "$NODES_YAML" "[\"$new\"]" || error "could not write $new"
  sops unset "$NODES_YAML" "[\"$old\"]" || error "$new written, but $old could not be removed"
  success "Renamed $old to $new"
  users=$(boot_users "$old")
  [[ -z "$users" ]] || warn "Boot routes still name $old ($users): update hydrix.router.vpn.mullvad.assign"
  next_steps
}

next_steps() {
  echo ""
  echo "Next: git -C $CONFIG_DIR add secrets/exit-nodes.yaml && rebuild && shard -R router"
}

case "${1:-help}" in
  list) cmd_list ;;
  import) shift; cmd_import "$@" ;;
  add) shift; cmd_add "$@" ;;
  remove) shift; cmd_remove "$@" ;;
  rename) shift; cmd_rename "$@" ;;
  help | -h | --help) usage ;;
  *) usage >&2; exit 2 ;;
esac
