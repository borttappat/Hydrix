# Hydrix QuickShell UI Suite options (hydrix.quickshell.*).
#
# Imported by lib/default.nix in optionsModules so host, VM, router and supply
# configurations can all evaluate machine files that set hydrix.quickshell.*.
{
  config,
  lib,
  ...
}: let
  gl = config.hydrix.glitch;

  # hydrix.quickshell.<module>.overrideDir: that module's fork (./qml-dir.nix).
  moduleOverrideDir = module:
    lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Directory of QML files for the ${module} only, laid over its files (Hydrix's
        theming/quickshell/modules.nix lists them) after overrideDir: every file in it is
        used, its own new files included, and a file it lacks stays Hydrix's. `hydrix fork quickshell-${module}` sets it to the config's
        local/quickshell-${module}/.
      '';
    };
in {
  options.hydrix.quickshell = {
    overrideDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Optional directory of QML files overlaid on top of Hydrix's built-in QuickShell
        QML suite: any file present here replaces the corresponding default QML file, in every
        module that uses it. `hydrix fork quickshell` sets it to the config's local/quickshell/.
        To change one module alone, use its overrideDir (hydrix.quickshell.bar.overrideDir,
        `hydrix fork quickshell-bar`, and so on).
      '';
    };

    dashboard = {
      overrideDir = moduleOverrideDir "dashboard";

      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "The QuickShell desktop dashboard (left half of the screen).";
      };

      preview =
        lib.mkEnableOption ''
          the hydrix preview dashboard command for windowed or live-QML testing'';

      monitors = lib.mkOption {
        type = lib.types.enum ["all" "internal"];
        default = "internal";
        description = ''
          Which monitors get a dashboard: every connected output, or only
          internal panels (outputs named eDP-*, LVDS-* or DSI-*). Ignored
          while workspace is set.
        '';
      };

      workspace = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = 1;
        description = ''
          Show the dashboard only on this workspace, on whichever monitor
          currently has it, and keep tiled windows on that workspace out of
          the dashboard's half. null: on every workspace of the monitors
          picked by monitors.
        '';
      };

      blocks = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.strMatching "[a-z0-9][a-z0-9-]*";
              description = "Identifier of the block (unique).";
            };
            title = lib.mkOption {
              type = lib.types.str;
              description = "Title shown in the block's header.";
            };
            command = lib.mkOption {
              type = lib.types.str;
              example = lib.literalExpression ''"''${myScript}/bin/my-block"'';
              description = ''
                Shell command run every 10 seconds (5 s timeout) that prints one JSON
                object: `visible` (default true), `aside` (header text on the right),
                `empty` (shown when there are no items) and `items`, a list of
                `{ label, when, title, text }` (all optional strings). Rows glitch when
                they change, like the built-in blocks. Output that is not a JSON object
                leaves the block hidden.
              '';
            };
          };
        });
        default = [];
        description = ''
          Extra dashboard blocks from the config, in the right column between TODO
          and WEATHER, in list order.
        '';
      };

      git.extraRepos = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        example = {Hydrix = "/home/user/Hydrix";};
        description = ''
          Extra repositories (label -> absolute path) for the dashboard's git
          block, on top of hydrix.paths.configDir and hydrix.repos.entries.
        '';
      };

      weather.locations = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Label shown in the weather block.";
            };
            latitude = lib.mkOption {
              type = lib.types.float;
              description = "Latitude in decimal degrees.";
            };
            longitude = lib.mkOption {
              type = lib.types.float;
              description = "Longitude in decimal degrees.";
            };
          };
        });
        default = [];
        description = "Locations for the dashboard's weather block (Open-Meteo via router VM).";
      };

      lockscreen = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            The VMS and NETWORK blocks on the hyprlock lockscreen, left and right
            of the clock on every monitor.
          '';
        };
        fontSize = lib.mkOption {
          type = lib.types.ints.positive;
          default = builtins.floor ((config.hydrix.graphical.font.size or 11) * 3 / 2);
          defaultText = lib.literalExpression "hydrix.graphical.font.size * 3 / 2";
          description = "Font size of the lockscreen blocks, in hyprlock's logical px.";
        };
        opacity = lib.mkOption {
          type = lib.types.numbers.between 0 1;
          default = 0;
          description = "Opacity of the lockscreen blocks' optional color0 background (0 = no background, floating text).";
        };
      };

      graphs = {
        height = lib.mkOption {
          type = lib.types.ints.positive;
          default = 72;
          description = "Height in px of each embedded dashboard history graph (CPU, RAM, TRAFFIC).";
        };
        cpuThresholdPct = lib.mkOption {
          type = lib.types.numbers.nonnegative;
          default = 2.0;
          description = "Minimum 2-minute window peak (% of total host CPU) for a VM to be plotted on the CPU graph.";
        };
        ramThresholdMb = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 256;
          description = "Minimum 2-minute window peak resident RAM (MB) for a VM to be plotted on the RAM graph.";
        };
        trafficThresholdBytes = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 1024;
          description = "Minimum 2-minute window peak combined rx+tx rate (bytes/s) for a VM to be plotted on the TRAFFIC graph.";
        };
      };

      glitch = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = gl.enable or false;
          defaultText = lib.literalExpression "config.hydrix.glitch.enable";
          description = ''
            Glitch updated or added rows on VMS, EXIT NODES, GIT, TODO, config
            blocks and WEATHER (NETWORK, TRAFFIC, CPU and RAM never glitch). Also respects
            hydrix.glitch.bursts and runtime ~/.config/hydrix/glitch.conf.
          '';
        };
        bursts = lib.mkOption {
          type = lib.types.bool;
          default = gl.bursts or true;
          defaultText = lib.literalExpression "config.hydrix.glitch.bursts";
          description = "Declared default for runtime bursts (overridable via hydrix glitch off|on|toggle).";
        };
        frames = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = gl.frames or 6;
          defaultText = lib.literalExpression "config.hydrix.glitch.frames";
          description = "Number of frames in each row-update glitch burst (0 disables bursts).";
        };
        frameMs = lib.mkOption {
          type = lib.types.ints.positive;
          default = gl.frameMs or 30;
          defaultText = lib.literalExpression "config.hydrix.glitch.frameMs";
          description = "Milliseconds per glitch frame.";
        };
        strength = lib.mkOption {
          type = lib.types.float;
          default = 1.0;
          description = "Burst scale for updated or added rows (1.0 matches the bar's pill glitches).";
        };
      };
    };

    bar = {
      overrideDir = moduleOverrideDir "bar";

      hostNetwork.enable = lib.mkOption {
        type = lib.types.bool;
        default =
          (config.hydrix.isHost or false)
          && (config.hydrix.gate.enable or false)
          && (config.hydrix.router.type or "none") != "none";
        defaultText = lib.literalExpression ''
          config.hydrix.isHost && config.hydrix.gate.enable
            && config.hydrix.router.type != "none"'';
        description = ''
          The HOST ONLINE / HOST OFFLINE pill right of the workspaces: whether the host
          network gate is open (microvm-gate running, `hydrix isolate off`) or closed.
        '';
      };

      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the QuickShell status bar (the Hyprland bar).";
      };

      preview = lib.mkEnableOption ''
        the hydrix preview bar command to test bar changes without
        restarting the live bar'';

      menus.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Dropdown menus under the bar's pills: a click on SHARDS lists the running VMs with
          their usage, CPU and RAM show the dashboard's history graphs. A menu's data is only
          fetched while it is open.
        '';
      };

      powerProfileCommand = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "power-mode get";
        description = ''
          Command printing the current power profile for the PWR pill: performance, balanced,
          powersave, cooldown, or any other name (shown in capitals). null reads
          powerprofilesctl, then the ACPI platform profile.
        '';
      };

      power = {
        modes = lib.mkOption {
          type = lib.types.listOf (lib.types.strMatching "[a-z][a-z0-9-]*");
          default = ["powersave" "balanced" "performance"];
          example = ["powersave" "balanced" "performance" "cooldown"];
          description = "The modes the PWR menu offers, in order.";
        };
        setCommand = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default =
            if config.services.power-profiles-daemon.enable or false
            then "powerprofilesctl set"
            else null;
          defaultText = lib.literalExpression ''"powerprofilesctl set" with power-profiles-daemon, else null'';
          example = "power-mode-request";
          description = ''
            Command the PWR menu runs with the chosen mode appended, as the user (no
            terminal, so no sudo prompt). null: the menu shows the modes but cannot switch.
          '';
        };
      };

      barType = lib.mkOption {
        type = lib.types.enum ["monobar" "dualbar"];
        default = "monobar";
        description = "monobar (single top bar) or dualbar (top + bottom bars).";
      };

      glitch = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = gl.enable or false;
          defaultText = lib.literalExpression "config.hydrix.glitch.enable";
          description = "Enable pill glitches (also respects hydrix glitch off|on|toggle).";
        };
        bursts = lib.mkOption {
          type = lib.types.bool;
          default = gl.bursts or true;
          defaultText = lib.literalExpression "config.hydrix.glitch.bursts";
          description = "Declared default for runtime bursts.";
        };
        frames = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = gl.frames or 6;
          defaultText = lib.literalExpression "config.hydrix.glitch.frames";
          description = "Frames per pill glitch burst.";
        };
        frameMs = lib.mkOption {
          type = lib.types.ints.positive;
          default = gl.frameMs or 30;
          defaultText = lib.literalExpression "config.hydrix.glitch.frameMs";
          description = "Milliseconds per glitch frame.";
        };
        strength = lib.mkOption {
          type = lib.types.float;
          default = 1.0;
          description = "Burst scale for pill glitches.";
        };
      };
    };

    notifications = {
      overrideDir = moduleOverrideDir "notifications";

      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable the QuickShell floating notification center.";
      };

      daemon = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Run QuickShell as the org.freedesktop.Notifications D-Bus daemon with
          card popups (disables hydrix-glitch notifications and swaync). Leave
          false to keep hydrix-glitch's custom background notification titles
          while using QuickShell for the Mod+Shift+N notification center.
        '';
      };

      preview = lib.mkEnableOption ''
        the hydrix preview notify command to test QuickShell notifications
        without disabling swaync or hydrix-glitch notifications'';

      popups = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Show floating top-right QuickShell card popups (only used when daemon = true).";
      };

      glitch = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = gl.enable or false;
          defaultText = lib.literalExpression "config.hydrix.glitch.enable";
          description = "Glitch arriving notification cards (respects hydrix glitch off|on|toggle).";
        };
        bursts = lib.mkOption {
          type = lib.types.bool;
          default = gl.bursts or true;
          defaultText = lib.literalExpression "config.hydrix.glitch.bursts";
          description = "Declared default for runtime bursts.";
        };
        frames = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = gl.frames or 6;
          defaultText = lib.literalExpression "config.hydrix.glitch.frames";
          description = "Frames per notification glitch burst.";
        };
        frameMs = lib.mkOption {
          type = lib.types.ints.positive;
          default = gl.frameMs or 30;
          defaultText = lib.literalExpression "config.hydrix.glitch.frameMs";
          description = "Milliseconds per glitch frame.";
        };
        strength = lib.mkOption {
          type = lib.types.float;
          default = 1.0;
          description = "Burst scale for arriving notification cards.";
        };
      };
    };

    launcher = {
      overrideDir = moduleOverrideDir "launcher";

      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          The QuickShell launcher as hydrix.graphical.ui.launcher.menu, Hydrix's
          menu behind hydrix-menu. Off: the config sets the menu itself.
        '';
      };

      preview = lib.mkEnableOption ''
        the hydrix preview launcher command to test the QuickShell launcher
        without making it the menu'';

      showTerminalApps = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Include Terminal=true desktop entries in drun mode (false shows graphical apps only).";
      };

      excludeIds = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["gvim.desktop" "kitty.desktop" "kitty-open.desktop"];
        description = "Desktop entry IDs hidden from drun mode.";
      };

      glitch = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = gl.enable or false;
          defaultText = lib.literalExpression "config.hydrix.glitch.enable";
          description = "Enable opening glitch on the launcher panel (respects hydrix glitch off|on|toggle).";
        };
        bursts = lib.mkOption {
          type = lib.types.bool;
          default = gl.bursts or true;
          defaultText = lib.literalExpression "config.hydrix.glitch.bursts";
          description = "Declared default for runtime bursts.";
        };
        openFrames = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = gl.launcher.openFrames or gl.frames or 6;
          defaultText = lib.literalExpression "config.hydrix.glitch.launcher.openFrames";
          description = "Frames per opening glitch burst.";
        };
        closeFrames = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = gl.launcher.closeFrames or 5;
          defaultText = lib.literalExpression "config.hydrix.glitch.launcher.closeFrames";
          description = "Frames per closing glitch burst (0 closes immediately).";
        };
        frameMs = lib.mkOption {
          type = lib.types.ints.positive;
          default = gl.frameMs or 30;
          defaultText = lib.literalExpression "config.hydrix.glitch.frameMs";
          description = "Milliseconds per glitch frame.";
        };
        strength = lib.mkOption {
          type = lib.types.float;
          default = gl.launcher.strength or 0.5;
          defaultText = lib.literalExpression "config.hydrix.glitch.launcher.strength";
          description = "Burst scale for the launcher panel.";
        };
      };
    };

    popups = {
      overrideDir = moduleOverrideDir "popups";

      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Enable the unified floating QuickShell popup suite (help, bluetooth,
          audio, wallpaper, vault, vms, files, power).
        '';
      };

      glitch = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = gl.enable or false;
          defaultText = lib.literalExpression "config.hydrix.glitch.enable";
          description = "Enable launcher-matched open/close glitch bursts on popups.";
        };
        bursts = lib.mkOption {
          type = lib.types.bool;
          default = gl.bursts or true;
          defaultText = lib.literalExpression "config.hydrix.glitch.bursts";
          description = "Declared default for runtime bursts.";
        };
      };
    };
  };
}
