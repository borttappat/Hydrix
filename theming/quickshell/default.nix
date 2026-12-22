# Hydrix QuickShell UI Suite (options: theming/quickshell/options.nix, hydrix.quickshell.*)
#
# Official desktop UI stack for Hyprland hosts:
#   - Status bar (monobar / dualbar) with island pills & pill glitches
#   - Launcher / dmenu (drop-in backend behind hydrix-menu)
#   - Floating notification center (backed by hydrix-glitch's history.jsonl + muted)
#   - Unified floating popup suite (help, todo, bluetooth, audio, wallpaper, vault, vms, files, power)
#   - Optional left-half desktop dashboard + lockscreen widgets
#
# The QML (./qml) is the forkable component `quickshell`: `hydrix fork quickshell` copies it
# into the config's local/quickshell/, which mkFlake sets as hydrix.quickshell.overrideDir.
{...}: {
  imports = [
    ./dashboard.nix
    ./bar.nix
    ./notifications.nix
    ./launcher.nix
    ./popups.nix
  ];
}
