# hydrix.glitch: the glitch look (theming/glitch/default.nix).
#
# One switch for all of it. With enable = false nothing of it is built or
# installed: Plymouth, SDDM and hyprlock stay plain, the launcher is wofi and
# notifications are swaync. Each surface has its own enable, defaulting to the
# master switch, to leave single ones out.
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.glitch;
  surface = name:
    lib.mkOption {
      type = lib.types.bool;
      default = cfg.enable;
      defaultText = lib.literalExpression "config.hydrix.glitch.enable";
      description = "The glitch on ${name}.";
    };
  ms = default: description:
    lib.mkOption {
      type = lib.types.ints.unsigned;
      inherit default description;
    };
in {
  options.hydrix.glitch = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        The glitch look: the boot splash, login and lock titles burst like a
        corrupted signal, workspace switches and notifications show as a
        glitching title where the splash's sits, and the menu glitches in and
        out. Off: none of it is in the system (wofi and swaync instead).
      '';
    };

    # One burst, shared by every surface.
    frames = lib.mkOption {
      type = lib.types.ints.between 1 30;
      default = 6;
      description = "Frames in one glitch burst.";
    };
    frameMs = lib.mkOption {
      type = lib.types.ints.between 20 1000;
      default = 40;
      description = "How long each burst frame shows (the splash rounds to its 20 ms ticks).";
    };
    gap = {
      minMs = ms 500 "Shortest pause between the repeating bursts of a title (splash, login, lock).";
      maxMs = ms 2000 "Longest pause between the repeating bursts of a title.";
    };

    splash.enable = surface "the Plymouth boot splash title";
    login.enable = surface "the SDDM login title (\"LOGIN\")";
    lock.enable = surface "the hyprlock title (\"LOCKED\", the frames its layout plays) and the patched hyprlock";

    indicator = {
      enable = surface "workspace switches: the workspace name shows where the splash title sits, and `hydrix-glitch-say` shows any text the same way";
      showMs = ms 1000 "How long a workspace name stays clean after its burst.";
      fadeMs = ms 200 "How long it takes to fade out.";
      glitchOut = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Glitch out while fading: the burst backwards, the strongest frame as it vanishes (workspace names, messages and notifications alike). The fade then lasts at least one burst.";
      };
      debounceMs = ms 200 "Quick workspace switches play once, this long after the last.";
      startupText = lib.mkOption {
        type = lib.types.str;
        default = "HYDRIX INIT COMPLETE";
        description = "Shown once per login. Empty: nothing.";
      };
    };

    notifications = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = cfg.indicator.enable;
        defaultText = lib.literalExpression "config.hydrix.glitch.indicator.enable";
        description = ''
          The indicator is the notification daemon in place of swaync: host notifications
          show bottom right, VM ones top right, all are kept in a history until reboot
          (`hydrix-notify`). Off with the indicator on: swaync stays and hands each summary
          to the indicator.
        '';
      };
      showMs = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 2 * cfg.indicator.showMs;
        defaultText = lib.literalExpression "2 * config.hydrix.glitch.indicator.showMs";
        description = "How long a notification stays clean after its burst.";
      };
      scale = lib.mkOption {
        type = lib.types.numbers.between 0.2 2.0;
        default = 1.0;
        description = "Notification text size, relative to workspace names (`hydrix-notify size` changes it until reboot).";
      };
    };

    windows = {
      open = lib.mkOption {
        type = lib.types.bool;
        default = cfg.indicator.enable;
        defaultText = lib.literalExpression "config.hydrix.glitch.indicator.enable";
        description = "New windows glitch as they open, drawn by the indicator's service (`openStyle`: their border or the whole window).";
      };
      openStyle = lib.mkOption {
        type = lib.types.enum ["border" "window"];
        default = "border";
        description = ''
          `border`: the window's border ring (its own size, rounding and gradient) glitches as the
          window opens with the session's animation; only the glitch is drawn, nothing of the
          window. `window`: the whole window glitches in from a capture of its first frame, the
          way the launcher does, while the framework's Hyprland config keeps the window nearly
          transparent under it (fadeIn, windowsIn).
        '';
      };
      focus = lib.mkOption {
        type = lib.types.bool;
        default = cfg.indicator.enable;
        defaultText = lib.literalExpression "config.hydrix.glitch.indicator.enable";
        description = "A window glitches when it takes focus, over itself: only the glitch is drawn, the window stays as it is. Not when a workspace switch brings the focus.";
      };
      fill = lib.mkOption {
        type = lib.types.bool;
        default = cfg.indicator.enable;
        defaultText = lib.literalExpression "config.hydrix.glitch.indicator.enable";
        description = "Tiled windows that take over a closed window's space glitch their border once they get there, and get there in `moveMs`.";
      };
      strength = lib.mkOption {
        type = lib.types.numbers.between 0.0 1.0;
        default = 0.5;
        description = "Opening burst strength, as a share of the titles'.";
      };
      focusStrength = lib.mkOption {
        type = lib.types.numbers.between 0.0 1.0;
        default = 0.25;
        description = "Focus burst strength, as a share of the titles'.";
      };
      focusFrames = lib.mkOption {
        type = lib.types.ints.between 1 30;
        default = 3;
        description = "Frames in a focus burst, each shown `frameMs`.";
      };
      fillStrength = lib.mkOption {
        type = lib.types.numbers.between 0.0 1.0;
        default = 0.4;
        description = "Fill burst strength, as a share of the titles'.";
      };
      moveMs = lib.mkOption {
        type = lib.types.ints.between 0 2000;
        default = 150;
        description = "With `fill`: Hyprland's window move animation (windowsMove), set at runtime by the indicator's service. 0: as the Hyprland config has it.";
      };
    };

    launcher = {
      enable = surface "the menu: hydrix-launcher replaces wofi behind hydrix-menu";
      openFrames = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = cfg.frames;
        defaultText = lib.literalExpression "config.hydrix.glitch.frames";
        description = "Frames it glitches in with.";
      };
      closeFrames = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 5;
        description = "Frames it glitches out with, while it fades. 0: closes at once.";
      };
      strength = lib.mkOption {
        type = lib.types.numbers.between 0.0 1.0;
        default = 0.5;
        description = "Burst strength, as a share of the titles'.";
      };
    };

    localSettings = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Write a commented ~/.config/hydrix/glitch.conf when there is none, listing what
        it can change at runtime (launcher and window strengths and frames, the move
        time). The file is the user's: it is never overwritten, and its values win over
        these options without a rebuild.
      '';
    };

    # For a user's own layouts (lockscreen, bar) to read.
    tools = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = {};
      internal = true;
      description = ''
        Set by theming/glitch while enabled (not for user configs to set): `frames` (command rendering a text's
        glitch frames: `<frames> --height PX PREFIX TEXT`), `framesRaw` (argv glitching
        drawn pixels), `hyprlockPatch` (lets hyprlock image widgets play frames),
        `titleSize`, `refHeight`, `rightRatio` and `bottomRatio` (the splash title's
        size and place), `lockTitle` (the LOCKED frames' path stem).
      '';
    };
  };
}
