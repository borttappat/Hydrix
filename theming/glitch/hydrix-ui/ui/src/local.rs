//! Local overrides of the declared glitch settings: ~/.config/hydrix/glitch.conf
//! ($XDG_CONFIG_HOME), `key = value` lines, `#` comments. Read at runtime, so
//! tuning needs no rebuild: the launcher reads it at every open,
//! hydrix-glitch-title whenever it changes. A key the file leaves out, or a
//! value that does not parse, keeps the declared one (the command line).

use std::{collections::HashMap, env, fs, path::PathBuf, time::SystemTime};

#[derive(Default)]
pub struct Local {
    values: HashMap<String, String>,
    stamp: Option<SystemTime>,
}

pub fn path() -> Option<PathBuf> {
    let base = env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).or_else(|| Some(PathBuf::from(env::var_os("HOME")?).join(".config")))?;
    Some(base.join("hydrix/glitch.conf"))
}

fn parse(text: &str) -> HashMap<String, String> {
    text.lines()
        .filter_map(|l| l.split('#').next()?.split_once('='))
        .map(|(k, v)| (k.trim().to_string(), v.trim().to_string()))
        .filter(|(k, v)| !k.is_empty() && !v.is_empty())
        .collect()
}

impl Local {
    pub fn load() -> Local {
        let mut l = Local::default();
        l.refresh();
        l
    }

    /// Reads the file again if it changed (or appeared, or went); true then.
    pub fn refresh(&mut self) -> bool {
        let Some(p) = path() else { return false };
        let stamp = fs::metadata(&p).and_then(|m| m.modified()).ok();
        if stamp == self.stamp && (stamp.is_some() || self.values.is_empty()) {
            return false;
        }
        self.stamp = stamp;
        self.values = fs::read_to_string(&p).map(|t| parse(&t)).unwrap_or_default();
        true
    }

    pub fn num(&self, key: &str) -> Option<f32> {
        self.values.get(key)?.parse().ok().filter(|v: &f32| v.is_finite())
    }

    /// `key`, else `declared`, within `lo..=hi`.
    pub fn num_or(&self, key: &str, declared: f32, lo: f32, hi: f32) -> f32 {
        self.num(key).unwrap_or(declared).clamp(lo, hi)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_lines() {
        let v = parse("# comment\nlauncher.strength = 0.4 # less\n\nbad line\nempty =\n windows.move_ms=120\n");
        assert_eq!(v.len(), 2);
        let l = Local { values: v, stamp: None };
        assert_eq!(l.num("launcher.strength"), Some(0.4));
        assert_eq!(l.num_or("windows.move_ms", 150.0, 0.0, 100.0), 100.0);
        assert_eq!(l.num_or("missing", 0.5, 0.0, 1.0), 0.5);
    }
}
