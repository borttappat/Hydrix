//! Text rendering and the glitch burst, ported from theming/glitch/plymouth-glitch.py
//! so the overlay matches the splash title. The launcher glitches a whole panel
//! with the same code (`frame` with a `Spread`).
//!
//! Images are premultiplied ARGB8888, the layout wl_shm's Argb8888 buffers use,
//! so frames go to the compositor without conversion and blending is integer math.

use ab_glyph::{point, Font, FontVec, PxScale, ScaleFont};

pub const TEAR: f32 = 0.12; // max band shift, as a share of the text width
pub const SPLIT: f32 = 0.025; // ghost offset, as a share of the text width
const SCANLINES: f32 = 0.45; // how transparent the scanlines get at full strength
const BURST: [f32; 5] = [1.0, 0.45, 0.85, 0.3, 0.12];
const OPAQUE: usize = 250; // alpha from which a pixel casts a ghost with `opaque_ghosts`

pub type Rgb = [f32; 3];

/// Premultiplied ARGB8888 pixels, one u32 each (0xAARRGGBB).
#[derive(Clone)]
pub struct Image {
    pub w: usize,
    pub h: usize,
    pub px: Vec<u32>,
}

/// `color` at `alpha`, premultiplied.
pub fn premul(color: Rgb, alpha: f32) -> u32 {
    let a = (alpha.clamp(0.0, 1.0) * 255.0 + 0.5) as u32;
    let ch = |c: f32| (c.clamp(0.0, 1.0) * a as f32 + 0.5) as u32;
    (a << 24) | (ch(color[0]) << 16) | (ch(color[1]) << 8) | ch(color[2])
}

/// Every channel of a premultiplied pixel times `f`/256 (f in 0..=256),
/// rounded. Two channels per multiply; each fits its 16-bit lane.
#[inline]
pub fn scale(p: u32, f: u32) -> u32 {
    let rb = ((((p & 0x00FF_00FF) * f) + 0x0080_0080) >> 8) & 0x00FF_00FF;
    let ag = ((((p >> 8) & 0x00FF_00FF) * f) + 0x0080_0080) & 0xFF00_FF00;
    rb | ag
}

/// Source-over for premultiplied pixels.
#[inline]
pub fn over(dst: u32, src: u32) -> u32 {
    let sa = src >> 24;
    match sa {
        255 => src,
        0 => dst,
        _ => src + scale(dst, 256 - (sa + (sa >> 7))),
    }
}

/// A 0..1 factor as `scale`'s 0..=256.
#[inline]
pub fn factor(f: f32) -> u32 {
    (f.clamp(0.0, 1.0) * 256.0 + 0.5) as u32
}

impl Image {
    pub fn new(w: usize, h: usize) -> Self {
        Image { w, h, px: vec![0; w * h] }
    }

    /// Source-over at (x0, y0), clipped.
    pub fn composite(&mut self, src: &Image, x0: i64, y0: i64) {
        self.composite_map(src, x0, y0, |p| p);
    }

    /// `composite` with every source pixel passed through `f` first.
    pub fn composite_map(&mut self, src: &Image, x0: i64, y0: i64, f: impl Fn(u32) -> u32) {
        let xs = (-x0).max(0) as usize;
        let xe = (self.w as i64 - x0).min(src.w as i64).max(0) as usize;
        if xs >= xe {
            return;
        }
        for y in 0..src.h {
            let ty = y as i64 + y0;
            if ty < 0 || ty >= self.h as i64 {
                continue;
            }
            let srow = &src.px[y * src.w + xs..y * src.w + xe];
            let start = ty as usize * self.w + (xs as i64 + x0) as usize;
            for (d, &s) in self.px[start..start + srow.len()].iter_mut().zip(srow) {
                if s != 0 {
                    *d = over(*d, f(s));
                }
            }
        }
    }

