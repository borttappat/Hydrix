//! What the menu lists and how typing narrows it: stdin lines (dmenu),
//! desktop entries (drun), executables on PATH (run), and the fuzzy match.

use std::{
    collections::{BTreeSet, HashMap, HashSet},
    env, fs,
    io::{self, IsTerminal, Read},
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
};

pub struct Item {
    pub label: String,
    /// What Return prints: the line itself (dmenu, run) or the command (drun).
    pub value: String,
    /// drun's desktop file id, for the use count.
    pub id: Option<String>,
}

pub fn stdin_items() -> Vec<Item> {
    let stdin = io::stdin();
    if stdin.is_terminal() {
        return Vec::new();
    }
    let mut buf = String::new();
    let _ = stdin.lock().read_to_string(&mut buf);
    buf.lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| Item { label: l.to_string(), value: l.to_string(), id: None })
        .collect()
}

/// Every executable name on PATH, once, sorted.
pub fn path_items() -> Vec<Item> {
    let mut names = BTreeSet::new();
    for dir in env::var("PATH").unwrap_or_default().split(':').filter(|d| !d.is_empty()) {
        let Ok(rd) = fs::read_dir(dir) else { continue };
        for e in rd.filter_map(Result::ok) {
            let Ok(meta) = fs::metadata(e.path()) else { continue };
            if meta.is_file() && meta.permissions().mode() & 0o111 != 0 {
                if let Some(n) = e.file_name().to_str() {
                    names.insert(n.to_string());
                }
            }
        }
    }
    names.into_iter().map(|n| Item { label: n.clone(), value: n, id: None }).collect()
}

/// Applications from the XDG data dirs, most used first, then by name.
/// Terminal=true entries run inside `terminal`.
pub fn desktop_items(terminal: &str) -> Vec<Item> {
    let mut dirs = vec![env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")))
        .unwrap_or_default()];
    let data = env::var("XDG_DATA_DIRS").unwrap_or_else(|_| "/usr/local/share:/usr/share".into());
    dirs.extend(data.split(':').filter(|d| !d.is_empty()).map(PathBuf::from));

    let mut seen = HashSet::new();
    let mut items = Vec::new();
    for dir in dirs {
        let apps = dir.join("applications");
        let mut files = Vec::new();
        collect(&apps, &apps, 0, &mut files);
        for (id, path) in files {
            // The first dir with an id wins, hidden or not (XDG precedence).
            if !seen.insert(id.clone()) {
                continue;
            }
            let Some(entry) = parse_desktop(&path) else { continue };
            let value = if entry.terminal { format!("{terminal} -e {}", entry.exec) } else { entry.exec };
            items.push(Item { label: entry.name, value, id: Some(id) });
        }
    }
    let counts = use_counts();
    items.sort_by(|a, b| {
        let ca = a.id.as_ref().and_then(|i| counts.get(i)).copied().unwrap_or(0);
        let cb = b.id.as_ref().and_then(|i| counts.get(i)).copied().unwrap_or(0);
        cb.cmp(&ca).then_with(|| a.label.to_lowercase().cmp(&b.label.to_lowercase()))
    });
    items
}

fn collect(root: &Path, dir: &Path, depth: usize, out: &mut Vec<(String, PathBuf)>) {
    let Ok(rd) = fs::read_dir(dir) else { return };
    let mut entries: Vec<_> = rd.filter_map(Result::ok).map(|e| e.path()).collect();
    entries.sort();
    for p in entries {
        if p.is_dir() && depth < 3 {
            collect(root, &p, depth + 1, out);
        } else if p.extension().is_some_and(|e| e == "desktop") {
            if let Ok(rel) = p.strip_prefix(root) {
                out.push((rel.to_string_lossy().replace('/', "-"), p.clone()));
            }
        }
    }
}

struct Desktop {
    name: String,
    exec: String,
    terminal: bool,
}

/// The [Desktop Entry] group of an application that wants to be listed.
fn parse_desktop(path: &Path) -> Option<Desktop> {
    let text = fs::read_to_string(path).ok()?;
    let mut main = false;
    let mut kv = HashMap::new();
    for line in text.lines() {
        let line = line.trim();
        if line.starts_with('[') {
            main = line == "[Desktop Entry]";
            continue;
        }
        if !main || line.starts_with('#') {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            kv.entry(k.trim().to_string()).or_insert_with(|| v.trim().to_string());
        }
    }
    let yes = |k: &str| kv.get(k).is_some_and(|v| v == "true");
    if kv.get("Type").map(String::as_str) != Some("Application") || yes("NoDisplay") || yes("Hidden") {
        return None;
    }
    let exec = strip_field_codes(kv.get("Exec")?);
    let name = kv.get("Name")?.clone();
    (!exec.is_empty() && !name.is_empty()).then(|| Desktop { name, exec, terminal: yes("Terminal") })
}

