//! The wal palette from ~/.cache/wal/colors.json, read when something is shown,
//! so a colorscheme change applies to the next one without a restart.

use std::{env, fs, path::PathBuf};

use crate::glitch::{parse_hex, Rgb};

pub struct Palette(serde_json::Value);

impl Palette {
    /// The current palette; `only_active` skips it unless a wal scheme is active
    /// (~/.cache/wal/.active), for programs with declared colors of their own.
    pub fn load(only_active: bool) -> Option<Palette> {
        Palette::load_from(&PathBuf::from(env::var_os("HOME")?).join(".cache/wal"), only_active)
    }

    /// `load` from a given wal cache dir (a root service reading a user's).
    pub fn load_from(wal: &std::path::Path, only_active: bool) -> Option<Palette> {
        if only_active && !wal.join(".active").exists() {
            return None;
        }
        let json = fs::read_to_string(wal.join("colors.json")).ok()?;
        serde_json::from_str(&json).ok().map(Palette)
    }

    /// `color0` .. `color15`.
    pub fn get(&self, name: &str) -> Option<Rgb> {
        self.0["colors"][name].as_str().and_then(parse_hex)
    }
}
