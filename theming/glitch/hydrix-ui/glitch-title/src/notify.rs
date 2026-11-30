//! Notification daemon: owns org.freedesktop.Notifications on the session bus,
//! keeps every notification in a history file and hands its summary to the
//! overlay. State lives in $XDG_RUNTIME_DIR/hydrix-notify (gone at reboot):
//!   history.jsonl  one JSON object per notification, oldest first
//!   muted          present: notifications are kept but not shown
//!   size           display scale; the daemon writes the configured one at start,
//!                  so `hydrix-notify size` lasts until the next start (reboot, rebuild)
//! `hydrix-notify` (this program's `notify` subcommand) reads and writes them.

use std::{
    collections::HashMap,
    fs,
    io::Write,
    path::PathBuf,
    sync::atomic::{AtomicU32, Ordering},
    time::{SystemTime, UNIX_EPOCH},
};

use serde_json::{json, Value};
use zbus::{interface, object_server::SignalEmitter, zvariant::OwnedValue};

const HISTORY_MAX: usize = 200;
pub const SIZE_MIN: f32 = 0.2;
pub const SIZE_MAX: f32 = 2.0;

pub struct Notification {
    pub id: u32,
    pub app: String,
    pub summary: String,
    pub body: String,
    pub urgency: u8, // 0 low, 1 normal, 2 critical
    pub category: String,
}

impl Notification {
    /// A notification the host relay forwarded from a VM.
    pub fn from_vm(&self) -> bool {
        self.category.starts_with("hydrix-vm-")
    }

    /// Kept in the history only: a host program marks what the overlay already
    /// showed another way (shard's VM start stages). The relay sets every VM
    /// notification's category itself, so a VM cannot use this.
    pub fn log_only(&self) -> bool {
        self.category == "hydrix-log"
    }

    /// The line the overlay shows: the summary's first line, else the body's.
    pub fn headline(&self) -> String {
        let s = if self.summary.trim().is_empty() { &self.body } else { &self.summary };
        s.lines().next().unwrap_or("").to_string()
    }
}

