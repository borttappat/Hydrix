//! hydrix-glitch: the glitch's desktop service and its command line.
//!
//!   hydrix-glitch daemon FLAGS       the service (hydrix-glitch.service)
//!   hydrix-glitch say [--top] [--vm KEY] TEXT   show TEXT like a workspace name
//!   hydrix-glitch console VM         stdin lines as a VM's boot console (console.rs)
//!   hydrix-glitch notify ...         notification history, mute, size (notify.rs)
//!   hydrix-glitch reload-colors      re-read wal/border colors on active surfaces
//!   hydrix-glitch on | off | toggle  glitch bursts on every surface, until the next activation
//!   hydrix-glitch status             bursts and the runtime settings file
//!   hydrix-glitch get KEY | set KEY VALUE   a runtime setting (glitch.conf)
//!   hydrix-glitch frames | frames-raw ...   PNG frames for SDDM and hyprlock (frames.rs)
//!
//! The service shows the focused workspace's name (and its VM, from the
//! registry) for a moment after each switch, glitched like the Plymouth title
//! and in the same place, then fades it out. Once per login it shows a startup
//! text instead.
//!
//! A layer-shell surface on the overlay layer with an empty input region, so
//! it draws over everything and every click goes through. Switches are
//! debounced: a run of quick switches plays once, for where it ends up.
//!
//! `say` hands TEXT to the running service through its socket in
//! XDG_RUNTIME_DIR (one message per line). Two places: bottom right where the
//! splash title sits (workspace names, host messages) and, with --top, the top
//! right corner below the bar (VM notifications), each with its own queue, so
//! both can show at once. A workspace switch takes over the bottom at once, its
//! queue carries on after. Everything shows in capitals, cut to fit the screen.
//! It shows on the focused monitor; with --vm on the monitor showing that VM's
//! workspace, when one does (shard's VM start stages).
//!
//! With --notifications it is also the session's notification daemon (notify.rs):
//! host notifications show bottom right, VM ones top right, all kept in a history
//! that `hydrix-glitch notify` lists.
//!
//! With --console it shows a starting VM's console lines, small, above the
//! bottom place (console.rs).
//!
//! With --windows-open, --windows-focus and --windows-fill windows glitch as
//! they open, take focus and fill the space a closed one leaves, like the
//! launcher (window.rs).
//!
//! Runtime settings (~/.config/hydrix/glitch.conf, hydrix_ui::local) are read
//! again before anything shows: `bursts` (off: the same timing and fades, drawn
//! clean; window bursts that only draw the glitch show nothing), the indicator's
//! and notifications' show and fade times, the notification size, and the
//! windows' strengths, shape and move time.

mod console;
mod frames;
mod notify;
mod window;

use std::{
    cell::{Cell, RefCell},
    collections::{HashMap, VecDeque},
    env, fs,
    io::{BufRead, BufReader, Read, Write},
    os::unix::net::{UnixListener, UnixStream},
    path::PathBuf,
    time::Duration,
};

use ab_glyph::FontVec;
use hydrix_ui::{
    glitch::{self, parse_hex, Colors, Rgb},
    hypr::{self, active_workspace},
    local::{self, Local},
    output,
    wal::Palette,
};
use smithay_client_toolkit::{
    compositor::{CompositorHandler, CompositorState, Region},
    delegate_compositor, delegate_layer, delegate_output, delegate_registry, delegate_shm,
    output::{OutputHandler, OutputState},
    reexports::{
        calloop::{
            channel,
            timer::{TimeoutAction, Timer},
            EventLoop, LoopHandle, RegistrationToken,
        },
        calloop_wayland_source::WaylandSource,
    },
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
    shell::{
        wlr_layer::{
            Anchor, KeyboardInteractivity, Layer, LayerShell, LayerShellHandler, LayerSurface,
            LayerSurfaceConfigure,
        },
        WaylandSurface,
    },
    shm::{slot::SlotPool, Shm, ShmHandler},
};
use wayland_client::{
    delegate_noop,
    globals::registry_queue_init,
    protocol::{wl_output, wl_shm, wl_surface},
    Connection, QueueHandle,
};
use wayland_protocols::wp::viewporter::client::{wp_viewport::WpViewport, wp_viewporter::WpViewporter};

const TICK_MS: u64 = 20; // 50 per second, the splash's refresh rate
const CONFIGURE_TIMEOUT_MS: u64 = 1500; // drop unconfigured surfaces during startup output churn
const STARTUP_DELAY_MS: u64 = 350; // let initial outputs settle before mapping startup text
const NAMESPACE: &str = "hydrix-glitch-indicator";
const MAX_CHARS: usize = 64; // longer messages are cut
const MAX_QUEUED: usize = 16; // further messages are dropped until it drains

enum Msg {
    Switch,
    WindowOpen(u64),
    WindowFocus(u64),
    WindowClose(u64),
    Layout,   // a window moved or floats now: where windows sit changed
    Reloaded, // Hyprland's config: animations back to configured, colors rechecked
    Recolor,  // wal or border colors changed: repaint active surfaces in place
    Say(Slot, Option<String>, String), // place, VM it is about (placement only), text
    Notify(notify::Notification),
    Console(String, String), // VM, line
    ConsoleEnd(String),
}

#[derive(Clone, Copy, PartialEq)]
enum Slot {
    Bottom = 0,
    Top = 1,
}

const SLOTS: [Slot; 2] = [Slot::Bottom, Slot::Top];

struct Config {
    font: FontVec,
    title_ratio: f32,  // text height / output height
    bottom_ratio: f32, // gap below the text / output height
    right_ratio: f32,  // gap right of the text / output height
    kerning_em: f32,
    frames: usize,
    frame_ms: u64,   // declared ms per glitch frame at speed = 1.0
    hold_ticks: u32, // ticks per glitch frame
    speed: f32,      // global glitch speed multiplier (higher = faster)
    show_ms: u64,
    fade_ms: u64,
    glitch_out: bool, // everything glitches out while it fades
    debounce_ms: u64,
    startup_text: String,
    bursts: bool,
    vm_registry: PathBuf, // /etc/hydrix/vm-registry.json: VM workspaces show the VM
    border_cmd: Option<PathBuf>, // prints "<first> <base>" border colors, for a VM given as $1
    notifications: bool,  // be the notification daemon
    notify_scale: f32,    // notification text size, relative to workspace names
    notify_show_ms: u64,  // how long a notification stays clean
    console: console::Settings,
    windows: window::Settings,
    defaults: [Rgb; 5], // text, split, split2, block, block2
}

/// The declared settings glitch.conf can change, as it has them now.
#[derive(Clone, Copy)]
pub struct Live {
    pub bursts: bool,
    pub speed: f32,
    show_ms: u64,
    fade_ms: u64,
    notify_scale: f32,
    notify_show_ms: u64,
}

