//! `hydrix-glitch frames`: a title and its glitch burst as PNGs, for
//! screens that play the frames themselves (the SDDM theme, hyprlock's patched
//! image widget), in the same look as the workspace names.
//!
//!   frames --font F --height PX [--kerning-em E] [--frames N] [--bursts on|off]
//!          [--colors text,split,split2,block,block2] [--wal-dir DIR] PREFIX TEXT
//!
//! Writes PREFIX-glitch-1.png ... -N.png (the title padded left and right by the
//! same amount, so a player centers them on it), then PREFIX.png (the title):
//! a player that reloads when PREFIX.png changes finds its frames already new.
//! Colors: wal's from DIR (default ~/.cache/wal) while a wal scheme is active,
//! the given ones otherwise. With bursts off (--bursts, or `bursts` in
//! glitch.conf, hydrix_ui::local) every frame is the clean title: players keep
//! their timing and show no glitch.
//!
//!   frames-raw [--frames N] [--bursts on|off] [--unit PX] [--jitter] [--colors ...] [--wal-dir DIR] W H PREFIX
//!
//! The same for an image drawn elsewhere: W x H premultiplied ARGB32 pixels on
//! stdin (cairo's FORMAT_ARGB32 on little endian), torn bands and blocks sized
//! from --unit px (a text line; default H). Only what is drawn glitches (its
//! bounds plus a unit of margin), placed back where it is, so a block on a large
//! empty canvas glitches around itself. --jitter: only a light sideways jitter of
//! bands (glitch::jitter), for text that must stay readable.

use std::{
    fs,
    io::{self, Read},
    path::PathBuf,
};

use ab_glyph::FontVec;
use hydrix_ui::{
    glitch::{self, parse_hex, Colors, Image, Spread},
    local::Local,
    png,
    wal::Palette,
};

pub fn cli(args: &[String]) -> i32 {
    cli_with(args, false)
}

pub fn cli_raw(args: &[String]) -> i32 {
    cli_with(args, true)
}

fn cli_with(args: &[String], raw: bool) -> i32 {
    match run(args, raw) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("hydrix-glitch frames: {e}");
            2
        }
    }
}