    /// Bytes for an Argb8888 wl_shm buffer (little endian: B, G, R, A).
    pub fn to_argb(&self) -> Vec<u8> {
        let mut out = vec![0; self.px.len() * 4];
        self.write_argb(&mut out, 1.0);
        out
    }

    /// Into an Argb8888 buffer, every pixel times `alpha` (a fade).
    pub fn write_argb(&self, out: &mut [u8], alpha: f32) {
        let f = factor(alpha);
        for (d, &p) in out.chunks_exact_mut(4).zip(&self.px) {
            let p = if f >= 256 { p } else { scale(p, f) };
            d.copy_from_slice(&p.to_le_bytes());
        }
    }
}

pub fn parse_hex(s: &str) -> Option<Rgb> {
    let h = s.strip_prefix('#')?;
    if h.len() != 6 || !h.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    let v = |i: usize| u8::from_str_radix(&h[i..i + 2], 16).ok().map(|n| n as f32 / 255.0);
    Some([v(0)?, v(2)?, v(4)?])
}

/// `text` in one line, `height` px from ascender to descender, with
/// `kerning_em` extra space between characters (as a share of the em).
pub fn render_text(font: &FontVec, text: &str, height: f32, kerning_em: f32, color: Rgb) -> Image {
    let scale = PxScale::from(height);
    let sf = font.as_scaled(scale);
    let em = height * font.units_per_em().unwrap_or(1000.0) / font.height_unscaled();
    let kern = kerning_em * em;

    let mut glyphs = Vec::new();
    let mut caret = 0.0f32;
    let mut prev = None;
    for ch in text.chars() {
        let id = font.glyph_id(ch);
        if let Some(p) = prev {
            caret += sf.kern(p, id);
        }
        glyphs.push(id.with_scale_and_position(scale, point(caret, sf.ascent())));
        caret += sf.h_advance(id) + kern;
        prev = Some(id);
    }
    let w = ((caret - kern).ceil() as usize).max(1);
    let h = (height.ceil() as usize).max(1);

    // Coverage first, then one color at that alpha.
    let mut cov = vec![0.0f32; w * h];
    for g in glyphs {
        if let Some(og) = font.outline_glyph(g) {
            let b = og.px_bounds();
            og.draw(|x, y, c| {
                let px = x as i64 + b.min.x as i64;
                let py = y as i64 + b.min.y as i64;
                if px >= 0 && py >= 0 && (px as usize) < w && (py as usize) < h {
                    let p = &mut cov[py as usize * w + px as usize];
                    *p = (*p + c).min(1.0);
                }
            });
        }
    }
    Image { w, h, px: cov.into_iter().map(|a| premul(color, a)).collect() }
}

/// Side padding every frame gets, so torn bands have room to move.
pub fn pad_for(width: usize) -> usize {
    (width as f32 * (TEAR + SPLIT)).round() as usize + 2
}

pub fn padded(title: &Image) -> Image {
    padded_spread(title, &Spread::NONE)
}

/// `padded` with the room around it that frames with `spread` have.
pub fn padded_spread(title: &Image, spread: &Spread) -> Image {
    let (pad, vpad) = (spread.pad(title.w), spread.vpad);
    let mut frame = Image::new(title.w + 2 * pad, title.h + 2 * vpad);
    frame.composite(title, pad as i64, vpad as i64);
    frame
}

/// The burst's frames, same curve and seeding as the splash.
pub fn burst(title: &Image, frames: usize, colors: &Colors) -> Vec<Image> {
    curve(frames)
        .into_iter()
        .enumerate()
        .map(|(i, k)| frame(title, k, i as u64, colors, title.h, &Spread::NONE))
        .collect()
}

/// The splash's strength per frame: its five steps, picked by position.
pub fn curve(frames: usize) -> Vec<f32> {
    (0..frames)
        .map(|i| BURST[((i * (BURST.len() - 1)) as f32 / (frames.max(2) - 1) as f32).round() as usize])
        .collect()
}

