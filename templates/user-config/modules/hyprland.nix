# Hyprland user configuration - keybindings, layout, input feel, animations, window
# rules, wlsunset. Everything here is a preference: change or delete freely.
#
# Binds: Hydrix ships stock Hyprland binds plus one per Hydrix function
# (hydrix.hyprland.binds, listed in Hydrix DOCUMENTATION.md, "Keybindings"). Change one by
# its name, drop one with enable = false, or add your own under a new name (examples below).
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
}: let
  username = config.hydrix.username;
  windowRules =
    map (class: {
      match.class = "^(${class})$";
      float = true;
    }) ["pavucontrol" "lxappearance" "nm-connection-editor"]
    ++ map (class: {
      match.class = "^(${class})$";
      opacity = "1.0 override";
    }) ["Alacritty" "alacritty" "imv"];
in {
  config = lib.mkIf config.hydrix.hyprland.enable {
    hydrix.hyprland.config = {
      settings = {
        general.layout = lib.mkDefault "dwindle";

        decoration.blur = {
          enabled = true;
          passes = 1;
          size = 3;
          vibrancy = 0.1696;
        };

        animations.enabled = true;

        input = {
          follow_mouse = 1;
          sensitivity = -0.2;
          natural_scroll = false;
          touchpad.natural_scroll = false;
        };

        cursor.inactive_timeout = 3;

        dwindle = {
          preserve_split = true;
          force_split = 2;
        };

        misc.focus_on_activate = true;
      };

      curves.easeOut = [0.25 0.1 0.25 1.0];
      animations = [
        {leaf = "windows"; speed = 3; curve = "easeOut";}
        {leaf = "border"; speed = 10;}
        {leaf = "fade"; speed = 2; curve = "easeOut";}
        {leaf = "workspaces"; speed = 4; curve = "easeOut";}
      ];

      inherit windowRules;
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

    home-manager.users.${username} = {lib, ...}: {
      services.wlsunset = {
        enable = lib.mkDefault true;
        sunrise = lib.mkDefault "07:00";
        sunset = lib.mkDefault "20:00";
        temperature.day = lib.mkDefault 6500;
        temperature.night = lib.mkDefault 3500;
      };
    };
  };
}
