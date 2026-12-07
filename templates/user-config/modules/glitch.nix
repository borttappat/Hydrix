# The glitch look (Hydrix theming/glitch, options hydrix.glitch): the splash, login
# and lock titles burst like a corrupted signal, workspace switches and
# notifications show as a glitching title where the splash's sits, the menu glitches
# in and out, and so do windows as they open, take focus and fill a closed one's
# space; waybar's pills and the lockscreen glitch with it.
#
# Runtime: ~/.config/hydrix/glitch.conf shows the active values of everything that
# changes without a rebuild (bursts, times, notification size, strengths, frames,
# the move time), each line noting what is declared here. Tweak it by hand or with
# `hydrix-glitch set KEY VALUE` / `hydrix-glitch notify size +`, then copy the
# values you keep here: every rebuild and boot rewrites it from these.
# `hydrix-glitch off|on|toggle` drops or restores the bursts the same way;
# `hydrix-glitch status` shows the state.
#
# enable = false leaves all of it out of the system: plain Plymouth, SDDM and
# hyprlock, wofi as the menu, swaync for notifications. bursts = false keeps all
# of it and only drops the glitching. Each surface has its own enable (default:
# follows enable).
#
# Font: the titles use the system family (modules/fonts.nix), or
# familyOverrides.glitch there; a bitmap family falls back to the splash font.
{lib, ...}: {
  hydrix.glitch = {
    enable = lib.mkDefault true;
    # bursts = false;                      # DEFAULT: true - false: same surfaces and fades, drawn clean

    # One burst for every surface.
    # frames = lib.mkDefault 6;            # DEFAULT: 6
    # frameMs = lib.mkDefault 40;          # DEFAULT: 40 (the splash rounds to 20 ms ticks)
    # gap.minMs = lib.mkDefault 500;       # DEFAULT: 500 - pause between a title's bursts
    # gap.maxMs = lib.mkDefault 2000;      # DEFAULT: 2000

    # splash.enable = false;               # Plymouth title
    # login.enable = false;                # SDDM "LOGIN"

    lock = {
      # enable = false;                    # hyprlock: "LOCKED", clock, date, field, blocks stacked and bursting
      # intervalMs = lib.mkDefault 3000;   # DEFAULT: 3000 - clock, date and field, each in turn
      # jitterMs = lib.mkDefault 1000;     # DEFAULT: 1000 - each gap intervalMs +- this
      # blockIntervalMs = lib.mkDefault 10000; # DEFAULT: 10000 - lock blocks, slower, only a light jitter
      # blockJitterMs = lib.mkDefault 3000;    # DEFAULT: 3000
      # clockHeight = lib.mkDefault 172;   # DEFAULT: null - the workspace names' size
      # dateHeight = lib.mkDefault 57;     # DEFAULT: null - a third of that
    };

    indicator = {
      # enable = false;                    # workspace names, hydrix-glitch say, shard's VM stages
      # showMs = lib.mkDefault 1000;       # DEFAULT: 1000 - clean after the burst
      # fadeMs = lib.mkDefault 200;        # DEFAULT: 200
      # glitchOut = false;                 # DEFAULT: true - glitch out while fading
      # debounceMs = lib.mkDefault 200;    # DEFAULT: 200 - quick switches play once
      # startupText = "HYDRIX INIT COMPLETE";  # DEFAULT, once per login; "" for none
    };

    notifications = {
      # enable = false;                    # swaync instead; summaries still reach the indicator
      # showMs = lib.mkDefault 2000;       # DEFAULT: 2 x indicator.showMs
      # scale = lib.mkDefault 1.0;         # DEFAULT: 1.0 - text size (runtime: hydrix-glitch notify size)
    };

    console = {
      # enable = false;                    # a starting VM's console lines above the bottom title
      # lines = lib.mkDefault 6;           # DEFAULT: 6
      # scale = lib.mkDefault 0.3;         # DEFAULT: 0.3 - text size, relative to workspace names
      # chars = lib.mkDefault 72;          # DEFAULT: 72 - per line, longer ones are cut
      # maxHeight = 0.15;                  # DEFAULT: null - share of the screen height, fewer lines if needed
      # maxWidth = 0.4;                    # DEFAULT: null - share of the screen width, lines cut to fit
      # belowWindows = false;              # DEFAULT: true - under windows; false: over everything
      # loginSummary = false;              # DEFAULT: true - running VMs and WiFi, once per login
    };

    windows = {
      # open = false;                      # new windows glitch as they open
      # openStyle = "window";              # DEFAULT: "panel" - the window fades in while a stand-in tears around it; "window": all of it glitches, like the menu
      # focus = false;                     # a window glitches as it takes focus
      # fill = false;                      # windows taking a closed one's space glitch their border
      # strength = lib.mkDefault 0.5;      # DEFAULT: 0.5 - opening
      # openFrames = lib.mkDefault 6;      # DEFAULT: 6 - opening burst, frames of frameMs; the window shows after
      # borderReach = lib.mkDefault 6;     # DEFAULT: 6 - with fill: logical px its burst reaches out of the border
      # focusStrength = lib.mkDefault 0.25; # DEFAULT: 0.25
      # focusFrames = lib.mkDefault 3;     # DEFAULT: 3 - frames of frameMs
      # fillStrength = lib.mkDefault 0.4;  # DEFAULT: 0.4
      # spread = lib.mkDefault 0.5;        # DEFAULT: 0.5 - how far bursts move, share of the launcher's
      # unit = lib.mkDefault 60;           # DEFAULT: 60 - largest grain, logical px; large windows keep it
      # density = lib.mkDefault 1.0;       # DEFAULT: 1.0 - blocks per area, times the launcher's
      # moveMs = lib.mkDefault 150;        # DEFAULT: 150 - Hyprland's windowsMove with fill; 0: config's own
    };

    launcher = {
      # enable = false;                    # wofi instead
      # openFrames = lib.mkDefault 6;      # DEFAULT: frames
      # closeFrames = lib.mkDefault 5;     # DEFAULT: 5 - 0 closes at once
      # strength = lib.mkDefault 0.5;      # DEFAULT: 0.5
    };

    # The bar's pills (modules/waybar.nix calls Hydrix's tools.waybar).
    waybar = {
      # enable = false;                    # plain pills, the battery alert only alternates
      # idle = false;                      # DEFAULT: true - false: no random bursts while in a state
      # idleIntervalMs = lib.mkDefault 10000; # DEFAULT: 10000 - random bursts while in a state
      # idleJitterMs = lib.mkDefault 3000; # DEFAULT: 3000 - +- per gap
      # strong = lib.mkDefault 2;          # DEFAULT: 2 - filled pills burst this much larger
      # fills = lib.mkDefault ["custom-cpu.high" "custom-memory.high"]; # DEFAULT: these
      # classes = lib.mkDefault ["high" "active" "connected" "warning" "critical" "charging" "full" "unsaved"]; # DEFAULT: these
    };

    # localSettings = false;               # DEFAULT: true - rewrite glitch.conf at every activation

    # Plumbing, set by Hydrix and the bar module, not settings: onToggle (runtime
    # on/off hooks), tools, waybar.style.
  };
}