/// The same curve, interpolated between its steps, so a burst of many frames
/// eases out instead of repeating steps.
pub fn curve_smooth(frames: usize) -> Vec<f32> {
    (0..frames)
        .map(|i| {
            let t = i as f32 / (frames.max(2) - 1) as f32 * (BURST.len() - 1) as f32;
            let j = (t.floor() as usize).min(BURST.len() - 2);
            let f = t - j as f32;
            BURST[j] * (1.0 - f) + BURST[j + 1] * f
        })
        .collect()
}

/// Vertical movement for a panel, so it does not only tear sideways: ghosts
/// also offset up and down, and column bands shift into `vpad` px of room
/// above and below, and the ghosts fade with the strength (a translucent
/// panel shows them through itself, so full ones tint it until the burst
/// ends). `Spread::NONE` is the splash's burst. Without `scanlines` every
/// pixel the glitch does not move keeps its value, so a player can tell the
/// glitch from the image (a window's focus burst draws only that); with
/// `opaque_ghosts` only the image's opaque pixels cast ghosts, so a
/// translucent background is not tinted all over. `reach` scales the sideways
/// movement (ghosts and torn bands, sized from the image's width): a wide
/// window tears as far as a narrower panel would. `density` multiplies the
/// corrupted blocks, so a large image gets as many per area as a small one.
pub struct Spread {
    pub vpad: usize,
    pub vsplit: f32, // ghost offset at full strength, as a share of the unit
    pub vtear: f32,  // max column shift at full strength, as a share of the unit
    pub fade_ghosts: bool,
    pub scanlines: bool,
    pub opaque_ghosts: bool,
    pub reach: f32,
    pub density: f32,
}

impl Spread {
    pub const NONE: Spread = Spread { vpad: 0, vsplit: 0.0, vtear: 0.0, fade_ghosts: false, scanlines: true, opaque_ghosts: false, reach: 1.0, density: 1.0 };

    /// Room for both movements at full strength, sized from `unit`.
    pub fn new(unit: usize, vsplit: f32, vtear: f32) -> Spread {
        let vpad = (unit as f32 * vsplit.max(vtear)).ceil() as usize + 2;
        Spread { vpad, vsplit, vtear, fade_ghosts: true, scanlines: true, opaque_ghosts: false, reach: 1.0, density: 1.0 }
    }

    /// Side padding of a `w` wide image's frames: `pad_for` at this reach.
    pub fn pad(&self, w: usize) -> usize {
        (w as f32 * (TEAR + SPLIT) * self.reach).round() as usize + 2
    }
}

#[derive(Clone, Copy, PartialEq)]
pub struct Colors {
    pub text: Rgb,
    pub split: Rgb,
    pub split2: Rgb,
    pub block: Rgb,
    pub block2: Rgb,
}

/// One glitched frame of `title` at strength `k`, seeded by `seed` (the frame
/// number, so every burst looks the same). Torn bands and blocks are sized from
/// `unit` px: the title's height, or a text line's for a taller image.
/// A light glitch for text that has to stay readable: only uneven bands shifted
/// sideways, by at most 3% of the width at full strength (no ghosts, blocks or
/// scanlines). Padded like `frame`, so a player places both the same way.
pub fn jitter(title: &Image, k: f32, seed: u64, unit: usize) -> Image {
    const SHIFT: f32 = 0.03;
    let rng = &mut Rng::new(seed);
    let (w, h) = (title.w, title.h);
    let u = unit.max(1) as f32;
    let pad = pad_for(w);
    let width = w + 2 * pad;
    let mut frame = Image::new(width, h);
    frame.composite(title, pad as i64, 0);
    let lo = ((u * 0.3).round() as usize).max(1);
    let hi = ((u * 1.0).round() as usize).max(2);
    let mut y = 0;
    while y < h {
        let y2 = (y + rng.range(lo, hi)).min(h);
        if rng.unit() < 0.4 * k {
            let dx = ((rng.unit() * 2.0 - 1.0) * w as f32 * SHIFT * k).round() as i64;
            let n = dx.unsigned_abs().min(width as u64) as usize;
            for row in y..y2 {
                let line = &mut frame.px[row * width..(row + 1) * width];
                if dx > 0 {
                    line.copy_within(..width - n, n);
                    line[..n].fill(0);
                } else if dx < 0 {
                    line.copy_within(n.., 0);
                    line[width - n..].fill(0);
                }
            }
        }
        y = y2;
    }
    frame
}

