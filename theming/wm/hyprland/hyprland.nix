# Hyprland Home Manager Configuration — Framework Layer
#
# Config files are written as plain writable files via home.activation so the
# user can edit them live between rebuilds. Rebuild always overwrites with the
# current Nix values.
#
# Split:
#   ~/.config/hypr/hydrix-generated.lua   - framework layer, always regenerated
#       colors preamble, monitor, keyboard, gaps/border/rounding/opacity/shadow (from
#       hydrix.graphical.*), framework exec-once, VM rules, rules for Hydrix surfaces
#   ~/.config/hypr/hyprland.lua           - user layer, editable freely
#       requires hydrix-generated; preferences from components/hyprland-settings and
#       the config; binds from hydrix.hyprland.binds (components/hyprland-binds)
#   ~/.config/hypr/hyprlock.conf          - lockscreen (session.nix; hydrix fork hyprlock)
#       sources colors-lock.conf and hyprlock-widgets.conf, which stay Hydrix's
#
# Keyboard layout is driven by hydrix.graphical.keyboard options — set in machines/<serial>.nix.
# VM window routing and border colors are generated from hydrix.networking.vmRegistry at build time.
#
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  cfg = config.hydrix.graphical;
  hyprlandPkg = config.programs.hyprland.package;

  gaps = config.hydrix.graphical.ui.gaps or 10;

  # Changes when a VM is added or its focusBorder changes, so home-manager
  # restarts the units that render the registry into Hyprland rules.
  registryHash = builtins.hashString "sha256" (builtins.toJSON (
    config.hydrix.networking.vmRegistry // config.hydrix.networking.infraVmRegistry
  ));

  clipGuardPlugin = pkgs.hyprlandPlugins.mkHyprlandPlugin {
    pluginName = "hypr-clip-guard";
    version = "0.6.0";
    src = ./plugins/hypr-clip-guard;
    nativeBuildInputs = [pkgs.cmake];
    meta.description = "VM clipboard isolation for Hyprland";
    meta.license = lib.licenses.mit;
  };

  hyprInternalOutput = cfg.scaling.hyprInternalOutput or "eDP-1";
  hyprInternalScale = cfg.scaling.hyprInternalScale or null;

  vmRegistry = config.hydrix.networking.vmRegistry or {};
  vmWindowRules = lib.concatLists (lib.mapAttrsToList (key: v:
    lib.optional ((v.hasDisplay or true) && v.workspace != null) {
      match.title = "^\\[${key}\\].*";
      workspace = toString v.workspace;
    })
  vmRegistry);

  # Hyprland matches match:title against the whole title (RE2 FullMatch), so every title
  # pattern here ends in .* to act as a prefix match.
  # VM windows cannot fullscreen, maximize or focus themselves, and cannot grab host keybinds.
  # Titled windows ("[<key>] ", set by the host's waypipe client) are covered from the moment
  # they open; hypr-clip-guard covers untitled ones by process (suppressed events, hydrix-vm tag).
  vmKeys = lib.attrNames (lib.filterAttrs (_: v: (v.hasDisplay or true) && v.workspace != null) vmRegistry);
  vmTitles = "^\\[(${lib.concatStringsSep "|" vmKeys})\\].*";
  vmGuardRules = lib.optionals (vmKeys != []) [
    {
      match.title = vmTitles;
      suppress_event = "fullscreen maximize activate activatefocus fullscreenoutput";
    }
    {
      match.title = vmTitles;
      no_shortcuts_inhibit = true;
    }
    {
      match.tag = "hydrix-vm";
      no_shortcuts_inhibit = true;
    }
  ];

  workspaceColors = config.hydrix.hyprland.workspaceColors;
  workspaceColorRules =
    lib.mapAttrsToList (ws: color: {
      match.workspace = ws;
      border_color = "rgba(${color})";
    })
    workspaceColors;

  # Active border is a gradient: first stop (per-VM or host color) -> baseColor.
  focusCfg = config.hydrix.vmThemeSync.focusDaemon;
  borderColors = import ./border-colors.nix {inherit config lib pkgs;};

  xwaylandEnabled = config.hydrix.hyprland.xwayland.enable;

  # hydrix.glitch.windows (theming/glitch, drawn by hydrix-glitch). A new window
  # opens at full size, where its glitch is drawn, and a closing one fades out at full
  # size, like the windows filling its space. With the panel opening style it fades
  # in over the first half of its burst, as the menu; with the whole-window style
  # it stays nearly transparent for the burst over it. Set before the user's
  # animations, which leave these children alone when they set `fade` or `windows`.
  glitch = config.hydrix.glitch;
  glitchWindows = glitch.enable && glitch.indicator.enable && (glitch.windows.open || glitch.windows.focus || glitch.windows.fill);

  # ── Generated config file (framework layer) ───────────────────────────────
  # Always regenerated on rebuild. User should not edit this file; edit hyprland.lua instead.
  render = import ./render.nix {inherit lib;};

  # ── Named actions ─────────────────────────────────────────────────────────
  # The stable names user binds point at (`dispatch = { action = "vault"; }`); the
  # command behind each may change between Hydrix releases.
  qs = config.hydrix.quickshell;
  popups = qs.popups.enable or false;
  term = config.hydrix.terminal;
  audio =
    if config.hydrix ? audio && config.hydrix.audio ? cli
    then "${config.hydrix.audio.cli}/bin/audio"
    else "audio";
  # Helpers off PATH, by store path (hydrix.hyprland.scripts).
  scripts = config.hydrix.hyprland.scripts;
  colorHooks = config.hydrix.graphical.colorHooks;
  wsApp = scripts.wsApp or "shard run";
  vmFileManager = "${wsApp} ${term} -e ${config.hydrix.fileManager}";
  needsPopups = what: ''${pkgs.libnotify}/bin/notify-send "Hydrix" "${what} needs hydrix.quickshell.popups.enable"'';
  popup = name: what:
    if popups
    then "hydrix-qs-${name}"
    else needsPopups what;

  # A hydrix command by store path, so a bind needs neither PATH nor the old name.
  cliCmds = config.hydrix.cli.commands;
  hydrixCmd = name: args:
    if cliCmds ? ${name}
    then "${cliCmds.${name}.run}${lib.optionalString (args != "") " ${args}"}"
    else "hydrix ${name}${lib.optionalString (args != "") " ${args}"}";

  defaultActions = {
    terminal = "${wsApp} ${term}";
    hostTerminal = term;
    floatTerminal = "${hyprFloatTerminal}/bin/hypr-float-terminal";
    apps = scripts.apps or "hydrix-apps";
    hostApps = "${scripts.apps or "hydrix-apps"} --host";
    focusMenu = hydrixCmd "focus" "menu";
    help =
      if popups
      then "hydrix-qs-help"
      else "hydrix-notify-panel";
    notifyPanel =
      if qs.notifications.enable or false
      then "hydrix-qs-notify-panel"
      else "hydrix-notify-panel";
    browser = "${wsApp} firefox";
    vmMenu =
      if popups
      then "hydrix-qs-vms"
      else scripts.vmSelect or "vm-select";
    vmSelect = scripts.vmSelect or "vm-select";
    vault =
      if popups
      then "hydrix-qs-vault"
      else "vault-pick";
    # The bridge is gone (a paste key pastes across VMs); kept a release so binds evaluate.
    clipBridge = ''${pkgs.libnotify}/bin/notify-send -a clipboard "The clipboard bridge is gone" "Paste in the other VM with Ctrl+V or a middle click"'';
    files =
      if popups
      then "hydrix-qs-files"
      else vmFileManager;
    fileManager = vmFileManager;
    wallpaper =
      if popups
      then "hydrix-qs-wallpaper"
      else hydrixCmd "colors" "random";
    wallpaperBlack = "wallpaper-black";
    bluetooth = popup "bluetooth" "The Bluetooth panel";
    audioPanel = popup "audio" "The audio panel";
    todo =
      if qs.dashboard.enable or false
      then "hydrix-qs-todo"
      else "${term} --class hypr-float --title todo -e hydrix todo";
    routerConsole = "${term} --class hypr-float -e shard -c router";
    mute = "${audio} mute";
    volumeDown = "${audio} volume -";
    volumeUp = "${audio} volume +";
    brightnessDown = "${hydrixBrightnessHypr}/bin/hydrix-brightness-hypr -";
    brightnessUp = "${hydrixBrightnessHypr}/bin/hydrix-brightness-hypr +";
    vibrancyDown = "${hydrixVibrancyHypr}/bin/hydrix-vibrancy-hypr -";
    vibrancyUp = "${hydrixVibrancyHypr}/bin/hydrix-vibrancy-hypr +";
    monitorLayout = hydrixCmd "display" "layout gui";
    toggleMouseFocus = hydrixCmd "display" "mouse-focus";
    gapsInnerUp = hydrixCmd "display" "gaps inner plus 5";
    gapsInnerDown = hydrixCmd "display" "gaps inner minus 5";
    gapsOuterUp = hydrixCmd "display" "gaps outer plus 5";
    gapsOuterDown = hydrixCmd "display" "gaps outer minus 5";
    lock = hydrixCmd "lock" "";
    powerMenu =
      if popups
      then "hydrix-qs-power"
      else hydrixCmd "lock" "";
    suspend = "systemctl suspend";
    exit = "hydrix session exit";
  };

  # A bind's `{ action = "<name>"; }` becomes `{ exec = "<command>"; }` before rendering.
  actions = config.hydrix.hyprland.actions;
  resolveBind = b:
    if b.dispatch ? action
    then let
      name = b.dispatch.action;
      combo = lib.concatStringsSep " + " ((b.mods or []) ++ [b.key]);
    in
      b
      // {
        dispatch.exec =
          actions.${name}
          or (throw "hydrix.hyprland: the bind ${combo} uses unknown action \"${name}\"; known actions: ${lib.concatStringsSep ", " (builtins.attrNames actions)}");
      }
    else b;
  # hydrix.hyprland.binds by name, as the renderer's list. A list in
  # hydrix.hyprland.config.binds (the old interface) replaces all of them.
  bindCombo = b: lib.concatStringsSep " + " (b.mods ++ [b.key]);
  keyedBinds = lib.mapAttrsToList (name: b: {
    inherit (b) mods key locked repeating mouse release;
    dispatch =
      if b.dispatch != null
      then b.dispatch
      else if b.exec != null
      then {inherit (b) exec;}
      else if b.action != null
      then {inherit (b) action;}
      else throw "hydrix.hyprland.binds.${name} (${bindCombo b}) needs action, exec or dispatch";
  }) (lib.filterAttrs (_: b: b.enable) config.hydrix.hyprland.binds);
  listBinds = config.hydrix.hyprland.config.binds;
  sharedCombos = let
    enabled = lib.filterAttrs (_: b: b.enable) config.hydrix.hyprland.binds;
    byCombo = lib.groupBy (n: bindCombo enabled.${n}) (builtins.attrNames enabled);
  in
    lib.filterAttrs (_: names: builtins.length names > 1) byCombo;
  # Every active bind, for `hydrix binds` and the help popup (hydrix.hyprland.bindList).
  keyName = k:
    {
      "mouse:272" = "LMB";
      "mouse:273" = "RMB";
      "mouse:274" = "MMB";
      mouse_down = "Wheel down";
      mouse_up = "Wheel up";
      SPACE = "Space";
      space = "Space";
      escape = "Esc";
      minus = "-";
      left = "Left";
      right = "Right";
      up = "Up";
      down = "Down";
    }
    .${
      k
    }
    or (
      if builtins.stringLength k == 1
      then lib.toUpper k
      else k
    );
  modName = m:
    {
      SUPER = "Mod";
      SHIFT = "Shift";
      CTRL = "Ctrl";
      CONTROL = "Ctrl";
      ALT = "Alt";
    }
    .${
      lib.toUpper m
    }
    or m;
  # Named binds pick dispatch, else exec, else action; a list bind has only dispatch.
  bindInfo = submap: name: b: let
    d = b.dispatch or null;
    exec =
      if d != null
      then d.exec or null
      else b.exec or null;
    action =
      if d != null
      then d.action or null
      else if exec == null
      then b.action or null
      else null;
    dName = builtins.head (builtins.attrNames d ++ ["?"]);
    dArg = d.${dName} or {};
  in {
    inherit name submap;
    keys = lib.concatStringsSep "+" (map modName (b.mods or []) ++ [(keyName b.key)]);
    description = b.description or null;
    cmd =
      if action != null
      then actions.${action} or null
      else exec;
    does =
      if action != null
      then "action ${action}"
      else if exec != null
      then exec
      else if dArg == {} || dArg == ""
      then dName
      else "${dName} ${builtins.toJSON dArg}";
  };
  bindList =
    (
      if listBinds != []
      then lib.imap1 (i: bindInfo null "bind${toString i}") listBinds
      else let
        on = lib.filterAttrs (_: b: b.enable) config.hydrix.hyprland.binds;
      in
        map (n: bindInfo null n on.${n}) (lib.naturalSort (builtins.attrNames on))
    )
    ++ lib.concatLists (lib.mapAttrsToList (sm: l: lib.imap1 (i: bindInfo sm "${sm}${toString i}") l)
      config.hydrix.hyprland.config.submaps);
  bindsJson = pkgs.writeText "hydrix-binds.json" (builtins.toJSON bindList);
  bindsCmd = pkgs.writeShellScript "hydrix-binds" ''
    if [ "''${1:-}" = "--json" ]; then
      exec ${pkgs.jq}/bin/jq . ${bindsJson}
    fi
    ${pkgs.jq}/bin/jq -r --arg q "''${1:-}" '
      .[]
      | select($q == "" or ([.name, .keys, .does, (.description // "")]
          | map(ascii_downcase) | any(contains($q | ascii_downcase))))
      | [(if .submap then .submap + ": " else "" end) + .keys, .name, (.description // .does)]
      | @tsv' ${bindsJson} | ${pkgs.util-linux}/bin/column -t -s "$(printf '\t')"
  '';

  userModel = let
    m = config.hydrix.hyprland.config;
  in
    m
    // {
      binds = map resolveBind (
        if listBinds != []
        then listBinds
        else keyedBinds
      );
      submaps = lib.mapAttrs (_: map resolveBind) m.submaps;
    };

  # ── Settings derived from Hydrix options ──────────────────────────────────
  # Wiring, not preference: each follows a hydrix.graphical.* option, so a user changes
  # the option, not these lines. The user layer loads after this file and can still set
  # any key itself.
  ui = config.hydrix.graphical.ui;
  kb = config.hydrix.graphical.keyboard;
  barType = config.hydrix.quickshell.bar.barType or "monobar";
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;
  shadowRange = builtins.floor (4 * ui.shadow.strength + 0.5);
  shadowAlpha = lib.fixedWidthString 2 "0" (lib.toHexString (lib.min 255 (builtins.floor (64 * ui.shadow.strength + 0.5))));

  derivedSettings = {
    general = {
      gaps_in = (gaps + 1) / 2;
      gaps_out = {
        top = 0;
        right = gaps;
        bottom =
          if barType == "monobar"
          then gaps
          else 0;
        left = gaps;
      };
      border_size = ui.border;
      "col.active_border" = render.mkRaw "hydrix_colors.active_border";
      "col.inactive_border" = render.mkRaw "hydrix_colors.inactive_border";
    };
    # rounding_power 4 makes a window corner read like ui.panelRadius on panels.
    decoration = {
      rounding = ui.cornerRadius;
      rounding_power = 4;
      active_opacity = ui.opacity.active;
      inactive_opacity = ui.opacity.inactive;
      shadow = {
        enabled = shadowOn;
        range = shadowRange;
        render_power = 2;
        color = "rgba(000000${shadowAlpha})";
      };
    };
    input =
      if kb.xkbFile != null
      then {kb_file = "${kb.xkbFile}";}
      else
        {kb_layout = kb.layout;}
        // lib.optionalAttrs (kb.variant != "") {kb_variant = kb.variant;}
        // lib.optionalAttrs (kb.xkbOptions != "") {kb_options = kb.xkbOptions;};
    misc.allow_session_lock_restore = true;
    ecosystem.no_update_news = true;
  };

  # Floating terminals Hydrix opens (hypr-float-terminal, router console, todo) and
  # hydrix.hyprland.hideBorderOnSingleWindow.
  derivedWindowRules =
    [
      {
        match.class = "^(hypr-float)$";
        float = true;
        size = "800 550";
      }
      {
        match.class = "^(hypr-float)$";
        opacity = "1.0 override";
      }
    ]
    ++ lib.optional config.hydrix.hyprland.hideBorderOnSingleWindow {
      match = {
        float = false;
        workspace = "w[tv1]";
      };
      border_size = 0;
    };

  # Hydrix's own surfaces animate themselves; translucent overlays (ui.opacity.overlay)
  # get blur behind them.
  derivedLayerRules =
    map (ns: {
      match.namespace = "^(${ns})$";
      no_anim = true;
    }) ["quickshell-dashboard" "quickshell-bar" "quickshell-notifications" "quickshell-launcher" "quickshell-todo" "quickshell-popup" "hydrix-glitch-indicator" "hydrix-glitch-console"]
    ++ lib.concatLists (lib.mapAttrsToList (app: namespaces: let
      o = ui.opacity.overlayOverrides.${app} or ui.opacity.overlay;
    in
      lib.optionals (o < 1.0) (map (ns: {
          match.namespace = "^(${ns})$";
          blur = true;
          ignore_alpha = o - 0.05;
        })
        namespaces)) {
      launcher = ["quickshell-launcher"];
      notifications = ["swaync-notification-window" "swaync-control-center"];
    });

  generatedModel = {
    # Border colours, written at runtime by hypr-apply-colors from wal; these fallbacks
    # hold on first boot before colors.lua exists. Rules for live VM labels that differ
    # from their key (engagement-named task slots) come from waypipe-connect.
    preamble = ''
      hydrix_colors = { active_border = "rgba(7aa2f7ff)", inactive_border = "rgba(1a1b26ff)" }
      pcall(require, "colors")
    '';
    raw = ''
      pcall(require, "vm-labels")
    '';

    monitors =
      lib.optional (hyprInternalScale != null) {
        output = hyprInternalOutput;
        position = "0x0";
        scale = hyprInternalScale;
      }
      ++ [
        {
          output = "";
          scale = "1";
        }
      ];

    # Clipboard isolation.
    plugins = ["${clipGuardPlugin}/lib/hypr-clip-guard.so"];

    # HYPRLAND_INSTANCE_SIGNATURE goes to systemd so hypr-vm-borders-init and other
    # WantedBy services can call hyprctl without needing exec-once.
    execOnce = [
      "systemctl --user set-environment HYPRLAND_INSTANCE_SIGNATURE=$HYPRLAND_INSTANCE_SIGNATURE"
      (scripts.pushDisplayMode or "vm-push-display-mode")
      (scripts.connectAll or "waypipe-connect-all")
    ];

    # Per-VM active border colours are set on focus by hypr-focus-daemon, not by
    # window rules here: a per-window rule would override the daemon's gradient.
    windowRules =
      derivedWindowRules
      ++ vmWindowRules
      ++ vmGuardRules
      ++ workspaceColorRules
      # Steam game windows and fullscreen surfaces: no blur, full opacity, so the
      # compositor skips that work on those frames.
      ++ lib.optionals xwaylandEnabled (map (match: {
          inherit match;
          no_blur = true;
          opacity = "1.0 override";
        }) [
          {class = "^(steam_app_.*)$";}
          {fullscreen = true;}
        ]);

    # hydrix.glitch.windows: a whole window's capture has no blur behind it, so
    # Hyprland blurs behind that overlay as behind the window, only where it draws.
    # Focus and border bursts draw only what they change, over the window itself.
    layerRules =
      derivedLayerRules
      ++ lib.optionals glitchWindows [
        {
          match.namespace = "^(hydrix-glitch-window(-whole)?)$";
          no_anim = true;
        }
        {
          match.namespace = "^(hydrix-glitch-window-whole)$";
          blur = true;
          ignore_alpha = 0.01;
        }
      ];

    # Panel: the window fades in over the first half of its burst, as the menu.
    # Window: it stays nearly transparent under its capture's burst. hydrix-glitch
    # retimes fadeIn to windows.open_frames.
    curves = lib.optionalAttrs (glitchWindows && glitch.windows.open) {
      hydrixGlitchIn = [1 0 1 0];
      hydrixFadeIn = [0 0 1 1];
    };
    animations = lib.optionals (glitchWindows && glitch.windows.open) (let
      effFrameMs = lib.max 10 (builtins.floor (glitch.frameMs / glitch.speed + 0.5));
    in [
      {
        leaf = "windowsIn";
        speed = glitch.frames * effFrameMs / 100.0;
        style = "popin 100%";
      }
      {
        leaf = "windowsOut";
        speed = glitch.frames * effFrameMs / 100.0;
        style = "popin 100%";
      }
      (
        if glitch.windows.openStyle == "panel"
        then {
          leaf = "fadeIn";
          speed = glitch.windows.openFrames * effFrameMs / 200.0;
          curve = "hydrixFadeIn";
        }
        else {
          leaf = "fadeIn";
          speed = glitch.windows.openFrames * effFrameMs / 100.0;
          curve = "hydrixGlitchIn";
        }
      )
    ]);

    settings = lib.recursiveUpdate derivedSettings {
      misc = {
        disable_hyprland_logo = true;
        disable_splash_rendering = true;
        background_color = "rgba(000000ff)";
        # Config files are rewritten via activation, which already triggers its own
        # explicit reload; the implicit inotify-based reload is redundant and can race it.
        disable_autoreload = true;
        # hyprland-launch supervises Hyprland in place of start-hyprland.
        disable_watchdog_warning = true;
      };
      # XWayland on (hydrix.hyprland.xwayland.enable): apps render at the physical
      # resolution, not the lower logical one under fractional scaling. Off: no X server.
      xwayland =
        if xwaylandEnabled
        then {force_zero_scaling = true;}
        else {enabled = false;};
    };
  };

  generatedLuaText = render.renderLua generatedModel;
  hyprlandGeneratedFile = pkgs.writeText "hypr-hydrix-generated.lua" generatedLuaText;

  # ── Scripts ──────────────────────────────────────────────────────────────────

  hyprApplyColors = pkgs.writeShellScriptBin "hypr-apply-colors" ''
    WAL="$HOME/.cache/wal/colors.sh"
    HYPR_OUT="$HOME/.config/hypr/colors.lua"

    # Files below that hyprland.lua sources; a reload is only needed when one changes.
    _sum_sourced() {
      ${pkgs.coreutils}/bin/cat "$HYPR_OUT" "$HOME/.config/hypr/vm-labels.lua" \
        2>/dev/null | ${pkgs.coreutils}/bin/cksum
    }
    _sum_before=$(_sum_sourced)

    if [ -f "$WAL" ]; then
      . "$WAL"
    else
      color0="#0c0c0c"; color1="#bf616a"; color2="#88c0d0"; color3="#ebcb8b"; color4="#7aa2f7"; color6="#5e81ac"; color7="#d8dee9"; color8="#4c566a"
    fi

    # Host active border: hostColor -> baseColor gradient (indirect wal keys).
    _host_key="${focusCfg.hostColor}"; _base_key="${focusCfg.baseColor}"
    _host="''${!_host_key:-$color4}"; _base="''${!_base_key:-$color4}"

    mkdir -p "$(dirname "$HYPR_OUT")"
    printf 'hydrix_colors = {\n  active_border = { colors = { "rgba(%sff)", "rgba(%sff)" }, angle = %s },\n  inactive_border = "rgba(%sff)",\n}\n' \
      "''${_host#\#}" "''${_base#\#}" "${toString focusCfg.gradientAngle}" "''${color0#\#}" > "$HYPR_OUT"

    LOCK_OUT="$HOME/.config/hypr/colors-lock.conf"
    mkdir -p "$(dirname "$LOCK_OUT")"
    printf '$lockBg = rgba(%sff)\n$lockFg = rgba(%sff)\n$lockAccent = rgba(%sff)\n$lockWrong = rgba(%sff)\n' \
      "''${color0#\#}" "''${color7#\#}" "''${color4#\#}" "''${color1#\#}" > "$LOCK_OUT"

    ${hyprVmBorders}/bin/hypr-vm-borders refresh
    ${lib.optionalString (scripts ? labelRules) "${scripts.labelRules} || true"}
    # Window colours are setprop overrides, which a reload keeps: recolour them first so the
    # old palette is never drawn after the reload.
    ${hyprFocusDaemon}/bin/hypr-focus-daemon reapply
    # hyprimate-sync applies its values live (hyprctl eval), no reload needed for them.
    ${lib.optionalString (scripts ? hyprimateSync) "${scripts.hyprimateSync} || true"}
    # Reload only when a file hyprland.lua sources changed, or the caller says a config file
    # changed (HYDRIX_HYPR_RELOAD, the rebuild): every reload re-lays out the monitors and
    # makes plugins rebuild their state, a visible hitch for nothing when the colours are
    # the same (every login, re-applying the current scheme).
    _sum_after=$(_sum_sourced)
    if [ "$_sum_before" != "$_sum_after" ] || [ -n "''${HYDRIX_HYPR_RELOAD:-}" ]; then
      ${pkgs.hyprland}/bin/hyprctl reload 2>/dev/null || true
    fi
  '';

  hydrixBrightnessHypr = pkgs.writeShellScriptBin "hydrix-brightness-hypr" ''
    STEP=10
    MONITOR=$(${pkgs.hyprland}/bin/hyprctl monitors -j \
      | ${pkgs.jq}/bin/jq -r '.[] | select(.focused) | .name')
    if [ -z "$MONITOR" ]; then exit 1; fi
    if [[ "$MONITOR" == eDP-* ]]; then
      case "$1" in
        +) ${pkgs.brightnessctl}/bin/brightnessctl set +''${STEP}% ;;
        -) ${pkgs.brightnessctl}/bin/brightnessctl set ''${STEP}%- ;;
        *) exit 1 ;;
      esac
    else
      DISPLAY_NUM=$(${pkgs.ddcutil}/bin/ddcutil detect --brief 2>/dev/null \
        | ${pkgs.gnugrep}/bin/grep -E "^Display [0-9]+" \
        | while IFS= read -r line; do
            NUM=$(echo "$line" | grep -oE "[0-9]+")
            DRMSYS=$(ls /sys/class/drm/card*-"$MONITOR" 2>/dev/null | head -1 || true)
            [ -n "$DRMSYS" ] && echo "$NUM" && break
          done)
      if [ -z "$DISPLAY_NUM" ]; then exit 1; fi
      case "$1" in
        +) ${pkgs.ddcutil}/bin/ddcutil --display "$DISPLAY_NUM" setvcp 10 + $STEP ;;
        -) ${pkgs.ddcutil}/bin/ddcutil --display "$DISPLAY_NUM" setvcp 10 - $STEP ;;
        *) exit 1 ;;
      esac
    fi
  '';

  hydrixVibrancyHypr = pkgs.writeShellScriptBin "hydrix-vibrancy-hypr" ''
        STEP=5
        STATE_DIR="$HOME/.cache/hydrix"
        STATE_FILE="$STATE_DIR/vibrancy"
        SHADER_FILE="$STATE_DIR/vibrancy.glsl"
        MONITOR=$(${pkgs.hyprland}/bin/hyprctl monitors -j \
          | ${pkgs.jq}/bin/jq -r '.[] | select(.focused) | .name')
        [ -z "$MONITOR" ] && exit 1
        if [[ "$MONITOR" != eDP-* ]]; then
          DISPLAY_NUM=$(${pkgs.ddcutil}/bin/ddcutil detect --brief 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep -E "^Display [0-9]+" \
            | while IFS= read -r line; do
                NUM=$(echo "$line" | grep -oE "[0-9]+")
                DRMSYS=$(ls /sys/class/drm/card*-"$MONITOR" 2>/dev/null | head -1 || true)
                [ -n "$DRMSYS" ] && echo "$NUM" && break
              done)
          if [ -n "$DISPLAY_NUM" ]; then
            case "$1" in
              +) ${pkgs.ddcutil}/bin/ddcutil --display "$DISPLAY_NUM" setvcp 8A + $STEP 2>/dev/null && exit 0 ;;
              -) ${pkgs.ddcutil}/bin/ddcutil --display "$DISPLAY_NUM" setvcp 8A - $STEP 2>/dev/null && exit 0 ;;
              *) exit 1 ;;
            esac
          fi
        fi
        mkdir -p "$STATE_DIR"
        CURRENT=$(cat "$STATE_FILE" 2>/dev/null); : "''${CURRENT:=100}"
        case "$1" in
          +) NEW=$(( CURRENT + STEP * 2 )) ;;
          -) NEW=$(( CURRENT - STEP * 2 )) ;;
          *) exit 1 ;;
        esac
        [ "$NEW" -lt 0 ] && NEW=0; [ "$NEW" -gt 200 ] && NEW=200
        echo "$NEW" > "$STATE_FILE"
        SAT=$(${pkgs.gawk}/bin/awk "BEGIN { printf \"%.4f\", $NEW / 100.0 }")
        cat > "$SHADER_FILE" <<'GLSL'
    #version 300 es
    precision mediump float;
    in vec2 v_texcoord;
    uniform sampler2D tex;
    out vec4 fragColor;
    void main() {
        vec4 col = texture(tex, v_texcoord);
        float luma = dot(col.rgb, vec3(0.299, 0.587, 0.114));
        col.rgb = mix(vec3(luma), col.rgb, SAT_VALUE);
        fragColor = col;
    }
    GLSL
        ${pkgs.gnused}/bin/sed -i "s/SAT_VALUE/$SAT/" "$SHADER_FILE"
        _shader="$SHADER_FILE"
        [ "$NEW" -eq 100 ] && _shader=""
        ${pkgs.hyprland}/bin/hyprctl eval "hl.config({ decoration = { screen_shader = '$_shader' } })" >/dev/null 2>&1
        ${pkgs.libnotify}/bin/notify-send -a vibrancy "Vibrancy $NEW%" "Window saturation" --urgency=low
  '';

  hyprVmBorders = pkgs.writeShellScriptBin "hypr-vm-borders" ''
    REGISTRY=/etc/hydrix/vm-registry.json
    CONF=$HOME/.config/hypr/vm-borders.lua
    STATE=$HOME/.config/hypr/vm-borders-enabled
    source ${borderColors}
    _generate() {
      local base
      base=$(_border_base)
      while IFS=' ' read -r key color; do
        echo "hl.window_rule({ match = { tag = \"vm-$key\" }, border_color = $(_lua_grad "$(_rgba "$color")" "$base") })"
      done < <(${pkgs.jq}/bin/jq -r 'to_entries[] | select(.value.focusBorder != null) | "\(.key) \(.value.focusBorder)"' "$REGISTRY")
    }
    _apply_keyword() {
      while IFS= read -r rule; do
        ${pkgs.hyprland}/bin/hyprctl eval "$rule" >/dev/null 2>&1 || true
      done < <(_generate)
    }
    _tag_existing() {
      while IFS=$'\t' read -r addr name; do
        ${pkgs.hyprland}/bin/hyprctl dispatch "hl.dsp.window.tag({ tag = '+vm-$name', window = 'address:$addr' })" >/dev/null 2>&1 || true
      done < <(${pkgs.hyprland}/bin/hyprctl clients -j \
        | ${pkgs.jq}/bin/jq -r '.[] | select(.title | test("^\\[[a-z]")) | [.address, (.title | capture("^\\[(?<n>[^\\]]+)\\]").n)] | @tsv')
    }
    case "''${1:-toggle}" in
      init)
        mkdir -p "$(dirname "$CONF")"
        if [[ ! -f "$CONF" ]]; then _generate > "$CONF"; touch "$STATE"
        elif [[ -f "$STATE" ]]; then _generate > "$CONF"; fi
        if [[ -f "$STATE" ]]; then _tag_existing; _apply_keyword; fi ;;
      # The rules carry wal's baseColor, so hypr-apply-colors rewrites them before its reload.
      refresh) [[ -f "$STATE" ]] && _generate > "$CONF" || true ;;
      on)  mkdir -p "$(dirname "$CONF")"; _generate > "$CONF"; touch "$STATE"; _tag_existing; _apply_keyword ;;
      off) : > "$CONF"; rm -f "$STATE"; ${pkgs.hyprland}/bin/hyprctl reload 2>/dev/null || true ;;
      toggle) [[ -f "$STATE" ]] && exec "$0" off || exec "$0" on ;;
      status) [[ -f "$STATE" ]] && echo "on" || echo "off" ;;
      *) echo "Usage: hypr-vm-borders [on|off|toggle|status|init|refresh]" >&2; exit 1 ;;
    esac
  '';

  # hydrix borders: the focus-override marker hypr-focus-daemon, swaync and glitch read (old
  # name hydrix-focus), and the static per-VM rules of hypr-vm-borders (static ...).
  glitchCli = config.hydrix.glitch.tools.cli or null;
  bordersCmd = pkgs.writeShellScript "hydrix-borders" ''
    MARKER="$HOME/.cache/hydrix/focus-override-active"
    mkdir -p "$(dirname "$MARKER")"

    status() {
      if [ -f "$MARKER" ]; then
        echo "Border override: ON"
      else
        echo "Border override: OFF"
      fi
    }

    # Hyprland: immediately re-apply border color for the focused window
    # using the new override state. The daemon checks the marker on every
    # subsequent focus event, so only the current window needs a nudge.
    # Notification borders follow the same state.
    signal_hyprland() {
      if [[ -n "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
        ${hyprFocusDaemon}/bin/hypr-focus-daemon reapply 2>/dev/null || true
      fi
      ${lib.concatMapStrings (n: lib.optionalString (colorHooks ? ${n}) "(${colorHooks.${n}.command}) 2>/dev/null || true\n") ["swaync" "glitch"]}
    }

    case "''${1:-status}" in
      static)
        shift
        exec ${hyprVmBorders}/bin/hypr-vm-borders "''${1:-status}"
        ;;
      on)
        touch "$MARKER"
        echo "Border override: ON"
        signal_hyprland
        ;;
      off)
        rm -f "$MARKER"
        echo "Border override: OFF"
        signal_hyprland
        ;;
      toggle)
        if [ -f "$MARKER" ]; then
          rm -f "$MARKER"
          echo "Border override: OFF"
        else
          touch "$MARKER"
          echo "Border override: ON"
        fi
        signal_hyprland
        ;;
      status)
        status
        ;;
      *)
        echo "Usage: hydrix borders [status|on|off|toggle] | static [status|on|off|toggle]"
        exit 1
        ;;
    esac
  '';

  hyprFloatTerminal = pkgs.writeShellScriptBin "hypr-float-terminal" ''
    STATE_FILE="/tmp/hypr_float_state"
    X_OFFSET=50; Y_OFFSET=50; MAX_WINDOWS=5; WIN_W=800; WIN_H=550
    # Use the focused monitor -- more reliable for keybinds than cursor position.
    # hyprctl returns physical pixels for width/height; divide by scale for logical coords,
    # since movewindowpixel exact works in logical pixel space.
    MON_JSON=$(${pkgs.hyprland}/bin/hyprctl monitors -j 2>/dev/null \
      | ${pkgs.jq}/bin/jq '[.[] | select(.focused)] | .[0]')
    [ -z "$MON_JSON" ] || [ "$MON_JSON" = "null" ] && exit 1
    MON_X=$(printf '%s' "$MON_JSON" | ${pkgs.jq}/bin/jq '.x')
    MON_Y=$(printf '%s' "$MON_JSON" | ${pkgs.jq}/bin/jq '.y')
    MON_W=$(printf '%s' "$MON_JSON" | ${pkgs.jq}/bin/jq '(.width / .scale) | floor')
    MON_H=$(printf '%s' "$MON_JSON" | ${pkgs.jq}/bin/jq '(.height / .scale) | floor')
    INIT_X=$(( (MON_W - WIN_W) / 2 - MAX_WINDOWS * X_OFFSET / 2 ))
    INIT_Y=$(( (MON_H - WIN_H) / 2 - MAX_WINDOWS * Y_OFFSET / 2 ))
    [ "$INIT_X" -lt 50 ] && INIT_X=50; [ "$INIT_Y" -lt 50 ] && INIT_Y=50
    WS=$(${pkgs.hyprland}/bin/hyprctl activeworkspace -j 2>/dev/null | ${pkgs.jq}/bin/jq '.id')
    NFLOAT=$(${pkgs.hyprland}/bin/hyprctl clients -j 2>/dev/null \
      | ${pkgs.jq}/bin/jq --argjson ws "$WS" '[.[] | select(.workspace.id == $ws and .floating)] | length')
    # State file: saved_count MON_X MON_Y CUR_X CUR_Y -- reset when monitor changes
    if [ -f "$STATE_FILE" ]; then read -r saved_count SAVED_MON_X SAVED_MON_Y CUR_X CUR_Y < "$STATE_FILE"
    else saved_count=0 SAVED_MON_X="" SAVED_MON_Y=""; fi
    if [ "''${NFLOAT:-0}" -eq 0 ] || [ "''${SAVED_MON_X}" != "$MON_X" ] || [ "''${SAVED_MON_Y}" != "$MON_Y" ]; then
      saved_count=0 CUR_X=$((MON_X + INIT_X)) CUR_Y=$((MON_Y + INIT_Y))
    else
      saved_count=$(( saved_count + 1 ))
      NX=$(( CUR_X + X_OFFSET )); NY=$(( CUR_Y + Y_OFFSET ))
      MAX_X=$(( MON_X + MON_W - WIN_W - 50 )); MAX_Y=$(( MON_Y + MON_H - WIN_H - 50 ))
      if [ "$saved_count" -gt "$MAX_WINDOWS" ] || [ "$NX" -gt "$MAX_X" ] || [ "$NY" -gt "$MAX_Y" ]; then
        saved_count=1 CUR_X=$((MON_X + INIT_X)) CUR_Y=$((MON_Y + INIT_Y))
      else CUR_X=$NX CUR_Y=$NY; fi
    fi
    printf '%s %s %s %s %s\n' "$saved_count" "$MON_X" "$MON_Y" "$CUR_X" "$CUR_Y" > "$STATE_FILE"
    TITLE="hypr-float-$$"
    alacritty --class hypr-float --title "$TITLE" &
    for _ in $(seq 30); do
      sleep 0.1
      ADDR=$(${pkgs.hyprland}/bin/hyprctl clients -j 2>/dev/null \
        | ${pkgs.jq}/bin/jq -r --arg t "$TITLE" '.[] | select(.title == $t) | .address' | head -1)
      [ -n "$ADDR" ] && break
    done
    [ -n "$ADDR" ] && ${pkgs.hyprland}/bin/hyprctl dispatch "hl.dsp.window.move({ x = $CUR_X, y = $CUR_Y, window = 'address:$ADDR' })" >/dev/null 2>&1 || true
  '';

  # Reads the event log hypr-clip-guard writes itself, one JSON line per decision, as it makes
  # it ($XDG_RUNTIME_DIR/hydrix-clipguard/events.jsonl). Nothing has to run in the background:
  # the plugin records every copy, delivery (allowed or blocked, with the rule) and paste-key
  # grant for the whole session, and this only formats and follows the file.
  clipLog = pkgs.writeShellApplication {
    name = "clip-log";
    runtimeInputs = [pkgs.jq pkgs.coreutils];
    text = ''
      usage() {
        cat <<'USAGE'
      clip-log: hypr-clip-guard's clipboard decisions, as the compositor made them

        clip-log              last 50 events, then follow new ones
        clip-log -a           everything since login (and the rotated file), then follow
        clip-log -n N         last N events, then follow
        clip-log --once       print and exit instead of following
        clip-log --blocked    only blocked deliveries
        clip-log --json       raw JSON lines
        clip-log --path       print the log file's path

      Each line: time, result, event, source -> recipient (process), and why.
      Events: copy/copy-pri (a new selection), data (Ctrl+V clipboard),
      pri (middle-click selection), wlr/ext (clipboard managers),
      *-init (a clipboard manager connecting), clear, bridge-*, start, stop.
      Lines with !! mean the log itself is incomplete.
      USAGE
      }

      dir="''${XDG_RUNTIME_DIR:?XDG_RUNTIME_DIR is not set}/hydrix-clipguard"
      log="$dir/events.jsonl"
      lines=50
      all=0
      follow=1
      json=0
      blocked=0
      while [ $# -gt 0 ]; do
        case "$1" in
          -a | --all) all=1 ;;
          -n) lines="''${2:?-n needs a number}"; shift ;;
          --once) follow=0 ;;
          --json) json=1 ;;
          --blocked) blocked=1 ;;
          --path) echo "$log"; exit 0 ;;
          -h | --help) usage; exit 0 ;;
          *) usage >&2; exit 1 ;;
        esac
        shift
      done
      case "$lines" in
        "" | *[!0-9]*) echo "clip-log: -n takes a number" >&2; exit 1 ;;
      esac

      if [ ! -e "$log" ]; then
        echo "clip-log: no log at $log" >&2
        echo "hypr-clip-guard writes it from its first event; a Hyprland session started" >&2
        echo "before the plugin had logging needs a restart (hydrix session exit, log in again)." >&2
        [ "$follow" = 1 ] || exit 1
        echo "Waiting for it..." >&2
      fi

      source_lines() {
        if [ "$all" = 1 ]; then
          [ -e "$log.1" ] && cat "$log.1"
          if [ "$follow" = 1 ]; then tail -n +1 -F "$log" 2>/dev/null; else cat "$log" 2>/dev/null; fi
        elif [ "$follow" = 1 ]; then
          tail -n "$lines" -F "$log" 2>/dev/null
        else
          tail -n "$lines" "$log" 2>/dev/null
        fi
      }

      color=0
      [ -t 1 ] && color=1

      # Raw lines go through fromjson? so a damaged line is shown, not fatal. Across lines
      # the filter tracks seq and lost per session: a gap or a rising lost count means the
      # file is missing events, and says so.
      # shellcheck disable=SC2016
      source_lines | jq -nrR --unbuffered \
        --argjson json "$json" --argjson blocked "$blocked" --argjson color "$color" '
        def c($code; $s): if $color == 1 then "\u001b[\($code)m\($s)\u001b[0m" else $s end;
        def res($r):
          if $r == "allowed" then c("32"; "ALLOWED")
          elif $r == "blocked" then c("1;31"; "BLOCKED")
          else c("2"; "info   ") end;
        def pad($n): tostring | . + (" " * ([0, $n - length] | max));
        foreach (inputs | . as $raw | (fromjson? // {bad: $raw})) as $e (
          {session: null, seq: null, lost: 0, out: []};
          .out = []
          | if $e.bad != null then .out = [c("1;33"; "!! unreadable log line: \($e.bad)")]
            else
              (if .session == $e.session and .seq != null and $e.seq != .seq + 1 then
                 .out += [c("1;33"; "!! \($e.seq - .seq - 1) event(s) missing from the log before seq \($e.seq)")]
               else . end)
              | (if .session == $e.session and ($e.lost // 0) > .lost then
                   .out += [c("1;33"; "!! the plugin could not write \(($e.lost) - .lost) event(s) to this file")]
                 elif .session != $e.session and ($e.lost // 0) > 0 then
                   .out += [c("1;33"; "!! \($e.lost) event(s) of this session were not written to the file")]
                 else . end)
              | (if .session != null and .session != $e.session then
                   .out += [c("2"; "-- new Hyprland session \($e.session)")]
                 else . end)
              | .session = $e.session | .seq = $e.seq | .lost = ($e.lost // 0)
              | if $blocked == 1 and $e.result != "blocked" then .
                elif $json == 1 then .out += [$e | tojson]
                else
                  .out += [
                    ($e.time | sub("T"; " ")) + "  " + res($e.result) + "  " + ($e.event | pad(9))
                    + "  " + $e.src + " -> " + $e.dst
                    + (if ($e.proc // "") != "" then " (\($e.proc) \($e.pid))" elif $e.pid > 0 then " (pid \($e.pid))" else "" end)
                    + (if ($e.why // "") != "" then "  " + c("2"; $e.why) else "" end)
                  ]
                end
            end;
          .out[]
        )'
    '';
  };

  hyprFocusDaemon = pkgs.writeShellScriptBin "hypr-focus-daemon" ''
    source ${borderColors}
    HC=${pkgs.hyprland}/bin/hyprctl
    JQ=${pkgs.jq}/bin/jq
    _grad() { echo "rgba($1) rgba($(_border_base)) $BORDER_ANGLE"; }
    # Appends one setprop (window $1, property $2, colour $3) to the caller's batch, $cmd.
    _setprop() {
      cmd="$cmd ; dispatch hl.dsp.window.set_prop({ prop = '$2', value = 'skip $3', window = 'address:$1' })"
    }
    # "<address> <profile>" per client ($1: only that address), profile empty for host
    # windows. A VM window's tag (vm-<key>, set by hypr-clip-guard from its process) wins
    # over the title, which a VM window may leave empty.
    _clients() {
      $HC clients -j 2>/dev/null | $JQ -r --arg a "''${1:-}" '.[] | select($a == "" or .address == $a)
        | "\(.address) \(([.tags[]? | select(startswith("vm-")) | sub("^vm-"; "") | rtrimstr("*")][0])
            // ((.title // "") | capture("^\\[(?<p>[^\\]]+)\\]").p) // "")"' 2>/dev/null
    }
    # Every window carries its own active colour (setprop), set when it opens, so focusing
    # it fades straight to that colour. Hyprland fades from the current colour to the new
    # target on every change, so a colour corrected after focus visibly restarts the fade.
    # The global col.active_border stays the host gradient from colors.lua.
    # Hyprland's setprop (0.55 to 0.57 at least) skips the first token of a colour value,
    # hence "skip"; a version without that bug drops it as an invalid colour.
    declare -A _set=()
    _assign() {
      local cmd="" addr profile g
      while read -r addr profile; do
        [ -n "$addr" ] || continue
        if [ -n "$profile" ]; then g=$(_grad "$(_border_vm "$profile")"); else g=$(_grad "$(_border_host)"); fi
        [ "''${_set[$addr]:-}" = "$g" ] && continue
        _set[$addr]=$g
        _setprop "$addr" active_border_color "$g"
      done
      [ -n "$cmd" ] && $HC --batch "''${cmd# ; }" >/dev/null 2>&1 || true
    }
    _assign_all() {
      _set=()
      _assign < <(_clients)
    }
    # Only where no reload just set it from colors.lua: a border config update re-lays out
    # every monitor's windows.
    _set_global() {
      $HC eval "hl.config({ general = { col = { active_border = $(_lua_grad "$(_border_host)" "$(_border_base)") } } })" >/dev/null 2>&1 || true
    }
    # No window is focused on the focused workspace: every window on a visible workspace gets
    # the neutral border, the inactive-border colour (wal color0, as written by
    # hypr-apply-colors), as both its active and inactive colour. Hyprland 0.55 can draw one
    # of them as focused, and gives them an inactive colour equal to their last active
    # gradient while no window has focus; a setprop override outranks both. Their own active
    # colours come back with the next focused window.
    _neutral=0
    _apply_neutral() {
      local neutral cmd="" a
      neutral="rgba($(_wal color0 1a1b26ff))"
      for a in $($HC clients -j 2>/dev/null | $JQ -r \
          --argjson vis "$($HC monitors -j 2>/dev/null | $JQ -c '[.[].activeWorkspace.id]')" \
          '.[] | select(.workspace.id as $w | $vis | index($w)) | .address' 2>/dev/null); do
        [ "''${_set[$a]:-}" = "$neutral" ] && continue
        _set[$a]=$neutral
        _setprop "$a" active_border_color "$neutral"
        _setprop "$a" inactive_border_color "$neutral"
      done
      [ -n "$cmd" ] && $HC --batch "''${cmd# ; }" >/dev/null 2>&1 || true
      _neutral=1
    }
    # Inactive overrides from _apply_neutral keep the old color0 after a colorscheme change.
    _refresh_inactive() {
      local neutral cmd="" a
      neutral="rgba($(_wal color0 1a1b26ff))"
      for a in $($HC clients -j 2>/dev/null | $JQ -r '.[].address' 2>/dev/null); do
        _setprop "$a" inactive_border_color "$neutral"
      done
      [ -n "$cmd" ] && $HC --batch "''${cmd# ; }" >/dev/null 2>&1 || true
    }
    # Hyprland keeps its last real window as "active" when focus moves to an
    # empty workspace -- no activewindow event fires, so check on every
    # workspace/monitor-focus event too whether the reported active window is
    # actually on the now-focused workspace.
    _recompute() {
      local aw aw_ws active_ws addr
      aw=$($HC activewindow -j 2>/dev/null)
      aw_ws=$(printf '%s' "$aw" | $JQ -r '.workspace.id // empty' 2>/dev/null)
      addr=$(printf '%s' "$aw" | $JQ -r '.address // empty' 2>/dev/null)
      active_ws=$($HC activeworkspace -j 2>/dev/null | $JQ -r '.id // empty')
      if [ -z "$aw_ws" ] || [ "$aw_ws" != "$active_ws" ]; then
        _apply_neutral
      elif [ "$_neutral" = 1 ]; then
        _neutral=0
        _assign < <(_clients)
      else
        # Normally a no-op: catches a window whose tag or title arrived after it opened.
        _assign < <(_clients "$addr")
      fi
    }
    _sig() {
      local sig="''${HYPRLAND_INSTANCE_SIGNATURE:-}"
      if [ -z "$sig" ]; then
        sig=$(ls "''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr/" 2>/dev/null | head -1)
      fi
      echo "$sig"
    }
    case "''${1:-}" in
      reapply) _set_global; _refresh_inactive; _assign_all; _recompute ;;
      *)
        SIG=$(_sig)
        [ -z "$SIG" ] && exit 1
        SOCKET="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr/$SIG/.socket2.sock"
        while true; do
          _set_global
          _assign_all
          _recompute
          # -u: socket to stdout only. Never reading stdin keeps the daemon running when it is
          # started from a terminal (a background job reading the tty gets stopped).
          # Process substitution keeps the loop, and _set with it, in this shell.
          while IFS= read -r _line; do
            case "$_line" in
              openwindow\>\>*) _a=''${_line#openwindow>>}; _assign < <(_clients "0x''${_a%%,*}") ;;
              closewindow\>\>*) unset "_set[0x''${_line#closewindow>>}]"; continue ;;
              # A reload (hypr-apply-colors on every colour change) brings new colours.
              configreloaded*) _refresh_inactive; _assign_all ;;
            esac
            _recompute
          done < <(${pkgs.socat}/bin/socat -u "UNIX-CONNECT:$SOCKET" - 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep --line-buffered -E '^(activewindow|workspace|focusedmon|configreloaded|openwindow|closewindow|windowtitlev2)>>')
          sleep 1
        done ;;
    esac
  '';
in
  lib.mkIf (cfg.enable && config.hydrix.hyprland.enable) {
    # The user layer (hydrix.hyprland.config, set in the user's modules) loads the
    # framework layer first.
    # The default binds and preferences: components/hyprland-binds, components/hyprland-settings.
    hydrix.hyprland.config.preamble = lib.mkBefore "require(\"hydrix-generated\")\n";

    warnings =
      lib.optional (listBinds != []) "hydrix.hyprland.config.binds is set: that list replaces every bind, Hydrix's defaults included, and hydrix.hyprland.binds is ignored. Move your binds to hydrix.hyprland.binds, changing or adding only the ones that differ from Hydrix's (hydrix news, 2026-12-22-keyed-binds)."
      ++ lib.optional (listBinds == [] && sharedCombos != {}) "hydrix.hyprland.binds: binds on the same keys, all of which fire: ${lib.concatStringsSep "; " (lib.mapAttrsToList (c: ns: "${c} (${lib.concatStringsSep ", " ns})") sharedCombos)}. Set enable = false on the ones you don't want.";

    hydrix.hyprland.actions = lib.mapAttrs (_: lib.mkDefault) defaultActions;

    hydrix.hyprland.bindList = bindList;
    hydrix.cli.commands.binds = {
      run = "${bindsCmd}";
      description = "List the Hyprland binds: keys, name, what each does";
      usage = ''
        binds [<text>]            every active bind, or those whose keys, name or
                                  command contain <text>
        binds --json              the same list as JSON
      '';
    };

    # hydrix borders: the override colors and the static per-VM rules
    hydrix.cli.commands.borders = {
      run = "${bordersCmd}";
      description = "VM borders from wal colors or each VM's focusBorder";
      usage = ''
        borders [status|on|off|toggle]
                                  on: every VM takes its dynamicColorMap wal color; off: its
                                  focusBorder, where set
        borders static [status|on|off|toggle]
                                  window rules that keep each VM window's focusBorder when
                                  unfocused too
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 borders' -a 'status on off toggle static'
        complete -c hydrix -n '__hydrix_at 2 borders static' -a 'status on off toggle'
      '';
    };

    hydrix.hyprland.scripts = {
      floatTerminal = "${hyprFloatTerminal}/bin/hypr-float-terminal";
      applyColors = "${hyprApplyColors}/bin/hypr-apply-colors";
    };

    # The compositor first: colors.lua, borders and a reload when they changed.
    hydrix.graphical.colorHooks.hyprland = {
      command = ''[ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ] || ${hyprApplyColors}/bin/hypr-apply-colors'';
      order = 100;
    };

    hydrix.hyprland.rendered = {
      "hydrix-generated.lua" = generatedLuaText;
      "hyprland.lua" = render.renderLua userModel;
    };

    # Ensure ~/.config/hypr exists with correct ownership before home-manager runs.
    # On fresh machines the directory (or files within) can be created by root during
    # early system activation, causing home.activation.hyprlandGenerated to fail with EPERM.
    systemd.tmpfiles.rules = [
      "d /home/${username}/.config/hypr 0755 ${username} users -"
      "Z /home/${username}/.config/hypr - ${username} users -"
    ];

    environment.systemPackages = [
      clipLog
      pkgs.hypridle
      pkgs.swaybg
      pkgs.wl-clipboard
      pkgs.cliphist
    ];

    home-manager.users.${username} = {
      pkgs,
      config,
      lib,
      ...
    }: {
      # Enable Hyprland HM module for session/systemd integration.
      # Config file management is handled via home.activation below - not extraConfig.
      wayland.windowManager.hyprland = {
        enable = true;
        configType = "lua";
        # Home Manager overrides the portal's `hyprland` input, which
        # xdg-desktop-portal-hyprland 1.5 (with Hyprland 0.57) no longer has.
        portalPackage = let
          portal = pkgs.xdg-desktop-portal-hyprland;
        in
          if (lib.functionArgs portal.override) ? hyprland
          then portal
          else portal // {override = _: portal;};
        # Minimal comment suppresses HM's "no configuration" warning.
        # The actual config is written as a plain editable file by home.activation.
        extraConfig = "-- config written by home.activation - edit ~/.config/hypr/hyprland.lua";
      };

      # Prevent HM from creating a read-only hyprland config symlink.
      # Our activation writes a plain editable file instead.
      xdg.configFile."hypr/hyprland.conf" = lib.mkForce {enable = false;};
      xdg.configFile."hypr/hyprland.lua" = lib.mkForce {enable = false;};

      # Seed gap state files on first install / rebuild.
      home.activation.initHyprGaps = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/hypr"
        mkdir -p "$_dir"
        [[ -f "$_dir/gaps-inner" ]] || echo "${toString (gaps * 2)}" > "$_dir/gaps-inner"
        [[ -f "$_dir/gaps-outer" ]] || echo "${toString (gaps * 2)}" > "$_dir/gaps-outer"
      '';

      # Write the framework-generated config (VM routing, keyboard, monitor, colors require).
      # Skip write when content is unchanged: the nix store path is a content hash,
      # so comparing stamp -> path avoids a Hyprland reload on every rebuild when
      # nothing structural changed.
      home.activation.hyprlandGenerated = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/hypr"
        mkdir -p "$_dir"
        _stamp="$_dir/.hydrix-generated-stamp"
        # Loaded by hydrix-generated.lua (written by waypipe-connect at runtime);
        # an empty file avoids a failed pcall lookup on first boot.
        [ -e "$_dir/vm-labels.lua" ] || : > "$_dir/vm-labels.lua"
        # Clean up any legacy pre-0.57 hyprlang config files.
        rm -f "$_dir/hyprland.conf" "$_dir/hydrix-generated.conf" "$_dir/.hyprland-conf-stamp"
        if [ "$(cat "$_stamp" 2>/dev/null)" != "${hyprlandGeneratedFile}" ] || [ ! -e "$_dir/hydrix-generated.lua" ]; then
          # Unconditional, not just the symlink case: a stale root-owned or
          # read-only regular file here also makes cp fail with EACCES. rm
          # only needs write permission on $_dir, not on the target itself.
          rm -f "$_dir/hydrix-generated.lua"
          cp ${hyprlandGeneratedFile} "$_dir/hydrix-generated.lua"
          chmod u+w "$_dir/hydrix-generated.lua"
          echo "${hyprlandGeneratedFile}" > "$_stamp"
          hydrixHyprReload=1
        fi
      '';

      # Reload Hyprland after rebuild, only when a config file it reads actually
      # changed. Any activation step that rewrites such a file sets
      # hydrixHyprReload=1 and orders itself before this entry. Activation runs
      # from a system service without HYPRLAND_INSTANCE_SIGNATURE, so running
      # instances are discovered via XDG_RUNTIME_DIR (imported from the user
      # session by home-manager). Activation runs with pipefail, and hyprctl can fail against a
      # Hyprland of another version, so the pipeline never fails activation.
      home.activation.reloadHyprland = lib.hm.dag.entryAfter ["hyprlandGenerated"] ''
        if [ -n "''${hydrixHyprReload:-}" ]; then
          ${hyprlandPkg}/bin/hyprctl instances -j 2>/dev/null \
            | ${pkgs.jq}/bin/jq -r '.[] | "\(.instance) \(.pid)"' 2>/dev/null \
            | while read -r _sig _pid; do
            # A running Hyprland of another version (the rebuild that moves to Lua and 0.57,
            # or back) would load a config in a language it does not read: it keeps its
            # config until the next login. The version is in its binary's store path; a
            # Hyprland with file capabilities is not dumpable, so /proc/<pid>/exe is unreadable
            # and argv[0] (the store path it was started from) is read instead.
            _ver=$({ readlink "/proc/$_pid/exe" || head -zn1 "/proc/$_pid/cmdline"; } 2>/dev/null | ${pkgs.gnused}/bin/sed -nE 's#^/nix/store/[^-]+-hyprland-([0-9]+\.[0-9]+).*#\1#p')
            if [ "$_ver" != "${lib.versions.majorMinor hyprlandPkg.version}" ]; then
              echo "Hyprland ''${_ver:-?} is running, ${hyprlandPkg.version} was built: log in again for the new config"
              continue
            fi
            HYPRLAND_INSTANCE_SIGNATURE="$_sig" HYDRIX_HYPR_RELOAD=1 ${hyprApplyColors}/bin/hypr-apply-colors 2>/dev/null || true
          done || true
        fi
      '';

      # Focus border colours. A user service rather than exec-once: home-manager restarts it
      # when a rebuild changes it, and hyprland-session.target (restarted with every Hyprland
      # start) restarts it after a compositor restart.
      systemd.user.services.hypr-focus-daemon = {
        Unit = {
          Description = "Hyprland focus border colours (hypr-focus-daemon)";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          ExecStart = "${hyprFocusDaemon}/bin/hypr-focus-daemon";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };

      # VM window border rules - oneshot that seeds vm-borders.lua and applies
      # window rules for all VMs that have focusBorder set.
      systemd.user.services.hypr-vm-borders-init = {
        Unit = {
          Description = "Initialize Hyprland VM window border rules";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
          X-Registry = registryHash;
        };
        Service = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${hyprVmBorders}/bin/hypr-vm-borders init";
          Restart = "on-failure";
          RestartSec = 2;
        };
        Install.WantedBy = ["hyprland-session.target"];
      };
    };
  }
