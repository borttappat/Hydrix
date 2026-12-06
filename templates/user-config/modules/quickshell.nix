# QuickShell UI suite (Hydrix theming/quickshell/): user preferences.
#
# By default on Hyprland hosts, Hydrix enables:
#   - Status bar (monobar / dualbar)
#   - Launcher / dmenu behind hydrix-menu (Mod+D / Mod+Shift+D / Mod+F4 / Mod+Shift+M)
#   - Floating notification center over hydrix-glitch's background notifications (Mod+Shift+N)
#   - Floating popups: help (Mod+I), todo (Mod+Shift+T), bluetooth (Mod+Shift+B),
#     audio (Mod+Shift+A), wallpaper (Mod+Ctrl+W), vault (Mod+P), vms (Mod+M),
#     files (Mod+Shift+O), power (Mod+Shift+Q)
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

    # Optional left-half desktop dashboard (enable per-machine in machines/<serial>.nix):
    # dashboard = {
    #   enable = true;
    #   workspace = 1;
    #   lockscreen.enable = true;
    # };
  };
}
