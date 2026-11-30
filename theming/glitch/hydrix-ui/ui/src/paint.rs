//! Panels and text drawn into an `Image`: rounded fills, the GTK-like drop
//! shadow eww/waybar/wofi use, and single lines of text. All sizes in physical px.

use ab_glyph::{point, Font, FontVec, PxScale, ScaleFont};

use crate::glitch::{over, premul, Image, Rgb};

/// Source-over one pixel of `c` at alpha `a`, clipped.
pub fn blend(img: &mut Image, x: i64, y: i64, c: Rgb, a: f32) {
    if a <= 0.0 || x < 0 || y < 0 || x >= img.w as i64 || y >= img.h as i64 {
        return;
    }
    let d = &mut img.px[y as usize * img.w + x as usize];
    *d = over(*d, premul(c, a));
}

#[derive(Clone, Copy)]
pub struct Rect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

/// Coverage (0..1) of pixel (px, py) by `r` with corner radius `rad`, antialiased.
fn coverage(r: Rect, rad: f32, px: f32, py: f32) -> f32 {
    let (cx, cy) = (px + 0.5, py + 0.5);
    let rad = rad.min(r.w / 2.0).min(r.h / 2.0).max(0.0);
    // Distance outside the rounded rect (signed), as in an SDF.
    let qx = (cx - (r.x + r.w / 2.0)).abs() - (r.w / 2.0 - rad);
    let qy = (cy - (r.y + r.h / 2.0)).abs() - (r.h / 2.0 - rad);
    let outside = (qx.max(0.0).powi(2) + qy.max(0.0).powi(2)).sqrt() + qx.max(qy).min(0.0) - rad;
    (0.5 - outside).clamp(0.0, 1.0)
}

pub fn fill_rounded(img: &mut Image, r: Rect, rad: f32, c: Rgb, alpha: f32) {
    let (x0, y0) = (r.x.floor().max(0.0) as usize, r.y.floor().max(0.0) as usize);
    let (x1, y1) = (((r.x + r.w).ceil() as usize).min(img.w), ((r.y + r.h).ceil() as usize).min(img.h));
    let solid = premul(c, alpha);
    // Away from the corners every pixel is fully covered: one color for the run.
    let inner = (rad.ceil() as usize) + 1;
    for y in y0..y1 {
        let corner_row = y < y0 + inner || y + inner >= y1;
        for x in x0..x1 {
            let edge = corner_row || x < x0 + inner || x + inner >= x1;
            let d = &mut img.px[y * img.w + x];
            if !edge {
                *d = over(*d, solid);
            } else {
                let cov = coverage(r, rad, x as f32, y as f32);
                if cov > 0.0 {
                    *d = over(*d, premul(c, alpha * cov));
                }
            }
        }
    }
}

/// CSS `box-shadow: 0 <dy>px <blur>px rgba(0,0,0,<alpha>)` for a rect: blurred
/// copies of its two edge profiles multiplied together (a blur of a rectangle
/// is separable), drawn only outside it, as CSS clips it to the outside of the
/// border box, so a translucent panel is not darkened. The corner radius is
/// left out of the shadow; at a few px it does not show.
pub fn shadow(img: &mut Image, r: Rect, rad: f32, blur: f32, dy: f32, alpha: f32) {
    if alpha <= 0.0 || blur <= 0.0 {
        return;
    }
    // Gaussian with sigma blur/2, approximated by three box blurs.
    let sigma = blur / 2.0;
    let radius = ((sigma * sigma * 4.0 + 1.0).sqrt() / 2.0).round().max(1.0) as usize;
    let profile = |len: usize, start: f32, size: f32| {
        let mut v: Vec<f32> = (0..len).map(|i| ((i as f32 + 1.0).min(start + size) - (i as f32).max(start)).clamp(0.0, 1.0)).collect();
        for _ in 0..3 {
            box_blur(&mut v, radius);
        }
        v
    };
    let fx = profile(img.w, r.x, r.w);
    let fy = profile(img.h, r.y + dy, r.h);
    // Well inside the rect nothing shows: skip those pixels.
    let m = rad.ceil() + 1.0;
    let inside = |x: usize, y: usize| {
        let (x, y) = (x as f32, y as f32);
        x >= r.x + m && x + 1.0 <= r.x + r.w - m && y >= r.y + m && y + 1.0 <= r.y + r.h - m
    };
    for (y, &py) in fy.iter().enumerate() {
        for (x, &px) in fx.iter().enumerate() {
            if inside(x, y) {
                continue;
            }
            let a = px * py * alpha;
            if a > 0.0 {
                let outside = 1.0 - coverage(r, rad, x as f32, y as f32);
                if outside > 0.0 {
                    blend(img, x as i64, y as i64, [0.0; 3], a * outside);
                }
            }
        }
    }
}

