# Custom Hydrix GRUB bootloader theme.
#
# Dark background with green accent menu, the boot font (converted to PF2),
# and "HYDRIX" branding label.
#
# Enable with: hydrix.grub.theme.enable = true
#
{ config, lib, pkgs, ... }:

let
  cfg = config.hydrix.grub.theme;

  # The boot font (boot-font.nix): Regular and Bold copies named fontName, so the
  # pf2 files grub-mkfont makes are "<fontName> Regular|Bold <size>", the names
  # theme.txt asks for.
  fontRegular = cfg.resolvedFont.regular;
  fontBold    = cfg.resolvedFont.bold;

  # Resolve the active colorscheme at build time (theming/lib.nix), so colors
  # below follow hydrix.colorscheme instead of a fixed hex default.
  scheme = (import ../lib.nix { inherit lib pkgs; }).resolveScheme config;

  menuSize  = cfg.fontSize;
  titleSize = builtins.floor (cfg.fontSize * 1.6);
  hintSize  = builtins.floor (cfg.fontSize * 0.75);

  # Selection box: 4px accent border, corners of radius cfg.rounding. Every
  # piece is cut from one (2s+1)px square so corners and edges line up; s
  # grows past the border when the radius does, keeping the inner arc.
  selBorder = 4;
  selRadius = cfg.rounding;
  selPiece  = lib.max selBorder selRadius;
  selFull   = 2 * selPiece + 1;
  selInner  = lib.max 0 (selRadius - selBorder);
  # roundrectangle with a zero radius draws nothing.
  rrect = x0: x1: r:
    if r == 0
    then "rectangle ${toString x0},${toString x0} ${toString x1},${toString x1}"
    else "roundrectangle ${toString x0},${toString x0} ${toString x1},${toString x1} ${toString r},${toString r}";
  selCrops = let
    p = toString selPiece;
    f = toString (selPiece + 1);
  in {
    nw = "${p}x${p}+0+0";    n = "1x${p}+${p}+0";    ne = "${p}x${p}+${f}+0";
    w  = "${p}x1+0+${p}";                            e  = "${p}x1+${f}+${p}";
    sw = "${p}x${p}+0+${f}"; s = "1x${p}+${p}+${f}"; se = "${p}x${p}+${f}+${f}";
  };

  # Renders the colored parts of the theme (images, theme.txt) into $1, with
  # colors from the environment. Shared by the build below and by the runtime
  # wal override (runtime-colors.nix), so both always produce the same layout.
  renderGrub = pkgs.writeShellScript "hydrix-grub-render" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.imagemagick pkgs.coreutils ]}
    dir=$1
    mkdir -p "$dir"

    # ── Background ─────────────────────────────────────────────────────
    ${if cfg.background != null then ''
      magick "${cfg.background}" -resize 1920x1200^ -gravity center -extent 1920x1200 PNG24:"$dir/background.png"
    '' else ''
      magick -size 1920x1200 "xc:$BG" PNG24:"$dir/background.png"
    ''}

    # ── Selection highlight ────────────────────────────────────────────
    # Center opaque; border pieces 8-bit RGBA (GRUB reads no palette PNGs)
    # so the rounded corners blend over the background.
    magick -size 64x64 "xc:$BG" \
      -fill "$ACCENT" -draw "color 0,0 reset" \
      -evaluate multiply 0.3 \
      PNG24:"$dir/select_c.png"
    center=$(magick "$dir/select_c.png" -format '#%[hex:p{0,0}]' info:)
    magick -size ${toString selFull}x${toString selFull} xc:none \
      -fill "$ACCENT" -draw "${rrect 0 (selFull - 1) selRadius}" \
      -fill "$center" -draw "${rrect selBorder (selFull - 1 - selBorder) selInner}" \
      -depth 8 PNG32:"$dir/select_full.png"
    ${lib.concatStrings (lib.mapAttrsToList (piece: geo: ''
      magick "$dir/select_full.png" -crop ${geo} +repage -depth 8 PNG32:"$dir/select_${piece}.png"
    '') selCrops)}
    rm "$dir/select_full.png"

    # ── Terminal box (styles GRUB terminal/console between menus) ──────
    # Must be large enough to tile properly across the full screen
    for piece in c n s w e nw ne sw se; do
      magick -size 32x32 "xc:$BG" PNG24:"$dir/terminal_box_$piece.png"
    done

    # ── theme.txt ──────────────────────────────────────────────────────
    cat > "$dir/theme.txt" << THEME
title-text: ""
desktop-image: "background.png"
desktop-color: "$BG"
terminal-font: "${cfg.fontName} Regular ${toString menuSize}"
terminal-left: "0"
terminal-top: "0"
terminal-width: "100%"
terminal-height: "100%"
terminal-border: "0"
terminal-box: "terminal_box_*.png"

