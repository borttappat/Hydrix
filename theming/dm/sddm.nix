# SDDM login manager with a theme mirroring the Hyprland lockscreen (hyprlock).
#
# Theme sources live in ./sddm (Main.qml, Glitch.qml, metadata.desktop);
# theme.conf is generated here from the same values hyprlock uses:
#   - text/font/blur/rounding     hydrix.graphical.lockscreen.*
#   - outline width               hydrix.graphical.ui.border
#   - colors                      colorscheme slots matching colors-lock.conf
#                                 (color0 bg, color7 fg, color4 accent, color1 wrong)
#   - clock, date, field bursts   hydrix.sddm.glitch (set by hydrix.glitch)
# The background defaults to the GRUB theme's image, so boot and login match.
# Session and power options sit under the field, hidden until Tab; they offer
# only hydrix.sddm.sessions.
#
# metadata.desktop must carry QtVersion=6: without it SDDM assumes a Qt5
# greeter, which this build does not ship, and silently falls back to its
# default theme.
#
# Enable with:  hydrix.sddm.enable = true
# Preview with: hydrix.sddm.preview = true, then run hydrix preview sddm
#               inside a graphical session (windowed test mode, Esc quits).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.sddm;
  gl = cfg.glitch;
  gfx = config.hydrix.graphical;
  lk = gfx.lockscreen;
  ui = gfx.ui;

  # The options' background opacity, as the bar's island pills.
  optionsOpacity = ui.opacity.overlayOverrides.bar or ui.opacity.overlay;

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
    scale=${toString cfg.scale}

    fieldWidth=${toString cfg.fieldWidth}
    fieldHeight=${toString cfg.fieldHeight}
    rounding=${toString lk.rounding}
    border=${toString ui.border}

    text=${q lk.text}
    wrongText=${q lk.wrongText}

    optionsOpacity=${toString optionsOpacity}
    optionsHint=${q cfg.optionsHint}
    sessions=${q (lib.concatStringsSep "," cfg.sessions)}

    glitchFrames=${toString gl.frames}
    glitchFrameMs=${toString gl.frameMs}
    lockIntervalMs=${toString gl.intervalMs}
    lockJitterMs=${toString gl.jitterMs}
    glitchFont=${q gl.font}
    glitchKerningEm=${toString gl.kerningEm}
    clockHeight=${toString gl.clockHeight}
    dateHeight=${toString gl.dateHeight}
    glitchText=${q gl.colors.text}
    glitchSplit=${q gl.colors.split}
    glitchSplit2=${q gl.colors.split2}
    glitchBlock=${q gl.colors.block}
    glitchBlock2=${q gl.colors.block2}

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
    cp ${./sddm/Glitch.qml} $dir/Glitch.qml
    cp ${./sddm/metadata.desktop} $dir/metadata.desktop
    cp ${themeConf} $dir/theme.conf
    ${lib.optionalString cfg.followWal ''
      # SDDM reads <ConfigFile>.user over theme.conf; theming/boot/runtime-colors.nix
      # writes the wal colors there while a wal scheme is active.
      ln -s /var/lib/hydrix-boot-theme/sddm/theme.conf.user $dir/theme.conf.user
    ''}
  '';

  # Runs the built theme in a window (Main.qml divides out the window's
  # pixel ratio itself, so sizes match the real greeter; QT_SCALE_FACTOR=1
  # prevents double-scaling on top of Hyprland's Wayland output scale).
  preview = pkgs.writeShellScriptBin "hydrix-sddm-preview" ''
    dir=$(${pkgs.coreutils}/bin/mktemp -d)
    trap 'rm -rf "$dir"' EXIT
    cp -r ${theme}/share/sddm/themes/hydrix/. "$dir"
    chmod -R u+w "$dir"
    echo "preview=true" >> "$dir/theme.conf"
    QT_SCALE_FACTOR=1 ${greeter} --test-mode --theme "$dir"
  '';

  hyprlandSession =
    pkgs.runCommand "hyprland-hydrix-session" {
      passthru.providedSessions = ["hyprland-hydrix"];
    } ''
      mkdir -p $out/share/wayland-sessions
      cat > $out/share/wayland-sessions/hyprland-hydrix.desktop << 'EOF'
      [Desktop Entry]
      Name=Hydrix
      Comment=Hyprland via hyprland-launch (supervised, logs to the journal)
      Exec=/run/current-system/sw/bin/hyprland-launch
      Type=Application
      DesktopNames=Hyprland
      EOF
    '';
  # Other display managers the config enables: with SDDM on they fail with an assertion that
  # says what to do, instead of NixOS's conflicting-definitions error or two greeters at boot.
  otherDms = builtins.filter (p: lib.attrByPath (lib.splitString "." p) false config) [
    "services.displayManager.gdm.enable"
    "services.displayManager.ly.enable"
    "services.displayManager.lemurs.enable"
    "services.displayManager.cosmic-greeter.enable"
    "services.xserver.displayManager.lightdm.enable"
    "services.greetd.enable"
  ];
