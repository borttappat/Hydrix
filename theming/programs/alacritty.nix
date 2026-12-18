# Alacritty Terminal Configuration
#
# Home Manager module for Alacritty terminal emulator.
# Colors are automatically applied by Stylix (when vmColors disabled).
# Font size uses appSizes.alacritty from fonts.nix (overrides Stylix default).
#
# VM Color Inheritance:
# When hydrix.vmColors.enable is true, Stylix alacritty target is disabled and we set:
# - Background: from host colorscheme (config.hydrix.vmColors.hostColorscheme)
# - Text colors: from VM's own colorscheme (hydrix.colorscheme)
# This makes terminal text the visual differentiator between host and VM windows.
#
# programs.alacritty normally symlinks alacritty.toml into the read-only nix
# store. That placement is disabled below and the same generated content is
# copied into a plain writable file instead, editable between rebuilds (on
# top of the already-live colors-runtime.toml import), like
# hyprland/eww in hydrix-config. Rebuild restores it to the settings
# above.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;

  # Scaling values
  ui = config.hydrix.graphical.ui;

  # Font configuration from unified options
  fontCfg = config.hydrix.graphical.font;
  fontSize = fontCfg.overrides.alacritty or fontCfg.size;

  # User-configurable cursor + selection options
  alCfg = config.hydrix.graphical.alacritty;
  isHost = config.hydrix.isHost;

  # VM Colors support
  vmColorsEnabled = config.hydrix.vmColors.enable;
  vmColorscheme = config.hydrix.colorscheme;
  hostColorscheme = config.hydrix.vmColors.hostColorscheme;

  # Resolve colorscheme paths (user dir first, then framework)
  resolve = config.hydrix.resolveColorscheme;

  # Parse host colorscheme for background (when vmColors enabled)
  hostBackground =
    if vmColorsEnabled && hostColorscheme != null
    then let
      jsonPath = resolve hostColorscheme;
    in
      if builtins.pathExists jsonPath
      then let
        data = builtins.fromJSON (builtins.readFile jsonPath);
        special = data.special or {};
      in
        special.background or data.colors.color0
      else null
    else null;

  # Parse VM's colorscheme for colors (text + background fallback)
  # Only used when vmColors.enable is true
  vmTextColors =
    if vmColorsEnabled && vmColorscheme != null
    then let
      jsonPath = resolve vmColorscheme;
    in
      if builtins.pathExists jsonPath
      then let
        data = builtins.fromJSON (builtins.readFile jsonPath);
        colors = data.colors;
        special = data.special or {};
        # Foreground from special or fallback to color7
        fg = special.foreground or colors.color7;
        # Background from special or fallback to color0
        bg = special.background or colors.color0;
      in {
        foreground = fg;
        background = bg;
        # Normal colors (color0-7)
        normal = {
          black = colors.color0;
          red = colors.color1;
          green = colors.color2;
          yellow = colors.color3;
          blue = colors.color4;
          magenta = colors.color5;
          cyan = colors.color6;
          white = colors.color7;
        };
        # Bright colors (color8-15)
        bright = {
          black = colors.color8;
          red = colors.color9 or colors.color1;
          green = colors.color10 or colors.color2;
          yellow = colors.color11 or colors.color3;
          blue = colors.color12 or colors.color4;
          magenta = colors.color13 or colors.color5;
          cyan = colors.color14 or colors.color6;
          white = colors.color15 or colors.color7;
        };
      }
      else null
    else null;

  # Generate build-time alacritty colors TOML for VM fallback
  # This is the initial color set before runtime colors are pushed via vsock
  # Uses host background if available, otherwise VM's own background
  effectiveBackground =
    if hostBackground != null
    then hostBackground
    else if vmTextColors != null
    then vmTextColors.background
    else null;

  buildTimeAlacrittyToml =
    if (vmColorsEnabled && vmTextColors != null && effectiveBackground != null)
    then ''
      # Build-time alacritty colors (fallback, overridden at runtime by write-alacritty-colors)
      [colors.primary]
      background = "${effectiveBackground}"
      foreground = "${vmTextColors.foreground}"

      [colors.normal]
      black = "${vmTextColors.normal.black}"
      red = "${vmTextColors.normal.red}"
      green = "${vmTextColors.normal.green}"
      yellow = "${vmTextColors.normal.yellow}"
      blue = "${vmTextColors.normal.blue}"
      magenta = "${vmTextColors.normal.magenta}"
      cyan = "${vmTextColors.normal.cyan}"
      white = "${vmTextColors.normal.white}"

      [colors.bright]
      black = "${vmTextColors.bright.black}"
      red = "${vmTextColors.bright.red}"
      green = "${vmTextColors.bright.green}"
      yellow = "${vmTextColors.bright.yellow}"
      blue = "${vmTextColors.bright.blue}"
      magenta = "${vmTextColors.bright.magenta}"
      cyan = "${vmTextColors.bright.cyan}"
      white = "${vmTextColors.bright.white}"
    ''
    else null;

  # Runtime global font-size helper: rewrites [font] size in writable alacritty.toml;
  # live_config_reload updates all windows, activation resets to the declared size.
  baseFontSize = config.home-manager.users.${username}.programs.alacritty.settings.font.size;
  fontSizeScript = pkgs.writeShellApplication {
    name = "alacritty-font-size";
    runtimeInputs = [pkgs.gawk pkgs.coreutils];
    text = ''
      file=''${ALACRITTY_FONT_FILE:-$HOME/.config/alacritty/alacritty.toml}
      [ -f "$file" ] || exit 0
      cur=$(awk '/^\[/ { f = ($0 == "[font]") } f && /^size *=/ { sub(/^size *= */, ""); print; exit }' "$file")
      case "''${1:-}" in
        up)    new=$(awk -v s="''${cur:-${toString baseFontSize}}" 'BEGIN { print s + 1 }') ;;
        down)  new=$(awk -v s="''${cur:-${toString baseFontSize}}" 'BEGIN { print (s > 5 ? s - 1 : 4) }') ;;
        reset) new=$(awk 'BEGIN { print ${toString baseFontSize} }') ;;
        *) echo "usage: alacritty-font-size up|down|reset" >&2; exit 1 ;;
      esac
      [ "$new" = "$cur" ] && exit 0
      tmp=$(mktemp "$file.XXXXXX")
      trap 'rm -f "$tmp"' EXIT
      awk -v n="$new" '
        /^\[/ { if (f && !done) { print "size = " n; done = 1 } f = ($0 == "[font]"); if (f) seen = 1 }
        f && /^size *=/ { if (!done) print "size = " n; done = 1; next }
        { print }
        END { if (!seen) printf "\n[font]\nsize = %s\n", n; else if (f && !done) print "size = " n }
      ' "$file" > "$tmp"
      chmod 644 "$tmp"
      mv "$tmp" "$file"
    '';
  };
