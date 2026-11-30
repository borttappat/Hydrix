# The glitch look (Hydrix theming/glitch, options hydrix.glitch): the splash, login
# and lock titles burst like a corrupted signal, workspace switches and
# notifications show as a glitching title where the splash's sits, the menu glitches
# in and out, waybar's pills and the lockscreen glitch with it.
#
# enable = false leaves all of it out of the system: plain Plymouth, SDDM and
# hyprlock, wofi as the menu, swaync for notifications. Each surface has its own
# enable (default: follows enable).
{lib, ...}: {
  hydrix.glitch = {
    enable = lib.mkDefault true;

    # One burst for every surface.
    # frames = lib.mkDefault 6;            # DEFAULT: 6
    # frameMs = lib.mkDefault 40;          # DEFAULT: 40 (the splash rounds to 20 ms ticks)
    # gap.minMs = lib.mkDefault 500;       # DEFAULT: 500 - pause between a title's bursts
    # gap.maxMs = lib.mkDefault 2000;      # DEFAULT: 2000

    # splash.enable = false;               # Plymouth title
    # login.enable = false;                # SDDM "LOGIN"
    # lock.enable = false;                 # hyprlock: "LOCKED", clock, date, field (modules/hyprland.nix)

    indicator = {
      # enable = false;                    # workspace names, hydrix-glitch-say, shard's VM stages
      # showMs = lib.mkDefault 1000;       # DEFAULT: 1000 - clean after the burst
      # fadeMs = lib.mkDefault 200;        # DEFAULT: 200
      # glitchOut = false;                 # DEFAULT: true - glitch out while fading
      # debounceMs = lib.mkDefault 200;    # DEFAULT: 200 - quick switches play once
      # startupText = "HYDRIX INIT COMPLETE";  # DEFAULT, once per login; "" for none
    };

    notifications = {
      # enable = false;                    # swaync instead; summaries still reach the indicator
      # showMs = lib.mkDefault 2000;       # DEFAULT: 2 x indicator.showMs
      # scale = lib.mkDefault 1.0;         # DEFAULT: 1.0 - text size (hydrix-notify size: until reboot)
    };

    launcher = {
      # enable = false;                    # wofi instead
      # openFrames = lib.mkDefault 6;      # DEFAULT: frames
      # closeFrames = lib.mkDefault 5;     # DEFAULT: 5 - 0 closes at once
      # strength = lib.mkDefault 0.75;     # DEFAULT: 0.75
    };
  };
}