impl Live {
    fn new(cfg: &Config, l: &Local) -> Live {
        let ms = |key, declared: u64| l.num_or(key, declared as f32, 0.0, 60000.0) as u64;
        Live {
            bursts: l.flag_or("bursts", cfg.bursts),
            speed: l.num_or("speed", cfg.speed, 0.25, 4.0),
            show_ms: ms("indicator.show_ms", cfg.show_ms),
            fade_ms: ms("indicator.fade_ms", cfg.fade_ms),
            notify_scale: l.num_or("notifications.scale", cfg.notify_scale, notify::SIZE_MIN, notify::SIZE_MAX),
            notify_show_ms: ms("notifications.show_ms", cfg.notify_show_ms),
        }
    }
}

pub fn calc_tick_ms(frame_ms: u64, hold_ticks: u32, speed: f32) -> u64 {
    let eff = (frame_ms as f32 / speed.clamp(0.25, 4.0)).round().max(10.0);
    (eff / hold_ticks.max(1) as f32).round().max(5.0) as u64
}

/// Source inputs kept on a title/notification overlay so a wal change can
/// re-render its frames in place without recreating the surface.
pub struct OverlaySource {
    text: String,
    vm: Option<String>,
    height: f32,
    colors: Colors,
}

struct Overlay {
    output: wl_output::WlOutput,
    layer: LayerSurface,
    viewport: WpViewport,
    w: u32,
    h: u32,
    burst: Vec<Vec<u8>>,
    clean: Vec<u8>,
    tick: u32,
    show_ticks: u32,
    fade_ticks: u32,
    configured: bool,
    is_console: bool,
    timer: Option<RegistrationToken>,
    source: Option<OverlaySource>,
}

/// One queued display: its text, whether it is a notification (its own size
/// and time), the VM it is about (its glitch takes that VM's border colors;
/// None: the host's), and the workspace it belongs on (shown on the monitor
/// showing it, else on the focused one).
struct Item {
    text: String,
    notification: bool,
    vm: Option<String>,
    ws: Option<i64>,
}

struct App {
    cfg: Config,
    registry: RegistryState,
    outputs: OutputState,
    compositor: CompositorState,
    layer_shell: LayerShell,
    viewporter: WpViewporter,
    shm: Shm,
    pool: SlotPool,
    qh: QueueHandle<App>,
    handle: LoopHandle<'static, App>,
    overlays: [Option<Overlay>; 2], // by Slot
    // Overlays a new one replaced on another monitor, playing out their fade there.
    leaving: Vec<Overlay>,
    leaving_timer: Option<RegistrationToken>,
    debounce: Option<RegistrationToken>,
    queues: [VecDeque<Item>; 2],
    windows: window::Windows,
    console: console::Console,
    local: Local,
    live: Live,
    border_cache: RefCell<HashMap<Option<String>, Option<(Rgb, Rgb)>>>,
    border_override: Cell<bool>,
}

fn main() {
    let argv: Vec<String> = env::args().collect();
    let rest = argv.get(2..).unwrap_or_default();
    let code = match argv.get(1).map(String::as_str) {
        Some("daemon") => daemon(rest),
        Some("say") => say_cli(rest),
        Some("frames") => frames::cli(rest),
        Some("frames-raw") => frames::cli_raw(rest),
        Some("notify") => notify::cli(rest),
        Some("console") => console::cli(rest),
        Some("reload-colors") => reload_colors(),
        Some(cmd @ ("on" | "off" | "toggle")) => bursts_cli(cmd),
        Some("status") => status(),
        Some("get") if rest.len() == 1 => match Local::load().get(&rest[0]) {
            Some(v) => {
                println!("{v}");
                0
            }
            None => 1,
        },
        Some("set") if rest.len() == 2 => match local::set(&rest[0], &rest[1]) {
            Ok(()) => 0,
            Err(e) => {
                eprintln!("hydrix-glitch: {e}");
                2
            }
        },
        _ => usage(),
    };
    std::process::exit(code);
}

fn usage() -> i32 {
    eprintln!(
        "usage: hydrix-glitch on | off | toggle | status\n\
         \x20      hydrix-glitch get KEY | set KEY VALUE\n\
         \x20      hydrix-glitch say [--top] [--vm KEY] TEXT\n\
         \x20      hydrix-glitch console VM < LINES\n\
         \x20      hydrix-glitch notify [list [N] | mute | unmute | size [+|-|SCALE] | clear | status]\n\
         \x20      hydrix-glitch reload-colors\n\
         \x20      hydrix-glitch frames | frames-raw ... | daemon FLAGS\n\
         Settings live in {}, rewritten from hydrix.glitch at every rebuild and boot.",
        local::path().map(|p| p.display().to_string()).unwrap_or_else(|| "~/.config/hydrix/glitch.conf".into())
    );
    2
}

/// on, off, toggle: writes `bursts` and prints the new state (on/off).
fn bursts_cli(cmd: &str) -> i32 {
    let on = match cmd {
        "on" => true,
        "off" => false,
        _ => !Local::load().flag_or("bursts", true),
    };
    let state = if on { "on" } else { "off" };
    match local::set("bursts", state) {
        Ok(()) => {
            println!("{state}");
            0
        }
        Err(e) => {
            eprintln!("hydrix-glitch: {e}");
            1
        }
    }
}

fn status() -> i32 {
    let l = Local::load();
    println!("bursts {}", if l.flag_or("bursts", true) { "on" } else { "off" });
    if let Some(p) = local::path() {
        println!("settings {}{}", p.display(), if p.exists() { "" } else { " (missing: declared values)" });
    }
    let running = control_socket().is_some_and(|s| UnixStream::connect(s).is_ok());
    println!("service {}", if running { "running" } else { "not running" });
    0
}

