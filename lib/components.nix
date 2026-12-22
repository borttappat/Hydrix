# Forkable components: name -> { path; use ? ...; }. `path` is the Hydrix directory that
# `hydrix fork <name>` copies into the config's local/<name>/. mkFlake uses that copy through
# `use` (the local directory -> a NixOS module); by default local/<name>/default.nix replaces
# Hydrix's module at `path`. Each holds values only; the options it sets stay declared outside
# it, so a fork cannot remove one the rest of Hydrix relies on.
{
  hyprland-settings.path = ../theming/wm/hyprland/components/hyprland-settings;
  hyprland-binds.path = ../theming/wm/hyprland/components/hyprland-binds;
  # The QML files (not a NixOS module): each one present in the fork replaces Hydrix's. Copied
  # into the store alone, so the QML does not depend on the whole config source.
  quickshell = {
    path = ../theming/quickshell/qml;
    use = dir: {
      hydrix.quickshell.overrideDir = builtins.path {
        path = dir;
        name = "hydrix-local-quickshell";
      };
    };
  };
}
