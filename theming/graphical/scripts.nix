# Graphical Helper Scripts
#
# This module provides colorscheme management scripts built directly in Nix.
# These are separate from the shell scripts in hydrix-scripts.nix.
#
# COLORSCHEME COMMANDS (available system-wide)
# --------------------------------------------
#   apply-colorscheme <file.json>   Apply a pywal JSON scheme (temporary)
#   restore-colorscheme             Revert to the nix-configured colorscheme
#   refresh-colors                  Reload all color-aware apps from wal cache
#   nixwal                          Update nix-specific wal cache files
#   init-wal-cache                  Initialize pywal cache from colorscheme
#
# LOCKSCREEN COMMANDS
# -------------------
#   lock                            Lock screen (waits for idle, then locks)
#   lock-instant                    Lock screen immediately
#   generate-lockscreen             Generate lockscreen background image
#
# HOST-ONLY COMMANDS
# ------------------
#   push-colors-to-vms              Push pywal colors to all running VMs
#   wifi-sync                       Sync WiFi credentials from router VM
#   display-recover                 Recover display after suspend/resume
#
# Profile VMs get host colors over vsock (vm-colorscheme-refresh, 14503).
#
# UTILITY
# -------
#   pomo                            Pomodoro timer with notification
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.graphical;
  # In a subshell: a failing or exiting extra command never stops walrgb.
  extraCommands = lib.optionalString (cfg.walrgbExtraCommands != "") ''
    (
    ${cfg.walrgbExtraCommands}
    ) || echo "walrgbExtraCommands failed" >&2
  '';
  # When vmColors.enable is true, VMs inherit the host colorscheme for wal cache
  # consistency (matches what Stylix uses at build time)
  ownColorscheme = config.hydrix.colorscheme;
  hostColorscheme = config.hydrix.vmColors.hostColorscheme;
  vmColorsEnabled = config.hydrix.vmColors.enable;
  colorscheme =
    if vmColorsEnabled && hostColorscheme != null
    then hostColorscheme
    else ownColorscheme;
  username = config.hydrix.username;
  vmType = config.hydrix.vmType;
  isHost = config.hydrix.isHost;
  # Shell test for "running on the host", fixed at build time (VMs have no host config share).
  onHost =
    if !isHost
    then "false"
    else "true";
  jq = "${pkgs.jq}/bin/jq";

  # Package colorschemes for runtime access
  # Merges framework colorschemes with user colorschemes (user takes priority)
  userCsDir = config.hydrix.userColorschemesDir;
  colorschemesPackage = pkgs.stdenvNoCC.mkDerivation {
    name = "hydrix-colorschemes";
    src = ../colorschemes;
    installPhase =
      ''
        mkdir -p $out/colorschemes
        cp -r $src/* $out/colorschemes/
      ''
      + lib.optionalString (userCsDir != null) ''
        cp -r ${userCsDir}/*.json $out/colorschemes/ 2>/dev/null || true
        cp -r ${userCsDir}/*.yaml $out/colorschemes/ 2>/dev/null || true
        cp -r ${userCsDir}/*.png $out/colorschemes/ 2>/dev/null || true
        cp -r ${userCsDir}/*.jpg $out/colorschemes/ 2>/dev/null || true
        cp -r ${userCsDir}/*.jpeg $out/colorschemes/ 2>/dev/null || true
      '';
  };

  # Resolve the declared colorscheme's colocated wallpaper image (if any).
  # Shared by hydrix-wallpaper-daemon and hydrix-wallpaper-set's non-systemd fallback.
  resolveDefaultWallpaper = ''
    resolve_default_wallpaper() {
      local scheme_name scheme_json wp_field wp_path
      [ -f /etc/hydrix-colorscheme ] || return 1
      scheme_name=$(${pkgs.coreutils}/bin/cat /etc/hydrix-colorscheme)
      scheme_json="${colorschemesPackage}/colorschemes/$scheme_name.json"
      [ -f "$scheme_json" ] || return 1
      wp_field=$(${jq} -r '.wallpaper // empty' "$scheme_json" 2>/dev/null || true)
      [ -n "$wp_field" ] || return 1
      wp_path="''${scheme_json%/*}/$wp_field"
      [ -f "$wp_path" ] || return 1
      printf '%s\n' "$wp_path"
    }
  '';

  # Long-running swaybg launcher managed by systemd (hydrix-wallpaper.service).
  # Reads persistent state from ~/.local/state/hydrix/wallpaper:
  #   - "black"           -> solid black (#000000)
  #   - "default"         -> declared colorscheme's colocated wallpaper
  #   - "/abs/path/img"   -> that image (falls back if deleted/missing)
  # When no state file exists yet, migrates from ~/.cache/wal/wal if it points
  # to an existing file, otherwise falls back to the declared colorscheme image.
  wallpaperDaemon = pkgs.writeShellScript "hydrix-wallpaper-daemon" ''
    set -eu

    STATE_FILE="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/wallpaper"

    # Wait briefly for WAYLAND_DISPLAY if hyprland-session.target raced set-environment.
    if [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      _i=0
      while [ "$_i" -lt 20 ]; do
        _line=$(${pkgs.systemd}/bin/systemctl --user show-environment 2>/dev/null \
          | ${pkgs.gnugrep}/bin/grep -m1 '^WAYLAND_DISPLAY=' || true)
        if [ -n "$_line" ]; then
          export WAYLAND_DISPLAY="''${_line#WAYLAND_DISPLAY=}"
          break
        fi
        ${pkgs.coreutils}/bin/sleep 0.1
        _i=$((_i + 1))
      done
    fi
    if [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      echo "hydrix-wallpaper: WAYLAND_DISPLAY is not set" >&2
      exit 1
    fi

    ${resolveDefaultWallpaper}

    MODE=""
    TARGET=""

    if [ -f "$STATE_FILE" ]; then
      SAVED=$(${pkgs.coreutils}/bin/head -n 1 "$STATE_FILE" 2>/dev/null || true)
      case "$SAVED" in
        black)
          MODE="black"
          ;;
        default)
          if TARGET=$(resolve_default_wallpaper); then
            MODE="image"
          else
            MODE="black"
          fi
          ;;
        *)
          if [ -n "$SAVED" ] && [ -f "$SAVED" ]; then
            MODE="image"
            TARGET="$SAVED"
          fi
          ;;
      esac
    fi

    if [ -z "$MODE" ]; then
      WAL_IMG=$(${pkgs.coreutils}/bin/cat "$HOME/.cache/wal/wal" 2>/dev/null || true)
      if [ -n "$WAL_IMG" ] && [ -f "$WAL_IMG" ]; then
        MODE="image"
        TARGET="$WAL_IMG"
      elif TARGET=$(resolve_default_wallpaper); then
        MODE="image"
      else
        MODE="black"
      fi
    fi

    # Clean up any legacy swaybg spawned outside this systemd service.
    ${pkgs.procps}/bin/pkill -x swaybg 2>/dev/null || true

    if [ "$MODE" = "black" ]; then
      exec ${pkgs.swaybg}/bin/swaybg -c 000000 -m solid_color
    else
      exec ${pkgs.swaybg}/bin/swaybg -i "$TARGET" -m fill
    fi
  '';

  # Persist the requested wallpaper choice ("black", "default", or an image path)
  # and apply it by restarting hydrix-wallpaper.service when in a Hyprland session.
  setWallpaperScript = pkgs.writeShellScript "hydrix-wallpaper-set" ''
    set -eu

    TARGET="''${1:?usage: hydrix-wallpaper-set <path|black|default>}"
    STATE_DIR="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix"
    STATE_FILE="$STATE_DIR/wallpaper"

    ${resolveDefaultWallpaper}

    case "$TARGET" in
      black|default)
        VALUE="$TARGET"
        ;;
      *)
        if [ ! -f "$TARGET" ]; then
          echo "File not found: $TARGET" >&2
          exit 1
        fi
        VALUE=$(${pkgs.coreutils}/bin/realpath -- "$TARGET")
        ;;
    esac

    ${pkgs.coreutils}/bin/mkdir -p "$STATE_DIR"
    printf '%s\n' "$VALUE" > "$STATE_FILE.tmp"
    ${pkgs.coreutils}/bin/mv -f "$STATE_FILE.tmp" "$STATE_FILE"

    if ${pkgs.systemd}/bin/systemctl --user is-active --quiet hyprland-session.target 2>/dev/null; then
      ${pkgs.systemd}/bin/systemctl --user restart hydrix-wallpaper.service && exit 0
    fi

    # Fallback when running in a Wayland session outside hyprland-session.target.
    if [ -n "''${WAYLAND_DISPLAY:-}" ]; then
      ${pkgs.procps}/bin/pkill -x swaybg 2>/dev/null || true
      if [ "$VALUE" = "black" ]; then
        ${pkgs.swaybg}/bin/swaybg -c 000000 -m solid_color >/dev/null 2>&1 &
      elif [ "$VALUE" = "default" ]; then
        if _img=$(resolve_default_wallpaper); then
          ${pkgs.swaybg}/bin/swaybg -i "$_img" -m fill >/dev/null 2>&1 &
        else
          ${pkgs.swaybg}/bin/swaybg -c 000000 -m solid_color >/dev/null 2>&1 &
        fi
      else
        ${pkgs.swaybg}/bin/swaybg -i "$VALUE" -m fill >/dev/null 2>&1 &
      fi
    fi
  '';

  # Shared script to refresh all color-aware applications
  # Called by walrgb, randomwalrgb, apply-colorscheme, restore-colorscheme
  refreshColorsScript = pkgs.writeShellScriptBin "refresh-colors" ''
    #!/usr/bin/env bash
    # Refresh all applications with current wal colors
    # Reads from ~/.cache/wal/colors.json

    WAL_COLORS="$HOME/.cache/wal/colors.json"

    if [ ! -f "$WAL_COLORS" ]; then
        echo "Error: No wal colors found at $WAL_COLORS"
        exit 1
    fi

    echo "Refreshing colors from wal cache..."

    ${lib.optionalString isHost ''
      # === Running microVMs (host/vm-theme-sync.nix) ===
      # First, so VMs repaint alongside the host instead of after it: the wal
      # cache they copy is complete once this script runs, and the push is
      # asynchronous. Restart, not start: a push still in flight carries the
      # previous colors.
      systemctl --user restart --no-block wal-cache-notify.service 2>/dev/null || true
    ''}

    # Extract colors
    COLOR0=$(${jq} -r '.colors.color0' "$WAL_COLORS")
    COLOR1=$(${jq} -r '.colors.color1' "$WAL_COLORS")
    COLOR2=$(${jq} -r '.colors.color2' "$WAL_COLORS")
    COLOR3=$(${jq} -r '.colors.color3' "$WAL_COLORS")
    COLOR4=$(${jq} -r '.colors.color4' "$WAL_COLORS")
    COLOR5=$(${jq} -r '.colors.color5' "$WAL_COLORS")
    COLOR6=$(${jq} -r '.colors.color6' "$WAL_COLORS")
    COLOR7=$(${jq} -r '.colors.color7' "$WAL_COLORS")
    COLOR8=$(${jq} -r '.colors.color8' "$WAL_COLORS")
    BG=$(${jq} -r '.special.background' "$WAL_COLORS")
    FG=$(${jq} -r '.special.foreground' "$WAL_COLORS")

    # === Window manager reload ===
    if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
      # Hyprland: write colors.lua, reload compositor, re-apply VM borders
      echo "  Applying hyprland colors..."
      if command -v hypr-apply-colors >/dev/null 2>&1; then
        hypr-apply-colors
      fi
    fi

    # === Firefox (pywalfox) ===
    if command -v pywalfox >/dev/null 2>&1; then
        echo "  Updating Firefox..."
        pywalfox update 2>/dev/null || true
    fi

    # === Zathura ===
    # New windows already get fresh colors at launch (zathura is wrapped,
    # see theming/programs/zathura.nix); this pushes the update live into
    # any already-open windows via zathura's D-Bus interface.
    if command -v zathura-reload-colors >/dev/null 2>&1; then
        echo "  Updating open zathura windows..."
        zathura-reload-colors
    fi

    # === GTK wal colors ===
    echo "  Generating GTK wal colors..."
    if command -v generate-gtk-colors >/dev/null 2>&1; then
        generate-gtk-colors
    fi

    # === Notifications (swaync reloads its CSS itself; hydrix-glitch repaints active surfaces) ===
    if command -v swaync-apply-colors >/dev/null 2>&1; then
        echo "  Updating notification colors..."
        swaync-apply-colors
    fi
    if command -v hydrix-glitch >/dev/null 2>&1; then
        hydrix-glitch reload-colors 2>/dev/null || true
    fi
    if command -v hydrix-hyprimate-sync >/dev/null 2>&1; then
        hydrix-hyprimate-sync 2>/dev/null || true
    fi

    # === GTK (for virt-manager, nautilus, etc) ===
    # GTK reads colors from the theme, we use wal-gtk if available
    if command -v wal-gtk >/dev/null 2>&1; then
        echo "  Updating GTK theme..."
        wal-gtk 2>/dev/null || true
    fi

    # === Alacritty ===
    # Update runtime colors TOML for live_config_reload (all alacritty instances reload)
    if command -v write-alacritty-colors >/dev/null 2>&1; then
        echo "  Updating alacritty runtime colors..."
        write-alacritty-colors
    fi

    # === Multiplexer (zellij) ===
    # Regenerate the themed config; running sessions repaint on relaunch (zj).
    if command -v zellij-apply-colors >/dev/null 2>&1; then
        zellij-apply-colors 2>/dev/null || true
    fi

    # Send wal escape sequences to terminals (host only - VMs use live_config_reload)
    # VMs don't need sequences because alacritty imports colors-runtime.toml
    WAL_SEQUENCES="$HOME/.cache/wal/sequences"
    if [ -f "$WAL_SEQUENCES" ] && ${onHost}; then
        echo "  Updating terminals via sequences..."
        for pts in /dev/pts/[0-9]*; do
            # Only write to our own terminals (clear OSC 12 so Alacritty keeps its cursor config)
            if [ -O "$pts" ] 2>/dev/null; then
                { ${pkgs.coreutils}/bin/cat "$WAL_SEQUENCES"; printf '\033]112\007'; } > "$pts" 2>/dev/null || true
            fi
        done
    fi

    # === Sync wal cache to hydrix-config for VMs ===
    # Libvirt VMs mount ~/.config/hydrix and read wal colors from there (microVMs get theirs
    # pushed over vsock 14503). Host only.
    HYDRIX_CONFIG="$HOME/.config/hydrix"
    WAL_ACTIVE="$HOME/.cache/wal/.active"
    if ${onHost} && [ -d "$HYDRIX_CONFIG" ] && [ -f "$WAL_COLORS" ]; then
        echo "  Syncing wal cache to hydrix-config..."
        mkdir -p "$HYDRIX_CONFIG/wal"
        cp -f "$WAL_COLORS" "$HYDRIX_CONFIG/wal/colors.json" 2>/dev/null || true
        # Also sync the .active marker so VMs know when wal is active
        if [ -f "$WAL_ACTIVE" ]; then
            touch "$HYDRIX_CONFIG/wal/.active"
        else
            rm -f "$HYDRIX_CONFIG/wal/.active"
        fi
    fi

    ${lib.optionalString isHost ''
      # === Boot theme (GRUB/Plymouth, theming/boot/runtime-colors.nix) ===
      # A root path unit watches this file and re-renders from the wal cache.
      mkdir -p "$HOME/.cache/hydrix"
      date +%s%N > "$HOME/.cache/hydrix/boot-theme.trigger"
    ''}
    echo "Colors refreshed!"
  '';

  # Write alacritty colors TOML from wal colors.json
  # Generates ~/.config/alacritty/colors-runtime.toml for live_config_reload
  # This replaces ANSI sequences injection for VMs - new terminals start with correct colors
  writeAlacrittyColorsScript = pkgs.writeShellScriptBin "write-alacritty-colors" ''
    WAL_COLORS="''${1:-$HOME/.cache/wal/colors.json}"
    ALACRITTY_COLORS="$HOME/.config/alacritty/colors-runtime.toml"

    if [ ! -f "$WAL_COLORS" ]; then
      exit 0
    fi

    mkdir -p "$(dirname "$ALACRITTY_COLORS")"

    # Single jq call to generate full TOML from wal colors.json
    ${jq} -r '
      "# Runtime colors - auto-generated by write-alacritty-colors\n" +
      "[colors.primary]\n" +
      "background = \"" + (.special.background // .colors.color0) + "\"\n" +
      "foreground = \"" + (.special.foreground // .colors.color7) + "\"\n\n" +
      "[colors.cursor]\n" +
      "cursor = \"" + (.special.cursor // .special.foreground // .colors.color7) + "\"\n" +
      "text = \"CellBackground\"\n\n" +
      "[colors.normal]\n" +
      "black = \"" + .colors.color0 + "\"\n" +
      "red = \"" + .colors.color1 + "\"\n" +
      "green = \"" + .colors.color2 + "\"\n" +
      "yellow = \"" + .colors.color3 + "\"\n" +
      "blue = \"" + .colors.color4 + "\"\n" +
      "magenta = \"" + .colors.color5 + "\"\n" +
      "cyan = \"" + .colors.color6 + "\"\n" +
      "white = \"" + .colors.color7 + "\"\n\n" +
      "[colors.bright]\n" +
      "black = \"" + .colors.color8 + "\"\n" +
      "red = \"" + (.colors.color9 // .colors.color1) + "\"\n" +
      "green = \"" + (.colors.color10 // .colors.color2) + "\"\n" +
      "yellow = \"" + (.colors.color11 // .colors.color3) + "\"\n" +
      "blue = \"" + (.colors.color12 // .colors.color4) + "\"\n" +
      "magenta = \"" + (.colors.color13 // .colors.color5) + "\"\n" +
      "cyan = \"" + (.colors.color14 // .colors.color6) + "\"\n" +
      "white = \"" + (.colors.color15 // .colors.color7) + "\"" +
      ${import ../programs/alacritty-runtime-colors.nix "(.special.background // .colors.color0)"}
    ' "$WAL_COLORS" > "$ALACRITTY_COLORS.tmp" && mv "$ALACRITTY_COLORS.tmp" "$ALACRITTY_COLORS"
  '';

  # Wrapper to apply a scheme and reload components
  # Creates ~/.cache/wal/.active marker for dynamic wal color mode
  applySchemeScript = pkgs.writeShellScriptBin "apply-colorscheme" ''
    set -euo pipefail
    SCHEME_PATH="$1"
    WAL_ACTIVE="$HOME/.cache/wal/.active"

    if [ ! -f "$SCHEME_PATH" ]; then
        echo "Error: Scheme file not found: $SCHEME_PATH"
        exit 1
    fi

    echo "Applying colorscheme from: $SCHEME_PATH"

    # Check if file is an image or JSON (suppress ImageMagick v7 deprecation warnings)
    if [[ "$SCHEME_PATH" == *.json ]]; then
        ${pkgs.pywal}/bin/wal -q --theme "$SCHEME_PATH" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true
    else
        ${pkgs.pywal}/bin/wal -q -i "$SCHEME_PATH" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true
    fi

    # Mark wal colors as active
    mkdir -p "$(dirname "$WAL_ACTIVE")"
    touch "$WAL_ACTIVE"

    # Run nixwal to update nix-specific cache
    ${nixWalScript}/bin/nixwal

    # Refresh all color-aware apps
    ${refreshColorsScript}/bin/refresh-colors

    echo "Colorscheme active (use restore-colorscheme to revert)"
  '';

  # Script to restore the default nix-configured scheme
  # Removes ~/.cache/wal/.active marker
  restoreSchemeScript = pkgs.writeShellScriptBin "restore-colorscheme" ''
    set -euo pipefail
    WAL_ACTIVE="$HOME/.cache/wal/.active"
    VM_SCHEME_JSON="/etc/hydrix-colorscheme.json"
    # Colorschemes packaged in Nix store (always available)
    NIX_COLORSCHEMES="${colorschemesPackage}/colorschemes"

    # Read the default scheme name from /etc (populated by Nix)
    if [ ! -f /etc/hydrix-colorscheme ]; then
        echo "Error: /etc/hydrix-colorscheme not found."
        echo "This system may not have a default colorscheme configured via Nix."
        exit 1
    fi

    SCHEME_NAME=$(cat /etc/hydrix-colorscheme)
    SCHEME_JSON="$NIX_COLORSCHEMES/$SCHEME_NAME.json"

    # Try Nix store path first, then baked JSON (VM fallback)
    # Suppress ImageMagick v7 deprecation warnings
    if [ -f "$SCHEME_JSON" ]; then
        echo "Restoring default colorscheme: $SCHEME_NAME"
        ${pkgs.pywal}/bin/wal -q --theme "$SCHEME_JSON" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true
        SCHEME_JSON_USED="$SCHEME_JSON"
    elif [ -f "$VM_SCHEME_JSON" ]; then
        echo "Restoring default colorscheme (from /etc): $SCHEME_NAME"
        ${pkgs.pywal}/bin/wal -q --theme "$VM_SCHEME_JSON" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true
        SCHEME_JSON_USED="$VM_SCHEME_JSON"
    else
        echo "Error: Colorscheme file not found."
        echo "  Tried: $SCHEME_JSON"
        echo "  Tried: $VM_SCHEME_JSON"
        exit 1
    fi

    # Remove the active marker
    rm -f "$WAL_ACTIVE"

    # Run nixwal to update nix-specific cache
    ${nixWalScript}/bin/nixwal

    # Refresh all color-aware apps
    ${refreshColorsScript}/bin/refresh-colors

    ${lib.optionalString isHost ''
      # Restore and persist the wallpaper declared by the colorscheme itself
      # (colocated image, "wallpaper" field resolved relative to the JSON's own directory)
      WALLPAPER_FIELD=$(${jq} -r '.wallpaper // empty' "$SCHEME_JSON_USED" 2>/dev/null || true)
      WALLPAPER_PATH=""
      if [ -n "$WALLPAPER_FIELD" ]; then
          WALLPAPER_PATH="$(dirname "$SCHEME_JSON_USED")/$WALLPAPER_FIELD"
      fi
      if [ -n "$WALLPAPER_PATH" ] && [ -f "$WALLPAPER_PATH" ]; then
          echo "Restoring wallpaper: $WALLPAPER_PATH"
          ${setWallpaperScript} default
          if command -v generate-lockscreen >/dev/null 2>&1; then
              generate-lockscreen "$WALLPAPER_PATH" &
          fi
      else
          ${setWallpaperScript} default
      fi
    ''}

    echo "Default colorscheme restored"
  '';

  # Convert pywal colors to a format usable by other tools
  nixWalScript = pkgs.writeShellScriptBin "nixwal" ''
    #!/usr/bin/env bash
    SOURCE="$HOME/.cache/wal/colors"
    TARGET="$HOME/.config/wal/nix-colors"
    mkdir -p "$(dirname "$TARGET")"

    if [ -f "$SOURCE" ]; then
        rm -f "$TARGET"
        while IFS= read -r line; do
            line="''${line//#/}"
            echo "\"$line\"" >> "$TARGET"
        done < "$SOURCE"
        echo "Generated $TARGET"
    fi
  '';

  # Main theme applicator (wallpaper + colors + RGB lighting)
  # Creates ~/.cache/wal/.active marker for dynamic wal color mode
  walRgbScript = pkgs.writeShellScriptBin "walrgb" ''
    #!/usr/bin/env bash
    if [ -z "$1" ]; then
      echo "Usage: walrgb /path/to/image.jpg"
      exit 1
    fi

    FILE_PATH="$1"
    WAL_ACTIVE="$HOME/.cache/wal/.active"

    echo "Setting colorscheme from $FILE_PATH"

    # Generate colors (suppress ImageMagick v7 deprecation warnings)
    ${pkgs.pywal}/bin/wal -q -i "$FILE_PATH" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true

    # Mark wal colors as active
    mkdir -p "$(dirname "$WAL_ACTIVE")"
    touch "$WAL_ACTIVE"

    # RGB Control (ASUS / OpenRGB) - suppress verbose output
    HEX_CODE=$(sed -n '2p' ~/.cache/wal/colors | sed 's/#//')

    if command -v asusctl >/dev/null 2>&1 && asusctl -v >/dev/null 2>&1; then
      echo "ASUS hardware detected, checking for AURA support..."
      # Check if AURA interface is available (asusctl -s outputs "No aura interface found" if not supported)
      if ! asusctl -s 2>&1 | grep -v '^\[INFO' | grep -q "No aura interface found"; then
        echo "AURA lighting supported, setting RGB color..."
        asusctl aura static -c "$HEX_CODE" >/dev/null 2>&1
        asusctl -k >/dev/null 2>&1
        echo "ASUS backlight set"
      else
        echo "AURA lighting not supported on this device, skipping RGB"
      fi
    elif command -v openrgb >/dev/null 2>&1; then
      if openrgb --list-devices 2>/dev/null | grep -q "Device"; then
        echo "Setting OpenRGB..."
        openrgb --device 0 --mode static --color "$HEX_CODE" 2>/dev/null || true
      fi
    fi

    # Set and persist wallpaper
    if [ -f "$FILE_PATH" ]; then
      ${setWallpaperScript} "$FILE_PATH"
    else
      SELECTED_WALLPAPER=$(cat "$HOME/.cache/wal/wal" 2>/dev/null || true)
      if [ -n "$SELECTED_WALLPAPER" ] && [ -f "$SELECTED_WALLPAPER" ]; then
        ${setWallpaperScript} "$SELECTED_WALLPAPER"
      fi
    fi

    # Run nixwal to update nix-specific cache
    ${nixWalScript}/bin/nixwal

    # Refresh all color-aware apps (bar, zathura, firefox, swaync, etc)
    ${refreshColorsScript}/bin/refresh-colors

    # hydrix.graphical.walrgbExtraCommands, with HEX_CODE and file_path set
    file_path="$FILE_PATH"
    ${extraCommands}

    # Pre-generate lockscreen background in background (instant lock on next use)
    if command -v generate-lockscreen >/dev/null 2>&1; then
      generate-lockscreen "$FILE_PATH" &
    fi

    echo "Done! (use restore-colorscheme to revert)"
  '';

  # Random wallpaper theme applicator
  randomWalRgbScript = pkgs.writeShellScriptBin "randomwalrgb" ''
    #!/usr/bin/env bash
    DEFAULT_WALLPAPER_DIR="$HOME/wallpapers"
    if [ ! -d "$DEFAULT_WALLPAPER_DIR" ]; then
      DEFAULT_WALLPAPER_DIR="$HOME/hydrix-config/wallpapers"
    fi
    WALLPAPER_DIR="''${1:-$DEFAULT_WALLPAPER_DIR}"
    WAL_ACTIVE="$HOME/.cache/wal/.active"

    if [ ! -d "$WALLPAPER_DIR" ]; then
      echo "Wallpaper directory not found: $WALLPAPER_DIR"
      exit 1
    fi

    echo "Setting random wallpaper from $WALLPAPER_DIR"

    # Generate colors from random wallpaper (suppress ImageMagick v7 deprecation warnings)
    ${pkgs.pywal}/bin/wal -q -i "$WALLPAPER_DIR" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true

    # Mark wal colors as active
    mkdir -p "$(dirname "$WAL_ACTIVE")"
    touch "$WAL_ACTIVE"

    # RGB Control (ASUS / OpenRGB) - suppress verbose output
    HEX_CODE=$(sed -n '2p' ~/.cache/wal/colors | sed 's/#//')

    if command -v asusctl >/dev/null 2>&1 && asusctl -v >/dev/null 2>&1; then
      echo "ASUS hardware detected, checking for AURA support..."
      # Check if AURA interface is available (asusctl -s outputs "No aura interface found" if not supported)
      if ! asusctl -s 2>&1 | grep -v '^\[INFO' | grep -q "No aura interface found"; then
        echo "AURA lighting supported, setting RGB color..."
        asusctl aura static -c "$HEX_CODE" >/dev/null 2>&1
        asusctl -k >/dev/null 2>&1
        echo "ASUS backlight set"
      else
        echo "AURA lighting not supported on this device, skipping RGB"
      fi
    elif command -v openrgb >/dev/null 2>&1; then
      if openrgb --list-devices 2>/dev/null | grep -q "Device"; then
        echo "Setting OpenRGB..."
        openrgb --device 0 --mode static --color "$HEX_CODE" 2>/dev/null || true
      fi
    fi

    # Set and persist wallpaper (pywal saves the selected wallpaper path in ~/.cache/wal/wal)
    SELECTED_WALLPAPER=$(cat "$HOME/.cache/wal/wal" 2>/dev/null)
    if [ -n "$SELECTED_WALLPAPER" ] && [ -f "$SELECTED_WALLPAPER" ]; then
      ${setWallpaperScript} "$SELECTED_WALLPAPER"
    fi

    # Run nixwal to update nix-specific cache
    ${nixWalScript}/bin/nixwal

    # Refresh all color-aware apps (bar, zathura, firefox, swaync, etc)
    ${refreshColorsScript}/bin/refresh-colors

    # hydrix.graphical.walrgbExtraCommands, with HEX_CODE and file_path set
    file_path="$SELECTED_WALLPAPER"
    ${extraCommands}

    # Pre-generate lockscreen background in background (instant lock on next use)
    if [ -n "$SELECTED_WALLPAPER" ] && [ -f "$SELECTED_WALLPAPER" ]; then
      if command -v generate-lockscreen >/dev/null 2>&1; then
        generate-lockscreen "$SELECTED_WALLPAPER" &
      fi
    fi

    echo "Done! (use restore-colorscheme to revert)"
  '';

  # Wallpaper-only scripts (no colorscheme regeneration)
  wallpaperScript = pkgs.writeShellScriptBin "wallpaper" ''
    #!/usr/bin/env bash
    if [ -z "''${1:-}" ]; then
      echo "Usage: wallpaper /path/to/image.jpg | --default"
      exit 1
    fi

    if [ "$1" = "--default" ]; then
      ${setWallpaperScript} default
      echo "Default wallpaper set"
      exit 0
    fi

    if [ ! -f "$1" ]; then
      echo "File not found: $1"
      exit 1
    fi

    ${setWallpaperScript} "$1"
    echo "Wallpaper set"
  '';

  wallpaperBlackScript = pkgs.writeShellScriptBin "wallpaper-black" ''
    #!/usr/bin/env bash
    ${setWallpaperScript} black
  '';

  # Initialize wal cache from configured colorscheme
  # This ensures ~/.cache/wal/colors.json exists for pywalfox and other tools
  initWalCacheScript = pkgs.writeShellScriptBin "init-wal-cache" ''
    set -euo pipefail
    # Colorschemes packaged in Nix store (always available)
    NIX_COLORSCHEMES="${colorschemesPackage}/colorschemes"
    WAL_CACHE="$HOME/.cache/wal"
    SCHEME_MARKER="$WAL_CACHE/.colorscheme-name"

    # Read the colorscheme name from /etc (populated by Nix at build time)
    if [ ! -f /etc/hydrix-colorscheme ]; then
        echo "No /etc/hydrix-colorscheme found, skipping wal cache init"
        exit 0
    fi

    SCHEME_NAME=$(cat /etc/hydrix-colorscheme)
    SCHEME_JSON="$NIX_COLORSCHEMES/$SCHEME_NAME.json"

    # Check if colorscheme changed since last cache (forces regeneration on rebuild)
    FORCE_REGEN=false
    if [ -f "$SCHEME_MARKER" ]; then
        CACHED_SCHEME=$(cat "$SCHEME_MARKER")
        if [ "$CACHED_SCHEME" != "$SCHEME_NAME" ]; then
            echo "Colorscheme changed: $CACHED_SCHEME -> $SCHEME_NAME (forcing regeneration)"
            FORCE_REGEN=true
            rm -rf "$WAL_CACHE"
        fi
    fi

    # init-wal-cache only generates the initial wal cache from the VM's own
    # colorscheme. Live host colors come from host/vm-theme-sync.nix (microVMs,
    # which disables this service) or wal-sync (libvirt VMs).

    # Skip wal cache regeneration if it's recent or a runtime scheme is active
    # (walrgb/apply-colorscheme, kept until restore-colorscheme), and the
    # declared colorscheme hasn't changed.
    # Still run per-app generators: their output files (gtk-wal.css, swaync,
    # etc.) live outside the wal cache and must exist after every rebuild.
    # Zathura needs no generator here -- it reads the wal cache fresh at
    # every launch (see theming/programs/zathura.nix) -- but already-open
    # windows still get pushed an update for consistency with the others.
    if [ "$FORCE_REGEN" = "false" ] && [ -f "$WAL_CACHE/colors.json" ]; then
        if [ -f "$WAL_CACHE/.active" ] || [ "$(find "$WAL_CACHE/colors.json" -mtime -1 2>/dev/null)" ]; then
            echo "Wal cache exists and is recent or active, generating per-app color files..."
            if command -v generate-gtk-colors >/dev/null 2>&1; then generate-gtk-colors; fi
            if command -v swaync-apply-colors >/dev/null 2>&1; then swaync-apply-colors; fi
            if command -v write-alacritty-colors >/dev/null 2>&1; then write-alacritty-colors; fi
            if command -v zathura-reload-colors >/dev/null 2>&1; then zathura-reload-colors; fi
            exit 0
        fi
    fi

    if [ -f "$SCHEME_JSON" ]; then
        echo "Initializing wal cache from colorscheme: $SCHEME_NAME"
        mkdir -p "$WAL_CACHE"

        # Use pywal to generate all cache files from the theme (suppress ImageMagick v7 deprecation warnings)
        ${pkgs.pywal}/bin/wal -q --theme "$SCHEME_JSON" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true

        # Save scheme name for change detection on next boot
        echo "$SCHEME_NAME" > "$SCHEME_MARKER"

        ${lib.optionalString isHost ''
      # Refresh all color-aware apps with the new wal cache
      # (wallpaper itself is managed by hydrix-wallpaper.service)
      if command -v refresh-colors >/dev/null 2>&1; then
          echo "Refreshing app colors..."
          refresh-colors 2>/dev/null || true
      fi
    ''}

        # Sync to ~/.config/hydrix for libvirt VMs to read (host only)
        HYDRIX_CONFIG="$HOME/.config/hydrix"
        if ${onHost}; then
            mkdir -p "$HYDRIX_CONFIG/wal"
            cp -f "$WAL_CACHE/colors.json" "$HYDRIX_CONFIG/wal/colors.json" 2>/dev/null || true
            echo "Synced to hydrix-config"
        fi

        echo "Wal cache initialized"
    else
        echo "Colorscheme not found: $SCHEME_JSON"
        echo "This may be normal for VMs without Hydrix repo access"

        # For VMs: check for baked colorscheme JSON first
        VM_SCHEME_JSON="/etc/hydrix-colorscheme.json"
        if [ -f "$VM_SCHEME_JSON" ]; then
            echo "Initializing wal cache from baked colorscheme: $SCHEME_NAME"
            mkdir -p "$WAL_CACHE"
            ${pkgs.pywal}/bin/wal -q --theme "$VM_SCHEME_JSON" 2>&1 | grep -v "WARNING: The convert command is deprecated" || true
            # Save scheme name for change detection on next boot
            echo "$SCHEME_NAME" > "$SCHEME_MARKER"
            echo "Wal cache initialized from /etc"
        else
            echo "No colorscheme JSON found (scheme: $SCHEME_NAME)"
            echo "Push model will provide host colors at runtime via vsock"
        fi
    fi

    # Ensure colors-runtime.toml exists so alacritty sets up an inotify watch.
    # Don't populate it — text colors come from build-time /etc/hydrix-alacritty-colors.toml.
    # The vsock handler writes only the host background override to this file.
    mkdir -p "$HOME/.config/alacritty"
    touch "$HOME/.config/alacritty/colors-runtime.toml"

    # Notification colors, for swaync to read on start
    if [ -f "$WAL_CACHE/colors.json" ]; then
        if command -v swaync-apply-colors >/dev/null 2>&1; then
            echo "Generating notification colors..."
            swaync-apply-colors
        fi
    fi
  '';

  # Pomodoro timer script
  # CLI: pomo start|stop|pause|reset|<none>
  # State file: /tmp/pomodoro_state (STATE START_TIME)
  # - STATE: WORK, PAUSE, PAUSED_WORK, PAUSED_PAUSE
  # - START_TIME: Unix timestamp when current phase started (or remaining seconds when paused)
  pomoScript = pkgs.writeShellScriptBin "pomo" ''
    #!/usr/bin/env bash
    STATE_FILE="/tmp/pomodoro_state"
    WORK_DURATION=1500   # 25 minutes
    PAUSE_DURATION=300   # 5 minutes

    get_state() {
      if [ -f "$STATE_FILE" ]; then
        cat "$STATE_FILE"
      else
        echo ""
      fi
    }

    write_state() {
      echo "$1 $2" > "$STATE_FILE"
    }

    start_timer() {
      local current=$(get_state)
      if [ -z "$current" ]; then
        # Fresh start - begin WORK phase
        write_state "WORK" "$(date +%s)"
        echo "Pomodoro started: WORK phase (25 min)"
      elif [[ "$current" == PAUSED_* ]]; then
        # Resume from pause
        local state=$(echo "$current" | awk '{print $1}')
        local remaining=$(echo "$current" | awk '{print $2}')
        local original_state="''${state#PAUSED_}"
        # Calculate new start time based on remaining seconds
        local now=$(date +%s)
        if [ "$original_state" = "WORK" ]; then
          local new_start=$((now - (WORK_DURATION - remaining)))
        else
          local new_start=$((now - (PAUSE_DURATION - remaining)))
        fi
        write_state "$original_state" "$new_start"
        echo "Pomodoro resumed: $original_state phase"
      else
        echo "Pomodoro is already running"
      fi
    }

    pause_timer() {
      local current=$(get_state)
      if [ -z "$current" ]; then
        echo "No timer running"
        return 1
      fi

      local state=$(echo "$current" | awk '{print $1}')
      local start_time=$(echo "$current" | awk '{print $2}')

      if [[ "$state" == PAUSED_* ]]; then
        echo "Timer is already paused"
        return 0
      fi

      local now=$(date +%s)
      local elapsed=$((now - start_time))
      local duration
      if [ "$state" = "WORK" ]; then
        duration=$WORK_DURATION
      else
        duration=$PAUSE_DURATION
      fi
      local remaining=$((duration - elapsed))
      if [ "$remaining" -lt 0 ]; then
        remaining=0
      fi

      write_state "PAUSED_$state" "$remaining"
      echo "Pomodoro paused: $remaining seconds remaining"
    }

    stop_timer() {
      if [ -f "$STATE_FILE" ]; then
        rm -f "$STATE_FILE"
        echo "Pomodoro stopped"
      else
        echo "No timer running"
      fi
    }

    reset_timer() {
      write_state "WORK" "$(date +%s)"
      echo "Pomodoro reset: WORK phase (25 min)"
    }

    # Advance to the next phase (WORK -> PAUSE -> WORK ...), fresh timer
    advance_phase() {
      local current=$(get_state)
      if [ -z "$current" ]; then
        echo "No timer running. Use 'pomo start' to begin."
        return 1
      fi

      local state="''${current%% *}"
      state="''${state#PAUSED_}"

      if [ "$state" = "WORK" ]; then
        write_state "PAUSE" "$(date +%s)"
        echo "Starting PAUSE phase (5 min)"
      else
        write_state "WORK" "$(date +%s)"
        echo "Starting WORK phase (25 min)"
      fi
    }

    # No-arg entry point: resume if paused, advance if the running phase has
    # expired, otherwise pause the running phase.
    toggle_pause() {
      local current=$(get_state)
      if [ -z "$current" ]; then
        start_timer
        return
      fi

      local state=$(echo "$current" | awk '{print $1}')

      if [[ "$state" == PAUSED_* ]]; then
        start_timer
        return
      fi

      local start_time=$(echo "$current" | awk '{print $2}')
      local now=$(date +%s)
      local duration
      [ "$state" = "WORK" ] && duration=$WORK_DURATION || duration=$PAUSE_DURATION
      local remaining=$((duration - (now - start_time)))

      if [ "$remaining" -le 0 ]; then
        advance_phase
      else
        pause_timer
      fi
    }

    case "''${1:-}" in
      start)
        start_timer
        ;;
      stop)
        stop_timer
        ;;
      pause)
        pause_timer
        ;;
      reset)
        reset_timer
        ;;
      "")
        # No argument: acknowledge alert and advance, or toggle pause
        toggle_pause
        ;;
      *)
        echo "Usage: pomo [start|stop|pause|reset]"
        echo "  start  - Start or resume timer"
        echo "  stop   - Stop and clear timer"
        echo "  pause  - Pause current timer"
        echo "  reset  - Reset to WORK phase"
        echo "  (none) - Acknowledge alert / toggle pause"
        exit 1
        ;;
    esac
  '';

  # Path to the colorscheme JSON file (user dir first, then framework)
  colorschemeJsonPath = config.hydrix.resolveColorscheme colorscheme;
  colorschemeJsonExists = builtins.pathExists colorschemeJsonPath;

  pushColorsToVmsScript = pkgs.writeShellScriptBin "push-colors-to-vms" ''
    #!/usr/bin/env bash
    # Push host background color to all running VMs via vsock port 14503.
    # VMs use this to override only the alacritty background while keeping
    # their own text colors from the build-time colorscheme.

    WAL_COLORS="$HOME/.cache/wal/colors.json"
    PORT=14503
    LOG="/tmp/push-colors.log"

    log() { echo "$(date '+%H:%M:%S') $*" >> "$LOG"; }

    if [ ! -f "$WAL_COLORS" ]; then
      log "No wal colors found, skipping push"
      exit 0
    fi

    # Extract just the background hex
    BG_HEX=$(${jq} -r '.special.background // .colors.color0' "$WAL_COLORS")
    if [ -z "$BG_HEX" ] || [ "$BG_HEX" = "null" ]; then
      log "No background color found"
      exit 0
    fi

    VM_REGISTRY="/etc/hydrix/vm-registry.json"
    if [[ ! -f "$VM_REGISTRY" ]]; then
      log "No VM registry found at $VM_REGISTRY, skipping VM color push"
      exit 0
    fi

    while IFS=$'\t' read -r vm cid; do
      [[ -z "$vm" || -z "$cid" ]] && continue
      if systemctl is-active --quiet "microvm@''${vm}.service" 2>/dev/null; then
        result=$(echo "$BG_HEX" | ${pkgs.socat}/bin/socat -t1 - "VSOCK-CONNECT:''${cid}:''${PORT}" 2>/dev/null || echo "FAIL")
        log "$vm (cid=$cid): $result"
      fi
    done < <(${jq} -r 'to_entries[] | [.value.vmName, (.value.cid | tostring)] | @tsv' "$VM_REGISTRY" 2>/dev/null)
  '';
in {
  config = lib.mkIf cfg.enable {
    # Save the current colorscheme name for the restore script
    environment.etc."hydrix-colorscheme".text = "${colorscheme}";

    # Also save the full colorscheme JSON for VMs (they don't have repo access)
    environment.etc."hydrix-colorscheme.json" = lib.mkIf colorschemeJsonExists {
      source = colorschemeJsonPath;
    };

    # Add scripts to system packages
    environment.systemPackages =
      [
        applySchemeScript
        restoreSchemeScript
        nixWalScript
        walRgbScript
        randomWalRgbScript
        wallpaperScript
        wallpaperBlackScript
        refreshColorsScript
        initWalCacheScript
        pomoScript
        writeAlacrittyColorsScript # Generate alacritty colors TOML from wal cache
      ]
      ++ lib.optionals isHost [
        pushColorsToVmsScript # Push colors to VMs via vsock (instant sync)
        pkgs.socat # For vsock communication with VMs
      ];

    # Systemd user service to initialize wal cache on login
    # This ensures pywalfox has colors to read before Firefox is launched
    home-manager.users.${username} = {...}: {
      systemd.user.services.init-wal-cache = {
        Unit =
          {
            Description = "Initialize pywal cache from colorscheme";
          }
          // lib.optionalAttrs isHost {
            # Host: wait for graphical session
            After = ["graphical-session-pre.target"];
            PartOf = ["graphical-session.target"];
          };
        Service = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${initWalCacheScript}/bin/init-wal-cache";
          Environment = [
            "HOME=/home/${username}"
          ];
        };
        Install = {
          # VMs: run on default.target (graphical-session never activates in microVMs)
          # Host: run on graphical-session.target as before
          WantedBy =
            if !isHost
            then ["default.target"]
            else ["graphical-session.target"];
        };
      };

      # Persistent desktop wallpaper daemon (host Hyprland sessions).
      # Starts swaybg on every Hyprland login/restart from ~/.local/state/hydrix/wallpaper
      # (falling back to ~/.cache/wal/wal or the declared colorscheme's wallpaper) and is
      # restarted by wallpaper/walrgb/wallpaper-black/restore-colorscheme on changes.
      systemd.user.services.hydrix-wallpaper = lib.mkIf (isHost && config.hydrix.hyprland.enable) {
        Unit = {
          Description = "Hydrix desktop wallpaper (swaybg)";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
          # Allow rapid wallpaper changes (picker try/random) and retries across restarts.
          StartLimitIntervalSec = 0;
        };
        Service = {
          Type = "simple";
          ExecStart = "${wallpaperDaemon}";
          Restart = "on-failure";
          RestartSec = 2;
          Environment = [
            "HOME=/home/${username}"
          ];
        };
        Install.WantedBy = ["hyprland-session.target"];
      };

      # VM color inheritance is handled entirely by:
      # 1. Build-time: /etc/hydrix-alacritty-colors.toml (full VM colorscheme)
      # 2. Runtime: host/vm-theme-sync.nix's vm-colorscheme-refresh service
      #    writes colors-runtime.toml from the host's wal cache (microVMs).

      # VM: watch wal colors and update Firefox via pywalfox in the user session.
      # Runs in proper user context (full env) — the sudo'd vsock handler lacks it.
      systemd.user.paths.pywalfox-update = lib.mkIf (!isHost) {
        Unit.Description = "Watch wal colors for pywalfox";
        Path.PathChanged = "%h/.cache/wal/colors.json";
        Install.WantedBy = ["default.target"];
      };

      systemd.user.services.pywalfox-update = lib.mkIf (!isHost) {
        Unit.Description = "Update Firefox colors via pywalfox";
        Service = {
          Type = "oneshot";
          ExecStart = "/run/current-system/sw/bin/pywalfox update";
        };
        Install.WantedBy = ["pywalfox-update.path"];
      };
    };
  };
}