fn daemon(args: &[String]) -> i32 {
    let cfg = match parse_args(args) {
        Ok(cfg) => cfg,
        Err(e) => {
            eprintln!("hydrix-glitch: {e}");
            return 2;
        }
    };

    let conn = Connection::connect_to_env().expect("no Wayland display");
    let (globals, mut queue) = registry_queue_init(&conn).expect("registry");
    let qh = queue.handle();
    let mut event_loop: EventLoop<App> = EventLoop::try_new().expect("event loop");

    let shm = Shm::bind(&globals, &qh).expect("wl_shm");
    let local = Local::load();
    let live = Live::new(&cfg, &local);
    let windows = window::Windows::new(cfg.windows, &local);
    let mut app = App {
        cfg,
        registry: RegistryState::new(&globals),
        outputs: OutputState::new(&globals, &qh),
        compositor: CompositorState::bind(&globals, &qh).expect("wl_compositor"),
        layer_shell: LayerShell::bind(&globals, &qh).expect("layer shell"),
        viewporter: globals.bind(&qh, 1..=1, ()).expect("wp_viewporter"),
        pool: SlotPool::new(1 << 20, &shm).expect("shm pool"),
        shm,
        qh: qh.clone(),
        handle: event_loop.handle(),
        overlays: [None, None],
        leaving: Vec::new(),
        leaving_timer: None,
        debounce: None,
        queues: [VecDeque::new(), VecDeque::new()],
        windows,
        console: console::Console::default(),
        local,
        live,
        border_cache: RefCell::new(HashMap::new()),
        border_override: Cell::new(focus_override_active()),
    };
    // Without Hyprland's toplevel export, windows open and take focus plainly.
    let (win_open, win_focus, win_fill) = (app.cfg.windows.open, app.cfg.windows.focus, app.cfg.windows.fill);
    if win_open || win_focus {
        app.windows.manager = globals.bind(&qh, 1..=1, ()).ok();
    }
    app.windows_animation();
    app.windows_layout();
    // Output names and sizes (xdg-output) arrive over the first roundtrips.
    queue.roundtrip(&mut app).expect("roundtrip");
    queue.roundtrip(&mut app).expect("roundtrip");

    WaylandSource::new(conn.clone(), queue).insert(event_loop.handle()).expect("wayland source");

    let (tx, rx) = channel::channel::<Msg>();
    event_loop
        .handle()
        .insert_source(rx, |ev, _, app: &mut App| match ev {
            channel::Event::Msg(Msg::Switch) => {
                if app.console_active() {
                    app.console_follow_workspace(false);
                }
                app.windows_switched();
                app.schedule()
            }
            channel::Event::Msg(Msg::WindowOpen(addr)) => app.window_opened(addr),
            channel::Event::Msg(Msg::WindowFocus(addr)) => app.window_focused(addr),
            channel::Event::Msg(Msg::WindowClose(addr)) => app.window_gone(addr),
            channel::Event::Msg(Msg::Layout) => app.windows_layout(),
            channel::Event::Msg(Msg::Reloaded) => {
                app.windows_animation();
                app.recolor();
            }
            channel::Event::Msg(Msg::Recolor) => app.recolor(),
            channel::Event::Msg(Msg::Say(slot, vm, text)) => {
                let ws = vm.and_then(|k| vm_workspace(&app.cfg.vm_registry, &k));
                app.say(slot, Item { text, notification: false, vm: None, ws })
            }
            channel::Event::Msg(Msg::Notify(n)) => app.notification(n),
            channel::Event::Msg(Msg::Console(vm, line)) => app.console_line(vm, line),
            channel::Event::Msg(Msg::ConsoleEnd(vm)) => app.console_end(vm),
            channel::Event::Closed => {}
        })
        .expect("channel");

    if app.cfg.notifications {
        notify::reset();
        let notify_tx = tx.clone();
        std::thread::spawn(move || {
            let (stx, srx) = std::sync::mpsc::channel();
            // Kept for the thread's life: dropping it releases the bus name.
            let _conn = match notify::serve(stx) {
                Ok(c) => c,
                Err(e) => {
                    eprintln!("not serving notifications: {e}");
                    return;
                }
            };
            for n in srx {
                if notify_tx.send(Msg::Notify(n)).is_err() {
                    break;
                }
            }
        });
    }

    let sock = control_socket().expect("XDG_RUNTIME_DIR is not set");
    let _ = fs::remove_file(&sock);
    let listener = UnixListener::bind(&sock).expect("control socket");
    let say_tx = tx.clone();
    let console_chars = app.cfg.console.chars;
    std::thread::spawn(move || {
        for conn in listener.incoming().map_while(Result::ok) {
            let _ = conn.set_read_timeout(Some(Duration::from_secs(1)));
            let mut buf = String::new();
            let _ = conn.take(4096).read_to_string(&mut buf);
            for line in buf.lines() {
                if line.trim() == "reload-colors" {
                    if say_tx.send(Msg::Recolor).is_err() {
                        return;
                    }
                    continue;
                }
                // A VM's console (console.rs): `console VM LINE`, `console-end VM`.
                let console = if let Some((vm, text)) = line.strip_prefix("console ").and_then(|r| r.split_once(' ')) {
                    let text = console::sanitize(text.as_bytes(), console_chars);
                    Some((valid_vm(vm) && !text.is_empty()).then(|| Msg::Console(vm.to_string(), text)))
                } else {
                    line.strip_prefix("console-end ").map(|vm| valid_vm(vm).then(|| Msg::ConsoleEnd(vm.to_string())))
                };
                if let Some(msg) = console {
                    if msg.is_some_and(|m| say_tx.send(m).is_err()) {
                        return;
                    }
                    continue;
                }
                // `vm KEY SLOT TEXT`: shown where that VM's workspace is.
                let (vm, line) = match line.strip_prefix("vm ").and_then(|r| r.split_once(' ')) {
                    Some((vm, rest)) if valid_vm(vm) => (Some(vm.to_string()), rest),
                    Some(_) => continue,
                    None => (None, line),
                };
                let (slot, rest) = match line.split_once(' ') {
                    Some(("top", rest)) => (Slot::Top, rest),
                    Some(("bottom", rest)) => (Slot::Bottom, rest),
                    _ => (Slot::Bottom, line),
                };
                let Some(text) = clean(rest) else { continue };
                if say_tx.send(Msg::Say(slot, vm, text)).is_err() {
                    return;
                }
            }
        }
    });

    let events = hypr::socket(".socket2.sock").expect("Hyprland socket not found");
    std::thread::spawn(move || {
        let Ok(stream) = UnixStream::connect(&events) else { std::process::exit(1) };
        for line in BufReader::new(stream).lines().map_while(Result::ok) {
            let msg = if line.starts_with("workspacev2>>") || line.starts_with("focusedmonv2>>") {
                Some(Msg::Switch)
            } else if let Some(rest) = line.strip_prefix("openwindow>>").filter(|_| win_open || win_fill) {
                rest.split(',').next().and_then(window::parse_addr).map(Msg::WindowOpen)
            } else if let Some(rest) = line.strip_prefix("activewindowv2>>").filter(|_| win_focus || win_fill) {
                window::parse_addr(rest).map(Msg::WindowFocus)
            } else if let Some(rest) = line.strip_prefix("closewindow>>").filter(|_| win_fill) {
                window::parse_addr(rest).map(Msg::WindowClose)
            } else if win_fill && (line.starts_with("movewindowv2>>") || line.starts_with("changefloatingmode>>")) {
                Some(Msg::Layout)
            } else if line.starts_with("configreloaded>>") {
                Some(Msg::Reloaded)
            } else {
                None
            };
            if msg.is_some_and(|m| tx.send(m).is_err()) {
                break;
            }
        }
        // Hyprland went away: exit, so the session's next instance starts clean.
        std::process::exit(1);
    });

    // Once per login: XDG_RUNTIME_DIR lives exactly as long as the session.
    // Wait briefly inside the event loop so initial monitor-layout / xdg-output
    // updates settle before mapping the first surface.
    if let Some(dir) = env::var_os("XDG_RUNTIME_DIR") {
        let marker = PathBuf::from(dir).join("hydrix-glitch.started");
        if !marker.exists() && fs::write(&marker, b"").is_ok() {
            let text = app.cfg.startup_text.clone();
            let timer = Timer::from_duration(Duration::from_millis(STARTUP_DELAY_MS));
            let _ = event_loop.handle().insert_source(timer, move |_, _, app| {
                let item = Item { text: text.clone(), notification: false, vm: None, ws: None };
                app.say(Slot::Bottom, item);
                TimeoutAction::Drop
            });
        }
    }

    loop {
        event_loop.dispatch(None, &mut app).expect("dispatch");
        // calloop-wayland-source logs a protocol error and carries on, and the dead
        // socket then wakes the loop forever: exit, so systemd starts a clean instance.
        if let Some(e) = conn.protocol_error() {
            eprintln!("hydrix-glitch: Wayland connection lost: {e}");
            std::process::exit(1);
        }
    }
}

