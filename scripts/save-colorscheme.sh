#!/usr/bin/env bash
# Save current pywal colors as a named scheme for use across VMs
#
# Usage: hydrix colors save <name>
# Example: hydrix colors save tokyo-night
#
# Saves ~/.cache/wal/colors.json to hydrix-config/colorschemes/<name>.json.
# User colorschemes take priority over framework built-ins — use any name
# to override the built-in (e.g. "hydrix") or add a new one.

set -euo pipefail

# Locate hydrix-config (same detection as wifi-sync, hydrix package, rebuild)
if [[ -n "${HYDRIX_FLAKE_DIR:-}" && -f "$HYDRIX_FLAKE_DIR/flake.nix" ]]; then
    PROJECT_DIR="$HYDRIX_FLAKE_DIR"
elif [[ -f "$HOME/hydrix-config/flake.nix" ]]; then
    PROJECT_DIR="$HOME/hydrix-config"
else
    echo "Error: No Hydrix config found at ~/hydrix-config" >&2
    exit 1
fi

SCHEMES_DIR="$PROJECT_DIR/colorschemes"
NAME="${1:-}"

if [ -z "$NAME" ]; then
    echo "Usage: hydrix colors save <scheme-name>"
    echo ""
    echo "Saves current pywal colors as a named scheme in hydrix-config/colorschemes/."
    echo "Set colors from an image first: hydrix colors set /path/to/image.jpg"
    echo ""
    echo "Existing user schemes:"
    ls -1 "$SCHEMES_DIR"/*.json 2>/dev/null | xargs -I{} basename {} .json || echo "  (none)"
    exit 1
fi

# Check pywal cache exists
if [ ! -f ~/.cache/wal/colors.json ]; then
    echo "Error: No pywal colors found at ~/.cache/wal/colors.json"
    echo "Run 'hydrix colors set /path/to/wallpaper.jpg' first"
    exit 1
fi

mkdir -p "$SCHEMES_DIR"
cp ~/.cache/wal/colors.json "$SCHEMES_DIR/${NAME}.json"

# Colocate the wallpaper image (pywal records the last "-i" image path at
# ~/.cache/wal/wal) so the saved scheme is self-contained and portable,
# rewriting the copied JSON's "wallpaper" field to the bare colocated filename.
WAL_IMAGE_PTR="$HOME/.cache/wal/wal"
if [ -f "$WAL_IMAGE_PTR" ]; then
    SRC_IMG=$(cat "$WAL_IMAGE_PTR")
    if [ -n "$SRC_IMG" ] && [ -f "$SRC_IMG" ]; then
        EXT="${SRC_IMG##*.}"
        cp "$SRC_IMG" "$SCHEMES_DIR/${NAME}.${EXT}"
        jq --arg wp "${NAME}.${EXT}" '.wallpaper = $wp' "$SCHEMES_DIR/${NAME}.json" \
            > "$SCHEMES_DIR/${NAME}.json.tmp" \
            && mv "$SCHEMES_DIR/${NAME}.json.tmp" "$SCHEMES_DIR/${NAME}.json"
        echo "Saved wallpaper: $SCHEMES_DIR/${NAME}.${EXT}"
    fi
fi

echo "Saved: $SCHEMES_DIR/${NAME}.json"
echo ""
echo "To use in a VM profile:"
echo "  hydrix.colorscheme = \"$NAME\";"
echo ""
echo "Build and switch the VM to apply: shard -r <profile>"
