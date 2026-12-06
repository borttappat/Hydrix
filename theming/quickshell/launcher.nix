# custom/quickshell-launcher.nix: QuickShell launcher & dmenu (drop-in
# replacement candidate for hydrix-launcher / wofi behind hydrix-menu).
#
# Implements the exact hydrix-menu backend interface:
#   hydrix-qs-launcher dmenu [--prompt P] [--lines N] [--width W] [--password]
#   hydrix-qs-launcher drun | run
#
# Preview safely without changing hydrix.graphical.ui.launcher.menu or Mod+D:
#   hydrix.quickshell.launcher.preview = true;
#   hydrix-qs-launcher-preview              # drun, prints choice instead of launching
#   hydrix-qs-launcher-preview --exec       # drun and launches chosen command
#   hydrix-qs-launcher-preview dmenu --prompt "pick> "
#   hydrix-qs-launcher-preview run
#   hydrix-qs-launcher-preview --no-glitch
#   hydrix-qs-launcher-preview --live ~/hydrix-config/custom/quickshell/launcher
#
# Replace hydrix-launcher / wofi when ready:
#   hydrix.quickshell.launcher.enable = true;
{
  config,
  lib,
  pkgs,
  hyprland ? null,
  ...
}: let
  cfg = config.hydrix.quickshell.launcher;
  installed = cfg.enable || cfg.preview;
  overrideDir = config.hydrix.quickshell.overrideDir;
  username = config.hydrix.username;

  hyprlandPkg =
    if (config.hydrix.hyprland.pinnedInput or false) && hyprland != null
    then hyprland.packages.${pkgs.stdenv.hostPlatform.system}.hyprland
    else pkgs.hyprland;
  hyprLua = config.hydrix.hyprland.configFormat == "lua";

  gfx = config.hydrix.graphical;
  ui = gfx.ui;
  gl = config.hydrix.glitch;

  fontFamily = gfx.font.familyOverrides.wofi or gfx.font.family or "Iosevka";
  fontSizePx = lib.max 11 (builtins.floor (gfx.font.size * (gfx.font.relations.wofi or 1.0)));
  launcherOpacity = ui.opacity.overlayOverrides.launcher or ui.opacity.overlayOverrides.wofi or ui.opacity.overlay;
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;

  configJson = pkgs.writeText "quickshell-launcher-config.json" (builtins.toJSON {
    inherit fontFamily fontSizePx;
    panelRadius = ui.panelRadius;
    shadowEnabled = shadowOn;
    launcher = {
      width = ui.launcher.width;
      height = ui.launcher.height;
      opacity = launcherOpacity;
      terminal = config.hydrix.terminal;
      openFrames = cfg.glitch.openFrames;
      closeFrames = cfg.glitch.closeFrames;
      strength = cfg.glitch.strength;
    };
    glitch = {
      enable = cfg.glitch.enable;
      bursts = cfg.glitch.bursts;
      frames = cfg.glitch.openFrames;
      frameMs = cfg.glitch.frameMs;
      strength = cfg.glitch.strength;
    };
  });

  qmlDir = pkgs.runCommand "hydrix-quickshell-launcher" {} ''
    mkdir -p "$out"
    cp ${./qml}/Theme.qml "$out/"
    cp ${./qml}/PanelGlitch.qml "$out/"
    cp ${./qml}/launcher.qml "$out/"
    ${lib.optionalString (overrideDir != null) ''
      for f in Theme.qml PanelGlitch.qml launcher.qml; do
        [ -f "${overrideDir}/$f" ] && cp -f "${overrideDir}/$f" "$out/$f"
      done
    ''}
    cp ${configJson} "$out/config.json"
  '';

  # Core menu runner matching hydrix-launcher's CLI + stdout/exit-code contract.
  launcherBin = pkgs.writeShellApplication {
    name = "hydrix-qs-launcher";
    runtimeInputs = [pkgs.quickshell pkgs.coreutils pkgs.findutils pkgs.gawk pkgs.jq];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      mode="''${1:-drun}"
      case "$mode" in
        dmenu|drun|run) shift ;;
        *) echo "usage: hydrix-qs-launcher dmenu|drun|run [flags]" >&2; exit 2 ;;
      esac

      prompt="" lines="" width="" password=0 no_glitch=0
      qml_path="''${HYDRIX_QS_LAUNCHER_DIR:-${qmlDir}/launcher.qml}"
      cfg_file="''${HYDRIX_QS_CONFIG:-${qmlDir}/config.json}"

      while [ $# -gt 0 ]; do
        case "$1" in
          --prompt|-p) prompt="$2"; shift 2 ;;
          --lines) lines="$2"; shift 2 ;;
          --width) width="$2"; shift 2 ;;
          --password) password=1; shift ;;
          --no-glitch) no_glitch=1; shift ;;
          --live) qml_path="$2"; shift 2 ;;
          --insensitive|-i) shift ;;
          *) shift ;;
        esac
      done
      [ -d "$qml_path" ] && qml_path="$qml_path/launcher.qml"

      tmp_in="" tmp_out="" tmp_cfg="" tmp_err=""
      # shellcheck disable=SC2329
      cleanup() { rm -f "$tmp_in" "$tmp_out" "$tmp_cfg" "$tmp_err"; }
      trap cleanup EXIT

      tmp_out=$(mktemp /tmp/hydrix-qs-out.XXXXXX)
      tmp_err=$(mktemp /tmp/hydrix-qs-err.XXXXXX)

      if [ "$no_glitch" = 1 ]; then
        tmp_cfg=$(mktemp /tmp/hydrix-qs-lcfg.XXXXXX.json)
        jq '.glitch.enable = false | .glitch.bursts = false' "$cfg_file" > "$tmp_cfg"
        cfg_file="$tmp_cfg"
      fi

      if [ "$mode" = dmenu ]; then
        tmp_in=$(mktemp /tmp/hydrix-qs-in.XXXXXX)
        if [ "$password" = 0 ]; then
          cat > "$tmp_in"
        fi
      elif [ "$mode" = run ]; then
        tmp_in=$(mktemp /tmp/hydrix-qs-in.XXXXXX)
        IFS=: read -ra dirs <<< "$PATH"
        for d in "''${dirs[@]}"; do
          [ -d "$d" ] && find -L "$d" -maxdepth 1 -type f -executable -printf '%f\n' 2>/dev/null || true
        done | sort -u > "$tmp_in"
      elif [ "$mode" = drun ]; then
        tmp_in=$(mktemp /tmp/hydrix-qs-in.XXXXXX)
        counts_file="''${XDG_CACHE_HOME:-$HOME/.cache}/hydrix-launcher/drun"
        show_term="''${HYDRIX_QS_LAUNCHER_TERMINAL_APPS:-${
        if cfg.showTerminalApps
        then "1"
        else "0"
      }}"
        exclude_ids="''${HYDRIX_QS_LAUNCHER_EXCLUDE:-${lib.concatStringsSep ":" cfg.excludeIds}}"
        {
          d0="''${XDG_DATA_HOME:-$HOME/.local/share}"
          [ -d "$d0/applications" ] && find -L "$d0/applications" -maxdepth 3 -type f -name '*.desktop' -printf '%H\t%P\n' 2>/dev/null || true
          IFS=: read -ra xdg_dirs <<< "''${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
          for d in "''${xdg_dirs[@]}"; do
            [ -n "$d" ] && [ -d "$d/applications" ] && find -L "$d/applications" -maxdepth 3 -type f -name '*.desktop' -printf '%H\t%P\n' 2>/dev/null || true
          done
        } | awk -F'\t' -v term=${lib.escapeShellArg config.hydrix.terminal} -v cf="$counts_file" -v show_term="$show_term" -v excl="$exclude_ids" '
          BEGIN {
            n_ex = split(excl, ex_arr, ":")
            for (i = 1; i <= n_ex; i++) if (ex_arr[i] != "") excluded[ex_arr[i]] = 1
            while ((getline l < cf) > 0) {
              sub(/^[ \t]+/, "", l); sub(/[ \t\r]+$/, "", l)
              sp = index(l, " ")
              if (sp > 0) counts[substr(l, sp + 1)] = substr(l, 1, sp - 1) + 0
            }
            close(cf)
          }
          function clean_exec(s,    out, i, n, ch, nx) {
            out = ""; n = length(s)
            for (i = 1; i <= n; i++) {
              ch = substr(s, i, 1)
              if (ch == "%" && i < n) {
                nx = substr(s, i + 1, 1)
                if (index("fFuUdDnNickvm", nx) > 0) { i++; continue }
                if (nx == "%") { out = out "%"; i++; continue }
                out = out "%" nx; i++; continue
              }
              out = out ch
            }
            sub(/^[ \t]+/, "", out); sub(/[ \t]+$/, "", out)
            return out
          }
          {
            base = $1; rel = $2
            id = rel; gsub(/\//, "-", id)
            if (id in seen) next
            seen[id] = 1
            if (id in excluded) next
            path = base "/" rel
            in_e = 0; type = ""; nodisp = 0; hidden = 0; isterm = 0; name = ""; ex = ""
            while ((getline l < path) > 0) {
              sub(/\r$/, "", l); sub(/^[ \t]+/, "", l); sub(/[ \t]+$/, "", l)
              if (l == "" || substr(l, 1, 1) == "#") continue
              if (substr(l, 1, 1) == "[") { in_e = (l == "[Desktop Entry]"); continue }
              if (!in_e) continue
              eq = index(l, "=")
              if (eq <= 1) continue
              k = substr(l, 1, eq - 1); v = substr(l, eq + 1)
              sub(/[ \t]+$/, "", k); sub(/^[ \t]+/, "", v)
              if (k == "Type") type = v
              else if (k == "NoDisplay") nodisp = (v == "true")
              else if (k == "Hidden") hidden = (v == "true")
              else if (k == "Terminal") isterm = (v == "true")
              else if (k == "Name") name = v
              else if (k == "Exec") ex = v
            }
            close(path)
            if (type != "Application" || nodisp || hidden || name == "" || ex == "") next
            if (isterm && show_term != "1") next
            ex = clean_exec(ex)
            if (ex == "") next
            if (isterm) ex = term " -e " ex
            gsub(/[\t\r\n]+/, " ", name)
            c = (id in counts) ? counts[id] : 0
            printf "%010d\t%s\t%s\t%s\t%s\n", 9999999999 - c, tolower(name), id, name, ex
          }
        ' | LC_ALL=C sort | cut -f3- > "$tmp_in"
      fi

      export QT_QPA_PLATFORM=wayland
      export QT_SCALE_FACTOR=1
      export HYDRIX_QS_CONFIG="$cfg_file"
      export HYDRIX_QS_LAUNCHER_MODE="$mode"
      export HYDRIX_QS_LAUNCHER_ITEMS="$tmp_in"
      export HYDRIX_QS_LAUNCHER_OUT="$tmp_out"
      export HYDRIX_QS_LAUNCHER_PROMPT="$prompt"
      export HYDRIX_QS_LAUNCHER_LINES="$lines"
      export HYDRIX_QS_LAUNCHER_WIDTH="$width"
      export HYDRIX_QS_LAUNCHER_PASSWORD="$password"

      rc=0
      quickshell -p "$qml_path" >"$tmp_err" 2>&1 || rc=$?
      if [ "$rc" -ne 0 ] && [ -s "$tmp_err" ]; then
        cat "$tmp_err" >&2
      fi

      if [ -s "$tmp_out" ]; then
        cat "$tmp_out"
        exit 0
      fi
      exit 1
    '';
  };

  previewCmd = pkgs.writeShellApplication {
    name = "hydrix-qs-launcher-preview";
    runtimeInputs = [launcherBin hyprlandPkg];
    bashOptions = ["nounset" "pipefail"];
    text = ''
      do_exec=0
      args=()
      mode=""
      while [ $# -gt 0 ]; do
        case "$1" in
          --exec) do_exec=1; shift ;;
          dmenu|drun|run) [ -z "$mode" ] && mode="$1" || args+=("$1"); shift ;;
          -h|--help)
            cat <<'EOF'
      usage: hydrix-qs-launcher-preview [drun|run|dmenu] [--exec] [--no-glitch] [--live DIR] [dmenu flags]
        (default)    runs drun and prints the chosen command (safe, launches nothing)
        --exec       launches the chosen drun/run command via hyprctl
        --no-glitch  run with opening glitch disabled
        --live PATH  load QML from DIR or launcher.qml (e.g. ~/hydrix-config/custom/quickshell)
      EOF
            exit 0 ;;
          *) args+=("$1"); shift ;;
        esac
      done
      mode="''${mode:-drun}"

      if [ "$mode" = dmenu ] && [ -t 0 ]; then
        choice=$(printf 'browsing\npentest\ndev\ncomms\nlurking\n' | hydrix-qs-launcher dmenu "''${args[@]}") || exit 1
        printf '%s\n' "$choice"
        exit 0
      fi

      if [ "$do_exec" = 0 ]; then
        export HYDRIX_QS_LAUNCHER_NO_COUNT=1
      fi
      choice=$(hydrix-qs-launcher "$mode" "''${args[@]}") || exit 1
      if [ "$do_exec" = 1 ] && [ "$mode" != dmenu ]; then
        ${
        if hyprLua
        then ''hyprctl dispatch "hl.dsp.exec_cmd([==[$choice]==])" >/dev/null''
        else ''hyprctl dispatch exec "$choice" >/dev/null''
      }
      else
        printf '%s\n' "$choice"
      fi
    '';
  };
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable && installed) {
    # Priority 1100 overrides hydrix-launcher (1200) when enabled, while staying
    # below any plain machine-level assignment.
    hydrix.graphical.ui.launcher.menu = lib.mkIf cfg.enable (lib.mkOverride 1100 "${launcherBin}/bin/hydrix-qs-launcher");
    hydrix.glitch.launcher.enable = lib.mkIf cfg.enable (lib.mkOverride 1100 false);

    home-manager.users.${username} = {
      home.packages = [
        pkgs.quickshell
        launcherBin
        previewCmd
      ];
    };
  };
}
