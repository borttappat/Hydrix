# Component hyprland-settings: Hyprland preferences (layout, blur, input feel, animations,
# window rules, wlsunset), each a default a config changes with a plain assignment.
# Animations and window rules come first (mkBefore), so a config's own come later and win;
# the renderer drops exact duplicates. What follows Hydrix's options
# (gaps, borders, rounding, opacity, shadow, keyboard, colours) is not here: Hydrix derives
# it in hydrix-generated.lua. `hydrix fork hyprland-settings` copies this directory to the
# config's local/hyprland-settings/, which then replaces it. Only values here: the options
# stay declared by Hydrix.
{
  config,
  lib,
  ...
}:
lib.mkIf config.hydrix.hyprland.enable {
  hydrix.hyprland.config = {
    settings = lib.mapAttrsRecursive (_: lib.mkDefault) {
      general.layout = "dwindle";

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

    curves = lib.mapAttrs (_: lib.mkDefault) {
      easeOut = [0.25 0.1 0.25 1.0];
    };
    animations = lib.mkBefore [
      {
        leaf = "windows";
        speed = 3;
        curve = "easeOut";
      }
      {
        leaf = "border";
        speed = 10;
      }
      {
        leaf = "fade";
        speed = 2;
        curve = "easeOut";
      }
      {
        leaf = "workspaces";
        speed = 4;
        curve = "easeOut";
      }
    ];

    windowRules = lib.mkBefore (
      map (class: {
        match.class = "^(${class})$";
        float = true;
      }) ["pavucontrol" "lxappearance" "nm-connection-editor"]
      ++ map (class: {
        match.class = "^(${class})$";
        opacity = "1.0 override";
      }) ["Alacritty" "alacritty" "imv"]
    );
  };

  # Blue-light filter
  home-manager.users.${config.hydrix.username}.services.wlsunset = lib.mapAttrsRecursive (_: lib.mkDefault) {
    enable = true;
    sunrise = "07:00";
    sunset = "20:00";
    temperature = {
      day = 6500;
      night = 3500;
    };
  };
}
