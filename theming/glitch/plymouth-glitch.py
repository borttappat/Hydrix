"""Glitch bursts on the Hydrix Plymouth title (theming/glitch/plymouth.nix).

Glitch style after DanielTallon/nix-packages plymouth-nixos-chase (MIT).

Takes a rendered Hydrix Plymouth theme directory and, in place:
  - renders glitch-1.png ... glitch-N.png from its title.png: two ghost
    copies split sideways, uneven horizontal bands torn, a few corrupted
    blocks and scanlines, in the given colors. Strength follows a burst
    curve (hits hard, stutters, fades out). Every frame is the title padded
    left and right by the same amount, so torn bands have room to move.
    Seeded per frame, so the output is identical on every render.
  - patches hydrix.script to show the clean title, and play the frames once
    at a random interval (no bursts while a password prompt is up).

Fails if hydrix.script no longer has the lines it patches, so a Hydrix
change to the splash script breaks the build instead of the boot.

Usage: plymouth-glitch.py <theme-dir> <frames> <hold-ticks> <min-ticks> <span-ticks>
                          <split> <split2> <block> <block2>
"""
import random
import sys
from pathlib import Path

from PIL import Image, ImageDraw

TEAR = 0.12       # max band shift, as a share of the title width
SPLIT = 0.025     # ghost offset, as a share of the title width
SCANLINES = 0.45  # how transparent the scanlines get at full strength
BURST = [1.0, 0.45, 0.85, 0.3, 0.12]
MARKER = "# ── Title glitch bursts (Hydrix theming/glitch/plymouth.nix)"


def rgb(value):
    h = value.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def strength(i, n):
    return BURST[round(i * (len(BURST) - 1) / max(1, n - 1))]


def glitch(title, pad, k, rng, split, split2, block, block2):
    w, h = title.size
    width = w + 2 * pad
    frame = Image.new("RGBA", (width, h), (0, 0, 0, 0))

    # Ghosts in two colorscheme colors, one each side, under the title.
    s = max(1, round(w * SPLIT * k))
    ghost_alpha = title.getchannel("A").point(lambda v: int(v * 0.8))
    for color, dx in ((split, -s), (split2, s)):
        ghost = Image.new("RGBA", title.size, color + (255,))
        ghost.putalpha(ghost_alpha)
        frame.alpha_composite(ghost, (pad + dx, 0))
    frame.alpha_composite(title, (pad, 0))

    # Tearing: uneven bands, some shifted sideways (clipped, not wrapped).
    lo, hi = max(1, round(h * 0.06)), max(2, round(h * 0.25))
    y = 0
    while y < h:
        y2 = min(y + rng.randint(lo, hi), h)
        if rng.random() < 0.45 * k:
            dx = round((rng.random() * 2 - 1) * w * TEAR * k)
            band = frame.crop((0, y, width, y2))
            frame.paste((0, 0, 0, 0), (0, y, width, y2))
            frame.paste(band, (dx, y))
        y = y2

    # Corrupted blocks over the title's area.
    draw = ImageDraw.Draw(frame)
    for _ in range(rng.randint(0, round(6 * k))):
        bw = rng.randint(max(2, round(h * 0.4)), max(3, round(h * 1.4)))
        bh = rng.randint(max(1, round(h * 0.08)), max(2, round(h * 0.2)))
        x0 = rng.randint(pad, max(pad, pad + w - bw))
        y0 = rng.randint(0, max(0, h - bh))
        draw.rectangle((x0, y0, x0 + bw, y0 + bh), fill=rng.choice((block, block2)) + (255,))

    # Scanlines: 2 faded rows out of every 4.
    alpha = frame.getchannel("A")
    faded = alpha.point(lambda v: int(v * (1 - SCANLINES * k)))
    mask = Image.new("L", frame.size, 0)
    mdraw = ImageDraw.Draw(mask)
    for row in range(0, h, 4):
        mdraw.rectangle((0, row, width, row + 1), fill=255)
    frame.putalpha(Image.composite(faded, alpha, mask))
    return frame