/// Exec= without %f, %U, ... (the launcher passes no files); %% stays a %.
fn strip_field_codes(exec: &str) -> String {
    let mut out = String::new();
    let mut chars = exec.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '%' {
            if let Some('%') = chars.next() {
                out.push('%');
            }
        } else {
            out.push(c);
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn counts_file() -> Option<PathBuf> {
    let base = env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|h| PathBuf::from(h).join(".cache")))?;
    Some(base.join("hydrix-launcher/drun"))
}

fn use_counts() -> HashMap<String, u64> {
    let Some(text) = counts_file().and_then(|p| fs::read_to_string(p).ok()) else { return HashMap::new() };
    text.lines()
        .filter_map(|l| {
            let (n, id) = l.split_once(' ')?;
            Some((id.to_string(), n.parse().ok()?))
        })
        .collect()
}

/// One more use of desktop entry `id`.
pub fn count_use(id: &str) {
    let Some(path) = counts_file() else { return };
    let mut counts = use_counts();
    *counts.entry(id.to_string()).or_insert(0) += 1;
    let mut lines: Vec<_> = counts.into_iter().collect();
    lines.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
    let text: String = lines.into_iter().map(|(id, n)| format!("{n} {id}\n")).collect();
    if let Some(dir) = path.parent() {
        let _ = fs::create_dir_all(dir);
    }
    let _ = fs::write(path, text);
}

/// Indices of `items` matching `query`, best first; an empty query keeps the order.
pub fn filter(items: &[Item], query: &str) -> Vec<usize> {
    let q: Vec<char> = query.to_lowercase().chars().filter(|c| !c.is_whitespace()).collect();
    if q.is_empty() {
        return (0..items.len()).collect();
    }
    let mut scored: Vec<(i64, usize)> = items
        .iter()
        .enumerate()
        .filter_map(|(i, it)| score(&q, &query.to_lowercase(), &it.label).map(|s| (s, i)))
        .collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0).then(a.1.cmp(&b.1)));
    scored.into_iter().map(|(_, i)| i).collect()
}

/// Case-insensitive: a substring beats a scattered match, an early one beats a
/// late one, and letters at word starts or in a row count more. None: no match.
fn score(q: &[char], query: &str, label: &str) -> Option<i64> {
    let lower = label.to_lowercase();
    let len = lower.chars().count() as i64;
    if let Some(pos) = lower.find(query.trim()) {
        let pos = lower[..pos].chars().count() as i64;
        let word = pos == 0 || !lower[..].chars().nth(pos as usize - 1).is_some_and(char::is_alphanumeric);
        return Some(10_000 - pos * 10 + if word { 1000 } else { 0 } - len);
    }
    let chars: Vec<char> = lower.chars().collect();
    let mut qi = 0;
    let mut total = 0i64;
    let mut last: Option<usize> = None;
    for (i, &c) in chars.iter().enumerate() {
        if qi < q.len() && c == q[qi] {
            let start = i == 0 || !chars[i - 1].is_alphanumeric();
            total += 10 + if start { 20 } else { 0 } + if last == Some(i.wrapping_sub(1)) { 15 } else { 0 };
            if let Some(l) = last {
                total -= (i - l - 1) as i64;
            }
            last = Some(i);
            qi += 1;
        }
    }
    (qi == q.len()).then_some(total - len)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn items(labels: &[&str]) -> Vec<Item> {
        labels.iter().map(|l| Item { label: l.to_string(), value: l.to_string(), id: None }).collect()
    }

    #[test]
    fn substring_first_then_fuzzy() {
        let it = items(&["Firefox", "Alacritty", "File Roller", "fzf"]);
        let got: Vec<_> = filter(&it, "fi").iter().map(|&i| it[i].label.clone()).collect();
        assert_eq!(got, ["Firefox", "File Roller"]);
        let got: Vec<_> = filter(&it, "ff").iter().map(|&i| it[i].label.clone()).collect();
        assert_eq!(got.len(), 2);
        assert!(got.contains(&"Firefox".to_string()) && got.contains(&"fzf".to_string()));
        assert!(filter(&it, "zzz").is_empty());
        assert_eq!(filter(&it, "").len(), 4);
    }

    #[test]
    fn field_codes() {
        assert_eq!(strip_field_codes("firefox %U"), "firefox");
        assert_eq!(strip_field_codes("sh -c 'echo 100%%' %f"), "sh -c 'echo 100%'");
    }
}