fn run(args: &[String], raw: bool) -> Result<(), String> {
    let mut font = None;
    let mut height = 0.0f32;
    let mut kerning_em = 0.035;
    let mut frames = 6;
    let mut defaults = [[0.02, 0.69, 0.35], [0.0, 0.98, 0.49], [0.01, 0.84, 0.42], [0.0, 1.0, 0.5], [0.0, 0.98, 0.49]];
    let mut wal_dir = None;
    let mut unit = 0.0f32;
    let mut light = false;
    let mut bursts = true;
    let mut rest = Vec::new();
    let mut a = args.iter().cloned();
    while let Some(flag) = a.next() {
        let mut val = || a.next().ok_or(format!("{flag} needs a value"));
        let num = |s: String| s.parse::<f32>().map_err(|e| format!("{flag}: {e}"));
        match flag.as_str() {
            "--font" => font = Some(val()?),
            "--height" => height = num(val()?)?,
            "--kerning-em" => kerning_em = num(val()?)?,
            "--frames" => frames = num(val()?)?.max(1.0) as usize,
            "--wal-dir" => wal_dir = Some(PathBuf::from(val()?)),
            "--unit" => unit = num(val()?)?,
            "--jitter" => light = true,
            "--bursts" => {
                bursts = match val()?.as_str() {
                    "on" => true,
                    "off" => false,
                    v => return Err(format!("--bursts: on or off, not {v}")),
                }
            }
            "--colors" => {
                let v: Vec<_> = val()?.split(',').map(parse_hex).collect::<Option<_>>().ok_or("--colors: five #rrggbb")?;
                defaults = v.try_into().map_err(|_| "--colors: five #rrggbb")?;
            }
            _ => rest.push(flag),
        }
    }

    let bursts = Local::load().flag_or("bursts", bursts);

    // hydrix-glitch's mapping: text color1, ghosts color4/color3, blocks color2/color4.
    let wal = match &wal_dir {
        Some(dir) => Palette::load_from(dir, true),
        None => Palette::load(true),
    };
    let d = defaults;
    let mut c = Colors { text: d[0], split: d[1], split2: d[2], block: d[3], block2: d[4] };
    if let Some(w) = wal {
        if let (Some(t), Some(s), Some(s2), Some(b)) = (w.get("color1"), w.get("color4"), w.get("color3"), w.get("color2")) {
            c = Colors { text: t, split: s, split2: s2, block: b, block2: s };
        }
    }

    let (title, prefix) = if raw {
        let [w, h, prefix] = <[String; 3]>::try_from(rest).map_err(|_| "needs W, H and PREFIX")?;
        let (w, h): (usize, usize) = (w.parse().map_err(|_| "W: not a number")?, h.parse().map_err(|_| "H: not a number")?);
        let mut bytes = Vec::new();
        io::stdin().read_to_end(&mut bytes).map_err(|e| format!("stdin: {e}"))?;
        if bytes.len() != w * h * 4 {
            return Err(format!("stdin: {} bytes, {w}x{h} needs {}", bytes.len(), w * h * 4));
        }
        let px = bytes.chunks_exact(4).map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
        (Image { w, h, px }, prefix)
    } else {
        let [prefix, text] = <[String; 2]>::try_from(rest).map_err(|_| "needs PREFIX and TEXT")?;
        if height < 1.0 {
            return Err("--height is required".into());
        }
        let path = font.ok_or("--font is required")?;
        let font = FontVec::try_from_vec(fs::read(&path).map_err(|e| format!("{path}: {e}"))?).map_err(|e| format!("{path}: {e}"))?;
        (glitch::render_text(&font, &text, height, kerning_em, c.text), prefix)
    };
    let unit = if unit >= 1.0 { unit as usize } else { title.h };

    let out = |suffix: &str| PathBuf::from(format!("{prefix}{suffix}.png"));
    if let Some(dir) = out("").parent() {
        fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    }
    // A drawn panel (translucent) gets ghosts that fade with the strength, as the
    // launcher's, so the burst does not end in a jump; titles keep the splash's.
    let spread = if raw { Spread { fade_ghosts: true, ..Spread::NONE } } else { Spread::NONE };
    let (part, x0, y0) = if raw { crop(&title, unit) } else { (title.clone(), 0, 0) };
    let pad = glitch::pad_for(title.w);
    for (i, k) in glitch::curve(frames).into_iter().enumerate() {
        let g = if !bursts {
            glitch::padded(&part)
        } else if light {
            glitch::jitter(&part, k, i as u64, unit)
        } else {
            glitch::frame(&part, k, i as u64, &c, unit, &spread)
        };
        // Every frame is the whole image padded by pad_for(its width), as a player expects.
        let mut f = Image::new(title.w + 2 * pad, title.h);
        f.composite(&g, (pad + x0) as i64 - glitch::pad_for(part.w) as i64, y0 as i64);
        png::write(&f, &out(&format!("-glitch-{}", i + 1))).map_err(|e| e.to_string())?;
    }
    png::write(&title, &out("")).map_err(|e| e.to_string())?;
    Ok(())
}

/// The drawn part of `img` (alpha above 0) plus `margin` px each way, clipped,
/// and where it sits. The whole image when nothing is drawn.
fn crop(img: &Image, margin: usize) -> (Image, usize, usize) {
    let (mut x0, mut y0, mut x1, mut y1) = (img.w, img.h, 0, 0);
    for y in 0..img.h {
        for x in 0..img.w {
            if img.px[y * img.w + x] >> 24 != 0 {
                (x0, y0, x1, y1) = (x0.min(x), y0.min(y), x1.max(x + 1), y1.max(y + 1));
            }
        }
    }
    if x0 >= x1 {
        return (img.clone(), 0, 0);
    }
    let (x0, y0) = (x0.saturating_sub(margin), y0.saturating_sub(margin));
    let (x1, y1) = ((x1 + margin).min(img.w), (y1 + margin).min(img.h));
    let mut part = Image::new(x1 - x0, y1 - y0);
    for y in y0..y1 {
        part.px[(y - y0) * part.w..(y - y0 + 1) * part.w].copy_from_slice(&img.px[y * img.w + x0..y * img.w + x1]);
    }
    (part, x0, y0)
}
