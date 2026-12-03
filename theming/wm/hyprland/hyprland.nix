# Hyprland Home Manager Configuration — Framework Layer
#
# Config files are written as plain writable files via home.activation so the
# user can edit them live between rebuilds. Rebuild always overwrites with the
# current Nix values.
#
# Split:
#   ~/.config/hypr/hydrix-generated.conf  — framework layer, always regenerated
#       colors preamble, monitor, keyboard (from options), framework exec-once, VM rules
#   ~/.config/hypr/hyprland.conf          — user layer, editable freely
#       sources hydrix-generated.conf; rest written by shared/hyprland.nix
#   ~/.config/hypr/hyprlock.conf          — lockscreen, editable freely
#       written by shared/hyprland.nix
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
  sc = config.hydrix.graphical.scaling.computed;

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

  hyprMonitorLine = let
    out = cfg.scaling.hyprInternalOutput or "eDP-1";
    scale = cfg.scaling.hyprInternalScale or null;
  in
    lib.optionalString (scale != null)
    "monitor = ${out}, preferred, 0x0, ${toString scale}";

  vmRegistry = config.hydrix.networking.vmRegistry or {};
  vmWindowRules = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (key: v:
      lib.optionalString ((v.hasDisplay or true) && v.workspace != null)
      "windowrule = workspace ${toString v.workspace}, match:title ^\\[${key}\\].*")
    vmRegistry
  );

  # Hyprland matches match:title against the whole title (RE2 FullMatch), so every title
  # pattern here ends in .* to act as a prefix match.
  # VM windows cannot fullscreen, maximize or focus themselves, and cannot grab host keybinds.
  # Titled windows ("[<key>] ", set by the host's waypipe client) are covered from the moment
  # they open; hypr-clip-guard covers untitled ones by process (suppressed events, hydrix-vm tag).
  vmKeys = lib.attrNames (lib.filterAttrs (_: v: (v.hasDisplay or true) && v.workspace != null) vmRegistry);
  vmGuardRules = lib.optionalString (vmKeys != []) ''
    windowrule = suppress_event fullscreen maximize activate activatefocus fullscreenoutput, match:title ^\[(${lib.concatStringsSep "|" vmKeys})\].*
    windowrule = no_shortcuts_inhibit 1, match:title ^\[(${lib.concatStringsSep "|" vmKeys})\].*
    windowrule = no_shortcuts_inhibit 1, match:tag hydrix-vm
  '';

  workspaceColors = config.hydrix.hyprland.workspaceColors;
  workspaceColorRules = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (ws: color: "windowrule = border_color rgba(${color}), match:workspace ${ws}")
    workspaceColors
  );

  # Active border is a gradient: first stop (per-VM or host color) -> baseColor.
  focusCfg = config.hydrix.vmThemeSync.focusDaemon;
  borderAngle = "${toString focusCfg.gradientAngle}deg";
  borderColors = import ./border-colors.nix {inherit config lib pkgs;};

  xwaylandEnabled = config.hydrix.hyprland.xwayland.enable;

  # hydrix.glitch.windows (theming/glitch, drawn by hydrix-glitch). A new window
  # opens at full size, where its glitch is drawn, and a closing one fades out at full
  # size, like the windows filling its space; with the whole-window opening
  # style it also stays nearly transparent for the burst over it (cubic ease-in over
  # the burst's length). Set before the user's animations, which leave these
  # children alone when they set `fade` or `windows`.
  glitch = config.hydrix.glitch;
  glitchWindows = glitch.enable && glitch.indicator.enable && (glitch.windows.open || glitch.windows.focus || glitch.windows.fill);
  glitchBurst = toString (glitch.frames * glitch.frameMs / 100.0);

  # ── Generated config file (framework layer) ───────────────────────────────
  # Always regenerated on rebuild. User should not edit this file — edit hyprland.conf instead.
  hyprlandGeneratedConf = pkgs.writeText "hypr-hydrix-generated.conf" ''
    # ── Colors (written at runtime by hypr-apply-colors from wal) ────────────
    # Fallback values used on first boot before colors.conf exists.
    $activeBorder   = rgba(7aa2f7ff)
    $inactiveBorder = rgba(1a1b26ff)
    source = ~/.config/hypr/colors.conf

    # ── Monitor ──────────────────────────────────────────────────────────────
    ${hyprMonitorLine}
    monitor = ,preferred,auto,1

    # ── Clipboard isolation plugin ───────────────────────────────────────────
    plugin = ${clipGuardPlugin}/lib/hypr-clip-guard.so

    # ── Framework services (VM integration) ──────────────────────────────────
    # Export HYPRLAND_INSTANCE_SIGNATURE to systemd so hypr-vm-borders-init
    # and other WantedBy services can call hyprctl without needing exec-once.
    exec-once = systemctl --user set-environment HYPRLAND_INSTANCE_SIGNATURE=$HYPRLAND_INSTANCE_SIGNATURE
    exec-once = vm-push-display-mode
    exec-once = waypipe-connect-all

    # ── VM window routing (generated from vmRegistry) ─────────────────────────
    ${vmWindowRules}

    # ── VM window restrictions ────────────────────────────────────────────────
    ${vmGuardRules}
    # Rules for live VM labels that differ from their key (engagement-named task slots),
    # written at runtime by waypipe-connect.
    source = ~/.config/hypr/vm-labels.conf
    # ── Per-workspace active border color overrides ───────────────────────────
    ${workspaceColorRules}

    # Per-VM active border colors are set on focus by hypr-focus-daemon, not by
    # windowrules here: a per-window rule would override the daemon's gradient.

    ${lib.optionalString glitchWindows ''
      # ── Glitching windows (hydrix.glitch.windows) ──────────────────────────
      # A whole window's capture has no blur behind it: Hyprland blurs behind that
      # overlay as behind the window, only where it draws. Focus and border bursts
      # draw only what they change, over the window itself, so they get none.
      layerrule = no_anim 1, match:namespace ^(hydrix-glitch-window(-whole)?)$
      layerrule = blur 1, match:namespace ^(hydrix-glitch-window-whole)$
      layerrule = ignore_alpha 0.01, match:namespace ^(hydrix-glitch-window-whole)$
      ${lib.optionalString glitch.windows.open ''
        animations {
          animation = windowsIn, 1, ${glitchBurst}, default, popin 100%
          animation = windowsOut, 1, ${glitchBurst}, default, popin 100%
          ${lib.optionalString (glitch.windows.openStyle == "window") ''
          bezier = hydrixGlitchIn, 1, 0, 1, 0
          animation = fadeIn, 1, ${glitchBurst}, hydrixGlitchIn
        ''}
        }
      ''}
    ''}
    # ── Misc ───────────────────────────────────────────────────────────────────
    misc {
      disable_hyprland_logo    = true
      disable_splash_rendering = true
      background_color         = 0xff000000
      # Config files are rewritten via activation, which already triggers its
      # own explicit reload; the implicit inotify-based reload is redundant
      # and can race it.
      disable_autoreload = true
      # hyprland-launch supervises Hyprland in place of start-hyprland.
      disable_watchdog_warning = true
    }

    ${lib.optionalString xwaylandEnabled ''
      # ── XWayland (hydrix.hyprland.xwayland.enable) ───────────────────────────
      # Render XWayland apps at physical resolution rather than logical resolution.
      # Needed for apps (Steam, games) that work better under XWayland — without
      # this, fractional scaling causes them to render at the lower logical size.
      xwayland {
        force_zero_scaling = true
      }

      # Disable blur and restore full opacity for Steam game windows and any
      # fullscreen surface — avoids compositor overhead on those frames.
      windowrule = no_blur 1, match:class ^(steam_app_.*)$
      windowrule = opacity 1.0 override, match:class ^(steam_app_.*)$
      windowrule = no_blur 1, match:fullscreen 1
      windowrule = opacity 1.0 override, match:fullscreen 1
    ''}
    ${lib.optionalString (!xwaylandEnabled) ''
      # XWayland off (hydrix.hyprland.xwayland.enable): no X server is started.
      xwayland {
        enabled = false
      }
    ''}
  '';

  # ── Scripts ──────────────────────────────────────────────────────────────────

  hyprlandGapsAdjust = pkgs.writeShellScriptBin "hyprland-gaps-adjust" ''
    TYPE="$1" DIR="$2" AMT="''${3:-5}"
    case "$TYPE" in
      inner) KEY="general:gaps_in"  ; STATE="$HOME/.config/hypr/gaps-inner" ;;
      outer) KEY="general:gaps_out" ; STATE="$HOME/.config/hypr/gaps-outer" ;;
      *) exit 1 ;;
    esac
    CURRENT=$(cat "$STATE" 2>/dev/null || echo "0")
    case "$DIR" in
      plus)  NEW=$((CURRENT + AMT)) ;;
      minus) NEW=$(( CURRENT - AMT < 0 ? 0 : CURRENT - AMT )) ;;
      *) exit 1 ;;
    esac
    echo "$NEW" > "$STATE"
    ${pkgs.hyprland}/bin/hyprctl keyword "$KEY" "$NEW"
  '';

  hyprApplyColors = pkgs.writeShellScriptBin "hypr-apply-colors" ''
    WAL="$HOME/.cache/wal/colors.sh"
    HYPR_OUT="$HOME/.config/hypr/colors.conf"
    BAR_OUT="$HOME/.config/waybar/colors.css"

    if [ -f "$WAL" ]; then
      . "$WAL"
    else
      color0="#0c0c0c"; color1="#bf616a"; color2="#88c0d0"; color3="#ebcb8b"; color4="#7aa2f7"; color6="#5e81ac"; color7="#d8dee9"; color8="#4c566a"
    fi

    # Host active border: hostColor -> baseColor gradient (indirect wal keys).
    _host_key="${focusCfg.hostColor}"; _base_key="${focusCfg.baseColor}"
    _host="''${!_host_key:-$color4}"; _base="''${!_base_key:-$color4}"

    mkdir -p "$(dirname "$HYPR_OUT")"
    printf '$activeBorder = rgba(%sff) rgba(%sff) %s\n$inactiveBorder = rgba(%sff)\n' \
      "''${_host#\#}" "''${_base#\#}" "${borderAngle}" "''${color0#\#}" > "$HYPR_OUT"

    mkdir -p "$(dirname "$BAR_OUT")"
    printf '@define-color background %s;\n' "$color0" > "$BAR_OUT"
    printf '@define-color foreground %s;\n' "$color7" >> "$BAR_OUT"
    printf '@define-color accent     %s;\n' "$color4" >> "$BAR_OUT"
    printf '@define-color alert      %s;\n' "$color1" >> "$BAR_OUT"
    printf '@define-color color6     %s;\n' "$color6" >> "$BAR_OUT"
    printf '@define-color color8     %s;\n' "$color8" >> "$BAR_OUT"
    printf '@define-color color1     %s;\n' "$color1" >> "$BAR_OUT"
    printf '@define-color color2     %s;\n' "$color2" >> "$BAR_OUT"
    printf '@define-color color4     %s;\n' "$color4" >> "$BAR_OUT"
    printf '@define-color vram       %s;\n' "$color1" >> "$BAR_OUT"
    printf '@define-color vcpu       %s;\n' "$color1" >> "$BAR_OUT"

    ${lib.optionalString (cfg.ui.launcher.menu == null) ''
      WOFI_OUT="$HOME/.config/wofi/colors.css"
      mkdir -p "$(dirname "$WOFI_OUT")"
      printf '@define-color background %s;\n' "$color0" > "$WOFI_OUT"
      printf '@define-color foreground %s;\n' "$color7" >> "$WOFI_OUT"
      printf '@define-color accent     %s;\n' "$color4" >> "$WOFI_OUT"
    ''}

    LOCK_OUT="$HOME/.config/hypr/colors-lock.conf"
    mkdir -p "$(dirname "$LOCK_OUT")"
    printf '$lockBg = rgba(%sff)\n$lockFg = rgba(%sff)\n$lockAccent = rgba(%sff)\n$lockWrong = rgba(%sff)\n' \
      "''${color0#\#}" "''${color7#\#}" "''${color4#\#}" "''${color1#\#}" > "$LOCK_OUT"

    ${hyprVmBorders}/bin/hypr-vm-borders refresh
    if command -v hydrix-vm-label-rules >/dev/null 2>&1; then hydrix-vm-label-rules || true; fi
    # Window colours are setprop overrides, which a reload keeps: recolour them first so the
    # old palette is never drawn after the reload.
    ${hyprFocusDaemon}/bin/hypr-focus-daemon reapply
    ${pkgs.hyprland}/bin/hyprctl reload 2>/dev/null || true
    # CSS-only reload through waybar's reload_style_on_change watch on
    # style.css (which imports colors.css). SIGUSR2 would rebuild every module,
    # racing the hyprland/workspaces reinit that `hyprctl reload` triggers.
    # The watch needs a content write in place; touch or mv does not fire it.
    # GTK keeps a running animation's colors while its name stays, so endless
    # loops named with -wal0-/-wal1- (glitch idle bursts, battery flash) swap names here
    # and restart in the new palette.
    _style="$HOME/.config/waybar/style.css"
    if [ -f "$_style" ]; then
      _css=$(cat "$_style"; echo x)
      _css=''${_css//-wal0-/-walT-}
      _css=''${_css//-wal1-/-wal0-}
      _css=''${_css//-walT-/-wal1-}
      printf '%s' "''${_css%x}" > "$_style"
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
        if [ "$NEW" -eq 100 ]; then
          ${pkgs.hyprland}/bin/hyprctl keyword decoration:screen_shader "" >/dev/null 2>&1
        else
          ${pkgs.hyprland}/bin/hyprctl keyword decoration:screen_shader "$SHADER_FILE" >/dev/null 2>&1
        fi
        ${pkgs.libnotify}/bin/notify-send -a vibrancy "Vibrancy $NEW%" "Window saturation" --urgency=low
  '';

  hyprVmBorders = pkgs.writeShellScriptBin "hypr-vm-borders" ''
    REGISTRY=/etc/hydrix/vm-registry.json
    CONF=$HOME/.config/hypr/vm-borders.conf
    STATE=$HOME/.config/hypr/vm-borders-enabled
    source ${borderColors}
    _generate() {
      local base
      base=$(_border_base)
      while IFS=' ' read -r key color; do
        echo "windowrule = border_color rgba($(_rgba "$color")) rgba($base) ${borderAngle}, match:tag vm-$key"
      done < <(${pkgs.jq}/bin/jq -r 'to_entries[] | select(.value.focusBorder != null) | "\(.key) \(.value.focusBorder)"' "$REGISTRY")
    }
    _apply_keyword() {
      while IFS= read -r rule; do
        ${pkgs.hyprland}/bin/hyprctl keyword windowrule "''${rule#windowrule = }" 2>/dev/null || true
      done < <(_generate)
    }
    _tag_existing() {
      while IFS=$'\t' read -r addr name; do
        ${pkgs.hyprland}/bin/hyprctl dispatch tagwindow "+vm-$name" "address:$addr" 2>/dev/null || true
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
    [ -n "$ADDR" ] && ${pkgs.hyprland}/bin/hyprctl dispatch movewindowpixel "exact $CUR_X $CUR_Y,address:$ADDR" >/dev/null 2>&1 || true
  '';

  clipTestHost = pkgs.writeShellScriptBin "clip-test-host" ''
    echo "=== Host Clipboard Test Runner ==="
    echo "Watching host compositor clipboard..."
    echo ""
    ${pkgs.wl-clipboard}/bin/wl-paste --watch ${pkgs.bash}/bin/bash -c '
      TS=$(date +%H:%M:%S.%3N)
      TITLE=$(${pkgs.hyprland}/bin/hyprctl activewindow -j 2>/dev/null \
        | ${pkgs.jq}/bin/jq -r ".title // \"?\"" | head -c 60)
      CONTENT=$(${pkgs.wl-clipboard}/bin/wl-paste --no-newline 2>/dev/null | head -c 200)
      LEN=''${#CONTENT}
      echo "[$TS] focused=\"$TITLE\" ''${LEN}B content=\"''${CONTENT:0:80}\"..."
    '
  '';

  # Unlike clip-test-host (which watches the host's own clipboard content via
  # the data-control protocol), this tails the plugin's own hook-level event
  # log via `hyprctl -j clipguard` -- every one of the 4 hooked protocols and
  # every allow/block/bridge decision, not just what data-control happens to
  # see. Polling is the only option: hyprctl has no push/subscribe mode.
  clipMonitorHost = pkgs.writeShellScriptBin "clip-monitor-host" ''
    set -euo pipefail
    echo "=== Host Clipboard Event Monitor (all hooks: data/pri/wlr/ext/bridge) ==="
    echo "Press Ctrl+C to stop."
    echo ""

    LAST=$(${pkgs.hyprland}/bin/hyprctl -j clipguard 2>/dev/null | ${pkgs.jq}/bin/jq -r '[.events[]?.seq] | max // 0')

    while true; do
      RESP=$(${pkgs.hyprland}/bin/hyprctl -j clipguard 2>/dev/null || echo '{}')
      printf '%s\n' "$RESP" | ${pkgs.jq}/bin/jq -r --argjson last "$LAST" '
        (.events // []) | map(select(.seq > $last)) | sort_by(.seq) | .[] |
        "[\(.ts)] [\(.hook)] \(.src) -> \(.dst) (pid \(.pid)) " + (if .allowed then "ALLOWED" else "BLOCKED" end)
      '
      NEW=$(printf '%s\n' "$RESP" | ${pkgs.jq}/bin/jq -r --argjson last "$LAST" '[(.events // [])[] | select(.seq > $last) | .seq] | max // $last')
      LAST=$NEW
      sleep 0.3
    done
  '';

  vmClipBridge = pkgs.writeShellScriptBin "vm-clip-bridge" ''
    RESP=$(${pkgs.hyprland}/bin/hyprctl -j clipguard bridge)
    ARMED=$(printf '%s' "$RESP" | ${pkgs.jq}/bin/jq -r '.armed // false')
    GROUP=$(printf '%s' "$RESP" | ${pkgs.jq}/bin/jq -r '.group // empty')
    ALREADY=$(printf '%s' "$RESP" | ${pkgs.jq}/bin/jq -r '.alreadyArmed // false')

    if [ "$ARMED" != "true" ]; then
      ${pkgs.libnotify}/bin/notify-send -a clipboard "Nothing to bridge" \
        "Copy something in a VM window first" --urgency=low --expire-time=4000
    elif [ "$ALREADY" = "true" ]; then
      ${pkgs.libnotify}/bin/notify-send -a clipboard "Bridge refreshed: $GROUP" \
        "Already armed from '$GROUP', timer restarted" --urgency=normal --expire-time=4000
    else
      ${pkgs.libnotify}/bin/notify-send -a clipboard "Bridge armed: $GROUP" \
        "Paste once in another VM within 20s" --urgency=normal --expire-time=4000
    fi
  '';

  hyprFocusDaemon = pkgs.writeShellScriptBin "hypr-focus-daemon" ''
    source ${borderColors}
    HC=${pkgs.hyprland}/bin/hyprctl
    JQ=${pkgs.jq}/bin/jq
    _grad() { echo "rgba($1) rgba($(_border_base)) $BORDER_ANGLE"; }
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
    # The global col.active_border stays the host gradient from colors.conf.
    # Hyprland 0.55's setprop skips the first token of a colour value, hence "skip"; a
    # version without that bug drops it as an invalid colour.
    declare -A _set=()
    _assign() {
      local cmd="" addr profile g
      while read -r addr profile; do
        [ -n "$addr" ] || continue
        if [ -n "$profile" ]; then g=$(_grad "$(_border_vm "$profile")"); else g=$(_grad "$(_border_host)"); fi
        [ "''${_set[$addr]:-}" = "$g" ] && continue
        _set[$addr]=$g
        cmd="$cmd ; dispatch setprop address:$addr active_border_color skip $g"
      done
      [ -n "$cmd" ] && $HC --batch "''${cmd# ; }" >/dev/null 2>&1 || true
    }
    _assign_all() {
      _set=()
      _assign < <(_clients)
    }
    # Only where no reload just set it from colors.conf: a border keyword re-lays out every
    # monitor's windows.
    _set_global() { $HC keyword general:col.active_border "$(_grad "$(_border_host)")" >/dev/null 2>&1 || true; }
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
        cmd="$cmd ; dispatch setprop address:$a active_border_color skip $neutral"
        cmd="$cmd ; dispatch setprop address:$a inactive_border_color skip $neutral"
      done
      [ -n "$cmd" ] && $HC --batch "''${cmd# ; }" >/dev/null 2>&1 || true
      _neutral=1
    }
    # Inactive overrides from _apply_neutral keep the old color0 after a colorscheme change.
    _refresh_inactive() {
      local neutral cmd="" a
      neutral="rgba($(_wal color0 1a1b26ff))"
      for a in $($HC clients -j 2>/dev/null | $JQ -r '.[].address' 2>/dev/null); do
        cmd="$cmd ; dispatch setprop address:$a inactive_border_color skip $neutral"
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
            | ${pkgs.gnugrep}/bin/grep --line-buffered -E '^(activewindow|workspace|focusedmon|configreloaded|openwindow|closewindow)>>')
          sleep 1
        done ;;
    esac
  '';
in
  lib.mkIf (cfg.enable && config.hydrix.hyprland.enable) {
    # Ensure ~/.config/hypr exists with correct ownership before home-manager runs.
    # On fresh machines the directory (or files within) can be created by root during
    # early system activation, causing home.activation.hyprlandGenerated to fail with EPERM.
    systemd.tmpfiles.rules = [
      "d /home/${username}/.config/hypr 0755 ${username} users -"
      "Z /home/${username}/.config/hypr - ${username} users -"
    ];

    environment.systemPackages = [
      hyprlandGapsAdjust
      hyprApplyColors
      hydrixBrightnessHypr
      hydrixVibrancyHypr
      hyprVmBorders
      hyprFloatTerminal
      hyprFocusDaemon
      clipTestHost
      clipMonitorHost
      vmClipBridge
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
      # Config file management is handled via home.activation below — not extraConfig.
      wayland.windowManager.hyprland = {
        enable = true;
        configType = "hyprlang";
        # Minimal comment suppresses HM's "no configuration" warning.
        # The actual config is written as a plain editable file by home.activation.
        extraConfig = "# config written by home.activation — edit ~/.config/hypr/hyprland.conf";
      };

      # Prevent HM from creating a read-only hyprland.conf symlink.
      # Our activation writes a plain editable file instead.
      xdg.configFile."hypr/hyprland.conf" = lib.mkForce {enable = false;};

      # Seed gap state files on first install / rebuild.
      home.activation.initHyprGaps = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/hypr"
        mkdir -p "$_dir"
        [[ -f "$_dir/gaps-inner" ]] || echo "${toString (gaps * 2)}" > "$_dir/gaps-inner"
        [[ -f "$_dir/gaps-outer" ]] || echo "${toString (gaps * 2)}" > "$_dir/gaps-outer"
      '';

      # Write the framework-generated config (VM routing, keyboard, monitor, colors source).
      # Skip write when content is unchanged: the nix store path is a content hash,
      # so comparing stamp -> path avoids a Hyprland reload on every rebuild when
      # nothing structural changed.
      home.activation.hyprlandGenerated = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config/hypr"
        mkdir -p "$_dir"
        _stamp="$_dir/.hydrix-generated-stamp"
        # Sourced by hydrix-generated.conf (written by waypipe-connect at runtime); Hyprland
        # reports a missing sourced file as an error, so it exists before any reload.
        [ -e "$_dir/vm-labels.conf" ] || : > "$_dir/vm-labels.conf"
        if [ "$(cat "$_stamp" 2>/dev/null)" != "${hyprlandGeneratedConf}" ]; then
          # Unconditional, not just the symlink case: a stale root-owned or
          # read-only regular file here also makes cp fail with EACCES. rm
          # only needs write permission on $_dir, not on the target itself.
          rm -f "$_dir/hydrix-generated.conf"
          cp ${hyprlandGeneratedConf} "$_dir/hydrix-generated.conf"
          echo "${hyprlandGeneratedConf}" > "$_stamp"
          hydrixHyprReload=1
        fi
      '';

      # Reload Hyprland after rebuild, only when a config file it reads actually
      # changed. Any activation step that rewrites such a file sets
      # hydrixHyprReload=1 and orders itself before this entry. Activation runs
      # from a system service without HYPRLAND_INSTANCE_SIGNATURE, so running
      # instances are discovered via XDG_RUNTIME_DIR (imported from the user
      # session by home-manager).
      home.activation.reloadHyprland = lib.hm.dag.entryAfter ["hyprlandGenerated"] ''
        if [ -n "''${hydrixHyprReload:-}" ]; then
          for _sig in $(${pkgs.hyprland}/bin/hyprctl instances -j 2>/dev/null | ${pkgs.jq}/bin/jq -r '.[].instance' 2>/dev/null); do
            HYPRLAND_INSTANCE_SIGNATURE="$_sig" ${hyprApplyColors}/bin/hypr-apply-colors 2>/dev/null || true
          done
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

      # VM window border rules — oneshot that seeds vm-borders.conf and applies
      # windowrule keywords for all VMs that have focusBorder set.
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