impl App {
    pub fn tick_ms(&self) -> u64 {
        calc_tick_ms(self.cfg.frame_ms, self.cfg.hold_ticks, self.live.speed)
    }

    /// glitch.conf again, if it changed: the live settings, and a new move
    /// time goes to Hyprland.
    pub fn refresh_local(&mut self) {
        if !self.local.refresh() {
            return;
        }
        let prev_speed = self.live.speed;
        self.live = Live::new(&self.cfg, &self.local);
        let before = (self.windows.set.move_ms, self.windows.set.open_frames);
        self.windows.set = self.cfg.windows.with_local(&self.local);
        if (self.windows.set.move_ms, self.windows.set.open_frames) != before
            || (self.live.speed - prev_speed).abs() > f32::EPSILON
        {
            self.windows_animation();
        }
    }

    /// Restarts the debounce; the name is looked up only once switching stops.
    fn schedule(&mut self) {
        if let Some(t) = self.debounce.take() {
            self.handle.remove(t);
        }
        let timer = Timer::from_duration(Duration::from_millis(self.cfg.debounce_ms));
        self.debounce = self
            .handle
            .insert_source(timer, |_, _, app| {
                app.debounce = None;
                if let Some((name, monitor)) = active_workspace() {
                    app.console_follow_workspace(true);
                    let (text, vm) = workspace_text(&app.cfg.vm_registry, &name);
                    let item = Item { text, notification: false, vm, ws: None };
                    app.show(Slot::Bottom, item, Some(&monitor));
                }
                TimeoutAction::Drop
            })
            .ok();
    }

    /// Plays now when that place is idle, otherwise after what is showing and
    /// already queued there.
    fn say(&mut self, slot: Slot, item: Item) {
        let idle = self.overlays[slot as usize].is_none() && (slot == Slot::Top || self.debounce.is_none());
        if idle {
            let monitor = item.ws.and_then(hypr::workspace_monitor).or_else(|| active_workspace().map(|(_, m)| m));
            self.show(slot, item, monitor.as_deref());
        } else if self.queues[slot as usize].len() < MAX_QUEUED {
            self.queues[slot as usize].push_back(item);
        }
    }

    fn next(&mut self, slot: Slot) {
        if let Some(item) = self.queues[slot as usize].pop_front() {
            self.say(slot, item);
        }
    }

    /// Kept in the history always; shown unless muted or log-only: VM ones top right.
    fn notification(&mut self, n: notify::Notification) {
        notify::record(&n);
        if notify::muted() || n.log_only() {
            return;
        }
        let Some(text) = clean(&n.headline()) else { return };
        let slot = if n.from_vm() { Slot::Top } else { Slot::Bottom };
        let vm = n.category.strip_prefix("hydrix-vm-").map(str::to_string);
        let item = Item { text, notification: true, vm, ws: None };
        self.say(slot, item);
    }

    fn hide(&mut self, slot: Slot) {
        if let Some(o) = self.overlays[slot as usize].take() {
            if let Some(t) = o.timer {
                self.handle.remove(t);
            }
            o.viewport.destroy();
        }
    }

    /// Starts the fade (or glitch-out) of what `slot` shows, where it is, and
    /// frees the slot: a switch to another monitor ends it there instead of
    /// cutting it off.
    fn retire(&mut self, slot: Slot) {
        if let Some(o) = self.overlays[slot as usize].take() {
            self.leave(o);
        }
    }

    /// Plays out `o`'s fade (or glitch-out) where it is, on its own.
    fn leave(&mut self, mut o: Overlay) {
        if let Some(t) = o.timer.take() {
            self.handle.remove(t);
        }
        if !o.configured {
            o.viewport.destroy();
            return;
        }
        let burst_ticks = self.cfg.frames as u32 * self.cfg.hold_ticks;
        let fade_ticks = effective_fade_ticks(o.fade_ticks, burst_ticks, self.cfg.glitch_out);
        o.tick = leave_start_tick(o.tick, burst_ticks, o.show_ticks, fade_ticks);
        self.leaving.push(o);
        if self.leaving_timer.is_none() {
            self.leaving_timer = self
                .handle
                .insert_source(Timer::immediate(), |_, _, app| {
                    let tms = app.tick_ms();
                    let App { leaving, cfg, pool, .. } = app;
                    leaving.retain_mut(|o| {
                        let more = paint(o, cfg, tms, pool);
                        if !more {
                            o.viewport.destroy();
                        }
                        more
                    });
                    if app.leaving.is_empty() {
                        app.leaving_timer = None;
                        TimeoutAction::Drop
                    } else {
                        TimeoutAction::ToDuration(Duration::from_millis(tms))
                    }
                })
                .ok();
        }
    }

