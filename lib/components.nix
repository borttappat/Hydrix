# Forkable components: name -> { path; files ? ...; use ? ...; }. `path` is the Hydrix directory
# that `hydrix fork <name>` copies into the config's local/<name>/; with `files`, only those
# paths under it. mkFlake uses that copy through `use` (the local directory -> a NixOS module);
# by default local/<name>/default.nix replaces Hydrix's module at `path`. Each holds values
# only; the options it sets stay declared outside it, so a fork cannot remove one the rest of
# Hydrix relies on.
let
  qmlModules = import ../theming/quickshell/modules.nix;
  # quickshell-<module>: one QuickShell module's QML, used by that module alone.
  qmlModule = module: {
    path = ../theming/quickshell/qml;
    files = qmlModules.${module};
    use = dir: {
      hydrix.quickshell.${module}.overrideDir = builtins.path {
        path = dir;
        name = "hydrix-local-quickshell-${module}";
        filter = p: _: baseNameOf p != ".hydrix-fork";
      };
    };
  };
in
  {
    hyprland-settings.path = ../theming/wm/hyprland/components/hyprland-settings;
    hyprland-binds.path = ../theming/wm/hyprland/components/hyprland-binds;
    # Every module's QML at once (not a NixOS module): each file present in the fork replaces
    # Hydrix's in every module that uses it. Copied into the store alone, so the QML does not
    # depend on the whole config source.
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
  // builtins.listToAttrs (map (m: {
    name = "quickshell-${m}";
    value = qmlModule m;
  }) (builtins.attrNames qmlModules))
