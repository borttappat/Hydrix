# Forkable components: name -> the Hydrix directory a config's local/<name>/ replaces
# (mkFlake) and `hydrix fork <name>` copies. Each holds values only; the options it sets stay
# declared outside it, so a fork cannot remove one the rest of Hydrix relies on.
{
  hyprland-settings = ../theming/wm/hyprland/components/hyprland-settings;
  hyprland-binds = ../theming/wm/hyprland/components/hyprland-binds;
}
