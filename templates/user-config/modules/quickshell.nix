# QuickShell UI suite (Hydrix theming/quickshell/): user preferences.
#
# By default on Hyprland hosts, Hydrix enables:
#   - Status bar (monobar / dualbar)
#   - Launcher / dmenu behind hydrix-menu (Mod+D / Mod+Shift+D / Mod+F4 / Mod+Shift+M)
#   - Floating notification center over hydrix-glitch's background notifications (Mod+Shift+N)
#   - Floating popups: help (Mod+I), todo (Mod+Shift+T), bluetooth (Mod+Shift+B),
#     audio (Mod+Shift+A), wallpaper (Mod+W), vault (Mod+P), vms (Mod+M),
#     files (Mod+O), power (Mod+Shift+Q)
#
# Customizing QML templates:
#   Editable copies of all QML files live in ../quickshell/. Uncomment
#   `overrideDir = ../quickshell;` below to overlay your edits on top of
#   Hydrix's defaults (or keep only the files you modify). Test edits live
#   without rebuilding via `hydrix-qs-<name> --live ~/hydrix-config/quickshell`.
{lib, ...}: {
  hydrix.quickshell = {
    # Uncomment to use your modified QML templates in ../quickshell/:
    # overrideDir = ../quickshell;

    bar = {
      enable = lib.mkDefault true;
      barType = lib.mkDefault "monobar"; # "monobar" | "dualbar"
      # preview = true; # adds hydrix-qs-bar-preview for --live testing
    };

    launcher = {
      enable = lib.mkDefault true;
      showTerminalApps = lib.mkDefault false;
      # excludeIds = [ "gvim.desktop" "kitty.desktop" "kitty-open.desktop" ];
    };

    notifications = {
      enable = lib.mkDefault true;
      # daemon = true; # take over org.freedesktop.Notifications instead of hydrix-glitch
    };

    popups = {
      enable = lib.mkDefault true;
    };

    # Left-half desktop dashboard, on by default on workspace 1, with its VMS and
    # NETWORK blocks on the lockscreen too. The weather block shows once it has locations.
    dashboard = {
      # enable = false;
      # workspace = null; # every workspace instead of only workspace 1
      # lockscreen.enable = false;
      # weather.locations = [ { name = "Stockholm"; latitude = 59.33; longitude = 18.07; } ];
    };
  };
}