    fn show(&mut self, slot: Slot, item: Item, monitor: Option<&str>) {
        self.refresh_local();
        let live = self.live;
        let tms = self.tick_ms();
        let (size, show_ms) = if item.notification { (live.notify_scale, live.notify_show_ms) } else { (1.0, live.show_ms) };
        let show_ticks = (show_ms / tms) as u32;
        let fade_ms = (live.fade_ms as f32 / live.speed.clamp(0.25, 4.0)).round() as u64;
        let fade_ticks = ((fade_ms / tms) as u32).max(1);
        let text = item.text.trim().to_uppercase();
        let Some(output::Picked { output, phys_w, phys_h, scale }) = output::pick(&self.outputs, monitor) else {
            self.hide(slot);
            return;
        };
        // Still showing on another monitor: let it fade there; on this one, replace it.
        if self.overlays[slot as usize].as_ref().is_some_and(|o| o.output != output) {
            self.retire(slot);
        } else {
            self.hide(slot);
        }
        if text.is_empty() {
            return;
        }
        let c = self.colors(item.vm.as_deref());
        let ph = phys_h as f32;
        let edge = ph * self.cfg.right_ratio;

        // Shrunk when a long text would not fit: frames are the text plus
        // torn-band padding, and they keep the same gap to the left edge.
        let mut height = (ph * self.cfg.title_ratio * size).round().max(1.0);
        let mut title = glitch::render_text(&self.cfg.font, &text, height, self.cfg.kerning_em, c.text);
        let room = (phys_w as f32 - 2.0 * edge) / (1.0 + 2.0 * (glitch::TEAR + glitch::SPLIT));
        if title.w as f32 > room {
            height = (height * room / title.w as f32).floor().max(1.0);
            title = glitch::render_text(&self.cfg.font, &text, height, self.cfg.kerning_em, c.text);
        }
        let pad = glitch::pad_for(title.w);
        let (w, h, burst, clean) = self.overlay_frames(&title, &c, live.bursts);

        let surface = self.compositor.create_surface(&self.qh);
        let layer = self.layer_shell.create_layer_surface(&self.qh, surface, Layer::Overlay, Some(NAMESPACE), Some(&output));
        let shown_on = output.clone();
        let logical = |px: f32| (px / scale).round() as i32;
        let right = logical(edge - pad as f32);
        let gap = logical(ph * self.cfg.bottom_ratio);
        layer.set_size(logical(w as f32).max(1) as u32, logical(h as f32).max(1) as u32);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        match slot {
            // Where the splash title sits, measured from the screen edge.
            Slot::Bottom => {
                layer.set_anchor(Anchor::BOTTOM | Anchor::RIGHT);
                layer.set_margin(0, right, gap, 0);
                layer.set_exclusive_zone(-1);
            }
            // Below the bar: exclusive zone 0 keeps clear of other surfaces' zones.
            Slot::Top => {
                layer.set_anchor(Anchor::TOP | Anchor::RIGHT);
                layer.set_margin(gap, right, 0, 0);
                layer.set_exclusive_zone(0);
            }
        }
        if let Ok(empty) = Region::new(&self.compositor) {
            layer.wl_surface().set_input_region(Some(empty.wl_region()));
        }
        let viewport = self.viewporter.get_viewport(layer.wl_surface(), &self.qh, ());
        viewport.set_destination(logical(w as f32).max(1), logical(h as f32).max(1));
        layer.commit();

        let watchdog = self
            .handle
            .insert_source(Timer::from_duration(Duration::from_millis(CONFIGURE_TIMEOUT_MS)), move |_, _, app| {
                if let Some(o) = app.overlays[slot as usize].as_mut().filter(|o| !o.configured) {
                    o.timer = None;
                    app.hide(slot);
                    app.next(slot);
                }
                TimeoutAction::Drop
            })
            .ok();
        let source = Some(OverlaySource { text, vm: item.vm, height, colors: c });
        self.overlays[slot as usize] = Some(Overlay {
            output: shown_on,
            layer,
            viewport,
            w,
            h,
            burst,
            clean,
            tick: 0,
            show_ticks,
            fade_ticks,
            configured: false,
            is_console: false,
            timer: watchdog,
            source,
        });
    }

    fn overlay_frames(&self, title: &glitch::Image, c: &Colors, bursts: bool) -> (u32, u32, Vec<Vec<u8>>, Vec<u8>) {
        let clean = glitch::padded(title);
        let clean_argb = clean.to_argb();
        // Bursts off: the same frames, timing and fade, every one clean.
        let burst = if bursts {
            glitch::burst(title, self.cfg.frames, c).iter().map(|f| f.to_argb()).collect()
        } else {
            vec![clean_argb.clone(); self.cfg.frames]
        };
        (clean.w as u32, clean.h as u32, burst, clean_argb)
    }

    /// Re-reads wal and border colors and repaints every active overlay and the
    /// boot console in place, keeping their geometry and timers intact.
    fn recolor(&mut self) {
        self.refresh_local();
        self.border_cache.borrow_mut().clear();
        self.border_override.set(focus_override_active());
        self.console_recolor();
        let bursts = self.live.bursts;
        let burst_ticks = self.cfg.frames as u32 * self.cfg.hold_ticks;
        for slot in SLOTS {
            let next = self.overlays[slot as usize]
                .as_ref()
                .and_then(|o| o.source.as_ref())
                .and_then(|src| {
                    let c = self.colors(src.vm.as_deref());
                    (c != src.colors).then(|| {
                        let title = glitch::render_text(&self.cfg.font, &src.text, src.height, self.cfg.kerning_em, c.text);
                        let (_, _, burst, clean) = self.overlay_frames(&title, &c, bursts);
                        (c, burst, clean)
                    })
                });
            if let (Some((c, burst, clean)), Some(o)) = (next, self.overlays[slot as usize].as_mut()) {
                o.burst = burst;
                o.clean = clean;
                if let Some(src) = o.source.as_mut() {
                    src.colors = c;
                }
                // Static hold sleeps without redrawing every tick; repaint once now.
                if o.configured && o.show_ticks > 0 && o.tick == burst_ticks + o.show_ticks {
                    commit_frame(o, &mut self.pool, &o.clean, 1.0);
                }
            }
        }
        for i in 0..self.leaving.len() {
            let next = self.leaving[i]
                .source
                .as_ref()
                .and_then(|src| {
                    let c = self.colors(src.vm.as_deref());
                    (c != src.colors).then(|| {
                        let title = glitch::render_text(&self.cfg.font, &src.text, src.height, self.cfg.kerning_em, c.text);
                        let (_, _, burst, clean) = self.overlay_frames(&title, &c, bursts);
                        (c, burst, clean)
                    })
                });
            if let Some((c, burst, clean)) = next {
                let o = &mut self.leaving[i];
                o.burst = burst;
                o.clean = clean;
                if let Some(src) = o.source.as_mut() {
                    src.colors = c;
                }
            }
        }
    }

    /// wal's colors while a wal scheme is active, the declared ones otherwise.
    /// With --border-cmd the ghosts and blocks take the border gradient's two
    /// stops instead, the host's or `vm`'s, as its windows show them (hydrix-focus
    /// included); the text keeps the host color.
    fn colors(&self, vm: Option<&str>) -> Colors {
        let d = self.cfg.defaults;
        let mut c = Colors { text: d[0], split: d[1], split2: d[2], block: d[3], block2: d[4] };
        if let Some(wal) = Palette::load(true) {
            let slot = |n: &str| wal.get(n);
            if let (Some(t), Some(s), Some(s2), Some(b)) = (slot("color1"), slot("color4"), slot("color3"), slot("color2")) {
                c = Colors { text: t, split: s, split2: s2, block: b, block2: s };
            }
        }
        if let Some((first, base)) = self.border_colors(vm) {
            c.split = first;
            c.block = first;
            c.split2 = base;
            c.block2 = base;
        }
        c
    }