+ boot_menu {
  left = 31%
  top = 30%
  width = 38%
  height = 45%
  item_font = "${cfg.fontName} Regular ${toString menuSize}"
  item_color = "$FG"
  selected_item_font = "${cfg.fontName} Bold ${toString menuSize}"
  selected_item_color = "$ACCENT_BRIGHT"
  item_height = ${toString (builtins.floor (menuSize * 2.2))}
  item_padding = ${toString (builtins.floor (menuSize * 0.5))}
  item_spacing = ${toString (builtins.floor (menuSize * 0.5))}
  selected_item_pixmap_style = "select_*.png"
  scrollbar = false
}

+ label {
  left = 0
  top = 85%
  width = 100%
  text = "HYDRIX"
  font = "${cfg.fontName} Bold ${toString titleSize}"
  color = "$ACCENT"
  align = "center"
}

+ label {
  left = 0
  top = 90%
  width = 100%
  text = "Use arrow keys to select, Enter to boot"
  font = "${cfg.fontName} Regular ${toString hintSize}"
  color = "$MUTED"
  align = "center"
}
THEME
  '';

  hydrixGrubTheme = pkgs.runCommand "hydrix-grub-theme" {
    nativeBuildInputs = [ pkgs.grub2 ];
    BG = cfg.colors.bg;
    FG = cfg.colors.fg;
    ACCENT = cfg.colors.accent;
    ACCENT_BRIGHT = cfg.colors.accentBright;
    MUTED = cfg.colors.muted;
  } ''
    dir=$out/grub/themes/hydrix
    mkdir -p $dir

    # ── Fonts (TTF → PF2) ─────────────────────────────────────────────
    # Loaded once from /theme by grub.cfg, so the runtime override reuses them.
    grub-mkfont --output=$dir/boot_regular_${toString menuSize}.pf2  --size=${toString menuSize}  ${fontRegular}
    grub-mkfont --output=$dir/boot_bold_${toString menuSize}.pf2     --size=${toString menuSize}  ${fontBold}
    grub-mkfont --output=$dir/boot_bold_${toString titleSize}.pf2    --size=${toString titleSize} ${fontBold}
    grub-mkfont --output=$dir/boot_regular_${toString hintSize}.pf2  --size=${toString hintSize}  ${fontRegular}

    ${renderGrub} $dir
  '';

  # Fullscreen GTK window for the screenshot; any key or click closes it.
  previewView = pkgs.stdenvNoCC.mkDerivation {
    name = "hydrix-grub-preview-view";
    dontUnpack = true;
    nativeBuildInputs = [ pkgs.wrapGAppsHook4 pkgs.gobject-introspection ];
    buildInputs = [ pkgs.gtk4 ];
    installPhase = let
      python = pkgs.python3.withPackages (p: [ p.pygobject3 ]);
    in ''
      mkdir -p $out/bin
      { echo "#!${python}/bin/python3"; cat ${./grub-preview-view.py}; } > $out/bin/hydrix-grub-preview-view
      chmod +x $out/bin/hydrix-grub-preview-view
    '';
  };

  # Boots a copy of the installed /boot (grub.cfg, theme, wal override) in a throwaway
  # QEMU with UEFI firmware and saves a screenshot of the menu (grub-preview.sh).
  previewScript = pkgs.writeShellApplication {
    name = "hydrix-grub-preview";
    runtimeInputs = with pkgs; [qemu_kvm grub2_efi dosfstools mtools util-linux socat imagemagick gnutar gnused gnugrep coreutils previewView];
    text = ''
      OVMF=${pkgs.OVMF.fd}/FV/OVMF.fd
      GRUB_EFI=${pkgs.grub2_efi}
      MODE=${lib.escapeShellArg config.boot.loader.grub.gfxmodeEfi}
      ${builtins.readFile ./grub-preview.sh}
    '';
  };

