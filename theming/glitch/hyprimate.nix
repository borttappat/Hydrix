# Window glitch on the GPU: hydrix.glitch.windows.hyprimate plays a continuous glitch as a
# hyprimate effect package (./hyprimate) inside Hyprland, on the window itself, instead of
# hydrix-glitch's layer-shell overlay (windows.open, which this turns off). Opening assembles
# the window from sliding slices; closing throws them out and switches it off like a CRT.
# Needs Hyprland 0.57+ (Lua config).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.glitch;
  w = cfg.windows;
  on = cfg.enable && config.hydrix.hyprland.enable && w.hyprimate.enable;
  borderPx = 1.0 * (config.hydrix.graphical.ui.border or 2);
  declaredBursts =
    if cfg.bursts
    then "on"
    else "off";
  event = ms: {
    enabled = cfg.bursts;
    effect = "${
      if w.hyprimate.livePath != null
      then w.hyprimate.livePath
      else ./hyprimate
    }/effect.json";
    effect_duration = ms;
    effect_parameters = builtins.toJSON {
      strength =
        if cfg.bursts
        then w.strength
        else 0.0;
      inherit (w) spread density;
      unit = 1.0 * w.unit;
      border_px = borderPx;
      sample_border = false;
    };
  };
  syncScript = pkgs.writeShellApplication {
    name = "hydrix-hyprimate-sync";
    runtimeInputs = with pkgs; [coreutils gawk jq hyprland];
    text = ''
      conf="''${XDG_CONFIG_HOME:-$HOME/.config}/hydrix/glitch.conf"
      wal="$HOME/.cache/wal/colors.json"

      get_key() {
        local key="$1" def="$2" val=""
        if [ -r "$conf" ]; then
          val=$(awk -v k="$key" '
            { sub(/#.*/, "") }
            match($0, /^[[:space:]]*([^[:space:]=]+)[[:space:]]*=[[:space:]]*(.*[^[:space:]])[[:space:]]*$/, m) {
              if (m[1] == k) v = m[2]
            }
            END { print v }
          ' "$conf")
        fi
        printf '%s' "''${val:-$def}"
      }

      clamp_float() {
        awk -v v="$1" -v lo="$2" -v hi="$3" -v d="$4" 'BEGIN {
          if (v !~ /^-?[0-9]+([.][0-9]+)?$/) v = d
          if (v + 0 < lo + 0) v = lo
          if (v + 0 > hi + 0) v = hi
          printf "%.4f", v + 0
        }'
      }

      clamp_int() {
        awk -v v="$1" -v lo="$2" -v hi="$3" -v d="$4" 'BEGIN {
          if (v !~ /^-?[0-9]+([.][0-9]+)?$/) v = d
          n = int(v + 0.5)
          if (n < lo) n = lo
          if (n > hi) n = hi
          printf "%d", n
        }'
      }

      hex_to_vec3() {
        local h="''${1#\#}"
        if [[ ! "$h" =~ ^[0-9a-fA-F]{6}$ ]]; then
          printf '[0.48,0.64,0.97]'
          return
        fi
        awk -v r="$((16#''${h:0:2}))" -v g="$((16#''${h:2:2}))" -v b="$((16#''${h:4:2}))" \
          'BEGIN { printf "[%.4f,%.4f,%.4f]", r/255, g/255, b/255 }'
      }

      bursts_raw=$(get_key bursts "${declaredBursts}")
      case "$bursts_raw" in
        off | false | no | 0) enabled="false" ;;
        *) enabled="true" ;;
      esac

      strength=$(clamp_float "$(get_key windows.strength "${toString w.strength}")" 0.0 1.0 "${toString w.strength}")
      spread=$(clamp_float "$(get_key windows.spread "${toString w.spread}")" 0.05 1.0 "${toString w.spread}")
      unit=$(clamp_float "$(get_key windows.unit "${toString w.unit}")" 8.0 400.0 "${toString w.unit}")
      density=$(clamp_float "$(get_key windows.density "${toString w.density}")" 0.0 8.0 "${toString w.density}")
      open_ms=$(clamp_int "$(get_key windows.open_ms "${toString w.hyprimate.openMs}")" 0 5000 "${toString w.hyprimate.openMs}")
      close_ms=$(clamp_int "$(get_key windows.close_ms "${toString w.hyprimate.closeMs}")" 0 5000 "${toString w.hyprimate.closeMs}")

      hex_a="#7aa2f7"
      hex_b="#ebcb8b"
      if [ -r "$wal" ]; then
        a=$(jq -r '.colors.color4 // empty' "$wal" 2>/dev/null || true)
        b=$(jq -r '.colors.color3 // .colors.color2 // empty' "$wal" 2>/dev/null || true)
        [ -n "$a" ] && hex_a="$a"
        [ -n "$b" ] && hex_b="$b"
      fi
      color_a=$(hex_to_vec3 "$hex_a")
      color_b=$(hex_to_vec3 "$hex_b")

      params=$(jq -nc \
        --argjson strength "$strength" \
        --argjson spread "$spread" \
        --argjson unit "$unit" \
        --argjson density "$density" \
        --argjson color_a "$color_a" \
        --argjson color_b "$color_b" \
        --argjson border_px "${toString borderPx}" \
        '{strength: $strength, spread: $spread, unit: $unit, density: $density, color_a: $color_a, color_b: $color_b, border_px: $border_px, sample_border: false}')

      lua="hl.config({ plugin = { hyprimate = { window = { open = { enabled = $enabled, effect_duration = $open_ms, effect_parameters = [==[$params]==] }, close = { enabled = $enabled, effect_duration = $close_ms, effect_parameters = [==[$params]==] } } } } })"

      # Persist for hyprctl reload / hypr-apply-colors so wal colors and runtime tweaks
      # are never wiped back to static defaults when Hyprland re-reads hyprland.lua.
      rt_dir="''${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
      mkdir -p "$rt_dir"
      printf '%s\n' "$lua" > "$rt_dir/hyprimate-runtime.lua.new"
      mv -f "$rt_dir/hyprimate-runtime.lua.new" "$rt_dir/hyprimate-runtime.lua"

      if [ -z "''${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
        sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' 2>/dev/null || true)
        [ -n "$sig" ] || exit 0
        export HYPRLAND_INSTANCE_SIGNATURE="$sig"
      fi

      hyprctl eval "$lua" >/dev/null 2>&1 || true
    '';
  };
