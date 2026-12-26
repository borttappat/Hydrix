# Hydrix QuickShell UI Suite (options: theming/quickshell/options.nix, hydrix.quickshell.*)
#
# Official desktop UI stack for Hyprland hosts:
#   - Status bar (monobar / dualbar) with island pills & pill glitches
#   - Launcher / dmenu (drop-in backend behind hydrix-menu)
#   - Floating notification center (backed by hydrix-glitch's history.jsonl + muted)
#   - Unified floating popup suite (help, todo, bluetooth, audio, wallpaper, vault, vms, files, power)
#   - Optional left-half desktop dashboard + lockscreen widgets
#
# Each module's QML is a forkable component (../../lib/components.nix): ./modules.nix lists its
# files, `hydrix fork quickshell-<module>` copies them into the config's local/quickshell-<module>/,
# which mkFlake sets as hydrix.quickshell.<module>.overrideDir, read by that module alone
# (./qml-dir.nix). `hydrix fork quickshell` takes every module's QML at once
# (hydrix.quickshell.overrideDir).
{...}: {
  imports = [
    ./dashboard.nix
    ./bar.nix
    ./notifications.nix
    ./launcher.nix
    ./popups.nix
  ];
}
