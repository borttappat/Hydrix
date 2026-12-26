# The glitch look (options: theming/glitch/options.nix, hydrix.glitch).
#
# Everything draws with hydrix-ui (hydrix-ui/, Rust: the shared ui library,
# and hydrix-glitch), placed and sized like the Plymouth
# splash title (theming/boot/plymouth.nix), so a burst on the desktop lands where
# the splash's did. `hydrix glitch` is the command line: on/off/toggle
# (bursts), status, get/set (runtime settings), say, notify.
#
# - indicator (service hydrix-glitch): after each workspace switch the workspace
#   name (and its VM) shows for showMs where the splash title sits, glitched, then
#   fades. Once per login startupText. `hydrix glitch say [--top] TEXT` shows any text the same way
#   (queued; --top: top right, below the bar); shard sends VM start stages
#   through it (hydrix.microvmHost.statusCommand). A layer-shell surface over
#   everything that never takes input. Glitch colors: the text in wal color1,
#   ghosts and blocks in the window border gradient's two stops, the host's or the
#   VM's (border-colors.nix, hydrix borders included).
# - notifications: the indicator is the notification daemon instead of swaync:
#   host notifications bottom right, VM ones top right, all kept in
#   $XDG_RUNTIME_DIR/hydrix-notify until reboot; category hydrix-log ones only
#   there. `hydrix glitch notify list [N] | mute | unmute | size [+|-|SCALE] |
#   clear | status`; `hydrix-notify-panel` lists them in a floating terminal.
# - console: the same service shows a starting VM's console lines, small, above
#   the bottom title; shard pipes the VM's journal through `hydrix-glitch console
#   <vm>` (hydrix.microvmHost.consoleCommand) while it boots.
#   Once per login (console.loginSummary, user service
#   hydrix-glitch-login-summary) it lists the running VMs and the WiFi connection.
# - windows: the same service glitches new windows (windows.open), windows taking
#   focus (windows.focus) and windows filling a closed one's space (windows.fill),
#   as the launcher glitches in. The window's fade-in under it:
#   theming/wm/hyprland/hyprland.nix.
# - runtime settings: ~/.config/hydrix/glitch.conf holds the active values of what
#   can change without a rebuild (bursts, times, notification size, strengths,
#   frames, the move time; hydrix-ui/ui/src/local.rs), rewritten from the declared
#   ones at every activation (localSettings). bursts = false, or `hydrix-glitch
#   off`, keeps every surface and draws it clean; onToggle carries a runtime
#   switch to surfaces built from files.
# - login, lock: "LOGIN" in SDDM (hydrix.sddm.title) and "LOCKED" frames for
#   hyprlock (`tools.lockTitle`), rendered with the declared colors and again with
#   wal's whenever the colorscheme changes. SDDM's clock, date, field and options
#   burst live in the theme (hydrix.sddm.glitch), in the same colors.
# - splash: plymouth.nix. The launcher is QuickShell's (theming/quickshell/launcher.nix),
#   glitched with launcher.strength and its frame counts.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.glitch;
  ply = config.hydrix.plymouth;
  desktop = cfg.enable && config.hydrix.graphical.enable && config.hydrix.hyprland.enable;

  pkg = pkgs.callPackage ./hydrix-ui/package.nix {};
  # Values derived for other modules' options: below a user's lib.mkDefault
  # (1000), above the option's own default (1500), so any user setting wins.
  derived = lib.mkOverride 1200;
  onOff = b:
    if b
    then "on"
    else "off";
  # onToggle with $state, failures ignored.
  hooks =
    lib.concatMapStrings (h: ''
      ${h} "$state" || true
    '')
    cfg.onToggle;
  # The command line on PATH. on/off/toggle then run onToggle.
  cli = pkgs.writeShellScriptBin "hydrix-glitch" ''
    case "''${1:-}" in
      on | off | toggle)
        state=$(${pkg}/bin/hydrix-glitch "$1") || exit
        echo "bursts $state (until the next rebuild or reboot)"
        ${hooks}
        ;;
      *) exec ${pkg}/bin/hydrix-glitch "$@" ;;
    esac
  '';
  # One executable for hydrix.microvmHost.statusCommand: a stage shows on the
  # monitor showing that VM's workspace (HYDRIX_STATUS_VM), else the focused one.
  say = pkgs.writeShellScript "hydrix-glitch-say" ''
    exec ${pkg}/bin/hydrix-glitch say ''${HYDRIX_STATUS_VM:+--vm "$HYDRIX_STATUS_VM"} "$@"
  '';
  # And one for hydrix.microvmHost.consoleCommand.
  consoleCmd = pkgs.writeShellScript "hydrix-glitch-console" ''
    exec ${pkg}/bin/hydrix-glitch console "$@"
  '';
  # Once per login, in the console block: the running VMs (registry keys, by
  # CID), then the WiFi connection once known. A running router (any registry key
  # with "router" in it) is asked over router-stats-server (POLL), for up to
  # 20 s while it does not answer or has no SSID yet; without one, the host's own
  # NetworkManager (fallback mode). The SSID is untrusted: the console CLI keeps
  # printable ASCII only.
  loginSummary = pkgs.writeShellApplication {
    name = "hydrix-glitch-login-summary";
    runtimeInputs = with pkgs; [coreutils gawk jq socat systemd];
    text = ''
      marker="$XDG_RUNTIME_DIR/hydrix-glitch-login.shown"
      if [[ -e "$marker" ]]; then exit 0; fi
      : > "$marker"
      registry=/etc/hydrix/vm-registry.json
      for _ in $(seq 20); do
        if [[ -S "$XDG_RUNTIME_DIR/hydrix-glitch.sock" ]]; then break; fi
        sleep 0.5
      done

      running=$(systemctl list-units --type=service --state=active --plain --no-legend 'microvm@*.service' \
        | awk '{ sub(/^microvm@/, "", $1); sub(/[.]service$/, "", $1); print $1 }')
      vms=""
      if [[ -r "$registry" ]]; then vms=$(jq -r --arg r "$running" '
        ($r | split("\n")) as $up
        | [to_entries[] | select(.value.vmName as $n | any($up[]; . == $n))]
        | unique_by(.value.vmName) | sort_by(.value.cid) | .[] | "\(.key) \(.value.cid)"
      ' "$registry" 2>/dev/null) || vms=""; fi

      wifi() {
        local key cid reply ssid answered=0
        local routers=()
        while read -r key cid; do
          if [[ "$key" == *router* ]]; then routers+=("$cid"); fi
        done <<< "$vms"
        if [[ ''${#routers[@]} -gt 0 ]]; then
          for _ in $(seq 20); do
            for cid in "''${routers[@]}"; do
              reply=$(echo POLL | timeout 3 socat -t2 - "VSOCK-CONNECT:$cid:14506" 2>/dev/null | head -c 65536) || true
              if [[ -n "$reply" ]]; then answered=1; fi
              ssid=$(jq -r '.current // empty' <<< "$reply" 2>/dev/null) || ssid=""
              if [[ -n "$ssid" ]]; then
                echo "CONNECTED TO WIFI - $ssid"
                return
              fi
            done
            sleep 1
          done
          if [[ "$answered" -eq 0 ]]; then
            echo "ROUTER NOT ANSWERING, WIFI UNKNOWN"
            return
          fi
        elif command -v nmcli > /dev/null; then
          ssid=$(nmcli -t -f TYPE,STATE,CONNECTION device 2>/dev/null \
            | awk -F: '$1 == "wifi" && $2 == "connected" { sub(/^[^:]*:[^:]*:/, ""); print; exit }') || ssid=""
          if [[ -n "$ssid" ]]; then
            echo "CONNECTED TO WIFI - $ssid"
            return
          fi
        fi
        echo "NO WIFI CONNECTION ACTIVE"
      }

      {
        if [[ -z "$vms" ]]; then
          echo "NO VMS RUNNING"
        else
          line="VMS RUNNING:"
          while read -r key _; do
            if [[ $(( ''${#line} + ''${#key} + 1 )) -gt 48 ]]; then
              echo "$line"
              line=" "
            fi
            line="$line $key"
          done <<< "$vms"
          echo "$line"
        fi
        wifi
        sleep 6
      } | ${pkg}/bin/hydrix-glitch console host
    '';
  };
  panel = pkgs.writeShellScriptBin "hydrix-notify-panel" ''
    exec ${pkgs.alacritty}/bin/alacritty --class hypr-float -e ${pkgs.bash}/bin/bash -c \
      '${pkg}/bin/hydrix-glitch notify list 50 | ${pkgs.less}/bin/less -R +G'
  '';

  # The border gradient's two stops, the host's or a VM's ($1: registry key or
  # label), as window borders draw them.
  borderColors = import ../wm/hyprland/border-colors.nix {inherit config lib pkgs;};
  borderCmd = pkgs.writeShellScript "hydrix-glitch-border" ''
    # shellcheck source=/dev/null
    . ${borderColors}
    if [ $# -gt 0 ]; then first=$(_border_vm "$1"); else first=$(_border_host); fi
    printf '%s %s\n' "$first" "$(_border_base)"
  '';

  # With swaync as the daemon: each summary's first line to the indicator (a
  # second line would show without the relay's [<label>] prefix), VM ones top right.
  swayncHook = pkgs.writeShellScript "hydrix-glitch-notify" ''
    [ "''${SWAYNC_APP_NAME:-}" = SwayNotificationCenter ] && exit 0
    [ "''${SWAYNC_CATEGORY:-}" = hydrix-log ] && exit 0
    dnd=$(${pkgs.coreutils}/bin/timeout 1 ${pkgs.swaynotificationcenter}/bin/swaync-client --skip-wait --get-dnd 2>/dev/null)
    [ "$dnd" = true ] && exit 0
    text=''${SWAYNC_SUMMARY:-}
    [ -n "$text" ] || text=''${SWAYNC_BODY:-}
    text=''${text%%$'\n'*}
    [ -n "$text" ] || exit 0
    case ''${SWAYNC_CATEGORY:-} in
      hydrix-vm-*) exec ${say} --top "$text" ;;
      *) exec ${say} "$text" ;;
    esac
  '';

  # The splash title's layout as fractions of the output height: title height,
  # the margin below it, and the progress bar plus gap to its right.
  refHeight = 1800.0;
  titleSize = builtins.floor (ply.fontSize * 1.6 * ply.titleScale);
  fontRatio = ply.fontSize / refHeight;
  titleRatio = titleSize / refHeight;
  rightRatio = ply.messageMargin + fontRatio / 6 + fontRatio * 0.9;
  # The titles' font (indicator, notifications, LOGIN, LOCKED, the lock clock):
  # the system family (hydrix.graphical.font, familyOverrides.glitch for these
  # only), its bold face found with fc-match in font.package (every installed font
  # with familyOverrides.glitch or no package). The renderer draws outlines from a single TTF or
  # OTF, so a bitmap family or a font collection falls back to the splash's font.
  gfont = config.hydrix.graphical.font;
  family = gfont.familyOverrides.glitch or gfont.family;
  bootFont = ply.resolvedFont.bold;
  font = toString (pkgs.runCommand "hydrix-glitch-font" {
      FONTCONFIG_FILE = pkgs.makeFontsConf {
        fontDirectories =
          if gfont.package != null && !(gfont.familyOverrides ? glitch)
          then [gfont.package]
          else config.fonts.packages;
      };
    } ''
      export XDG_CACHE_HOME=$TMPDIR
      IFS=$'\n' read -r -d "" file scalable got < <(${pkgs.fontconfig}/bin/fc-match \
        -f '%{file}\n%{scalable}\n%{family}\n' ${lib.escapeShellArg "${family}:style=Bold"}) || true
      case "''${file,,}" in *.ttf | *.otf) ok=1 ;; *) ok= ;; esac
      if [ -n "$ok" ] && [ "$scalable" = True ] && [[ ",''${got,,}," == *,${lib.escapeShellArg (lib.toLower family)},* ]]; then
        ln -s "$file" $out
      else
        echo "hydrix-glitch: no scalable single-file ${family} (got $got: $file), using the splash font" >&2
        ln -s ${bootFont} $out
      fi
    '');
  kerningEm = toString (6.0 / titleSize);
  # Declared splash colors (text, ghosts, blocks); wal's replace them while active.
  declaredColors = with ply.colors; lib.concatStringsSep "," [accent highlight warn accentBright highlight];

  framesCmd = "${pkg}/bin/hydrix-glitch frames ${lib.escapeShellArgs [
    "--font"
    font
    "--height"
    (toString titleSize)
    "--kerning-em"
    kerningEm
    "--frames"
    (toString cfg.frames)
    "--bursts"
    (onOff cfg.bursts)
    "--colors"
    declaredColors
  ]}";

  loginFrames = pkgs.runCommand "hydrix-login-title" {} ''
    ${framesCmd} --wal-dir /nonexistent $out/login LOGIN
  '';
  # Runs after the boot-theme sync, which writes theme.conf.user only while a wal
  # scheme is active: the title's frames and the live bursts' colors follow wal,
  # mapped as hydrix-glitch maps them (text color1, ghosts color4/color3, blocks
  # color2/color4).
  sddmDir = "/var/lib/hydrix-boot-theme/sddm";
  walDir = "${config.users.users.${config.hydrix.username}.home}/.cache/wal";
  sddmTitleSync = pkgs.writeShellScript "hydrix-sddm-title-sync" ''
    set -eu
    if [ -f ${sddmDir}/theme.conf.user ]; then
      ${framesCmd} --wal-dir ${walDir} ${sddmDir}/title/login LOGIN
      printf 'titleImage="%s"\n' ${sddmDir}/title/login.png >> ${sddmDir}/theme.conf.user
      ${pkgs.jq}/bin/jq -r '.colors | [
        "glitchText=\"\(.color1)\"", "glitchSplit=\"\(.color4)\"", "glitchSplit2=\"\(.color3)\"",
        "glitchBlock=\"\(.color2)\"", "glitchBlock2=\"\(.color4)\""
      ] | .[]' ${walDir}/colors.json >> ${sddmDir}/theme.conf.user
    else
      rm -rf ${sddmDir}/title
    fi
  '';

  # Not ~/.cache/hydrix/hyprlock: a lock script may recreate that one at every lock.
  lockTitle = "${config.users.users.${config.hydrix.username}.home}/.cache/hydrix/lock-title/locked";

  effFrameMs = lib.max 10 (builtins.floor (cfg.frameMs / cfg.speed + 0.5));

  args = lib.escapeShellArgs ([
      "--font"
      font
      "--title-ratio"
      (toString titleRatio)
      "--bottom-ratio"
      (toString ply.messageMargin)
      "--right-ratio"
      (toString rightRatio)
      "--kerning-em"
      kerningEm
      "--frames"
      (toString cfg.frames)
      "--frame-ms"
      (toString cfg.frameMs)
      "--speed"
      (toString cfg.speed)
      "--show-ms"
      (toString cfg.indicator.showMs)
      "--fade-ms"
      (toString cfg.indicator.fadeMs)
      "--debounce-ms"
      (toString cfg.indicator.debounceMs)
      "--startup-text"
      cfg.indicator.startupText
      "--bursts"
      (onOff cfg.bursts)
      "--notify-scale"
      (toString cfg.notifications.scale)
      "--notify-show-ms"
      (toString cfg.notifications.showMs)
      "--border-cmd"
      "${borderCmd}"
      "--colors"
      declaredColors
    ]
    ++ lib.optional cfg.indicator.glitchOut "--glitch-out"
    ++ lib.optional cfg.notifications.enable "--notifications"
    ++ lib.optionals cfg.console.enable [
      "--console"
      "--console-lines"
      (toString (orZero cfg.console.lines))
      "--console-scale"
      (toString cfg.console.scale)
      "--console-chars"
      (toString cfg.console.chars)
    ]
    ++ lib.optional (cfg.console.enable && cfg.console.belowWindows) "--console-below"
    ++ lib.optionals (cfg.console.enable && cfg.console.maxHeight != null) ["--console-max-height" (toString cfg.console.maxHeight)]
    ++ lib.optionals (cfg.console.enable && cfg.console.maxWidth != null) ["--console-max-width" (toString cfg.console.maxWidth)]
    ++ lib.optionals cfg.windows.open ["--windows-open" "--windows-open-style" cfg.windows.openStyle]
    ++ lib.optional cfg.windows.focus "--windows-focus"
    ++ lib.optional cfg.windows.fill "--windows-fill"
    ++ [
      "--window-strength"
      (toString cfg.windows.strength)
      "--window-open-frames"
      (toString cfg.windows.openFrames)
      "--window-border-reach"
      (toString cfg.windows.borderReach)
      "--window-focus-strength"
      (toString cfg.windows.focusStrength)
      "--window-focus-frames"
      (toString cfg.windows.focusFrames)
      "--window-fill-strength"
      (toString cfg.windows.fillStrength)
      "--window-spread"
      (toString cfg.windows.spread)
      "--window-unit"
      (toString cfg.windows.unit)
      "--window-density"
      (toString cfg.windows.density)
      "--window-move-ms"
      (toString cfg.windows.moveMs)
    ]);

  windowsOn = cfg.windows.open || cfg.windows.focus || cfg.windows.fill;

  orZero = v:
    if v == null
    then 0
    else v;

  # A float as written in Nix: 0.5, 1.0, not toString's 0.500000.
  fmt = v:
    if builtins.isFloat v
    then let
      s = toString v;
      t = builtins.match "(-?[0-9]+[.][0-9]*[1-9])0*" s;
    in
      if t != null
      then builtins.head t
      else builtins.head (builtins.match "(-?[0-9]+)[.].*" s) + ".0"
    else toString v;
  # `key = value`, then the declared value and the option setting it.
  setting = key: value: option: let
    assign = "${key} = ${value}";
  in "${assign}${lib.concatStrings (lib.genList (_: " ") (lib.max 1 (32 - lib.stringLength assign)))}# declared: ${value} (${option})";
  n = key: v: option: setting key (fmt v) option;

  # The runtime settings, active as declared.
  localTemplate = pkgs.writeText "glitch.conf" ''
    # Runtime glitch settings, the values active now. Rewritten from hydrix.glitch
    # at every home-manager activation (an edited file is kept as glitch.conf.bak).
    # Edits apply without a rebuild: the menu reads this at every open, the
    # hydrix-glitch service whenever it changes. "declared" is what your config
    # sets (hydrix.glitch.<option>): to keep a tweak, set it there.
    #
    #   hydrix glitch on | off | toggle   the bursts (the bar and the lock screen follow)
    #   hydrix glitch set KEY VALUE       any line below
    #   hydrix glitch notify size + | -   notifications.scale

    # Glitch bursts on every surface. off: the same surfaces, timing and fades, clean.
    ${setting "bursts" (onOff cfg.bursts) "bursts"}
    # Global animation speed multiplier across windows, popups, bar and overlays (higher = faster).
    ${n "speed" cfg.speed "speed"}

    # Workspace names and hydrix glitch say: ms clean after the burst, ms to fade.
    ${n "indicator.show_ms" cfg.indicator.showMs "indicator.showMs"}
    ${n "indicator.fade_ms" cfg.indicator.fadeMs "indicator.fadeMs"}

    # Notifications: text size relative to workspace names, ms clean after the burst.
    ${n "notifications.scale" cfg.notifications.scale "notifications.scale"}
    ${n "notifications.show_ms" cfg.notifications.showMs "notifications.showMs"}

    # A starting VM's console: lines shown (0: fill between top and bottom titles), text size relative to workspace names.
    ${n "console.lines" (orZero cfg.console.lines) "console.lines"}
    ${n "console.scale" cfg.console.scale "console.scale"}
    # Shares of the screen's height and width the block may take, 0: no limit.
    ${n "console.max_height" (orZero cfg.console.maxHeight) "console.maxHeight"}
    ${n "console.max_width" (orZero cfg.console.maxWidth) "console.maxWidth"}

    # The menu: burst strength, frames glitching in and out (0: closes at once).
    ${n "launcher.strength" cfg.launcher.strength "launcher.strength"}
    ${n "launcher.open_frames" cfg.launcher.openFrames "launcher.openFrames"}
    ${n "launcher.close_frames" cfg.launcher.closeFrames "launcher.closeFrames"}

    # Windows opening, taking focus and filling a closed window's space.
    ${n "windows.strength" cfg.windows.strength "windows.strength"}
    # Frames of frameMs an opening (and a fill) glitches; how far a fill's burst
    # reaches out of the border, logical px.
    ${n "windows.open_frames" cfg.windows.openFrames "windows.openFrames"}
    ${n "windows.border_reach" cfg.windows.borderReach "windows.borderReach"}
    ${n "windows.focus_strength" cfg.windows.focusStrength "windows.focusStrength"}
    ${n "windows.focus_frames" cfg.windows.focusFrames "windows.focusFrames"}
    ${n "windows.fill_strength" cfg.windows.fillStrength "windows.fillStrength"}
    # How far bursts spread sideways, as a share of the launcher's.
    ${n "windows.spread" cfg.windows.spread "windows.spread"}
    # Largest glitch grain on a window, logical px: small windows glitch at their
    # own scale, large ones keep this one (the launcher's is about 60).
    ${n "windows.unit" cfg.windows.unit "windows.unit"}
    # Corrupted blocks, times the launcher's per area.
    ${n "windows.density" cfg.windows.density "windows.density"}
    # How long windows take to move into freed space, ms (0: Hyprland's own).
    ${n "windows.move_ms" cfg.windows.moveMs "windows.moveMs"}${lib.optionalString cfg.windows.hyprimate.enable ''

      # GPU window open and close glitch duration, ms (hyprimate).
      ${n "windows.open_ms" cfg.windows.hyprimate.openMs "windows.hyprimate.openMs"}
      ${n "windows.close_ms" cfg.windows.hyprimate.closeMs "windows.hyprimate.closeMs"}''}
  '';
in {
  imports = [
    ./plymouth.nix
    ./hyprimate.nix
    (lib.mkRemovedOptionModule ["hydrix" "glitch" "launcher" "enable"] "hydrix-launcher is gone: the QuickShell launcher is Hydrix's menu (hydrix.quickshell.launcher). launcher.strength and the frame counts still set its glitch.")
  ];

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      # Repaints the indicator's active surfaces in the new colors.
      hydrix.graphical.colorHooks.glitch.command = "${cli}/bin/hydrix-glitch reload-colors 2>/dev/null || true";
      hydrix.glitch.tools = {
        frames = framesCmd;
        cli = "${cli}/bin/hydrix-glitch";
        framesRaw = ["${pkg}/bin/hydrix-glitch" "frames-raw" "--frames" (toString cfg.frames) "--bursts" (onOff cfg.bursts) "--colors" declaredColors];
        hyprlockPatch = ./hyprlock-glitch-frames.patch;
        inherit titleSize refHeight rightRatio lockTitle;
        bottomRatio = ply.messageMargin;
      };
      assertions = [
        {
          assertion = cfg.notifications.enable -> cfg.indicator.enable;
          message = "hydrix.glitch.notifications.enable needs hydrix.glitch.indicator.enable: the indicator is the notification daemon.";
        }
        {
          assertion = windowsOn -> cfg.indicator.enable;
          message = "hydrix.glitch.windows needs hydrix.glitch.indicator.enable: the indicator's service draws it.";
        }
      ];
    })

    (lib.mkIf (desktop && cfg.indicator.enable) {
      hydrix.microvmHost.statusCommand = derived "${say}";
      hydrix.microvmHost.consoleCommand = lib.mkIf cfg.console.enable (derived "${consoleCmd}");
      hydrix.graphical.ui.notifications = derived (
        if cfg.notifications.enable
        then {daemon = "none";}
        else {command = "${swayncHook}";}
      );

      home-manager.users.${config.hydrix.username} = {
        home.packages = lib.optional cfg.notifications.enable panel;
        systemd.user.services.hydrix-glitch = {
          Unit = {
            Description = "Glitched workspace names${lib.optionalString cfg.notifications.enable ", notifications"}${lib.optionalString cfg.console.enable ", VM consoles"}${lib.optionalString windowsOn ", windows"}";
            After = ["hyprland-session.target"];
            PartOf = ["hyprland-session.target"];
            # Keeps retrying while the compositor is away (a restart, a stale session
            # environment) instead of giving up after a few quick failures.
            StartLimitIntervalSec = 0;
          };
          Service = {
            ExecStart = "${pkg}/bin/hydrix-glitch daemon ${args}";
            Restart = "on-failure";
            RestartSec = 2;
          };
          Install.WantedBy = ["hyprland-session.target"];
        };
        systemd.user.services.hydrix-glitch-login-summary = lib.mkIf (cfg.console.enable && cfg.console.loginSummary) {
          Unit = {
            Description = "Running VMs and WiFi, once per login";
            After = ["hydrix-glitch.service"];
            Wants = ["hydrix-glitch.service"];
            PartOf = ["hyprland-session.target"];
          };
          Service = {
            Type = "oneshot";
            ExecStart = "${loginSummary}/bin/hydrix-glitch-login-summary";
            TimeoutStartSec = 120;
          };
          # Pulled in by the daemon, not the target: a target is ordered after what
          # it wants, and the daemon is ordered after the target, so WantedBy the
          # target is a cycle systemd breaks by dropping this job. The marker keeps
          # daemon restarts from showing it again.
          Install.WantedBy = ["hydrix-glitch.service"];
        };
      };
    })

    (lib.mkIf (cfg.enable && cfg.login.enable && config.hydrix.sddm.enable) {
      hydrix.sddm.title = derived {
        image = "${loginFrames}/login.png";
        inherit (cfg) frames;
        frameMs = effFrameMs;
        gapMinMs = cfg.gap.minMs;
        gapMaxMs = cfg.gap.maxMs;
        height = titleRatio;
        right = rightRatio;
        bottom = ply.messageMargin;
      };
      # The lockscreen's look: the title's font, size, interval/jitter, and declared colors.
      hydrix.sddm.glitch = derived {
        frames =
          if cfg.bursts
          then cfg.frames
          else 0;
        frameMs = effFrameMs;
        intervalMs = cfg.lock.intervalMs;
        jitterMs = cfg.lock.jitterMs;
        font = family;
        kerningEm = 6.0 / titleSize;
        clockHeight =
          if cfg.lock.clockHeight != null
          then cfg.lock.clockHeight
          else titleSize;
        dateHeight =
          if cfg.lock.dateHeight != null
          then cfg.lock.dateHeight
          else builtins.floor (titleSize / 3);
        colors = with ply.colors; {
          text = accent;
          split = highlight;
          split2 = warn;
          block = accentBright;
          block2 = highlight;
        };
      };
      fonts.packages = [ply.fontPackage];
      systemd.services = lib.mkIf config.hydrix.sddm.followWal (
        lib.genAttrs ["hydrix-boot-theme" "hydrix-boot-theme-init"]
        (_: {serviceConfig.ExecStartPost = [sddmTitleSync];})
      );
    })

    (lib.mkIf desktop {
      hydrix.cli.commands.glitch = {
        run = "${cli}/bin/hydrix-glitch";
        description = "The glitch look at runtime";
        usage = ''
          glitch <command>          on, off, toggle (the bursts, until the next rebuild or
                                    reboot), status, get/set KEY [VALUE] (glitch.conf), say
                                    TEXT, notify list|mute|unmute|size|clear, reload-colors
        '';
        completion = ''
          function __hydrix_glitch_keys
              string replace -rf '^([a-z_.]+) = .*' '$1' < ~/.config/hydrix/glitch.conf 2>/dev/null
          end
          complete -c hydrix -n '__hydrix_at 1 glitch' -a on -d 'Bursts on until the next activation'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a off -d 'Bursts off until the next activation'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a toggle -d 'Bursts on or off'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a status -d 'Bursts and runtime settings'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a get -d 'A runtime setting'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a set -d 'Set a runtime setting'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a say -d 'Show text like a workspace name'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a notify -d 'Notification history, mute, size'
          complete -c hydrix -n '__hydrix_at 1 glitch' -a reload-colors -d 'Re-read wal and border colors'
          complete -c hydrix -n '__hydrix_at 2 glitch get; or __hydrix_at 2 glitch set' -a '(__hydrix_glitch_keys)'
          complete -c hydrix -n '__hydrix_at 2 glitch notify' -a 'list mute unmute size clear status'
          complete -c hydrix -n '__hydrix_at 3 glitch notify size' -a '+ -'
        '';
      };
    })

    # Back to the declared values (hydrix.configFiles keeps an edited file as .bak); when that
    # changes `bursts`, onToggle follows. Function form so `lib` is home-manager's (lib.hm.dag).
    (lib.mkIf (desktop && cfg.localSettings) {
      home-manager.users.${config.hydrix.username} = {lib, ...}: {
        hydrix.configFiles.files.".config/hydrix/glitch.conf" = {
          source = localTemplate;
          app = "glitch";
        };
        home.activation.hydrixGlitchConfBefore = lib.hm.dag.entryBefore ["hydrixConfigFiles"] ''
          _glitch_bursts_was=$(${pkgs.gnused}/bin/sed -n 's/^bursts *= *\([a-z0-9]*\).*/\1/p' "$HOME/.config/hydrix/glitch.conf" 2>/dev/null || true)
        '';
        home.activation.hydrixGlitchConf = lib.hm.dag.entryAfter ["hydrixConfigFiles"] ''
          if [ -n "$_glitch_bursts_was" ] && [ "$_glitch_bursts_was" != ${onOff cfg.bursts} ]; then
            ${hooks}
          fi
        '';
      };
    })

    # The LOCKED frames, before any lock and after colorscheme changes
    # (refresh-colors writes the trigger for every walrgb/apply/restore).
    (lib.mkIf (desktop && cfg.lock.enable) {
      hydrix.glitch.onToggle = [
        "${pkgs.writeShellScript "hydrix-lock-title-rerender" ''
          ${pkgs.systemd}/bin/systemctl --user start hydrix-lock-title.service
        ''}"
      ];
      home-manager.users.${config.hydrix.username} = {
        systemd.user.services.hydrix-lock-title = {
          Unit.Description = "Render the lock screen's glitched title";
          Service = {
            Type = "oneshot";
            ExecStart = "${framesCmd} ${lockTitle} LOCKED";
          };
          Install.WantedBy = ["hyprland-session.target"];
        };
        systemd.user.paths.hydrix-lock-title = {
          Unit.Description = "Re-render the lock title on colorscheme changes";
          Path.PathChanged = "%h/.cache/hydrix/boot-theme.trigger";
          Install.WantedBy = ["hyprland-session.target"];
        };
      };
    })
  ];
}
