# Hyprland: your changes to Hydrix's defaults. Everything here is a preference.
#
# Hydrix ships two forkable components:
#   hyprland-settings  layout, blur, input feel, animations, window rules, wlsunset
#   hyprland-binds     stock Hyprland binds plus one per Hydrix function
# Change single values here (examples below), or copy a whole component into
# local/<name>/ with `hydrix fork <name>` and edit it there.
#
# Hydrix sets what follows its own options in hydrix-generated.lua, loaded first:
# gaps (hydrix.graphical.ui.gaps), border size, rounding, opacity and shadow
# (hydrix.graphical.ui.*), border colours (the colorscheme), keyboard layout
# (hydrix.graphical.keyboard), blur and animation rules for Hydrix's own surfaces.
# Change those through the options; a key set here still wins over Hydrix's value.
{
  config,
  lib,
  ...
}: {
  config = lib.mkIf config.hydrix.hyprland.enable {
    hydrix.hyprland.config = {
      # settings.input.sensitivity = 0;
      # settings.general.layout = "master";
      # windowRules = [ { match.class = "^(mpv)$"; float = true; } ];
    };

    hydrix.hyprland.binds = {
      # Change a Hydrix bind by its name:
      # browser.key = "W";
      # Drop one:
      # todo.enable = false;
      # Add your own, by a command, a Hydrix action or a Hyprland dispatcher:
      # htop = { mods = ["SUPER" "SHIFT"]; key = "U"; exec = "hypr-ws-app alacritty -e htop"; };
      # vault2 = { mods = ["SUPER" "ALT"]; key = "P"; action = "vault"; };
      # cycle = { mods = ["SUPER"]; key = "SPACE"; dispatch."window.cycle_next" = {}; };
    };

    # home-manager.users.${config.hydrix.username}.services.wlsunset.sunset = "21:00";
  };
}