pub fn state_dir() -> Option<PathBuf> {
    Some(PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR")?).join("hydrix-notify"))
}

pub fn muted() -> bool {
    state_dir().is_some_and(|d| d.join("muted").exists())
}

pub fn size(default: f32) -> f32 {
    state_dir()
        .and_then(|d| fs::read_to_string(d.join("size")).ok())
        .and_then(|s| s.trim().parse::<f32>().ok())
        .map(|s| s.clamp(SIZE_MIN, SIZE_MAX))
        .unwrap_or(default)
}

/// Daemon start: back to the configured state.
pub fn reset(default_size: f32) {
    let Some(dir) = state_dir() else { return };
    let _ = fs::create_dir_all(&dir);
    let _ = fs::remove_file(dir.join("muted"));
    let _ = fs::write(dir.join("size"), format!("{default_size}\n"));
}

pub fn record(n: &Notification) {
    let Some(dir) = state_dir() else { return };
    let path = dir.join("history.jsonl");
    let time = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let entry = json!({
        "id": n.id, "time": time, "app": n.app, "summary": n.summary, "body": n.body,
        "urgency": n.urgency, "category": n.category,
    });
    if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(&path) {
        let _ = writeln!(f, "{entry}");
    }
    // Trim to the newest HISTORY_MAX once it has grown well past it.
    if let Ok(text) = fs::read_to_string(&path) {
        let lines: Vec<_> = text.lines().collect();
        if lines.len() > HISTORY_MAX + HISTORY_MAX / 4 {
            let keep = lines[lines.len() - HISTORY_MAX..].join("\n") + "\n";
            let tmp = dir.join("history.jsonl.new");
            if fs::write(&tmp, keep).is_ok() {
                let _ = fs::rename(tmp, &path);
            }
        }
    }
}

pub struct Server {
    pub tx: std::sync::mpsc::Sender<Notification>,
    pub next_id: AtomicU32,
}

#[interface(name = "org.freedesktop.Notifications")]
impl Server {
    fn get_capabilities(&self) -> Vec<String> {
        vec!["body".into()]
    }

    #[allow(clippy::too_many_arguments)]
    fn notify(
        &self,
        app_name: String,
        replaces_id: u32,
        _app_icon: String,
        summary: String,
        body: String,
        _actions: Vec<String>,
        hints: HashMap<String, OwnedValue>,
        _expire_timeout: i32,
    ) -> u32 {
        let id = if replaces_id != 0 { replaces_id } else { self.next_id.fetch_add(1, Ordering::Relaxed) };
        let urgency = hints.get("urgency").and_then(|v| u8::try_from(v).ok()).unwrap_or(1);
        let category = hints
            .get("category")
            .and_then(|v| <&str>::try_from(v).ok())
            .unwrap_or("")
            .to_string();
        let _ = self.tx.send(Notification { id, app: app_name, summary, body, urgency, category });
        id
    }

    /// Nothing stays on screen to close; the signal tells the sender it is gone.
    async fn close_notification(&self, id: u32, #[zbus(signal_emitter)] emitter: SignalEmitter<'_>) {
        let _ = Self::notification_closed(&emitter, id, 3).await;
    }

    fn get_server_information(&self) -> (String, String, String, String) {
        ("hydrix-notify".into(), "Hydrix".into(), env!("CARGO_PKG_VERSION").into(), "1.2".into())
    }

    #[zbus(signal)]
    async fn notification_closed(emitter: &SignalEmitter<'_>, id: u32, reason: u32) -> zbus::Result<()>;
}

/// Owns the bus name and serves until the process ends. Err: the name is taken
/// (another notification daemon runs) or there is no session bus.
pub fn serve(tx: std::sync::mpsc::Sender<Notification>) -> zbus::Result<zbus::blocking::Connection> {
    zbus::blocking::connection::Builder::session()?
        .name("org.freedesktop.Notifications")?
        .serve_at("/org/freedesktop/Notifications", Server { tx, next_id: AtomicU32::new(1) })?
        .build()
}

/// `hydrix-notify`: list, mute, unmute, size, clear, status. Returns the exit code.
pub fn cli(args: &[String]) -> i32 {
    let Some(dir) = state_dir() else {
        eprintln!("hydrix-notify: XDG_RUNTIME_DIR is not set");
        return 1;
    };
    let _ = fs::create_dir_all(&dir);
    let cmd = args.first().map(String::as_str).unwrap_or("list");
    match cmd {
        "list" => {
            let n = match args.get(1).map(|s| s.parse::<usize>()) {
                None => 10,
                Some(Ok(n)) => n,
                Some(Err(_)) => return usage(),
            };
            let text = fs::read_to_string(dir.join("history.jsonl")).unwrap_or_default();
            let lines: Vec<_> = text.lines().collect();
            if lines.is_empty() {
                println!("No notifications");
            }
            let entries = lines[lines.len().saturating_sub(n)..]
                .iter()
                .filter_map(|l| serde_json::from_str::<Value>(l).ok());
            for (i, v) in entries.enumerate() {
                if i > 0 {
                    println!("{}", "\u{2500}".repeat(48));
                }
                print_entry(&v);
            }
            0
        }
        "mute" => fs::write(dir.join("muted"), b"").map(|_| println!("Muted until unmute, reboot or rebuild")).map_or(1, |_| 0),
        "unmute" => {
            let _ = fs::remove_file(dir.join("muted"));
            println!("Unmuted");
            0
        }
        "size" => {
            let current = size(1.0);
            let new = match args.get(1).map(String::as_str) {
                None => {
                    println!("{current:.2}");
                    return 0;
                }
                Some("+") => current + 0.1,
                Some("-") => current - 0.1,
                Some(v) => match v.parse::<f32>() {
                    Ok(v) => v,
                    Err(_) => return usage(),
                },
            }
            .clamp(SIZE_MIN, SIZE_MAX);
            match fs::write(dir.join("size"), format!("{new:.2}\n")) {
                Ok(()) => {
                    println!("{new:.2} (until reboot or rebuild)");
                    0
                }
                Err(e) => {
                    eprintln!("hydrix-notify: {e}");
                    1
                }
            }
        }
        "clear" => {
            let _ = fs::remove_file(dir.join("history.jsonl"));
            0
        }
        "status" => {
            let count = fs::read_to_string(dir.join("history.jsonl")).map(|t| t.lines().count()).unwrap_or(0);
            println!("{}, size {:.2}, {count} in history", if muted() { "muted" } else { "showing" }, size(1.0));
            0
        }
        _ => usage(),
    }
}

fn usage() -> i32 {
    eprintln!(
        "usage: hydrix-notify [list [N] | mute | unmute | size [+|-|SCALE] | clear | status]\n\
         list: the latest N notifications (default 10). mute and size last until reboot or rebuild."
    );
    2
}

fn print_entry(v: &Value) {
    let time = v["time"].as_i64().unwrap_or(0);
    let when = chrono::DateTime::from_timestamp(time, 0)
        .map(|t| t.with_timezone(&chrono::Local).format("%m-%d %H:%M:%S").to_string())
        .unwrap_or_default();
    let urgency = match v["urgency"].as_u64() {
        Some(0) => "low",
        Some(2) => "CRITICAL",
        _ => "normal",
    };
    let category = v["category"].as_str().unwrap_or("");
    let source = match category.strip_prefix("hydrix-vm-") {
        Some(vm) => format!("vm:{vm}"),
        None => v["app"].as_str().unwrap_or("").to_string(),
    };
    let clean = |s: &str| s.chars().filter(|c| !c.is_control() || *c == '\n').collect::<String>();
    println!("{when}  {urgency:<8} {source}");
    println!("  {}", clean(v["summary"].as_str().unwrap_or("")));
    for line in clean(v["body"].as_str().unwrap_or("")).lines() {
        println!("    {line}");
    }
}