    fn border_colors(&self, vm: Option<&str>) -> Option<(Rgb, Rgb)> {
        let cmd = self.cfg.border_cmd.as_ref()?;
        let ov = focus_override_active();
        if ov != self.border_override.get() {
            self.border_override.set(ov);
            self.border_cache.borrow_mut().clear();
        }
        let key = vm.map(str::to_string);
        if let Some(&cached) = self.border_cache.borrow().get(&key) {
            return cached;
        }
        let mut command = std::process::Command::new(cmd);
        if let Some(vm) = vm {
            // A registry key or label, from the host relay's category or the registry.
            if !valid_vm(vm) {
                return None;
            }
            command.arg(vm);
        }
        let res = command
            .stderr(std::process::Stdio::null())
            .output()
            .ok()
            .and_then(|out| String::from_utf8(out.stdout).ok())
            .and_then(|text| {
                let mut it = text.split_whitespace().map(|s| s.get(..6).and_then(|h| parse_hex(&format!("#{h}"))));
                Some((it.next()??, it.next()??))
            });
        self.border_cache.borrow_mut().insert(key, res);
        res
    }

    fn step(&mut self, slot: Slot) -> Option<Duration> {
        let tms = self.tick_ms();
        let App { overlays, cfg, pool, .. } = self;
        let o = overlays[slot as usize].as_mut()?;
        paint_step(o, cfg, tms, pool)
    }

    fn start_animation(&mut self, slot: Slot) {
        let timer = Timer::immediate();
        let token = self
            .handle
            .insert_source(timer, move |_, _, app| {
                if let Some(delay) = app.step(slot) {
                    TimeoutAction::ToDuration(delay)
                } else {
                    if let Some(o) = app.overlays[slot as usize].as_mut() {
                        o.timer = None;
                    }
                    app.hide(slot);
                    app.next(slot);
                    TimeoutAction::Drop
                }
            })
            .ok();
        if let Some(o) = self.overlays[slot as usize].as_mut() {
            o.timer = token;
        }
    }

    fn slot_of(&self, layer: &LayerSurface) -> Option<Slot> {
        SLOTS.into_iter().find(|s| self.overlays[*s as usize].as_ref().is_some_and(|o| o.layer == *layer))
    }
}

fn focus_override_active() -> bool {
    env::var_os("HOME").is_some_and(|h| PathBuf::from(h).join(".cache/hydrix/focus-override-active").exists())
}

fn commit_frame(o: &Overlay, pool: &mut SlotPool, src: &[u8], alpha: f32) {
    let (w, h) = (o.w as i32, o.h as i32);
    let Ok((buffer, canvas)) = pool.create_buffer(w, h, w * 4, wl_shm::Format::Argb8888) else { return };
    // The pool rounds slots up, so the canvas can be longer than the frame.
    let canvas = &mut canvas[..src.len()];
    if alpha >= 1.0 {
        canvas.copy_from_slice(src);
    } else {
        let a = (alpha.max(0.0) * 256.0) as u32;
        for (d, s) in canvas.iter_mut().zip(src) {
            *d = ((*s as u32 * a) >> 8) as u8;
        }
    }
    let surface = o.layer.wl_surface();
    if buffer.attach_to(surface).is_err() {
        return;
    }
    surface.damage_buffer(0, 0, w, h);
    surface.commit();
}

/// One step of an overlay: burst (sleeping `hold_ticks` per distinct frame),
/// clean hold (committed once, sleeping `show_ticks`), then fade (20 ms steps).
/// Returns the delay until the next step, or None once its sequence is over.
/// With --glitch-out the fade plays the burst backwards (faintest frame first,
/// the strongest as it vanishes), lasting at least the burst.
fn paint_step(o: &mut Overlay, cfg: &Config, tick_ms: u64, pool: &mut SlotPool) -> Option<Duration> {
    let burst_ticks = cfg.frames as u32 * cfg.hold_ticks;
    let mut fade_ticks = o.fade_ticks;
    if cfg.glitch_out {
        fade_ticks = fade_ticks.max(burst_ticks);
    }
    let show_ticks = o.show_ticks;
    let t = o.tick;

    let (src, alpha, delay_ticks) = if t < burst_ticks && !o.burst.is_empty() {
        let idx = ((t / cfg.hold_ticks) as usize).min(o.burst.len() - 1);
        let next_tick = (idx as u32 + 1) * cfg.hold_ticks;
        let wait = next_tick.saturating_sub(t).max(1);
        o.tick = next_tick;
        (&o.burst[idx], 1.0, wait)
    } else if t < burst_ticks + show_ticks {
        let wait = (burst_ticks + show_ticks - t).max(1);
        o.tick = burst_ticks + show_ticks;
        (&o.clean, 1.0, wait)
    } else if t < burst_ticks + show_ticks + fade_ticks {
        let f = t - burst_ticks - show_ticks;
        let alpha = 1.0 - (f + 1) as f32 / fade_ticks as f32;
        let n = o.burst.len();
        o.tick = t + 1;
        if cfg.glitch_out && n > 0 {
            let i = ((f * n as u32) / fade_ticks) as usize;
            (&o.burst[n - 1 - i.min(n - 1)], alpha, 1)
        } else {
            (&o.clean, alpha, 1)
        }
    } else {
        return None;
    };

    commit_frame(o, pool, src, alpha);
    Some(Duration::from_millis(tick_ms * delay_ticks as u64))
}

fn paint(o: &mut Overlay, cfg: &Config, tick_ms: u64, pool: &mut SlotPool) -> bool {
    paint_step(o, cfg, tick_ms, pool).is_some()
}

/// `say [--top] [--vm KEY] TEXT`.
fn say_cli(mut rest: &[String]) -> i32 {
    let (mut slot, mut vm) = ("bottom", None);
    loop {
        match rest {
            [f, r @ ..] if f == "--top" => (slot, rest) = ("top", r),
            [f, k, r @ ..] if f == "--vm" && valid_vm(k) => (vm, rest) = (Some(k.as_str()), r),
            [f, ..] if f == "--vm" => return usage(),
            _ => break,
        }
    }
    say(slot, vm, &rest.join(" "))
}

