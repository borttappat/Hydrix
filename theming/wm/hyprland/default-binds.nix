# Hydrix's default bind set: stock Hyprland binds plus every Hydrix function, by name, for
# hydrix.hyprland.binds (hyprland.nix sets each field with mkDefault). A config changes one
# bind by its name (`browser.key = "W";`), drops one (`todo.enable = false;`) or adds its
# own under a new name. A bind for a Hydrix function is named after its action
# (hydrix.hyprland.actions), so it keeps working when Hydrix changes the script behind it.
{lib}: let
  mod = "SUPER";
  M = [mod];
  MS = [mod "SHIFT"];
  MC = [mod "CTRL"];
  # name = { mods; key; action }, the name being the action's
  acts = mods: keys:
    lib.mapAttrs (action: key: {inherit mods key action;}) keys;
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
  cap = s: lib.toUpper (builtins.substring 0 1 s) + builtins.substring 1 (-1) s;

  binds =
    # Terminal, launcher, focus, help
    acts M {
      terminal = "Return"; # the workspace's VM, else the host
      floatTerminal = "S";
      apps = "D";
      focusMenu = "F4";
      help = "I";
      # Browser in the workspace's VM; file & PDF browser
      browser = "B";
      files = "O";
      # VMs, vault credential picker
      vmMenu = "M";
      vault = "P";
      # Audio, brightness, monitors
      mute = "F1";
      volumeDown = "F2";
      volumeUp = "F3";
      brightnessDown = "F7";
      brightnessUp = "F8";
      monitorLayout = "F9";
      wallpaper = "W";
    }
    // acts MS {
      hostTerminal = "Return";
      hostApps = "D";
      notifyPanel = "N";
      fileManager = "F";
      vmSelect = "M";
      clipBridge = "P"; # cross-VM clipboard bridge (one-shot)
      routerConsole = "R";
      # Panels
      bluetooth = "B";
      audioPanel = "A";
      todo = "T";
      vibrancyDown = "F7";
      vibrancyUp = "F8";
      wallpaperBlack = "W";
      # Session
      lock = "E";
      suspend = "S";
      powerMenu = "Q";
      # Gaps
      gapsInnerUp = "up";
      gapsInnerDown = "down";
      gapsOuterUp = "right";
      gapsOuterDown = "left";
    }
    // acts MC {toggleMouseFocus = "M";}
    // acts [mod "CTRL" "SHIFT"] {exit = "E";}
    // {
      close = {
        mods = M;
        key = "Q";
        dispatch."window.close" = {};
      };
      screenshot = {
        mods = M;
        key = "F12";
        exec = ''grim -g "$(slurp)" ~/screenshots/$(date +%Y%m%d_%H%M%S).png'';
      };
      # Layout
      fullscreen = {
        mods = M;
        key = "F";
        dispatch."window.fullscreen".mode = "fullscreen";
      };
      float = {
        mods = MS;
        key = "SPACE";
        dispatch."window.float" = {};
      };
      resizeMode = {
        mods = M;
        key = "R";
        dispatch.submap = "resize";
      };
      # Special workspace (scratchpad)
      moveToSpecial = {
        mods = MS;
        key = "minus";
        dispatch."window.move".workspace = "special";
      };
      toggleSpecial = {
        mods = M;
        key = "minus";
        dispatch."workspace.toggle_special" = "";
      };
      # Mouse: move/resize windows, scroll through workspaces
      mouseMove = {
        mods = M;
        key = "mouse:272";
        dispatch."window.drag" = {};
        mouse = true;
      };
      mouseResize = {
        mods = M;
        key = "mouse:273";
        dispatch."window.resize" = {};
        mouse = true;
      };
      workspaceNext = {
        mods = M;
        key = "mouse_down";
        dispatch.focus.workspace = "e+1";
      };
      workspacePrev = {
        mods = M;
        key = "mouse_up";
        dispatch.focus.workspace = "e-1";
      };
    }
    # Focus (arrows): focusLeft, ...
    // lib.listToAttrs (map (d: {
      name = "focus${cap d}";
      value = {
        mods = M;
        key = d;
        dispatch.focus.direction = d;
      };
    }) ["left" "down" "up" "right"])
    # Workspaces, and moving the window there (0 is 10): workspace1, moveToWorkspace1, ...
    // lib.listToAttrs (lib.concatMap (n: let
      key = toString (lib.mod n 10);
    in [
      {
        name = "workspace${toString n}";
        value = {
          mods = M;
          inherit key;
          dispatch.focus.workspace = n;
        };
      }
      {
        name = "moveToWorkspace${toString n}";
        value = {
          mods = MS;
          inherit key;
          dispatch."window.move".workspace = n;
        };
      }
    ]) (lib.range 1 10));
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