in {
  config = lib.mkIf config.hydrix.graphical.enable {
    system.activationScripts.alacrittyFontReset = ''
      _file=${config.users.users.${username}.home}/.config/alacritty/alacritty.toml
      if [ -f "$_file" ]; then
        ${pkgs.util-linux}/bin/runuser -u ${username} -- \
          ${pkgs.coreutils}/bin/env ALACRITTY_FONT_FILE="$_file" ${fontSizeScript}/bin/alacritty-font-size reset || true
      fi
    '';

    # Bake build-time alacritty colors to /etc for VM import fallback
    # This ensures alacritty has correct colors even before init-wal-cache runs
    environment.etc."hydrix-alacritty-colors.toml" = lib.mkIf (buildTimeAlacrittyToml != null) {
      text = buildTimeAlacrittyToml;
    };

    home-manager.users.${username} = {
      lib,
      pkgs,
      ...
    } @ hmArgs: {
      programs.alacritty = {
        enable = lib.mkDefault true;

        settings = {
          font.size = lib.mkDefault fontSize;
          # Selection
          selection = {
            save_to_clipboard = alCfg.selection.saveToClipboard;
          };

          # Scrollback buffer, large by default so long tool output is not lost
          # (Alacritty caps history at 100000). Override like any other setting.
          scrolling.history = lib.mkDefault 100000;

          # Terminal output may not write the clipboard (OSC 52): text printed
          # from a VM reply or a remote shell must never reach it.
          terminal.osc52 = lib.mkDefault "Disabled";

          # General
          general = {
            live_config_reload = lib.mkDefault true;
            ipc_socket = lib.mkDefault true;
            # colors-runtime.toml is the sole color source for all alacritty instances.
            # Host: written by write-alacritty-colors on every walrgb run.
            # VMs: written by init-wal-cache or vsock handler (host bg + VM text colors).
            import = [
              "~/.config/alacritty/colors-runtime.toml"
            ];
          };

          # Environment
          env = {
            TERM = lib.mkDefault "xterm-256color";
          };

          # Cursor
          cursor = {
            thickness = alCfg.cursor.thickness;
            unfocused_hollow = alCfg.cursor.unfocusedHollow;
            blink_timeout = alCfg.cursor.blinkTimeout;
            blink_interval = alCfg.cursor.blinkInterval;
            style = {
              shape = alCfg.cursor.shape;
              blinking = alCfg.cursor.blinking;
            };
          };

          # Font configuration - handled by Stylix
          # Uncomment to override Stylix fonts:
          # font = {
          #   size = fontSize;
          #   builtin_box_drawing = false;
          #   offset = { x = 0; y = 0; };
          #   normal = { family = fontName; style = "Regular"; };
          #   bold = { family = fontName; style = "Bold"; };
          #   italic = { family = fontName; style = "Italic"; };
          #   bold_italic = { family = fontName; style = "Bold Italic"; };
          # };

          # Keyboard bindings
          keyboard.bindings =
            [
              {
                action = "Paste";
                key = "V";
                mods = "Control|Shift";
              }
              {
                action = "Copy";
                key = "C";
                mods = "Control|Shift";
              }
              {
                action = "PasteSelection";
                key = "Insert";
                mods = "Shift";
              }
              {
                action = "ResetFontSize";
                key = "Key0";
                mods = "Control";
              }
              {
                action = "IncreaseFontSize";
                key = "Equals";
                mods = "Control";
              }
              {
                action = "IncreaseFontSize";
                key = "Plus";
                mods = "Control";
              }
              {
                action = "DecreaseFontSize";
                key = "Minus";
                mods = "Control";
              }
            ]
            # In a VM, Ctrl+V reaching fish runs wl-paste, which has no data-control there
            # and maps a blank surface to take focus, one that VM rules keep from closing.
            # Alacritty pastes through its own focused window instead. Vi mode keeps its
            # Ctrl+V block selection.
            ++ lib.optional (!isHost && alCfg.vmCtrlVPaste)
            {
              action = "Paste";
              key = "V";
              mods = "Control";
              mode = "~Vi";
            };

          # Window
          # Alacritty handles its own opacity.
          # This keeps text 100% sharp while having transparent background.
          #
          # Opacity: overlayOverrides.alacritty, else ui.opacity.overlay
          #
          # resize_increments: Disabled for VMs to prevent display-capture edge artifacts.
          # When enabled, alacritty snaps content to character cell boundaries,
          # leaving small gaps at right/bottom edges that VM display forwarding captures as artifacts.
          window = let
            opacityCfg = config.hydrix.graphical.ui.opacity;
            effectiveOpacity = opacityCfg.overlayOverrides.alacritty or opacityCfg.overlay;
          in {
            opacity = lib.mkDefault effectiveOpacity;
            dynamic_padding = lib.mkDefault true;
            resize_increments = lib.mkDefault (!vmColorsEnabled); # Disable for VMs to fix display-capture artifacts
            class = {
              general = lib.mkDefault "Alacritty";
              instance = lib.mkDefault "Alacritty";
            };
            padding = {
              x = ui.padding;
              y = ui.padding + 2;
            };
          };

          # Selection colors - use CellForeground to keep original text colors visible
          # VM colors are NOT set here - they come from colors-runtime.toml import
          # (written at runtime by write-alacritty-colors, with /etc fallback for first boot)
          colors = {
            cursor = {
              text = lib.mkDefault "CellBackground";
              cursor = lib.mkDefault "CellForeground";
            };
            vi_mode_cursor = {
              text = lib.mkDefault "CellBackground";
              cursor = lib.mkDefault "CellForeground";
            };
            selection = {
              text = lib.mkDefault "CellForeground"; # Keep original text colors instead of inverting
            };
          };
        };
      };

      home.packages = [fontSizeScript];

      xdg.configFile."alacritty/alacritty.toml".enable = lib.mkForce false;

      home.activation.alacrittyConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/alacritty"
        mkdir -p "$_dir"
        [ -L "$_dir/alacritty.toml" ] && rm -f "$_dir/alacritty.toml"
        cat ${hmArgs.config.xdg.configFile."alacritty/alacritty.toml".source} > "$_dir/alacritty.toml"
      '';
    };
  };
}
