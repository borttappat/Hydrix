# Hydrix's default bind set: stock Hyprland binds plus every Hydrix function by action
# name. Used when a config sets no binds of its own (hyprland.nix, mkOptionDefault); any
# bind list a user sets replaces all of it. The template
# (templates/user-config/modules/hyprland.nix) ships this same set for users to edit.
{lib}: let
  mod = "SUPER";
  bind = mods: key: dispatch: {inherit mods key dispatch;};
  exec = mods: key: cmd: bind mods key {exec = cmd;};
  act = mods: key: name: bind mods key {action = name;};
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

  # Stock Hyprland binds plus every Hydrix function. A Hydrix function is bound by its
  # action name (hydrix.hyprland.actions), so it keeps working when Hydrix changes the
  # script behind it. Change keys freely; add your own with `exec` or `bind`.
  binds =
    # Terminal
    [
      (act M "Return" "terminal") # the workspace's VM, else the host
      (act MS "Return" "hostTerminal")
      (act M "S" "floatTerminal")
    ]
    # Launcher / Focus / Help
    ++ [
      (bind M "Q" {"window.close" = {};})
      (act M "D" "apps")
      (act MS "D" "hostApps")
      (act M "F4" "focusMenu")
      (act M "I" "help")
      (act MS "N" "notifyPanel")
    ]
    # Browser and file manager in the workspace's VM; file & PDF browser
    ++ [
      (act M "B" "browser")
      (act MS "F" "fileManager")
      (act M "O" "files")
    ]
    # VMs, vault credential picker, cross-VM clipboard bridge (one-shot)
    ++ [
      (act M "M" "vmMenu")
      (act MS "M" "vmSelect")
      (act M "P" "vault")
      (act MS "P" "clipBridge")
      (act MS "R" "routerConsole")
    ]
    # Panels
    ++ [
      (act MS "B" "bluetooth")
      (act MS "A" "audioPanel")
      (act MS "T" "todo")
    ]
    # Audio, brightness, vibrancy, monitors, mouse focus
    ++ [
      (act M "F1" "mute")
      (act M "F2" "volumeDown")
      (act M "F3" "volumeUp")
      (act M "F7" "brightnessDown")
      (act M "F8" "brightnessUp")
      (act MS "F7" "vibrancyDown")
      (act MS "F8" "vibrancyUp")
      (act M "F9" "monitorLayout")
      (act MC "M" "toggleMouseFocus")
    ]
    # Screenshot
    ++ [(exec M "F12" ''grim -g "$(slurp)" ~/screenshots/$(date +%Y%m%d_%H%M%S).png'')]
    # Wallpaper
    ++ [
      (act M "W" "wallpaper")
      (act MS "W" "wallpaperBlack")
    ]
    # Lock / Suspend / Session menu / Exit
    ++ [
      (act MS "E" "lock")
      (act MS "S" "suspend")
      (act MS "Q" "powerMenu")
      (act [mod "CTRL" "SHIFT"] "E" "exit")
    ]
    # Focus (arrows)
    ++ map (d: bind M d {focus.direction = d;}) ["left" "down" "up" "right"]
    # Layout
    ++ [
      (bind M "F" {"window.fullscreen".mode = "fullscreen";})
      (bind MS "SPACE" {"window.float" = {};})
      (bind M "R" {submap = "resize";})
    ]
    # Gaps
    ++ [
      (act MS "up" "gapsInnerUp")
      (act MS "down" "gapsInnerDown")
      (act MS "right" "gapsOuterUp")
      (act MS "left" "gapsOuterDown")
    ]
    # Special workspace (scratchpad)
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
in {
  inherit binds;
  submaps.resize =
    lib.concatLists (lib.mapAttrsToList (k: d: let
        step =
          {
            left = [(-10) 0];
            right = [10 0];
            up = [0 (-10)];
            down = [0 10];
          }.${
            d
          };
      in [
        (resize k (builtins.elemAt step 0) (builtins.elemAt step 1))
        (resize d (builtins.elemAt step 0) (builtins.elemAt step 1))
      ])
      dirs)
    ++ [
      {
        key = "escape";
        dispatch.submap = "reset";
      }
      {
        key = "Return";
        dispatch.submap = "reset";
      }
    ];
}
