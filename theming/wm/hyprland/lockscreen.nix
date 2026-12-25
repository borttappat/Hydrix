# Lockscreen widgets and the hyprlock that draws them.
#
# User configs write hyprlock.conf and the lock session; this module gives them
# hydrix.hyprland.hyprlock (internal):
#   package  hyprlock with Hydrix's fixes, plus the glitch patch with the glitch lock
#   widgets  ~/.config/hypr/hyprlock-widgets.conf, which hyprlock.conf sources: password
#            field, clock and date, the blocks
#            (hydrix.hyprland.hyprlockBlocks) and, glitching, the LOCKED title
#   run      runs `package` with "$@" while it renders the blocks (and the glitch
#            clock and date) into ~/.cache/hydrix/hyprlock, which `widgets` reads
#
# With hydrix.glitch.lock (theming/glitch/options.nix) the clock, date, password
# field and block row stack at equal gaps and burst in turn; without it, the plain
# layout. Nothing of the glitch is built when it is off.
{
  config,
  lib,
  pkgs,
  ...
}: let
  ui = config.hydrix.graphical.ui;
  lk = config.hydrix.graphical.lockscreen;
  borderSize = toString ui.border;
  glitch = config.hydrix.glitch;
  gl = glitch.lock;
  glitchOn = glitch.enable && gl.enable;

  # Two races in hyprlock's async resources that leave a widget waiting on a
  # finished render for good: the finished listener is attached after the
  # gatherer thread may already be done (hyprwm/hyprlock#1071), and unload()
  # of a widget's null texture (the block images before their first render)
  # releases another widget's in-flight resource, such as the clock's.
  # The glitch patch (tools.hyprlockPatch): image widgets can play glitch frames
  # in bursts (glitch_frames, ...) and size/place themselves for a reference
  # screen height (reference_height); the lock title uses both.
  hyprlockPkg = pkgs.hyprlock.overrideAttrs (old: {
    patches =
      (old.patches or [])
      ++ [./hyprlock-async-resources.patch]
      ++ lib.optional glitchOn glitch.tools.hyprlockPatch;
  });

  blocks = config.hydrix.hyprland.hyprlockBlocks;
  # Shared bottom edge of the lockscreen blocks, below the password field
  # (center 0, -80, height 55) and the battery block's height above it.
  blocksBottom = -250;

  # The glitching lockscreen. Clock, date, password field and the block row stack
  # at equal gaps (hyprlock px, y up from the screen center); blocks hang from one
  # top line, so the gap above them stays even. Clock and date are images
  # re-rendered every minute while locked; they, the field and glitching blocks
  # burst every intervalMs, phases spread over it. Clock at the workspace names'
  # size by default.
  frames = glitch.tools.frames;
  # Blocks only jitter lightly: their text has to stay readable.
  framesRaw = glitch.tools.framesRaw ++ ["--jitter"];
  clockHeight =
    if gl.clockHeight != null
    then gl.clockHeight
    else glitch.tools.titleSize;
  dateHeight =
    if gl.dateHeight != null
    then gl.dateHeight
    else builtins.floor (glitch.tools.titleSize / 3);
  fieldH = 55 + 2 * ui.border;
  stackGap = 40;
  fieldY = -60;
  dateY = fieldY + fieldH / 2 + stackGap + dateHeight / 2;
  clockY = dateY + dateHeight / 2 + stackGap + clockHeight / 2;
  blocksTop = fieldY - fieldH / 2 - stackGap;
  phase = n: n * gl.intervalMs / 4;
  # Where a block sits on its canvas, and the canvas center's y: on the line
  # below the password field (plain lockscreen), hanging from the stack's
  # (align "stack"), or centered on the screen (align "center").
  canvasAlign = b:
    if !glitchOn
    then "bottom"
    else if b.align == "stack"
    then "top"
    else "center";
  blockY = b:
    {
      bottom = blocksBottom + blockCanvas / 2;
      top = blocksTop - blockCanvas / 2;
      center = 0;
    }.${
      canvasAlign b
    };
  # Each widget draws its next gap itself, uniformly from interval +- jitter,
  # after a first burst at its phase.
  glitchKeysEvery = intervalMs: jitterMs: phaseMs: ''
    glitch_frame_ms = ${toString (lib.max 10 (builtins.floor (glitch.frameMs / glitch.speed + 0.5)))}
    glitch_gap_min_ms = ${toString (lib.max 0 (intervalMs - jitterMs))}
    glitch_gap_max_ms = ${toString (intervalMs + jitterMs)}
    glitch_phase_ms = ${toString phaseMs}
  '';
  glitchKeys = glitchKeysEvery gl.intervalMs gl.jitterMs;
  # Glitching blocks: every blockIntervalMs, phases spread evenly over it in
  # the order of their names, so no two burst together.
  glitchBlocks = lib.filter (n: blocks.${n}.glitch) (lib.attrNames blocks);
  blockPhase = name:
    (lib.lists.findFirstIndex (n: n == name) 0 glitchBlocks + 1)
    * gl.blockIntervalMs
    / (builtins.length glitchBlocks + 1);
  # Clock and date while locked: once before hyprlock starts (`once`), then at
  # every minute.
  lockClock = pkgs.writeShellScript "hyprlock-clock" ''
    PATH=${lib.makeBinPath [pkgs.coreutils]}
    render() {
      ${frames} --height ${toString clockHeight} "$1/clock" "$(date +%H:%M)"
      ${frames} --height ${toString dateHeight} "$1/date" "$(date '+%A %d %B %Y' | tr '[:lower:]' '[:upper:]')"
    }
    if [ "''${2:-}" = once ]; then
      render "$1"
      exit 0
    fi
    sleep_pid=
    trap 'kill "$sleep_pid" 2>/dev/null; exit 0' TERM INT
    while :; do
      sleep $((60 - 10#$(date +%S))) &
      sleep_pid=$!
      wait "$sleep_pid"
      render "$1"
    done
  '';
  # Square canvas every block is drawn on. hyprlock scales an image so its
  # shorter side equals `size`; a fixed square keeps that scale at exactly 1.
  blockCanvas = 40 * 4 / 3 * lib.foldl' lib.max 1 (lib.mapAttrsToList (_: b: b.fontSize) blocks);

  # Renders the lockscreen blocks while hyprlock runs, into
  # $XDG_RUNTIME_DIR/hyprlock: every block command's pango markup becomes a
  # PNG (transparent by default; optional rounded color0 background when
  # opacity > 0). Exits with the lock session that started it.
  lockWidgetsConfig = pkgs.writeText "hyprlock-widgets.json" (builtins.toJSON {
    canvas = blockCanvas;
    radius = lk.rounding;
    font = config.hydrix.graphical.font.family;
    blocks =
      lib.mapAttrs (_: b: {
        inherit (b) command fontSize opacity group glitch;
        align = canvasAlign b;
      })
      blocks;
    framesRaw =
      if glitchOn
      then framesRaw
      else null;
  });
  lockWidgetsPy = pkgs.writeText "hyprlock-widgets.py" ''
    import json, os, signal, subprocess, sys, threading
    import gi
    gi.require_version("Pango", "1.0")
    gi.require_version("PangoCairo", "1.0")
    from gi.repository import GLib, Pango, PangoCairo
    import cairo

    with open(sys.argv[1]) as f:
        cfg = json.load(f)
    out = sys.argv[2]
    parent = os.getppid()
    stop = threading.Event()


    def colors():
        try:
            with open(os.path.expanduser("~/.cache/wal/colors.json")) as f:
                w = json.load(f)
            return w["colors"]["color0"], w["special"]["foreground"]
        except (OSError, ValueError, KeyError):
            return "#101010", "#dfdfdf"


    def rgb(h):
        h = h.lstrip("#")
        return [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]


    def replace(path, write):
        write(path + ".tmp")
        os.replace(path + ".tmp", path)


    def layout_for(ctx, block, markup):
        layout = PangoCairo.create_layout(ctx)
        font = Pango.FontDescription.from_string(cfg["font"])
        font.set_size(block["fontSize"] * Pango.SCALE)
        layout.set_font_description(font)
        try:
            layout.set_markup(markup, -1)
        except GLib.Error:
            layout.set_text(markup, -1)
        if block["opacity"] > 0:
            em = block["fontSize"] * 4 / 3
            return layout, round(em * 1.2), round(em * 0.8)
        return layout, 0, 0


    def measure(block, markup):
        ctx = cairo.Context(cairo.ImageSurface(cairo.FORMAT_ARGB32, 1, 1))
        layout, px, py = layout_for(ctx, block, markup)
        _, text = layout.get_pixel_extents()
        return text.width + 2 * px, text.height + 2 * py


    # Draws the block horizontally centered on the canvas, at its bottom edge,
    # top edge or vertical center (the block's align), so hyprlock positions it
    # by that, at size w x h (its group's largest block). A glitching block's
    # frames come from framesRaw.
    def render(path, block, markup, w, h, bg, fg):
        size = cfg["canvas"]
        surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
        if markup:
            ctx = cairo.Context(surface)
            layout, px, py = layout_for(ctx, block, markup)
            _, text = layout.get_pixel_extents()
            scale = min(1, size / max(w, h))
            top = {"top": 0, "center": (size - h * scale) / 2}.get(block["align"], size - h * scale)
            ctx.translate((size - w * scale) / 2, top)
            ctx.scale(scale, scale)
            if block["opacity"] > 0:
                r = min(cfg["radius"], w / 2, h / 2)
                ctx.new_sub_path()
                ctx.arc(w - r, r, r, -1.5708, 0)
                ctx.arc(w - r, h - r, r, 0, 1.5708)
                ctx.arc(r, h - r, r, 1.5708, 3.1416)
                ctx.arc(r, r, r, 3.1416, 4.7124)
                ctx.close_path()
                ctx.set_source_rgba(*rgb(bg), block["opacity"])
                ctx.fill()
            ctx.set_source_rgb(*rgb(fg))
            ctx.move_to(px - text.x, py - text.y)
            PangoCairo.show_layout(ctx, layout)
        if block["glitch"] and cfg["framesRaw"]:
            # Frames first, then the block itself (framesRaw writes both).
            surface.flush()
            stride, data = surface.get_stride(), bytes(surface.get_data())
            rows = b"".join(data[r * stride:r * stride + size * 4] for r in range(size))
            unit = round(block["fontSize"] * 4 / 3 * 1.2)
            try:
                subprocess.run(cfg["framesRaw"] + ["--unit", str(unit), str(size), str(size), path[:-len(".png")]],
                               input=rows, timeout=10, check=True)
                return
            except (OSError, subprocess.SubprocessError):
                pass
        replace(path, surface.write_to_png)


    def run(command):
        try:
            return subprocess.run(["/bin/sh", "-c", command], capture_output=True,
                                  text=True, timeout=10).stdout.rstrip("\n")
        except (OSError, subprocess.TimeoutExpired):
            return ""


    def blocks():
        last = {}
        while not stop.is_set():
            bg, fg = colors()
            markups = {name: run(block["command"]) for name, block in cfg["blocks"].items()}
            sizes = {name: measure(cfg["blocks"][name], m) for name, m in markups.items() if m.strip()}
            # Shown blocks sharing a group take the group's widest and tallest size.
            own = dict(sizes)
            for name in sizes:
                group = cfg["blocks"][name]["group"]
                if group is not None:
                    peers = [own[n] for n in own if cfg["blocks"][n]["group"] == group]
                    sizes[name] = (max(w for w, _ in peers), max(h for _, h in peers))
            for name, block in cfg["blocks"].items():
                markup = markups[name] if name in sizes else ""
                w, h = sizes.get(name, (0, 0))
                if last.get(name) != (markup, w, h, bg, fg):
                    last[name] = (markup, w, h, bg, fg)
                    render(os.path.join(out, name + ".png"), block, markup, w, h, bg, fg)
            stop.wait(5)



    def quit(*_):
        stop.set()
        sys.exit(0)


    signal.signal(signal.SIGTERM, quit)
    signal.signal(signal.SIGINT, quit)
    threading.Thread(target=blocks, daemon=True).start()
    while os.getppid() == parent:
        stop.wait(1)
    quit()
  '';
  lockWidgets = pkgs.writeShellScript "hyprlock-widgets" ''
    export GI_TYPELIB_PATH=${lib.makeSearchPath "lib/girepository-1.0" [pkgs.pango.out pkgs.glib.out pkgs.harfbuzz pkgs.gobject-introspection]}
    exec ${pkgs.python3.withPackages (ps: [ps.pygobject3 ps.pycairo])}/bin/python3 ${lockWidgetsPy} ${lockWidgetsConfig} "$@"
  '';
  # BATTERY block: charge bar, status and time to empty/full, from the first
  # BAT* power supply. Prints nothing without one, which hides the block.
  hyprlockBattery = pkgs.writeShellApplication {
    name = "hyprlock-battery";
    runtimeInputs = [pkgs.jq pkgs.coreutils];
    text = ''
      bat=$(find /sys/class/power_supply -maxdepth 1 -name 'BAT*' | sort | head -n1)
      [ -n "$bat" ] || exit 0
      read_() { cat "$bat/$1" 2>/dev/null || echo 0; }
      cap=$(read_ capacity)
      status=$(read_ status)
      now=$(read_ energy_now); full=$(read_ energy_full); rate=$(read_ power_now)
      if [ "$now" = 0 ]; then now=$(read_ charge_now); full=$(read_ charge_full); rate=$(read_ current_now); fi
      wal="$HOME/.cache/wal/colors.json"
      [ -f "$wal" ] || wal=/dev/null
      jq -rn --argjson cap "$cap" --arg status "$status" --argjson now "$now" --argjson full "$full" \
        --argjson rate "$rate" --argjson w 32 --slurpfile wal "$wal" '
        def color($col): "<span color=\"\($col)\">\(.)</span>";
        def rep($n): if $n > 0 then . * $n else "" end;
        def hm: (. * 60 | floor) as $m | "\($m / 60 | floor)h \($m % 60 | tostring | if length < 2 then "0" + . else . end)m";
        ($wal[0] // {}) as $p
        | {fg: ($p.special.foreground // "#dfdfdf"), title: ($p.colors.color4 // "#7aa2f7"),
           on: ($p.colors.color2 // "#9ece6a"), dim: ($p.colors.color8 // "#808080"),
           warn: ($p.colors.color1 // "#f7768e")} as $c
        | (($cap | tostring) + "%") as $aside
        | ([$cap * $w / 100 | round, $w] | min) as $fill
        | (if $rate <= 0 then ""
           elif $status == "Discharging" then " · " + ($now / $rate | hm) + " left"
           elif $status == "Charging" then " · " + (($full - $now) / $rate | hm) + " to full"
           else "" end) as $eta
        | [ ("<b>" + ("BATTERY" | color($c.title)) + (" " * ($w - 7 - ($aside | length))) + ($aside | color($c.fg)) + "</b>"),
            (("█" | rep($fill) | color(if $status == "Discharging" and $cap <= 20 then $c.warn else $c.on end))
              + ("░" | rep($w - $fill) | color($c.dim))),
            ((if $status == "Not charging" then "plugged in · held at \($cap)%" else ($status | ascii_downcase) end) + $eta | color($c.dim)) ]
        | join("\n")' 2>/dev/null || true
    '';
  };

  # The widget renderer lives exactly as long as hyprlock. hyprlock.conf reads
  # the rendered images through ~/.cache/hydrix/hyprlock, since its paths cannot
  # expand $XDG_RUNTIME_DIR. Not exec'd, so the trap cleans up after hyprlock.
  run = pkgs.writeShellScript "hyprlock-run" ''
    dir="$XDG_RUNTIME_DIR/hyprlock"
    rm -rf "$dir" && mkdir -p "$dir" "$HOME/.cache/hydrix"
    ln -sfn "$dir" "$HOME/.cache/hydrix/hyprlock"
    ${lockWidgets} "$dir" &
    helpers=$!
    ${lib.optionalString glitchOn ''
      ${lockClock} "$dir" once
      ${lockClock} "$dir" &
      helpers="$helpers $!"
    ''}
    trap 'kill $helpers 2>/dev/null; rm -rf "$dir"' EXIT
    ${lib.optionalString glitchOn ''
      # Bursts off at runtime (hydrix-glitch off): the password field without them.
      # The clock, date, blocks and title already render their frames clean.
      state=$(${glitch.tools.cli} get bursts 2>/dev/null) || state=${
        if glitch.bursts
        then "on"
        else "off"
      }
      if [ "$state" = off ]; then
        # Both files, the config pointed at the copied widgets.
        ${pkgs.gnused}/bin/sed 's/^\([[:space:]]*\)glitch = 1$/\1glitch = 0/' \
          "$HOME/.config/hypr/hyprlock-widgets.conf" > "$dir/hyprlock-widgets.conf" &&
          ${pkgs.gnused}/bin/sed -e 's/^\([[:space:]]*\)glitch = 1$/\1glitch = 0/' \
            -e "s|$HOME/.config/hypr/hyprlock-widgets.conf|$dir/hyprlock-widgets.conf|" \
            "$HOME/.config/hypr/hyprlock.conf" > "$dir/hyprlock.conf" &&
          set -- --config "$dir/hyprlock.conf"
      fi
    ''}
    ${hyprlockPkg}/bin/hyprlock "$@"
  '';

  # The LOCKED title where the splash title sits (frames rendered by Hydrix),
  # sized for the splash's reference height and scaled to each screen by the
  # patched hyprlock (reference_height).
  title = let
    t = glitch.tools;
  in ''
    image {
      monitor =
      path = ${t.lockTitle}.png
      size = ${toString t.titleSize}
      reference_height = ${toString (builtins.floor t.refHeight)}
      rounding = 0
      border_size = 0
      halign = right
      valign = bottom
      position = -${toString (builtins.floor (t.rightRatio * t.refHeight + 0.5))}, ${toString (builtins.floor (t.bottomRatio * t.refHeight + 0.5))}
      glitch_frames = ${toString glitch.frames}
      glitch_frame_ms = ${toString (lib.max 10 (builtins.floor (glitch.frameMs / glitch.speed + 0.5)))}
      glitch_gap_min_ms = ${toString glitch.gap.minMs}
      glitch_gap_max_ms = ${toString glitch.gap.maxMs}
    }
  '';

  widgets = ''
    input-field {
      size = 300, 55
      position = 0, ${toString (
      if glitchOn
      then fieldY
      else -80
    )}
      monitor =
      dots_center = true
      fade_on_empty = false
      placeholder_text = ${lk.text}
      fail_text = ${lk.wrongText}
      rounding = ${toString lk.rounding}
      outline_thickness = ${borderSize}
      font_family = ${lk.font}
      outer_color = $lockAccent
      inner_color = $lockBg
      font_color = $lockFg
      fail_color = $lockWrong
      check_color = $lockAccent
      halign = center
      valign = center
      ${lib.optionalString glitchOn ''
      glitch = 1
      glitch_color_1 = $lockAccent
      glitch_color_2 = $lockWrong
      glitch_block_color = $lockAccent
      ${glitchKeys (phase 2)}''}
    }

    ${
      if glitchOn
      then
        lib.concatMapStrings (w: ''
          image {
            monitor =
            path = ~/.cache/hydrix/hyprlock/${w.name}.png
            reload_time = 1
            size = ${toString w.height}
            rounding = 0
            border_size = 0
            position = 0, ${toString w.y}
            halign = center
            valign = center
            glitch_frames = ${toString glitch.frames}
            ${glitchKeys (phase 1)}
          }
        '') [
          {
            name = "clock";
            height = clockHeight;
            y = clockY;
          }
          {
            name = "date";
            height = dateHeight;
            y = dateY;
          }
        ]
      else ''
        label {
          monitor =
          text = cmd[update:1000] echo "$(date +"%H:%M:%S")"
          color = $lockFg
          font_size = ${toString lk.clockSize}
          font_family = ${lk.font}
          position = 0, 180
          halign = center
          valign = center
        }

        label {
          monitor =
          text = cmd[update:1000] echo "$(date +"%A, %B %d, %Y")"
          color = $lockFg
          font_size = ${toString (lk.clockSize / 3)}
          font_family = ${lk.font}
          position = 0, 100
          halign = center
          valign = center
        }
      ''
    }

    ${lib.concatStrings (lib.mapAttrsToList (name: b: ''
        image {
          monitor =
          path = ~/.cache/hydrix/hyprlock/${name}.png
          reload_time = 1
          size = ${toString blockCanvas}
          rounding = 0
          border_size = 0
          position = ${b.x}, ${toString (blockY b)}
          halign = center
          valign = center
          ${lib.optionalString (glitchOn && b.glitch) ''
          glitch_frames = ${toString glitch.frames}
          ${glitchKeysEvery gl.blockIntervalMs gl.blockJitterMs (blockPhase name)}''}
        }
      '')
      blocks)}

    ${lib.optionalString glitchOn title}
  '';
in {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.hyprland.enable) {
    hydrix.hyprland.hyprlock = {
      package = hyprlockPkg;
      inherit widgets run;
    };

    # Centered below the password field.
    hydrix.hyprland.hyprlockBlocks.battery = lib.mkIf lk.battery.enable {
      command = "${hyprlockBattery}/bin/hyprlock-battery";
      x = "0";
      align = "stack";
    };
  };
}
