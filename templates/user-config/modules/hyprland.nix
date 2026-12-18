# Hyprland user configuration - appearance, keybindings, window/layer rules, wlsunset.
#
# Session plumbing (hypridle, hyprlock, monitor-layout, dock-right, toggle-mouse-focus,
# PAM, polkit suspend, hyprland-session.target, writable config activation) lives in
# Hydrix theming/wm/hyprland/session.nix.
{
  config,
  lib,
  pkgs,
  hydrix,
  ...
}: let
  render = import "${hydrix}/theming/wm/hyprland/render.nix" {inherit lib;};
  username = config.hydrix.username;
  ui = config.hydrix.graphical.ui;

  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;
  shadowRange = builtins.floor (4 * ui.shadow.strength + 0.5);
  shadowAlpha = lib.fixedWidthString 2 "0" (lib.toHexString (lib.min 255 (builtins.floor (64 * ui.shadow.strength + 0.5))));

  layerBlur = lib.concatLists (lib.mapAttrsToList (app: namespaces: let
    o = ui.opacity.overlayOverrides.${app} or ui.opacity.overlay;
  in
    lib.optionals (o < 1.0) (map (ns: {
        match.namespace = "^(${ns})$";
        blur = true;
        ignore_alpha = o - 0.05;
      })
      namespaces)) {
    launcher = ["hydrix-launcher"];
    notifications = ["swaync-notification-window" "swaync-control-center"];
  });

  gaps = ui.gaps or 10;
  barType = config.hydrix.quickshell.bar.barType or "monobar";
  gapsOutBottom =
    if barType == "monobar"
    then gaps
    else 0;
  gapsIn = (gaps + 1) / 2;

  configDir = config.hydrix.paths.configDir;
  kb = config.hydrix.graphical.keyboard;

  mod = "SUPER";
  bind = mods: key: dispatch: {inherit mods key dispatch;};
  exec = mods: key: cmd: bind mods key {exec = cmd;};
  M = [mod];
  MS = [mod "SHIFT"];
  MC = [mod "CTRL"];
  dirs = {
    H = "left";
    J = "down";
    K = "up";
    L = "right";
  };
  resize = key: x: y: {
    inherit key;
    dispatch."window.resize" = {
      inherit x y;
      relative = true;
    };
    repeating = true;
  };

  binds =
    # Terminal
    [
      (exec M "Return" "hypr-ws-app alacritty")
      (exec MS "Return" "alacritty")
      (exec M "S" "hypr-float-terminal")
    ]
    # Launcher / Focus
    ++ [
      (bind M "Q" {"window.close" = {};})
      (exec M "D" "hydrix-apps")
      (exec MS "D" "hydrix-apps --host")
      (exec M "F4" "focus-menu")
      (exec M "I" (
        if (config.hydrix.quickshell.popups.enable or false)
        then "hydrix-qs-help"
        else "hydrix-notify-panel"
      ))
      (exec MS "N" (
        if (config.hydrix.quickshell.notifications.enable or false)
        then "hydrix-qs-notify-panel"
        else "hydrix-notify-panel"
      ))
    ]
    # Browser (via VM)
    ++ [(exec M "B" "hypr-ws-app firefox")]
    # Applications
    ++ [
      (exec M "M" (
        if (config.hydrix.quickshell.popups.enable or false)
        then "hydrix-qs-vms"
        else "alacritty -e hydrix-tui"
      ))
      (exec MS "M" "vm-select")
    ]
    # Vault credential picker; cross-VM clipboard bridge (one-shot)
    ++ [
      (exec M "P" (
        if (config.hydrix.quickshell.popups.enable or false)
        then "hydrix-qs-vault"
        else "vault-pick"
      ))
      (exec MS "P" "vm-clip-bridge")
    ]
    # Brightness / Vibrancy
    ++ [
      (exec M "F7" "hydrix-brightness-hypr -")
      (exec M "F8" "hydrix-brightness-hypr +")
      (exec MS "F7" "hydrix-vibrancy-hypr -")
      (exec MS "F8" "hydrix-vibrancy-hypr +")
    ]
    # Monitor arrangement & mouse focus toggle
    ++ [
      (exec M "F9" "monitor-layout gui")
      (exec MC "M" "hydrix-toggle-mouse-focus")
    ]
    # Audio (`audio` CLI from Hydrix shared/core/audio.nix)
    ++ [
      (exec M "F1" "audio mute")
      (exec M "F2" "audio volume -")
      (exec M "F3" "audio volume +")
    ]
    # Screenshot
    ++ [(exec M "F12" ''grim -g "$(slurp)" ~/screenshots/$(date +%Y%m%d_%H%M%S).png'')]
    # System monitors
    ++ [(exec MS "U" "hypr-ws-app alacritty -e htop")]
    # Bluetooth / audio / router console / todo list (floating)
    ++ [
      (exec MS "B" "hydrix-qs-bluetooth")
      (exec MS "A" "hydrix-qs-audio")
      (exec MS "T" (
        if (config.hydrix.quickshell.dashboard.enable or false)
        then "hydrix-qs-todo"
        else "alacritty --class hypr-float --title todo -e todo"
      ))
      (exec MS "R" "alacritty --class hypr-float -e shard -c router")
    ]
    # File manager / file & PDF browser (VM + Host tab)
    ++ [
      (exec MS "F" "hypr-ws-app ${config.hydrix.terminal} -e ${config.hydrix.fileManager}")
      (exec M "O" (
        if (config.hydrix.quickshell.popups.enable or false)
        then "hydrix-qs-files"
        else "file-finder"
      ))
    ]
    # Git status in hydrix-config
    ++ [(exec MS "G" "alacritty -e fish -c 'clear && cd ${configDir} && git status && exec fish'")]
    # Wallpaper
    ++ [
      (exec M "W" "hydrix-qs-wallpaper")
      (exec MS "W" "wallpaper-black")
    ]
    # Lock / Suspend / Session menu / Exit
    ++ [
      (exec MS "E" "hydrix-hypr-lock")
      (exec MS "S" "systemctl suspend")
      (exec MS "Q" (
        if (config.hydrix.quickshell.popups.enable or false)
        then "hydrix-qs-power"
        else "hydrix-hypr-lock"
      ))
      (exec [mod "CTRL" "SHIFT"] "E" "exit-wayland")
    ]
    # Focus (hjkl + arrows)
    ++ lib.mapAttrsToList (k: d: bind M k {focus.direction = d;}) dirs
    ++ map (d: bind M d {focus.direction = d;}) ["left" "down" "up" "right"]
    # Move windows (hjkl)
    ++ lib.mapAttrsToList (k: d: bind MS k {"window.move".direction = d;}) dirs
    # Layout
    ++ [
      (bind M "C" {layout = "preselect d";})
      (bind M "V" {layout = "preselect r";})
      (bind M "F" {"window.fullscreen".mode = "fullscreen";})
      (exec MS "SPACE" "hydrix-dock-right")
      (bind M "SPACE" {"window.cycle_next" = {};})
      (bind M "R" {submap = "resize";})
    ]
    # Gaps
    ++ [
      (exec MS "up" "hyprland-gaps-adjust inner plus 5")
      (exec MS "down" "hyprland-gaps-adjust inner minus 5")
      (exec MS "right" "hyprland-gaps-adjust outer plus 5")
      (exec MS "left" "hyprland-gaps-adjust outer minus 5")
    ]
    # Scratchpad
    ++ [
      (bind MS "minus" {"window.move".workspace = "special";})
      (bind M "minus" {"workspace.toggle_special" = "";})
    ]
    # Workspaces, and moving the window there (0 is 10)
    ++ map (n: bind M (toString (lib.mod n 10)) {focus.workspace = n;}) (lib.range 1 10)
    ++ map (n: bind MS (toString (lib.mod n 10)) {"window.move".workspace = n;}) (lib.range 1 10)
    # Mouse: move/resize windows, scroll through workspaces
    ++ [
      ((bind M "mouse:272" {"window.drag" = {};}) // {mouse = true;})
      ((bind M "mouse:273" {"window.resize" = {};}) // {mouse = true;})
      (bind M "mouse_down" {focus.workspace = "e+1";})
      (bind M "mouse_up" {focus.workspace = "e-1";})
    ];

  windowRules =
    map (class: {
      match.class = "^(${class})$";
      float = true;
    }) ["pavucontrol" "lxappearance" "nm-connection-editor"]
    ++ [
      {
        match.class = "^(hypr-float)$";
        float = true;
        size = "800 550";
      }
    ]
    ++ map (class: {
      match.class = "^(${class})$";
      opacity = "1.0 override";
    }) ["Alacritty" "alacritty" "hypr-float" "imv"]
    ++ lib.optional config.hydrix.hyprland.hideBorderOnSingleWindow {
      match = {
        float = false;
        workspace = "w[tv1]";
      };
      border_size = 0;
    };

  layerRules =
    map (ns: {
      match.namespace = "^(${ns})$";
      no_anim = true;
    }) ["quickshell-dashboard" "quickshell-bar" "quickshell-notifications" "quickshell-launcher" "quickshell-todo" "quickshell-popup" "hydrix-glitch-indicator" "hydrix-glitch-console" "hydrix-launcher"]
    ++ layerBlur;
in {
  config = lib.mkIf config.hydrix.hyprland.enable {
    hydrix.hyprland.config = {
      settings = {
        general = {
          gaps_in = gapsIn;
          gaps_out = {
            top = 0;
            right = gaps;
            bottom = gapsOutBottom;
            left = gaps;
          };
          border_size = ui.border;
          "col.active_border" = render.mkRaw "hydrix_colors.active_border";
          "col.inactive_border" = render.mkRaw "hydrix_colors.inactive_border";
          layout = lib.mkDefault "dwindle";
        };

        decoration = {
          rounding = ui.cornerRadius;
          rounding_power = 4;
          active_opacity = ui.opacity.active;
          inactive_opacity = ui.opacity.inactive;
          blur = {
            enabled = true;
            passes = 1;
            size = 3;
            vibrancy = 0.1696;
          };
          shadow = {
            enabled = shadowOn;
            range = shadowRange;
            render_power = 2;
            color = "rgba(000000${shadowAlpha})";
          };
        };

        animations.enabled = true;

        input =
          {
            follow_mouse = 1;
            sensitivity = -0.2;
            natural_scroll = false;
            touchpad.natural_scroll = false;
          }
          // (
            if kb.xkbFile != null
            then {kb_file = "${kb.xkbFile}";}
            else
              {kb_layout = kb.layout;}
              // lib.optionalAttrs (kb.variant != "") {kb_variant = kb.variant;}
              // lib.optionalAttrs (kb.xkbOptions != "") {kb_options = kb.xkbOptions;}
          );

        cursor.inactive_timeout = 3;

        dwindle = {
          preserve_split = true;
          force_split = 2;
        };

        misc = {
          disable_hyprland_logo = true;
          disable_splash_rendering = true;
          focus_on_activate = true;
          allow_session_lock_restore = true;
        };

        ecosystem.no_update_news = true;
      };

      curves.easeOut = [0.25 0.1 0.25 1.0];
      animations = [
        {leaf = "windows"; speed = 3; curve = "easeOut";}
        {leaf = "border"; speed = 10;}
        {leaf = "fade"; speed = 2; curve = "easeOut";}
        {leaf = "workspaces"; speed = 4; curve = "easeOut";}
      ];

      inherit binds windowRules layerRules;

      submaps.resize =
        lib.concatLists (lib.mapAttrsToList (k: d: let
            step = {left = [(-10) 0]; right = [10 0]; up = [0 (-10)]; down = [0 10];}.${d};
          in [
            (resize k (builtins.elemAt step 0) (builtins.elemAt step 1))
            (resize d (builtins.elemAt step 0) (builtins.elemAt step 1))
          ])
          dirs)
        ++ [
          {key = "escape"; dispatch.submap = "reset";}
          {key = "Return"; dispatch.submap = "reset";}
        ];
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