in {
  options.hydrix.glitch.windows.hyprimate = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Glitch windows as they open and close with the hyprimate plugin (GPU, inside
        Hyprland, drawn on the window itself, moving continuously) instead of
        hydrix-glitch's overlay (`windows.open`, turned off by this). Opening assembles the
        window from slices that slide in and settle; closing throws them out and switches
        it off like a CRT. Uses `strength`, `spread`, `unit` and `density`; ghosts and blocks
        take the window's border colours. Needs hydrix.hyprland.configFormat = "lua".
      '';
    };
    livePath = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "/home/user/Hydrix/theming/glitch/hyprimate";
      description = ''
        Load the effect package from this directory instead of the store copy, for tuning:
        hyprimate rereads effect.json and the shader at every `hyprctl reload`, so edits apply
        without a rebuild. Parameters can also change live with `hyprctl eval`
        (plugin.hyprimate.window.open.effect_parameters).
      '';
    };
    openMs = lib.mkOption {
      type = lib.types.ints.between 100 5000;
      default = 500;
      description = "How long an opening glitch lasts, ms.";
    };
    closeMs = lib.mkOption {
      type = lib.types.ints.between 100 5000;
      default = 350;
      description = "How long a closing glitch lasts, ms.";
    };
  };

  config = lib.mkIf on {
    assertions = [
      {
        assertion = !w.open;
        message = "hydrix.glitch.windows.hyprimate replaces hydrix.glitch.windows.open; turn one off.";
      }
    ];
    hydrix.glitch.windows.open = lib.mkOverride 1200 false;
    hydrix.hyprland.hyprimate.enable = true;
    # Stock Hyprland 0.57 skips hyprimate's custom window shader whenever a window
    # blurs behind itself; disabling per-window blur lets every window run the shader
    # while keeping decoration.blur.enabled = true for layer-shell surfaces.
    hydrix.hyprland.config.windowRules = [
      {
        match.class = ".*";
        no_blur = true;
      }
    ];
    # Keep Hyprland's native open/close virtually full-size (popin 99%: no visible zoom,
    # while still keeping Hyprland's animatingIn() flag active so hyprimate triggers), and
    # snap sibling windows straight to their new tiled geometry instead of sliding underneath.
    hydrix.hyprland.config.animations = [
      {
        leaf = "windowsIn";
        enabled = true;
        speed = w.hyprimate.openMs / 100.0;
        style = "popin 99%";
      }
      {
        leaf = "windowsOut";
        enabled = true;
        speed = w.hyprimate.closeMs / 100.0;
        style = "popin 99%";
      }
      {
        leaf = "windowsMove";
        enabled = false;
        speed = 1;
      }
    ];
    hydrix.hyprland.config.settings.plugin.hyprimate.window = {
      open = event w.hyprimate.openMs;
      close = event w.hyprimate.closeMs;
    };
    # Re-apply synced wal colors and live glitch.conf values after every hyprctl reload.
    hydrix.hyprland.config.raw.lua = ''
      package.loaded["hyprimate-runtime"] = nil
      pcall(require, "hyprimate-runtime")
    '';
    home-manager.users.${config.hydrix.username} = {
      systemd.user.services.hydrix-hyprimate-sync = {
        Unit = {
          Description = "Sync hydrix glitch.conf and wal colors into hyprimate";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${syncScript}/bin/hydrix-hyprimate-sync";
        };
        Install.WantedBy = ["hyprland-session.target"];
      };
      systemd.user.paths.hydrix-hyprimate-sync = {
        Unit = {
          Description = "Watch glitch.conf and wal colors for hyprimate runtime sync";
          PartOf = ["hyprland-session.target"];
        };
        Path.PathChanged = [
          "%h/.config/hydrix/glitch.conf"
          "%h/.cache/wal/colors.json"
          "%h/.cache/hydrix/boot-theme.trigger"
          "%h/.config/hypr/colors.lua"
        ];
        Install.WantedBy = ["hyprland-session.target"];
      };
    };
  };
}
