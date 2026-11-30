# SDDM login manager with a theme mirroring the Hyprland lockscreen (hyprlock).
#
# Theme sources live in ./sddm (Main.qml, metadata.desktop); theme.conf is
# generated here from the same values hyprlock uses:
#   - text/font/clock size/blur   hydrix.graphical.lockscreen.*
#   - outline width               hydrix.graphical.scaling.computed.border
#   - rounding                    hydrix.graphical.ui.cornerRadius (x2, min 2)
#   - colors                      colorscheme slots matching colors-lock.conf
#                                 (color0 bg, color7 fg, color4 accent, color1 wrong)
# The background defaults to the GRUB theme's image, so boot and login match.
# The session and power pills at the bottom use the waybar island-pill
# values (bar font, gaps, pill radius/padding/opacity, shared shadow).
#
# metadata.desktop must carry QtVersion=6: without it SDDM assumes a Qt5
# greeter, which this build does not ship, and silently falls back to its
# default theme.
#
# Enable with:  hydrix.sddm.enable = true   (mutually exclusive with greetd)
# Preview with: hydrix.sddm.preview = true, then run hydrix-sddm-preview
#               inside a graphical session (windowed test mode, Esc quits).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.sddm;
  gfx = config.hydrix.graphical;
  lk = gfx.lockscreen;
  sc = gfx.scaling.computed;
  ui = gfx.ui;

  # Same derivation as the waybar module's island pills.
  pill = let
    fontSize = lib.max 11 (builtins.floor (gfx.font.size * (gfx.font.relations.waybar or 1.0)));
    padBottom = builtins.ceil (ui.gaps * 0.3);
  in {
    font = gfx.font.family;
    inherit fontSize padBottom;
    padTop = padBottom + 1;
    height = builtins.ceil (fontSize * 1.5) + 2 * padBottom + 1;
    radius =
      if ui.pillRadius != null
      then ui.pillRadius
      else builtins.floor (ui.cornerRadius * ui.pillRadiusScale);
    opacity = ui.opacity.overlayOverrides.waybar or ui.opacity.overlay;
    shadow = sc.shadow {
      blur = 4;
      alpha = 0.5;
    };
    shadowAlpha = lib.min 1.0 (0.5 * ui.shadow.strength);
  };

  scheme = (import ../lib.nix {inherit lib pkgs;}).resolveScheme config;

  greeter = "${cfg.package}/bin/sddm-greeter-qt6";

  # QSettings splits unquoted values on commas ("Papers, please" -> list).
  q = s: ''"${lib.escape ["\\" "\""] (toString s)}"'';

  themeConf = pkgs.writeText "theme.conf" ''
    [General]
    background=${q (
      if cfg.background == null
      then ""
      else "${cfg.background}"
    )}
    blur=${lib.boolToString lk.blur}
    dim=0.5
    vibrancy=0.2

    bg=${q cfg.colors.bg}
    fg=${q cfg.colors.fg}
    accent=${q cfg.colors.accent}
    wrong=${q cfg.colors.wrong}

    font=${q lk.font}
    clockSize=${toString lk.clockSize}
    scale=${toString cfg.scale}

    fieldWidth=${toString cfg.fieldWidth}
    fieldHeight=${toString cfg.fieldHeight}
    rounding=${toString (
      if (ui.cornerRadius or 0) > 0
      then ui.cornerRadius * 2
      else 2
    )}
    border=${toString (sc.border or 2)}

    text=${q lk.text}
    wrongText=${q lk.wrongText}

    gaps=${toString ui.gaps}
    pillFont=${q pill.font}
    pillFontSize=${toString pill.fontSize}
    pillHeight=${toString pill.height}
    pillRadius=${toString pill.radius}
    pillOpacity=${toString pill.opacity}
    pillShadow=${toString pill.shadow.room}
    pillShadowAlpha=${toString pill.shadowAlpha}

    titleImage=${q (
      if cfg.title.image == null
      then ""
      else cfg.title.image
    )}
    titleFrames=${toString cfg.title.frames}
    titleFrameMs=${toString cfg.title.frameMs}
    titleGapMin=${toString cfg.title.gapMinMs}
    titleGapMax=${toString cfg.title.gapMaxMs}
    titleHeight=${toString cfg.title.height}
    titleRight=${toString cfg.title.right}
    titleBottom=${toString cfg.title.bottom}
  '';

  theme = pkgs.runCommand "hydrix-sddm-theme" {} ''
    dir=$out/share/sddm/themes/hydrix
    mkdir -p $dir
    cp ${./sddm/Main.qml} $dir/Main.qml
    cp ${./sddm/metadata.desktop} $dir/metadata.desktop
    cp ${themeConf} $dir/theme.conf
    ${lib.optionalString cfg.followWal ''
      # SDDM reads <ConfigFile>.user over theme.conf; theming/boot/runtime-colors.nix
      # writes the wal colors there while a wal scheme is active.
      ln -s /var/lib/hydrix-boot-theme/sddm/theme.conf.user $dir/theme.conf.user
    ''}
  '';

  # Runs the built theme in a window (Main.qml divides out the window's
  # pixel ratio itself, so sizes match the real greeter).
  preview = pkgs.writeShellScriptBin "hydrix-sddm-preview" ''
    dir=$(${pkgs.coreutils}/bin/mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    cp -r ${theme}/share/sddm/themes/hydrix/. "$dir"
    chmod -R u+w "$dir"
    echo "preview=true" >> "$dir/theme.conf"
    ${greeter} --test-mode --theme "$dir"
  '';

  hyprlandSession =
    pkgs.runCommand "hyprland-hydrix-session" {
      passthru.providedSessions = ["hyprland-hydrix"];
    } ''
      mkdir -p $out/share/wayland-sessions
      cat > $out/share/wayland-sessions/hyprland-hydrix.desktop << 'EOF'
      [Desktop Entry]
      Name=Hyprland
      Comment=Hyprland via hyprland-launch (supervised, logs to the journal)
      Exec=/run/current-system/sw/bin/hyprland-launch
      Type=Application
      DesktopNames=Hyprland
      EOF
    '';
in {
  options.hydrix.sddm = {
    enable = lib.mkEnableOption "Hydrix SDDM login manager (replaces greetd)";

    preview = lib.mkEnableOption ''
      the hydrix-sddm-preview command, which opens the theme in a window
      without switching display manager'';

    package = lib.mkPackageOption pkgs ["kdePackages" "sddm"] {};

    background = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = config.hydrix.grub.theme.background;
      defaultText = lib.literalExpression "config.hydrix.grub.theme.background";
      description = "Login background image, blurred and dimmed like hyprlock. null = solid bg color.";
    };

    scale = lib.mkOption {
      type = lib.types.either lib.types.int lib.types.float;
      default = let
        s = gfx.scaling.hyprInternalScale;
      in
        if s == null
        then 1.0
        else s;
      defaultText = lib.literalExpression "config.hydrix.graphical.scaling.hyprInternalScale (or 1.0)";
      description = ''
        Physical pixels per logical pixel, the output scale Hyprland runs at,
        so the greeter matches hyprlock and waybar; the greeter itself
        (Weston kiosk) runs unscaled.
      '';
    };

    fieldWidth = lib.mkOption {
      type = lib.types.int;
      default = 300;
      description = "Input field width, mirrors hyprlock's input-field size.";
    };

    fieldHeight = lib.mkOption {
      type = lib.types.int;
      default = 55;
      description = "Input field height, mirrors hyprlock's input-field size.";
    };

    followWal = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Recolor the greeter from the runtime wal colors while a wal scheme is
        active (walrgb, apply-colorscheme), back to the declared colors on
        restore-colorscheme, without a rebuild (theming/boot/runtime-colors.nix).
        Colors pinned explicitly in hydrix.sddm.colors stay pinned.
      '';
    };

    title = {
      image = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Image shown in the bottom-right corner, like the Plymouth splash's
          title. null: none. With frames > 0, <stem>-glitch-1.png ... -N.png
          next to it (the image padded left and right by the same amount) play
          in its place every gapMinMs to gapMaxMs. A theme.conf.user may point
          titleImage elsewhere at runtime (a recolored copy).
        '';
      };
      frames = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = "Glitch frames next to the title image; 0 shows it still.";
      };
      frameMs = lib.mkOption {
        type = lib.types.ints.positive;
        default = 40;
        description = "How long each glitch frame shows.";
      };
      gapMinMs = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 500;
        description = "Shortest pause between glitch bursts.";
      };
      gapMaxMs = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 2000;
        description = "Longest pause between glitch bursts.";
      };
      height = lib.mkOption {
        type = lib.types.float;
        default = 0.1;
        description = "Title height, as a share of the screen height.";
      };
      right = lib.mkOption {
        type = lib.types.float;
        default = 0.03;
        description = "Gap right of the title, as a share of the screen height.";
      };
      bottom = lib.mkOption {
        type = lib.types.float;
        default = 0.03;
        description = "Gap below the title, as a share of the screen height.";
      };
    };

    # Defaults resolve from the active hydrix.colorscheme (theming/lib.nix),
    # using the same pywal slots hyprlock reads from colors-lock.conf.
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
        default = "#${scheme.base0D}";
      };
      wrong = lib.mkOption {
        type = lib.types.str;
        default = "#${scheme.base08}";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.preview {
      environment.systemPackages = [preview];
    })

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = !config.hydrix.greetd.enable;
          message = "hydrix.sddm and hydrix.greetd are both enabled; pick one login manager.";
        }
      ];

      services.getty.autologinUser = lib.mkForce null;

      services.displayManager.sddm = {
        enable = true;
        package = cfg.package;
        wayland.enable = true;
        theme = "hydrix";
      };
      services.displayManager.sessionPackages = [hyprlandSession];
      services.displayManager.defaultSession = "hyprland-hydrix";

      environment.systemPackages = [theme];
    })
  ];
}
