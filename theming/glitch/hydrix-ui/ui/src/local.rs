//! Runtime glitch settings: ~/.config/hydrix/glitch.conf ($XDG_CONFIG_HOME),
//! `key = value` lines, `#` comments. Written from the declared values
//! (hydrix.glitch) at every home-manager activation, so it always shows what is
//! active; edits apply without a rebuild and last until the next activation.
//! The launcher reads it at every open, hydrix-glitch whenever it changes. A key
//! the file leaves out, or a value that does not parse, keeps the declared one
//! (the command line).

use std::{collections::HashMap, env, fs, io, path::PathBuf, time::SystemTime};

/// Every key the file knows, for `hydrix-glitch set` to check against.
pub const KEYS: &[&str] = &[
    "bursts",
    "speed",
    "indicator.show_ms",
    "indicator.fade_ms",
    "notifications.scale",
    "notifications.show_ms",
    "console.lines",
    "console.scale",
    "console.max_height",
    "console.max_width",
    "launcher.strength",
    "launcher.open_frames",
    "launcher.close_frames",
    "windows.strength",
    "windows.open_frames",
    "windows.border_reach",
    "windows.focus_strength",
    "windows.focus_frames",
    "windows.fill_strength",
    "windows.spread",
    "windows.unit",
    "windows.density",
    "windows.move_ms",
    "windows.open_ms",
    "windows.close_ms",
];

#[derive(Default)]
pub struct Local {
    values: HashMap<String, String>,
    stamp: Option<SystemTime>,
}

pub fn path() -> Option<PathBuf> {
    let base = env::var_os("XDG_CONFIG_HOME").map(PathBuf::from).or_else(|| Some(PathBuf::from(env::var_os("HOME")?).join(".config")))?;
    Some(base.join("hydrix/glitch.conf"))
}

/// The key and value of a `key = value` line, comment cut off.
fn entry(line: &str) -> Option<(&str, &str)> {
    let (k, v) = line.split('#').next()?.split_once('=')?;
    let (k, v) = (k.trim(), v.trim());
    (!k.is_empty() && !v.is_empty()).then_some((k, v))
}

fn parse(text: &str) -> HashMap<String, String> {
    text.lines().filter_map(entry).map(|(k, v)| (k.to_string(), v.to_string())).collect()
}

fn flag(v: &str) -> Option<bool> {
    match v {
        "on" | "true" | "yes" | "1" => Some(true),
        "off" | "false" | "no" | "0" => Some(false),
        _ => None,
    }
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

    pub fn get(&self, key: &str) -> Option<&str> {
        self.values.get(key).map(String::as_str)
    }

    pub fn num(&self, key: &str) -> Option<f32> {
        self.get(key)?.parse().ok().filter(|v: &f32| v.is_finite())
    }

    /// `key`, else `declared`, within `lo..=hi`.
    pub fn num_or(&self, key: &str, declared: f32, lo: f32, hi: f32) -> f32 {
        self.num(key).unwrap_or(declared).clamp(lo, hi)
    }

    /// `key` as on/off (true/false, yes/no, 1/0), else `declared`.
    pub fn flag_or(&self, key: &str, declared: bool) -> bool {
        self.get(key).and_then(flag).unwrap_or(declared)
    }
}

/// `text` with `key`'s value replaced, its comment kept where it was, or the
/// line appended when there is none.
fn with_value(text: &str, key: &str, value: &str) -> String {
    let mut found = false;
    let mut out: Vec<String> = text
        .lines()
        .map(|line| {
            if found || entry(line).map(|(k, _)| k) != Some(key) {
                return line.to_string();
            }
            found = true;
            let assign = format!("{key} = {value}");
            match line.find('#') {
                Some(i) => format!("{assign:<w$}{}", &line[i..], w = i.max(assign.len() + 1)),
                None => assign,
            }
        })
        .collect();
    if !found {
        out.push(format!("{key} = {value}"));
    }
    out.join("\n") + "\n"
}

/// Sets `key` in the file, written whole and renamed into place so a reader
/// never sees half of it.
pub fn set(key: &str, value: &str) -> io::Result<()> {
    let bad = |m: String| io::Error::new(io::ErrorKind::InvalidInput, m);
    if !KEYS.contains(&key) {
        return Err(bad(format!("unknown key {key} (known: {})", KEYS.join(", "))));
    }
    if value.is_empty() || value.contains(['#', '=', '\n']) {
        return Err(bad(format!("bad value {value:?}")));
    }
    let p = path().ok_or_else(|| bad("neither XDG_CONFIG_HOME nor HOME is set".into()))?;
    if let Some(dir) = p.parent() {
        fs::create_dir_all(dir)?;
    }
    let text = fs::read_to_string(&p).unwrap_or_default();
    let tmp = p.with_extension("conf.new");
    fs::write(&tmp, with_value(&text, key, value))?;
    fs::rename(tmp, p)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_lines() {
        let v = parse("# comment\nlauncher.strength = 0.4 # less\n\nbad line\nempty =\n windows.move_ms=120\nbursts = off\n");
        assert_eq!(v.len(), 3);
        let l = Local { values: v, stamp: None };
        assert_eq!(l.num("launcher.strength"), Some(0.4));
        assert_eq!(l.num_or("windows.move_ms", 150.0, 0.0, 100.0), 100.0);
        assert_eq!(l.num_or("missing", 0.5, 0.0, 1.0), 0.5);
        assert!(!l.flag_or("bursts", true));
        assert!(l.flag_or("missing", true));
    }

    #[test]
    fn sets_values() {
        let text = "# head\nbursts = on                # declared: on\nwindows.unit = 60\n";
        assert_eq!(
            with_value(text, "bursts", "off"),
            "# head\nbursts = off               # declared: on\nwindows.unit = 60\n"
        );
        assert_eq!(with_value(text, "windows.unit", "80"), "# head\nbursts = on                # declared: on\nwindows.unit = 80\n");
        assert_eq!(with_value("", "bursts", "off"), "bursts = off\n");
    }
}