/// `say`: hands the text to the running service, every line for `slot`
/// ("top" or "bottom"), placed where `vm`'s workspace shows. 0 on success.
fn say(slot: &str, vm: Option<&str>, text: &str) -> i32 {
    let Some(path) = control_socket() else {
        eprintln!("hydrix-glitch: XDG_RUNTIME_DIR is not set");
        return 1;
    };
    let prefix = vm.map(|k| format!("vm {k} ")).unwrap_or_default();
    let msg: String = text.lines().map(|l| format!("{prefix}{slot} {l}\n")).collect();
    match UnixStream::connect(&path).and_then(|mut s| s.write_all(msg.as_bytes())) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("hydrix-glitch: {}: {e} (is the service running?)", path.display());
            1
        }
    }
}

/// `reload-colors`: tells the running service to re-read wal and border colors
/// and repaint active surfaces in place. Quiet no-op if the service is not up.
fn reload_colors() -> i32 {
    if let Some(path) = control_socket() {
        if let Ok(mut s) = UnixStream::connect(&path) {
            let _ = s.write_all(b"reload-colors\n");
        }
    }
    0
}

/// A registry key or label as the socket and the border command take it.
fn valid_vm(vm: &str) -> bool {
    !vm.is_empty() && vm.len() <= 64 && vm.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

fn control_socket() -> Option<PathBuf> {
    Some(PathBuf::from(env::var_os("XDG_RUNTIME_DIR")?).join("hydrix-glitch.sock"))
}

/// One display line: control characters dropped, trimmed, at most MAX_CHARS.
fn clean(line: &str) -> Option<String> {
    let text: String = line.chars().filter(|c| !c.is_control()).collect();
    let text: String = text.trim().chars().take(MAX_CHARS).collect();
    (!text.is_empty()).then_some(text)
}

/// A registry key's workspace, None for keys without one.
fn vm_workspace(registry: &PathBuf, key: &str) -> Option<i64> {
    let reg: serde_json::Value = serde_json::from_str(&fs::read_to_string(registry).ok()?).ok()?;
    reg[key]["workspace"].as_i64()
}

/// "3 BROWSING" and its registry key for a VM's workspace, the plain name
/// otherwise. Several VMs can share one (task slots follow their profile): a
/// graphical one wins, then the shortest registry key, which is the base profile.
fn workspace_text(registry: &PathBuf, name: &str) -> (String, Option<String>) {
    let plain = (name.to_string(), None);
    let Ok(ws) = name.parse::<i64>() else { return plain };
    let Some(reg) = fs::read_to_string(registry).ok().and_then(|s| serde_json::from_str::<serde_json::Value>(&s).ok()) else {
        return plain;
    };
    let Some((key, v)) = reg
        .as_object()
        .into_iter()
        .flatten()
        .filter(|(_, v)| v["workspace"].as_i64() == Some(ws))
        .min_by_key(|(k, v)| (!v["hasDisplay"].as_bool().unwrap_or(false), k.len()))
    else {
        return plain;
    };
    let label = v["label"].as_str().map(str::to_string).unwrap_or_else(|| key.to_uppercase());
    (format!("{name} {label}"), Some(key.clone()))
}

fn parse_args(args: &[String]) -> Result<Config, String> {
    let path = args
        .iter()
        .position(|a| a == "--font")
        .and_then(|i| args.get(i + 1))
        .ok_or("--font is required")?;
    let bytes = fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    let font = FontVec::try_from_vec(bytes).map_err(|e| format!("{path}: {e}"))?;

    let mut a = args.iter().cloned();
    let mut cfg = Config {
        font,
        title_ratio: 0.0956,
        bottom_ratio: 0.01,
        right_ratio: 0.03,
        kerning_em: 0.035,
        frames: 6,
        frame_ms: 30,
        hold_ticks: 2,
        speed: 1.0,
        show_ms: 1000,
        fade_ms: 400,
        glitch_out: false,
        debounce_ms: 250,
        startup_text: "HYDRIX INIT COMPLETE".into(),
        bursts: true,
        vm_registry: PathBuf::from("/etc/hydrix/vm-registry.json"),
        border_cmd: None,
        notifications: false,
        notify_scale: 1.0,
        notify_show_ms: 2000,
        console: console::Settings { enable: false, lines: 0, scale: 0.3, chars: 72, below: false, max_height: 0.0, max_width: 0.0 },
        windows: window::Settings {
            open: false,
            open_panel: true,
            focus: false,
            fill: false,
            strength: 0.5,
            open_frames: 6,
            border_reach: 6.0,
            focus_strength: 0.25,
            focus_frames: 3,
            fill_strength: 0.4,
            reach: 0.5,
            unit: 60.0,
            density: 1.0,
            move_ms: 150,
        },
        defaults: [[0.02, 0.69, 0.35], [0.0, 0.98, 0.49], [0.01, 0.84, 0.42], [0.0, 1.0, 0.5], [0.0, 0.98, 0.49]],
    };
    while let Some(flag) = a.next() {
        let mut val = || a.next().ok_or(format!("{flag} needs a value"));
        let num = |s: String| s.parse::<f32>().map_err(|e| format!("{flag}: {e}"));
        match flag.as_str() {
            "--font" => drop(val()?),
            "--title-ratio" => cfg.title_ratio = num(val()?)?,
            "--bottom-ratio" => cfg.bottom_ratio = num(val()?)?,
            "--right-ratio" => cfg.right_ratio = num(val()?)?,
            "--kerning-em" => cfg.kerning_em = num(val()?)?,
            "--frames" => cfg.frames = num(val()?)?.max(1.0) as usize,
            "--frame-ms" => cfg.frame_ms = num(val()?)?.clamp(10.0, 1000.0) as u64,
            "--speed" => cfg.speed = num(val()?)?.clamp(0.25, 4.0),
            "--frame-ticks" => {
                let h = num(val()?)?.max(1.0) as u32;
                cfg.hold_ticks = h;
                cfg.frame_ms = h as u64 * TICK_MS;
            }
            "--show-ms" => cfg.show_ms = num(val()?)? as u64,
            "--fade-ms" => cfg.fade_ms = num(val()?)? as u64,
            "--debounce-ms" => cfg.debounce_ms = num(val()?)? as u64,
            "--startup-text" => cfg.startup_text = val()?,
            "--vm-registry" => cfg.vm_registry = PathBuf::from(val()?),
            "--border-cmd" => cfg.border_cmd = Some(PathBuf::from(val()?)),
            "--notifications" => cfg.notifications = true,
            "--console" => cfg.console.enable = true,
            "--console-lines" => cfg.console.lines = num(val()?)?.clamp(0.0, 100.0) as usize,
            "--console-scale" => cfg.console.scale = num(val()?)?.clamp(0.1, 1.0),
            "--console-chars" => cfg.console.chars = num(val()?)?.clamp(8.0, 200.0) as usize,
            "--console-below" => cfg.console.below = true,
            "--console-max-height" => cfg.console.max_height = num(val()?)?.clamp(0.0, 1.0),
            "--console-max-width" => cfg.console.max_width = num(val()?)?.clamp(0.0, 1.0),
            "--glitch-out" => cfg.glitch_out = true,
            "--bursts" => {
                cfg.bursts = match val()?.as_str() {
                    "on" => true,
                    "off" => false,
                    v => return Err(format!("--bursts: on or off, not {v}")),
                }
            }
            "--notify-show-ms" => cfg.notify_show_ms = num(val()?)? as u64,
            "--windows-open" => cfg.windows.open = true,
            "--windows-focus" => cfg.windows.focus = true,
            "--windows-fill" => cfg.windows.fill = true,
            "--windows-open-style" => {
                cfg.windows.open_panel = match val()?.as_str() {
                    "panel" => true,
                    "window" => false,
                    v => return Err(format!("--windows-open-style: panel or window, not {v}")),
                }
            }
            "--window-strength" => cfg.windows.strength = num(val()?)?.clamp(0.0, 1.0),
            "--window-open-frames" => cfg.windows.open_frames = num(val()?)?.clamp(1.0, 30.0) as usize,
            "--window-border-reach" => cfg.windows.border_reach = num(val()?)?.clamp(1.0, 40.0),
            "--window-focus-strength" => cfg.windows.focus_strength = num(val()?)?.clamp(0.0, 1.0),
            "--window-focus-frames" => cfg.windows.focus_frames = num(val()?)?.max(1.0) as usize,
            "--window-fill-strength" => cfg.windows.fill_strength = num(val()?)?.clamp(0.0, 1.0),
            "--window-spread" => cfg.windows.reach = num(val()?)?.clamp(0.05, 1.0),
            "--window-unit" => cfg.windows.unit = num(val()?)?.clamp(8.0, 400.0),
            "--window-density" => cfg.windows.density = num(val()?)?.clamp(0.0, 8.0),
            "--window-move-ms" => cfg.windows.move_ms = num(val()?)?.max(0.0) as u32,
            "--notify-scale" => cfg.notify_scale = num(val()?)?.clamp(notify::SIZE_MIN, notify::SIZE_MAX),
            "--colors" => {
                // text,split,split2,block,block2
                let v: Vec<_> = val()?.split(',').map(parse_hex).collect::<Option<_>>().ok_or("--colors: five #rrggbb")?;
                cfg.defaults = v.try_into().map_err(|_| "--colors: five #rrggbb")?;
            }
            _ => return Err(format!("unknown argument {flag}")),
        }
    }
    Ok(cfg)
}

impl CompositorHandler for App {
    fn scale_factor_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: i32) {}
    fn transform_changed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: wl_output::Transform) {}
    fn frame(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: u32) {}
    fn surface_enter(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: &wl_output::WlOutput) {}
    fn surface_leave(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_surface::WlSurface, _: &wl_output::WlOutput) {}
}