fn box_blur(v: &mut [f32], r: usize) {
    let src = v.to_vec();
    let at = |i: i64| if i < 0 || i >= src.len() as i64 { 0.0 } else { src[i as usize] };
    let n = (2 * r + 1) as f32;
    let mut sum: f32 = (-(r as i64)..=r as i64).map(at).sum();
    for (i, d) in v.iter_mut().enumerate() {
        *d = sum / n;
        sum += at(i as i64 + r as i64 + 1) - at(i as i64 - r as i64);
    }
}

/// One font at one size: `em` px is CSS's font-size.
pub struct Text<'a> {
    font: &'a FontVec,
    scale: PxScale,
}

impl<'a> Text<'a> {
    pub fn new(font: &'a FontVec, em: f32) -> Self {
        let units = font.units_per_em().unwrap_or(1000.0);
        Text { font, scale: PxScale::from(em * font.height_unscaled() / units) }
    }

    pub fn ascent(&self) -> f32 {
        self.font.as_scaled(self.scale).ascent()
    }

    /// Line height: ascent to descent plus the font's line gap, as GTK lays out a label.
    pub fn line_height(&self) -> f32 {
        let sf = self.font.as_scaled(self.scale);
        sf.height() + sf.line_gap()
    }

    pub fn width(&self, text: &str) -> f32 {
        let sf = self.font.as_scaled(self.scale);
        let mut w = 0.0;
        let mut prev = None;
        for ch in text.chars() {
            let id = self.font.glyph_id(ch);
            if let Some(p) = prev {
                w += sf.kern(p, id);
            }
            w += sf.h_advance(id);
            prev = Some(id);
        }
        w
    }

    /// `text` with its top at `y`, starting at `x`, cut with an ellipsis to fit
    /// `max_w`, in `c` at `alpha`. Returns the x where it ended.
    pub fn draw(&self, img: &mut Image, x: f32, y: f32, text: &str, c: Rgb, alpha: f32, max_w: f32) -> f32 {
        let fitted = self.fit(text, max_w);
        let sf = self.font.as_scaled(self.scale);
        let base = y + sf.ascent();
        let mut caret = x;
        let mut prev = None;
        for ch in fitted.chars() {
            let id = self.font.glyph_id(ch);
            if let Some(p) = prev {
                caret += sf.kern(p, id);
            }
            let g = id.with_scale_and_position(self.scale, point(caret.round(), base.round()));
            if let Some(og) = self.font.outline_glyph(g) {
                let b = og.px_bounds();
                og.draw(|gx, gy, cov| {
                    blend(img, gx as i64 + b.min.x as i64, gy as i64 + b.min.y as i64, c, cov.min(1.0) * alpha);
                });
            }
            caret += sf.h_advance(id);
            prev = Some(id);
        }
        caret
    }

    fn fit(&self, text: &str, max_w: f32) -> String {
        if self.width(text) <= max_w {
            return text.to_string();
        }
        let ell = if self.font.glyph_id('…').0 != 0 { "…" } else { "..." };
        let mut chars: Vec<char> = text.chars().collect();
        while !chars.is_empty() {
            chars.pop();
            let s: String = chars.iter().collect::<String>() + ell;
            if self.width(&s) <= max_w {
                return s;
            }
        }
        String::new()
    }
}
