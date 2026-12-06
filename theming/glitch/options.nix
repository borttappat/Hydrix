# hydrix.glitch: the glitch look (theming/glitch/default.nix).
#
# One switch for all of it. With enable = false nothing of it is built or
# installed: Plymouth, SDDM and hyprlock stay plain, the launcher is wofi and
# notifications are swaync. Each surface has its own enable, defaulting to the
# master switch, to leave single ones out. bursts = false keeps every surface
# and only drops the glitch itself; `hydrix-glitch on|off` flips it at runtime.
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

    bursts = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        The glitch bursts themselves. false keeps every surface, its timing and its
        fades (workspace names, notifications, the menu, the lock and login titles,
        waybar's pills) and draws them clean; the splash is plain Plymouth. At runtime
        `hydrix-glitch on|off|toggle` flips it (`bursts` in glitch.conf, see
        `localSettings`) until the next rebuild or reboot: the services, the menu and
        the lock screen follow at once, the login and splash titles keep the declared
        value, other surfaces through `onToggle`.
      '';
    };

    onToggle = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      description = ''
        Executables run with `on` or `off` after `hydrix-glitch on|off|toggle`, and
        after an activation that changes `bursts` back to the declared value: for
        surfaces drawn from build-time files, such as a waybar stylesheet with and
        without its bursts. Failures are ignored.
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
    lock = {
      enable = surface "the lockscreen: the LOCKED title, clock, date, password field and blocks stacked and bursting in turn (the patched hyprlock)";
      intervalMs = ms 3000 "Time between bursts of the clock, date and password field; their first bursts a quarter of it apart.";
      jitterMs = ms 1000 "Randomness of intervalMs: each gap is drawn from intervalMs +- jitterMs, per widget.";
      blockIntervalMs = ms 10000 "Time between a glitching block's bursts (slow); the blocks' first bursts are spread evenly over it.";
      blockJitterMs = ms 3000 "Randomness of blockIntervalMs: each gap is drawn from blockIntervalMs +- blockJitterMs, per block.";
      clockHeight = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Clock text height, px. null: the workspace names' size (the splash title's).";
      };
      dateHeight = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Date text height, px. null: a third of the workspace names' size.";
      };
    };

    indicator = {
      enable = surface "workspace switches: the workspace name shows where the splash title sits, and `hydrix-glitch say` shows any text the same way";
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
          (`hydrix-glitch notify`). Off with the indicator on: swaync stays and hands each summary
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
        description = "Notification text size, relative to workspace names (`hydrix-glitch notify size` or `notifications.scale` in glitch.conf change it at runtime).";
      };
    };

    console = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = cfg.indicator.enable;
        defaultText = lib.literalExpression "config.hydrix.glitch.indicator.enable";
        description = ''
          A starting VM's console, small, stacked above where the bottom title sits: shard
          pipes the VM's journal through `hydrix-glitch console <vm>`, then its own `WAYPIPE:`
          steps and the waypipe-connect log, from the start until the tunnel is up
          (hydrix.microvmHost.consoleCommand), only when it runs without a terminal, like the
          start stages. The newest line glitches in, older ones dim; the block glitches out at
          the end. VM output is untrusted: escape sequences are dropped, only printable ASCII
          shows.
        '';
      };
      lines = lib.mkOption {
        type = lib.types.ints.between 1 20;
        default = 6;
        description = "Lines the block shows (`console.lines` in glitch.conf changes it at runtime).";
      };
      scale = lib.mkOption {
        type = lib.types.numbers.between 0.1 1.0;
        default = 0.3;
        description = "Text size, relative to workspace names (`console.scale` in glitch.conf).";
      };
      chars = lib.mkOption {
        type = lib.types.ints.between 8 200;
        default = 72;
        description = "Characters per line; longer lines are cut. Also the block's width.";
      };
      maxHeight = lib.mkOption {
        type = lib.types.nullOr (lib.types.numbers.between 0.05 1.0);
        default = null;
        example = 0.15;
        description = ''
          Share of the screen's height the block may take: fewer lines than `lines` when they
          would not fit. null: `lines` decides (the default 6 lines at scale 0.3 take about 22%).
          `console.max_height` in glitch.conf (0: no limit).
        '';
      };
      maxWidth = lib.mkOption {
        type = lib.types.nullOr (lib.types.numbers.between 0.05 1.0);
        default = null;
        example = 0.4;
        description = ''
          Share of the screen's width the block may take: lines are cut to fit. null: `chars`
          decides (72 characters at scale 0.3: roughly two thirds of a 16:10 screen, by font).
          `console.max_width` in glitch.conf (0: no limit).
        '';
      };
      belowWindows = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Draw the block under windows (the bottom layer), so it only shows where no window covers it. false: over everything, like the titles.";
      };
      loginSummary = lib.mkOption {
        type = lib.types.bool;
        default = cfg.console.enable;
        description = "Once per login, show the VMs that are running and the WiFi connection (the router's, or the host's own without a router) in the console block, in the host's colors.";
      };
    };

    windows = {
      open = lib.mkOption {
        type = lib.types.bool;
        default = cfg.indicator.enable;
        defaultText = lib.literalExpression "config.hydrix.glitch.indicator.enable";
        description = "New windows glitch as they open, drawn by the indicator's service (`openStyle`: a stand-in panel or the whole window).";
      };
      openStyle = lib.mkOption {
        type = lib.types.enum ["panel" "window"];
        default = "panel";
        description = ''
          `panel`: the window fades in over the first half of its burst, as the launcher, while a
          stand-in tears around it: the window's shape filled with its background (sampled at the
          edges of its first frame) inside its border ring, glitched the way the launcher is and
          drawn only outside the window (slivers past its sides, ghosts, blocks), translucent. The
          window's border and content are never covered or glitched.
          `window`: the whole window glitches in from a capture of its first frame, the way the
          launcher does, while the framework's Hyprland config keeps the window nearly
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
      openFrames = lib.mkOption {
        type = lib.types.ints.between 1 30;
        default = 6;
        description = "Frames of the opening burst (and of `fill`'s), each shown `frameMs`. It fades in over the first half, like the launcher, and the window shows once it ends.";
      };
      borderReach = lib.mkOption {
        type = lib.types.numbers.between 1 40;
        default = 6;
        description = "With `fill`: how far its burst reaches out of the border at full strength, logical px.";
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
      spread = lib.mkOption {
        type = lib.types.numbers.between 0.05 1.0;
        default = 0.5;
        description = "How far window bursts spread sideways, as a share of the launcher's: ghosts and torn bands grow with the width, so a wide window's would reach far past it.";
      };
      unit = lib.mkOption {
        type = lib.types.ints.between 8 400;
        default = 60;
        description = "Largest glitch grain on a window (torn band and block size), logical px. Small windows glitch at their own scale; larger ones keep this grain, as the launcher's (two menu rows), and tear sideways no further than a launcher-wide panel.";
      };
      density = lib.mkOption {
        type = lib.types.numbers.between 0.0 8.0;
        default = 1.0;
        description = "Corrupted blocks on a window, as a multiple of the launcher's per area (so a large window gets more).";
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

    waybar = {
      enable = surface "waybar's pills: they burst on appearing and disappearing, on a state change, on hover and at random moments while in a state; the battery below 5% at every switch of its alert flash";
      idle = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Random bursts while a pill is in a state (idleIntervalMs). false: pills burst only on appearing, disappearing, a state change and hover.";
      };
      idleIntervalMs = ms 10000 "Time between a pill's random bursts while it is in a state.";
      idleJitterMs = ms 3000 "Randomness of idleIntervalMs: each gap is drawn from idleIntervalMs +- idleJitterMs (at build time, CSS has no random numbers).";
      strong = lib.mkOption {
        type = lib.types.ints.positive;
        default = 2;
        description = "How much larger the bursts of filled pills (`fills`) are.";
      };
      fills = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["custom-cpu.high" "custom-memory.high"];
        description = "Pill states (`<pill id>.<class>`) drawn with a full color fill, which burst `strong` times larger.";
      };
      classes = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["high" "active" "connected" "warning" "critical" "charging" "full" "unsaved"];
        description = "The state classes: a pill bursts when it gains or drops one, and at random while it has one.";
      };
      style = lib.mkOption {
        type = lib.types.nullOr (lib.types.functionTo lib.types.str);
        default = null;
        internal = true;
        description = ''
          Set by the module that writes waybar's style.css: the stylesheet as a
          function of the bursts (true/false). With it `hydrix-glitch on|off` swaps
          the two (through onToggle).
        '';
      };
    };

    localSettings = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Write ~/.config/hydrix/glitch.conf at every home-manager activation (rebuild,
        boot) with the active runtime settings: `bursts`, the indicator's and
        notifications' times, the notification size, launcher and window strengths,
        frames and shape, the move time. Each line notes its declared value. Edits
        (by hand or `hydrix-glitch set KEY VALUE`) apply without a rebuild and last
        until the next activation, which keeps the replaced file as glitch.conf.prev.
        Off: the declared values only, and `hydrix-glitch on|off` has no file to write.
      '';
    };

    # For a user's own layouts (lockscreen, bar) to read.
    tools = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.anything;
      default = {};
      internal = true;
      description = ''
        Set by theming/glitch while enabled (not for user configs to set): `cli` (the
        hydrix-glitch command: `get bursts` prints the runtime state), `frames` (command rendering a text's
        glitch frames: `<frames> --height PX PREFIX TEXT`), `framesRaw` (argv glitching
        drawn pixels), `hyprlockPatch` (lets hyprlock image widgets play frames),
        `titleSize`, `refHeight`, `rightRatio` and `bottomRatio` (the splash title's
        size and place), `lockTitle` (the LOCKED frames' path stem). Always set:
        `waybar` (`wrapBars`, `pills`, `css`, `bursts`; see waybar.nix).
      '';
    };
  };
}