impl OutputHandler for App {
    fn output_state(&mut self) -> &mut OutputState {
        &mut self.outputs
    }
    fn new_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {
        for slot in SLOTS {
            if self.overlays[slot as usize].is_none() {
                self.next(slot);
            }
        }
    }
    fn update_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {}
    fn output_destroyed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {
        SLOTS.into_iter().for_each(|s| self.hide(s));
        for o in self.leaving.drain(..) {
            o.viewport.destroy();
        }
        self.windows_switched();
    }
}

impl LayerShellHandler for App {
    fn closed(&mut self, _: &Connection, _: &QueueHandle<Self>, layer: &LayerSurface) {
        if self.window_closed(layer) || self.console_closed(layer) {
            return;
        }
        if let Some(slot) = self.slot_of(layer) {
            self.hide(slot);
            self.next(slot);
        }
    }
    fn configure(&mut self, _: &Connection, _: &QueueHandle<Self>, layer: &LayerSurface, _: LayerSurfaceConfigure, _: u32) {
        if self.window_configured(layer) || self.console_configured(layer) {
            return;
        }
        let Some(slot) = self.slot_of(layer) else { return };
        let old_timer = {
            let Some(o) = self.overlays[slot as usize].as_mut() else { return };
            if o.configured {
                return;
            }
            o.configured = true;
            o.timer.take()
        };
        if let Some(t) = old_timer {
            self.handle.remove(t);
        }
        self.start_animation(slot);
    }
}

impl ShmHandler for App {
    fn shm_state(&mut self) -> &mut Shm {
        &mut self.shm
    }
}

impl ProvidesRegistryState for App {
    fn registry(&mut self) -> &mut RegistryState {
        &mut self.registry
    }
    registry_handlers![OutputState];
}

delegate_compositor!(App);
delegate_output!(App);
delegate_shm!(App);
delegate_layer!(App);
delegate_registry!(App);
delegate_noop!(App: WpViewporter);
delegate_noop!(App: WpViewport);

fn effective_fade_ticks(fade_ticks: u32, burst_ticks: u32, glitch_out: bool) -> u32 {
    if glitch_out {
        fade_ticks.max(burst_ticks)
    } else {
        fade_ticks
    }
}

/// Tick at which a retiring overlay enters its fade / glitch-out sequence.
/// Preserves mid-fade progress, but snaps both mid-burst ticks and ticks that
/// were parked past a shortened `show_ticks` (like the boot console's `HOLD`)
/// back to the start of the fade so the glitch-out always plays.
fn leave_start_tick(tick: u32, burst_ticks: u32, show_ticks: u32, fade_ticks: u32) -> u32 {
    let fade_start = burst_ticks + show_ticks;
    if tick < fade_start || tick >= fade_start + fade_ticks {
        fade_start
    } else {
        tick
    }
}

#[cfg(test)]
mod tests {
    use super::{effective_fade_ticks, leave_start_tick};

    #[test]
    fn leave_after_hold_replays_full_glitch_out() {
        let burst_ticks = 12;
        let fade_ticks = effective_fade_ticks(10, burst_ticks, true);
        assert_eq!(fade_ticks, 12);
        // Console sat in static hold (o.tick == burst_ticks + HOLD), then console_close
        // cleared show_ticks to 0: leave_start_tick must snap back to burst_ticks.
        let parked = burst_ticks + (u32::MAX / 4);
        assert_eq!(leave_start_tick(parked, burst_ticks, 0, fade_ticks), burst_ticks);
        // Mid-burst retirement jumps straight to fade_start.
        assert_eq!(leave_start_tick(4, burst_ticks, 0, fade_ticks), burst_ticks);
        // Already mid-fade continues smoothly.
        assert_eq!(leave_start_tick(burst_ticks + 5, burst_ticks, 0, fade_ticks), burst_ticks + 5);
    }
}