def script_parts(frames, hold, min_ticks, span_ticks):
    # Loaded inside a function: a top-level loop would make i a global, and
    # Plymouth resolves a name globally before creating a local one, so every
    # function's i would be that one variable. Nested loops (layout_messages
    # -> render_line -> string_find) then never end and plymouthd hangs.
    load = f"""
# Glitch frames are the title padded left and right by the same amount.
glitch_frames = {frames};
fun glitch_load() {{
  for (i = 0; i < glitch_frames; i++)
    global.glitch_img[i] = Image("glitch-" + (i + 1) + ".png");
}}
glitch_load();
glitch_pad = (glitch_img[0].GetWidth() - title_orig_w) / 2;
"""
    layout = """  global.title_y = screen_h - margin_px - title_h;
  global.title_scaled = title_image.Scale(title_w, title_h);
  title_sprite.SetImage(title_scaled);
  title_sprite.SetPosition(title_x, title_y, 10);
  # Scaled once per layout, so a burst only swaps images.
  global.glitch_x = title_x - Math.Int(glitch_pad * title_h / title_orig_h);
  for (i = 0; i < glitch_frames; i++)
    global.glitch_scaled[i] = glitch_img[i].Scale(Math.Int(glitch_img[i].GetWidth() * title_h / title_orig_h), title_h);
  global.glitch_step = -1;
"""
    funcs = f"""{MARKER}
# The clean title most of the time; every so often the glitch frames play
# once, {hold} refresh ticks (50 per second) each. No bursts start while a
# password prompt is up.
fun glitch_reset_wait() {{
  global.glitch_wait = {min_ticks} + Math.Int(Math.Random() * {span_ticks});
}}
glitch_reset_wait();
global.glitch_tick = 0;

fun glitch_show(step) {{
  title_sprite.SetImage(glitch_scaled[step]);
  title_sprite.SetPosition(glitch_x, title_y, 10);
}}

fun glitch_cb() {{
  if (global.glitch_step < 0) {{
    if (global.awaiting_password) return;
    global.glitch_wait = global.glitch_wait - 1;
    if (global.glitch_wait > 0) return;
    global.glitch_step = 0;
    global.glitch_tick = 0;
    glitch_show(0);
    return;
  }}
  global.glitch_tick = global.glitch_tick + 1;
  if (global.glitch_tick < {hold}) return;
  global.glitch_tick = 0;
  global.glitch_step = global.glitch_step + 1;
  if (global.glitch_step < glitch_frames) {{
    glitch_show(global.glitch_step);
    return;
  }}
  global.glitch_step = -1;
  glitch_reset_wait();
  title_sprite.SetImage(title_scaled);
  title_sprite.SetPosition(title_x, title_y, 10);
}}

"""
    return load, layout, funcs


def patch(text, frames, hold, min_ticks, span_ticks):
    if MARKER in text:
        return text
    load, layout, funcs = script_parts(frames, hold, min_ticks, span_ticks)
    edits = [
        ('bar_image = Image("progress.png");\nbar_sprite = Sprite();\n',
         lambda a: a + load),
        ("  title_sprite.SetImage(title_image.Scale(title_w, title_h));\n"
         "  title_sprite.SetPosition(title_x, screen_h - margin_px - title_h, 10);\n",
         lambda a: layout),
        ("fun resize_cb() {\n  ticker_cb();\n",
         lambda a: funcs + "fun resize_cb() {\n  ticker_cb();\n  glitch_cb();\n"),
    ]
    for anchor, replace in edits:
        if text.count(anchor) != 1:
            sys.exit(f"plymouth-glitch: hydrix.script changed, cannot find:\n{anchor}")
        text = text.replace(anchor, replace(anchor))
    if any(line.startswith("for (") for line in text.splitlines()):
        sys.exit("plymouth-glitch: top-level for loop in hydrix.script (global loop variable)")
    return text


def main():
    theme = Path(sys.argv[1])
    frames, hold, min_ticks, span_ticks = (int(a) for a in sys.argv[2:6])
    split, split2, block, block2 = (rgb(c) for c in sys.argv[6:10])

    title = Image.open(theme / "title.png").convert("RGBA")
    pad = round(title.width * (TEAR + SPLIT)) + 2
    for i in range(frames):
        frame = glitch(title, pad, strength(i, frames), random.Random(i), split, split2, block, block2)
        frame.save(theme / f"glitch-{i + 1}.png")

    script = theme / "hydrix.script"
    script.write_text(patch(script.read_text(), frames, hold, min_ticks, span_ticks))


main()