in {
  options.hydrix.sddm = {
    enable =
      lib.mkEnableOption "Hydrix SDDM login manager"
      // {
        default = config.hydrix.hyprland.enable;
        defaultText = lib.literalExpression "config.hydrix.hyprland.enable";
      };

    preview = lib.mkEnableOption ''
      the hydrix preview sddm command, which opens the theme in a window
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
      default = 1.0;
      description = ''
        Size multiplier for the greeter widgets in physical pixels. Defaults to
        1.0 so every widget matches hyprlock 1:1 (hyprlock draws at the output's
        native physical resolution, and the Weston kiosk greeter runs unscaled).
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
      default = true;
      description = ''
        Recolor the greeter from the runtime wal colors while a wal scheme is
        active (hydrix colors set, apply), back to the declared colors on
        hydrix colors restore, without a rebuild (theming/boot/runtime-colors.nix).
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

    sessions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["hyprland-hydrix.desktop"];
      example = ["hyprland-hydrix.desktop" "hyprland.desktop"];
      description = ''
        Session files the options menu offers, in the display manager's
        order. Others stay installed but are not offered (the Hyprland package
        brings its own hyprland.desktop and hyprland-uwsm.desktop, which skip
        hyprland-launch). Empty: every session.
      '';
    };

    optionsHint = lib.mkOption {
      type = lib.types.str;
      default = "PRESS TAB FOR OPTIONS";
      description = "Shown under the password field while the options are hidden.";
    };

    # The lockscreen's glitch stack (theming/glitch sets these from
    # hydrix.glitch); frames = 0 keeps the same layout, drawn still.
    glitch = {
      frames = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 0;
        description = "Frames per burst of the clock, date, field, hint and options; 0: no bursts.";
      };
      frameMs = lib.mkOption {
        type = lib.types.ints.positive;
        default = 40;
        description = "How long each burst frame shows.";
      };
      intervalMs = lib.mkOption {
        type = lib.types.ints.positive;
        default = 3000;
        description = "Time between bursts of the clock, date and field, like the lockscreen's.";
      };
      jitterMs = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 1000;
        description = "Randomness of intervalMs: each gap is intervalMs +- jitterMs.";
      };
      font = lib.mkOption {
        type = lib.types.str;
        default = lk.font;
        defaultText = lib.literalExpression "config.hydrix.graphical.lockscreen.font";
        description = "Font family of the clock and date, drawn bold.";
      };
      kerningEm = lib.mkOption {
        type = lib.types.float;
        default = 0.0;
        description = "Extra space between clock and date letters, in em.";
      };
      clockHeight = lib.mkOption {
        type = lib.types.ints.positive;
        default = builtins.floor (lk.clockSize * cfg.scale);
        defaultText = lib.literalExpression "lockscreen.clockSize * scale";
        description = "Clock text height (ascent + descent), physical px.";
      };
      dateHeight = lib.mkOption {
        type = lib.types.ints.positive;
        default = builtins.floor (gl.clockHeight / 3);
        defaultText = lib.literalExpression "clockHeight / 3";
        description = "Date text height, physical px.";
      };
      # text, ghosts each side, corrupted blocks
      colors = lib.genAttrs ["text" "split" "split2" "block" "block2"] (n:
        lib.mkOption {
          type = lib.types.str;
          default =
            if n == "split2"
            then cfg.colors.wrong
            else cfg.colors.accent;
          defaultText = lib.literalExpression (
            if n == "split2"
            then "hydrix.sddm.colors.wrong"
            else "hydrix.sddm.colors.accent"
          );
        });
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
      hydrix.cli.previews.sddm = {
        run = "${preview}/bin/hydrix-sddm-preview";
        description = "the SDDM login theme in a window";
      };
    })

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = otherDms == [];
          message = "hydrix.sddm is the login manager, so ${lib.concatStringsSep " and " otherDms} must stay off; or set hydrix.sddm.enable = false to use another one.";
        }
      ];

      services.getty.autologinUser = lib.mkForce null;

      services.displayManager.sddm = {
        enable = true;
        package = lib.mkDefault cfg.package;
        wayland.enable = true;
        theme = "hydrix";
        # The theme's own store path, not /run/current-system/sw: Qt caches
        # compiled QML by path and mtime, every store file has the same mtime,
        # so behind a stable path the greeter kept running a stale Main.qml.
        # nixpkgs' qtdeclarative never caches /nix/store paths.
        settings.Theme.ThemeDir = "${theme}/share/sddm/themes";
      };
      services.displayManager.sessionPackages = [hyprlandSession];
      services.displayManager.defaultSession = "hyprland-hydrix";

      environment.systemPackages = [theme];
    })
  ];
}