pub fn frame(title: &Image, k: f32, seed: u64, c: &Colors, unit: usize, spread: &Spread) -> Image {
    let rng = &mut Rng::new(seed);
    let w = title.w;
    let u = unit.max(1) as f32;
    let pad = spread.pad(w);
    let reach = w as f32 * spread.reach;
    let vpad = spread.vpad;
    let width = w + 2 * pad;
    let h = title.h + 2 * vpad;
    let mut frame = Image::new(width, h);

    // Ghosts in two colorscheme colors, one each side (and up/down with a
    // spread), under the title.
    let s = ((reach * SPLIT * k).round() as i64).max(1);
    let vs = (u * spread.vsplit * k).round() as i64;
    let ghost = if spread.fade_ghosts { 0.8 * k.min(1.0) } else { 0.8 };
    for (color, dx, dy) in [(c.split, -s, vs), (c.split2, s, -vs)] {
        let tint: [u32; 256] = std::array::from_fn(|a| {
            let cast = !spread.opaque_ghosts || a >= OPAQUE;
            if cast { premul(color, a as f32 / 255.0 * ghost) } else { 0 }
        });
        frame.composite_map(title, pad as i64 + dx, vpad as i64 + dy, |p| tint[(p >> 24) as usize]);
    }
    frame.composite(title, pad as i64, vpad as i64);

    // Tearing: uneven bands, some shifted sideways (clipped, not wrapped).
    let lo = ((u * 0.06).round() as usize).max(1);
    let hi = ((u * 0.25).round() as usize).max(2);
    let mut y = 0;
    while y < h {
        let y2 = (y + rng.range(lo, hi)).min(h);
        if rng.unit() < 0.45 * k {
            let dx = ((rng.unit() * 2.0 - 1.0) * reach * TEAR * k).round() as i64;
            let n = dx.unsigned_abs().min(width as u64) as usize;
            for row in y..y2 {
                let line = &mut frame.px[row * width..(row + 1) * width];
                if dx > 0 {
                    line.copy_within(..width - n, n);
                    line[..n].fill(0);
                } else if dx < 0 {
                    line.copy_within(n.., 0);
                    line[width - n..].fill(0);
                }
            }
        }
        y = y2;
    }

    // With a spread: column bands, some shifted up or down into the room above
    // and below. Drawn only then, so the splash's random sequence is unchanged.
    if spread.vtear > 0.0 {
        let lo = ((u * 0.3).round() as usize).max(1);
        let hi = ((u * 1.2).round() as usize).max(2);
        let mut x = 0;
        while x < width {
            let x2 = (x + rng.range(lo, hi)).min(width);
            if rng.unit() < 0.35 * k {
                let dy = ((rng.unit() * 2.0 - 1.0) * u * spread.vtear * k).round() as i64;
                let n = (dy.unsigned_abs() as usize).min(h);
                let band = x..x2;
                if dy > 0 {
                    for row in (n..h).rev() {
                        frame.px.copy_within((row - n) * width + band.start..(row - n) * width + band.end, row * width + band.start);
                    }
                    for row in 0..n {
                        frame.px[row * width + band.start..row * width + band.end].fill(0);
                    }
                } else if dy < 0 {
                    for row in 0..h - n {
                        frame.px.copy_within((row + n) * width + band.start..(row + n) * width + band.end, row * width + band.start);
                    }
                    for row in h - n..h {
                        frame.px[row * width + band.start..row * width + band.end].fill(0);
                    }
                }
            }
            x = x2;
        }
    }

    // Corrupted blocks over the title's area (and the room around it).
    for _ in 0..rng.range(0, (6.0 * k * spread.density).round() as usize) {
        let bw = rng.range(((u * 0.4).round() as usize).max(2), ((u * 1.4).round() as usize).max(3));
        let bh = rng.range(((u * 0.08).round() as usize).max(1), ((u * 0.2).round() as usize).max(2));
        let x0 = rng.range(pad, pad.max((pad + w).saturating_sub(bw)));
        let y0 = rng.range(0, h.saturating_sub(bh));
        let color = premul(if rng.unit() < 0.5 { c.block } else { c.block2 }, 1.0);
        for yy in y0..=(y0 + bh).min(h - 1) {
            frame.px[yy * width + x0..=yy * width + (x0 + bw).min(width - 1)].fill(color);
        }
    }

    // Scanlines: 2 faded rows out of every 4.
    if spread.scanlines {
        let f = factor(1.0 - SCANLINES * k);
        for row in (0..h).filter(|r| r % 4 < 2) {
            for p in &mut frame.px[row * width..(row + 1) * width] {
                *p = scale(*p, f);
            }
        }
    }
    frame
}

