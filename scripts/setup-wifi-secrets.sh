#!/usr/bin/env bash
# hydrix secrets migrate wifi - Migrate WiFi credentials from an old modules/wifi.nix into sops
#
# Hydrix no longer reads hydrix.router.wifi.networks (credentials in the Nix
# store). This one-time migration creates secrets/wifi.yaml (sops-encrypted)
# from that list, then guides you through the rest. New setups need no
# migration: hydrix wifi creates secrets/wifi.yaml on its first save.
#
# Prereqs: hydrix.secrets.enable = true, rebuild done (age key exists),
#          sops CLI available, .sops.yaml configured with your age key as recipient.
#
# Usage: hydrix secrets migrate wifi
set -euo pipefail
case "${1:-}" in -h | --help | help) sed -n '/^set -e/q; /^#!/d; s/^# \{0,1\}//p' "$0"; exit 0 ;; esac

# HYDRIX_FLAKE_DIR is set by the mkHydrixScript wrapper; fall back for direct invocation.
if [[ -n "${HYDRIX_FLAKE_DIR:-}" && -f "$HYDRIX_FLAKE_DIR/flake.nix" ]]; then
  CONFIG_DIR="$HYDRIX_FLAKE_DIR"
elif [[ -f "$HOME/hydrix-config/flake.nix" ]]; then
  CONFIG_DIR="$HOME/hydrix-config"
else
  echo "Error: hydrix-config not found" >&2; exit 1
fi

WIFI_NIX="$CONFIG_DIR/modules/wifi.nix"
SECRETS_DIR="$CONFIG_DIR/secrets"
OUT="$SECRETS_DIR/wifi.yaml"

if [[ -f "$OUT" ]]; then
  echo "Error: $OUT already exists. Remove it first if you want to regenerate." >&2
  exit 1
fi

if [[ ! -f "$WIFI_NIX" ]]; then
  echo "Error: $WIFI_NIX not found." >&2
  exit 1
fi

# Extract networks from modules/wifi.nix using Python
NETWORKS=$(python3 - "$WIFI_NIX" <<'PY'
import sys, re, json
content = open(sys.argv[1]).read()
m = re.search(r'\.networks\s*=\s*\[(.*?)\]', content, re.DOTALL)
if m:
    entries = []
    for e in re.finditer(r'\{([^}]+)\}', m.group(1)):
        s  = re.search(r'ssid\s*=\s*"([^"]*)"', e.group(1))
        p  = re.search(r'(?:password|psk)\s*=\s*"([^"]*)"', e.group(1))
        pr = re.search(r'priority\s*=\s*(\d+)', e.group(1))
        if s and p:
            entries.append({"ssid": s.group(1), "psk": p.group(1),
                            "priority": int(pr.group(1)) if pr else 100})
    print(json.dumps(entries))
    sys.exit(0)
# Legacy single-network format
s = re.search(r'ssid\s*=\s*"([^"]*)"', content)
p = re.search(r'(?:password|psk)\s*=\s*"([^"]*)"', content)
if s and p:
    print(json.dumps([{"ssid": s.group(1), "psk": p.group(1), "priority": 100}]))
else:
    print("[]")
PY
)

COUNT=$(echo "$NETWORKS" | python3 -c "import json,sys; print(len(json.load(sys.stdin)))")
if [[ "$COUNT" -eq 0 ]]; then
  echo "No WiFi networks found in $WIFI_NIX, nothing to migrate. Delete it and its imports." >&2
  exit 1
fi

echo "Found $COUNT network(s) in modules/wifi.nix"
echo "$NETWORKS" | python3 -c "
import json, sys
for n in json.load(sys.stdin):
    print(f\"  {n['ssid']} (priority {n.get('priority', 100)})\")
"

# YAML with networks as a JSON string value (sops encrypts per key); a JSON string
# literal is a valid YAML double-quoted scalar. Piped straight into sops: the
# passwords never reach an argument or a plaintext file.
umask 077
trap 'rm -f "$OUT.tmp"' EXIT
echo "Encrypting with sops..."
printf '%s' "$NETWORKS" \
  | python3 -c "import sys, json; print('networks: ' + json.dumps(sys.stdin.read()))" \
  | sops --config "$SECRETS_DIR/.sops.yaml" --encrypt --filename-override "$OUT" \
      --input-type yaml --output-type yaml /dev/stdin > "$OUT.tmp"
mv "$OUT.tmp" "$OUT"

echo ""
echo "Created: $OUT"
echo ""
echo "Next steps:"
echo "  1. git -C $CONFIG_DIR add secrets/wifi.yaml"
echo "     git -C $CONFIG_DIR commit -m 'feat(secrets): add encrypted wifi credentials'"
echo ""
echo "  2. In your machine config, add:"
echo "       hydrix.secrets.enable = true;"
echo "       hydrix.secrets.wifiSecretsFile = ../secrets/wifi.yaml;"
echo "       and secrets = [ \"wifi\" ]; on the router entry in hydrix.microvmHost.vms"
echo ""
echo "  3. Delete modules/wifi.nix and every ./modules/wifi.nix import in flake.nix"
echo "     (hydrix.router.wifi.networks no longer exists)."
echo ""
echo "  4. rebuild"
echo "  5. shard -bR router"
echo "  6. hydrix wifi   # verify"