in {
  options.hydrix.grub.theme = {
    enable = lib.mkEnableOption "Hydrix-themed GRUB bootloader" // {
      default = config.hydrix.isHost;
      defaultText = lib.literalExpression "config.hydrix.isHost";
    };

    fontSize = lib.mkOption {
      type    = lib.types.int;
      default = let
        scale = config.hydrix.graphical.scaling.hyprInternalScale or null;
      in
        builtins.floor ((config.hydrix.graphical.font.size or 11) * 4.0 / 3
          * (if scale == null then 1.0 else scale) + 0.5);
      defaultText = lib.literalExpression "font.size * 4/3 * scaling.hyprInternalScale, rounded";
      description = ''
        Base menu font size in px (title = 1.6x, hints = 0.75x). The default is the
        terminal's text size on the internal panel; set it per machine when GRUB's
        resolution (gfxmodeEfi) differs from the desktop's.
      '';
    };

    rounding = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = let
        scale = config.hydrix.graphical.scaling.hyprInternalScale;
      in
        builtins.floor (config.hydrix.graphical.ui.panelRadius
          * (if scale == null then 1.0 else scale)
          + 0.5);
      defaultText = lib.literalExpression "ui.panelRadius * scaling.hyprInternalScale, rounded";
      description = ''
        Corner radius of the selected menu entry, matching the dashboard panels and
        hyprlock by default. GRUB draws at the native resolution, so this is
        in physical px. 0 = square corners.
      '';
    };

    background = lib.mkOption {
      type    = lib.types.nullOr lib.types.path;
      default = null;
      description = "Wallpaper path for GRUB background. null = solid colors.bg.";
    };

    fontPackage = lib.mkOption {
      type = lib.types.package;
      default = let pkg = config.hydrix.graphical.font.package or null; in
        if pkg != null then pkg else pkgs.iosevka-normal;
      defaultText = lib.literalExpression "hydrix.graphical.font.package, or pkgs.iosevka-normal when that is null";
      description = ''
        Package the boot font comes from. With fontFileNames null, fc-scan finds
        fontName's Regular and Bold faces anywhere under share/fonts in it.
      '';
    };

    fontName = lib.mkOption {
      type = lib.types.str;
      default =
        if (config.hydrix.graphical.font.package or null) != null
        then config.hydrix.graphical.font.family
        else "Iosevka";
      defaultText = lib.literalExpression "hydrix.graphical.font.family, or \"Iosevka\" when font.package is null";
      description = ''
        Family of the boot font, as embedded in fontPackage's files (fc-scan
        --format '%{family}\n' <file>). The boot copies are renamed to it, which
        is the name theme.txt and Plymouth use.
      '';
    };

    fontFileNames = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options = {
          regular = lib.mkOption { type = lib.types.str; default = "Iosevka-Regular.ttf"; };
          bold    = lib.mkOption { type = lib.types.str; default = "Iosevka-Bold.ttf"; };
        };
      });
      default = null;
      example = { regular = "CozetteVector.ttf"; bold = "CozetteVectorBold.ttf"; };
      description = ''
        null: fc-scan picks fontName's Regular and Bold faces in fontPackage (a
        bold face of the family, else a family "<fontName> Bold" or
        "<fontName>Bold", else Regular again), and Iosevka when the package has
        no scalable face of fontName. Set both to choose the files by hand:
        paths relative to fontPackage/share/fonts/truetype ("../opentype/X.otf"
        for other folders). /etc/hydrix/boot-font/grub.txt shows what was used.
      '';
    };

    resolvedFont = lib.mkOption {
      type = lib.types.attrs;
      internal = true;
      readOnly = true;
      default = import ./boot-font.nix { inherit lib pkgs; } {
        package = cfg.fontPackage;
        family = cfg.fontName;
        fileNames = cfg.fontFileNames;
      };
      description = "The boot font files (regular, bold, report), from boot-font.nix.";
    };

    preview = lib.mkEnableOption ''
      the hydrix preview grub command, which boots a copy of the installed /boot
      (grub.cfg, theme, wal colors, fonts) in QEMU and saves a screenshot of the menu
      at gfxmodeEfi'';

    followWal = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Recolor GRUB from the runtime wal colors while a wal scheme is active
        (hydrix colors set, apply), back to the declared colors on
        hydrix colors restore. Applied without a rebuild through an override
        theme on the ESP (theming/boot/runtime-colors.nix). Colors pinned
        explicitly in hydrix.grub.theme.colors stay pinned.
      '';
    };

    renderer = lib.mkOption {
      type = lib.types.package;
      internal = true;
      readOnly = true;
      default = renderGrub;
    };

    # Defaults resolve from the active hydrix.colorscheme (theming/lib.nix) —
    # override any of these to pin a specific color regardless of colorscheme.
    colors = {
      bg = lib.mkOption {
        type = lib.types.str;
        default = "#${scheme.base00}";
      };
      fg = lib.mkOption {
        type = lib.types.str;
        default = "#${scheme.base05}";
      };
      accent = lib.mkOption {
        type = lib.types.str;
        default = "#${scheme.base08}";
      };
      accentBright = lib.mkOption {
        type = lib.types.str;
        default = "#${scheme.base0B}";
      };
      muted = lib.mkOption {
        type = lib.types.str;
        default = "#${scheme.base03}";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Solid black, pinned (above the option default's priority) so followWal leaves it black;
    # a config's mkDefault or plain value still wins.
    hydrix.grub.theme.colors.bg = lib.mkOverride 1200 "#000000";

    boot.loader.grub.theme = "${hydrixGrubTheme}/grub/themes/hydrix";

    environment.etc."hydrix/boot-font/grub.txt".source = cfg.resolvedFont.report;
    hydrix.cli.previews.grub = lib.mkIf cfg.preview {
      run = "${previewScript}/bin/hydrix-grub-preview";
      description = "the installed GRUB menu, booted in QEMU";
    };

    # Style the GRUB terminal/console text (submenus, countdown, editor).
    # terminal-box handles the background; these control text color.
    # GRUB color format: foreground/background (named colors only).
    # "black" = #000000 (close enough to our #050505 bg).
    boot.loader.grub.extraConfig = ''
      set color_normal=dark-gray/black
      set color_highlight=green/black
      set menu_color_normal=dark-gray/black
      set menu_color_highlight=green/black
    '';

    # Disable NixOS default splash (grey square with NixOS logo)
    boot.loader.grub.splashImage = null;
    boot.loader.grub.backgroundColor = "#050505";

    # Keep GRUB framebuffer resolution for Plymouth (prevents letterboxing)
    boot.loader.grub.gfxpayloadEfi = "keep";
  };
}