/// xorshift64*, seeded per frame so every burst looks the same.
struct Rng(u64);

impl Rng {
    fn new(seed: u64) -> Self {
        Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ 0xD1B5_4A32_D192_ED03)
    }
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    fn unit(&mut self) -> f32 {
        (self.next() >> 40) as f32 / (1u64 << 24) as f32
    }
    /// Inclusive, like Python's randint.
    fn range(&mut self, lo: usize, hi: usize) -> usize {
        if hi <= lo {
            return lo;
        }
        lo + (self.next() % (hi - lo + 1) as u64) as usize
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blending() {
        let red = premul([1.0, 0.0, 0.0], 1.0);
        let half_blue = premul([0.0, 0.0, 1.0], 0.5);
        assert_eq!(red, 0xFFFF_0000);
        assert_eq!(over(red, 0), red);
        assert_eq!(over(0, half_blue), half_blue);
        let mixed = over(red, half_blue);
        assert_eq!(mixed >> 24, 0xFF);
        assert!(((mixed >> 16) & 0xFF).abs_diff(127) <= 1 && (mixed & 0xFF).abs_diff(128) <= 1);
        assert_eq!(scale(0xFF80_4020, 256), 0xFF80_4020);
        assert_eq!(scale(0xFF80_4020, 0), 0);
    }

    #[test]
    fn opaque_ghosts_leave_translucent_pixels_alone() {
        // A uniformly translucent "window": every pixel of a burst is the image
        // itself, cleared (a torn gap) or a block, unless ghosts tint it.
        let img = Image { w: 200, h: 100, px: vec![premul([0.2, 0.2, 0.2], 0.8); 200 * 100] };
        let c = Colors { text: [1.0; 3], split: [1.0, 0.0, 0.0], split2: [0.0, 0.0, 1.0], block: [0.0, 1.0, 0.0], block2: [1.0, 1.0, 0.0] };
        let blocks = [premul(c.block, 1.0), premul(c.block2, 1.0)];
        let tinted = |opaque_ghosts: bool| {
            let spread = Spread { scanlines: false, opaque_ghosts, ..Spread::new(20, 0.08, 0.35) };
            let f = frame(&img, 1.0, 3, &c, 20, &spread);
            f.px.iter().filter(|&&p| p != 0 && p != img.px[0] && !blocks.contains(&p)).count()
        };
        assert_eq!(tinted(true), 0);
        assert!(tinted(false) > 0);
    }

    #[test]
    fn smooth_curve_hits_the_steps() {
        let c = curve_smooth(9);
        assert_eq!(c.len(), 9);
        assert!((c[0] - 1.0).abs() < 1e-6 && (c[8] - 0.12).abs() < 1e-6 && (c[2] - 0.45).abs() < 1e-6);
    }
}
