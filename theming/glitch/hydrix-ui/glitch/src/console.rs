//! The boot console: a starting VM's console lines, small and stacked right
//! above where the bottom title sits. shard pipes the VM's microvm@ journal
//! through `hydrix-glitch console VM` (hydrix.microvmHost.consoleCommand) from
//! the start until the VM answers, so the gap between `BOOTING <VM>` and
//! `<VM> BOOTED` shows what the VM is doing.
//!
//! The newest line glitches in at the bottom as it arrives, older ones move up
//! and dim. The whole block glitches out once the stream ends (or goes quiet).
//! One block at a time: lines from another VM replace it.
//!
//! A VM's block shows only on that VM's workspace (vm-registry.json), on the
//! monitor showing it, focused or not. Lines that arrive while no monitor shows
//! it are held; switching a monitor to the VM's workspace shows the block there
//! as it stands by then, glitching in whole; once no monitor shows it the block
//! glitches out at once. A stream that ends while hidden is dropped. Keys without
//! a workspace (the login summary's `host`) show on the focused monitor.
//!
//! By default on the bottom layer, under windows: it shows on an empty or
//! partly covered workspace without drawing over what you work in.
//!
//! VM output is untrusted: escape sequences are dropped whole, only printable
//! ASCII is kept, lines are cut and rate limited, and the block only ever draws
//! in its own place, small and in that VM's border colors.

use std::{
    collections::VecDeque,
    io::{BufRead, Write},
    os::unix::net::UnixStream,
    time::{Duration, Instant},
};

use hydrix_ui::{
    glitch::{self, Colors, Image, Spread},
    hypr::{active_workspace, monitor_reserved, workspace_monitor},
    local::Local,
    output,
};
use smithay_client_toolkit::{
    compositor::Region,
    reexports::calloop::{
        timer::{TimeoutAction, Timer},
        RegistrationToken,
    },
    shell::{
        wlr_layer::{Anchor, KeyboardInteractivity, Layer, LayerSurface},
        WaylandSurface,
    },
};

use crate::{commit_frame, control_socket, paint_step, valid_vm, vm_workspace, App, Overlay};

const NAMESPACE: &str = "hydrix-glitch-console";
const IDLE_MS: u64 = 40_000; // a stream this quiet ends (the tunnel wait is up to 30 s)
const MAX_PENDING: usize = 64; // queued lines staged to scroll in; oldest dropped past this
const STEP_MAX_MS: u64 = 80; // pace between lines for small bursts (~12.5 lines/s)
const STEP_MIN_MS: u64 = 35; // fastest pace when a large burst backs up (~28 lines/s)
const STEP_FAST_AT: usize = 12; // pending depth at which pacing hits STEP_MIN_MS
const MAX_BYTES: usize = 512; // the CLI's cut; the daemon cuts to `chars`
const LINE_GAP: f32 = 0.3; // between lines, as a share of the text height
const ABOVE_TITLE: f32 = 0.15; // gap to the title, as a share of its height
const DIM_OLDEST: f32 = 0.4; // the oldest line's opacity, the newest is 1
// Lines every VM boot prints that say nothing about this boot: the kernel probes PCI config
// access before reading the ACPI table that describes the microvm machine's PCIe region, then
// finds it there. Dropped from the overlay only; the journal keeps them.
const KNOWN_NOISE: &[&str] = &["PCI: Fatal: No config space access function found"];
const HOLD: u32 = u32::MAX / 4; // ticks: clean until the next line or the end

#[derive(Clone, Copy)]
pub struct Settings {
    pub enable: bool,
    pub lines: usize,
    pub scale: f32,
    pub chars: usize,
    pub below: bool, // under windows (the bottom layer), not over everything
    pub max_height: f32, // share of the screen's height the block may take, 0: no limit
    pub max_width: f32,  // share of its width, 0: no limit
}

impl Settings {
    /// With glitch.conf's `console.lines`, `console.scale`, `console.max_height` and
    /// `console.max_width`. `console.lines = 0` fills between top and bottom titles.
    pub fn with_local(self, l: &Local) -> Settings {
        Settings {
            lines: l.num_or("console.lines", self.lines as f32, 0.0, 100.0) as usize,
            scale: l.num_or("console.scale", self.scale, 0.1, 1.0),
            max_height: l.num_or("console.max_height", self.max_height, 0.0, 1.0),
            max_width: l.num_or("console.max_width", self.max_width, 0.0, 1.0),
            ..self
        }
    }
}

/// The block's layout, fixed for its surface's life.
struct Layout {
    height: f32,   // text px
    inner: usize,  // widest line, px
    pad: usize,    // room for torn bands, each side
    line_h: usize, // text plus gap
    lines: usize,
}

struct Line {
    text: String,
    img: Image, // rendered once at full opacity; dimmed during composition
}

#[derive(Default)]
pub struct Console {
    vm: Option<String>,
    lines: VecDeque<Line>,
    pending: VecDeque<String>, // arriving lines staged to scroll in one by one
    ending: bool,              // console-end arrived while pending still had lines
    colors: Option<Colors>,
    layout: Option<Layout>,
    content: Option<Image>, // the lines, clean and unpadded: the glitch-out's source
    overlay: Option<Overlay>,
    timer: Option<RegistrationToken>,
    pace: Option<RegistrationToken>,
    idle: Option<RegistrationToken>,
    end: Option<RegistrationToken>,
    last_step: Option<Instant>,
    glitch_in_until: Option<Instant>, // hold incoming line pacing until whole-block burst finishes
    count: u64,
    ws: Option<i64>,           // the VM's workspace; None: shows on any
    monitor: Option<String>,   // the monitor showing `ws`, as of the last switch
    hidden: bool,              // the stream runs while no monitor shows `ws`
    backlog: VecDeque<String>, // its lines meanwhile, newest last
}

/// `hydrix-glitch console VM`: every stdin line to the running service, then
/// the end. Lines that clean to nothing are skipped. 0 on success.
pub fn cli(args: &[String]) -> i32 {
    let Some(vm) = args.first().filter(|v| args.len() == 1 && valid_vm(v)) else {
        eprintln!("usage: hydrix-glitch console VM < lines");
        return 2;
    };
    let Some(sock) = control_socket() else {
        eprintln!("hydrix-glitch: XDG_RUNTIME_DIR is not set");
        return 1;
    };
    let send = |msg: String| {
        if let Ok(mut s) = UnixStream::connect(&sock) {
            let _ = s.write_all(msg.as_bytes());
        }
    };
    for raw in std::io::stdin().lock().split(b'\n').map_while(Result::ok) {
        if let Some(text) = readable(&sanitize(&raw, MAX_BYTES)) {
            send(format!("console {vm} {text}\n"));
        }
    }
    send(format!("console-end {vm}\n"));
    0
}

/// One console line as printable ASCII: what follows the last carriage return
/// (a status line redrawn in place), escape sequences dropped whole, runs of
/// whitespace as one space, at most `max` characters.
pub fn sanitize(raw: &[u8], max: usize) -> String {
    let raw = raw.rsplit(|&b| b == b'\r').find(|s| !s.is_empty()).unwrap_or_default();
    let mut out = String::new();
    let mut space = false;
    let mut i = 0;
    while i < raw.len() {
        let b = raw[i];
        i += 1;
        match b {
            0x1b => i = skip_escape(raw, i),
            0x9b => i = skip_csi(raw, i),
            0x90 | 0x9d | 0x9e | 0x9f => i = skip_string(raw, i),
            b' ' | b'\t' => space = !out.is_empty(),
            0x21..=0x7e => {
                if out.len() + usize::from(space) >= max {
                    break;
                }
                if space {
                    out.push(' ');
                    space = false;
                }
                out.push(b as char);
            }
            _ => {}
        }
    }
    out
}

/// A sanitized line worth showing: the kernel's `[    1.234567] ` timestamp
/// cut off, and None for an empty line, a `KNOWN_NOISE` line or one that is mostly
/// hex (the kernel decompressor's `input_len: 0x...`, the memory map's
/// `[mem 0x...-0x...]`).
pub fn readable(line: &str) -> Option<String> {
    let line = match line.strip_prefix('[').and_then(|r| r.split_once(']')) {
        Some((stamp, rest)) if !stamp.trim().is_empty() && stamp.trim().bytes().all(|b| b.is_ascii_digit() || b == b'.') => rest.trim_start(),
        _ => line,
    };
    let total = line.bytes().filter(|b| !b.is_ascii_whitespace()).count();
    if total == 0 || KNOWN_NOISE.contains(&line) {
        return None;
    }
    // Characters in 0x-numbers and long bare hex runs.
    let mut hex = 0;
    let b = line.as_bytes();
    let mut i = 0;
    while i < b.len() {
        let prefixed = b[i] == b'0' && b.get(i + 1).is_some_and(|c| *c == b'x' || *c == b'X');
        let start = if prefixed { i + 2 } else { i };
        let mut end = start;
        while end < b.len() && b[end].is_ascii_hexdigit() {
            end += 1;
        }
        let run = end - start;
        let at_word_start = i == 0 || !b[i - 1].is_ascii_alphanumeric();
        if at_word_start && ((prefixed && run > 0) || run >= 8) {
            hex += end - i;
            i = end;
        } else {
            i += 1;
        }
    }
    (hex * 2 <= total).then(|| line.to_string())
}

/// Past an escape sequence whose ESC is just before `i`.
fn skip_escape(raw: &[u8], mut i: usize) -> usize {
    match raw.get(i) {
        Some(b'[') => skip_csi(raw, i + 1),
        Some(b']' | b'P' | b'X' | b'^' | b'_') => skip_string(raw, i + 1),
        Some(_) => {
            // Intermediates, then one final byte (ESC ( B, ESC 7, ...).
            while raw.get(i).is_some_and(|b| (0x20..=0x2f).contains(b)) {
                i += 1;
            }
            (i + 1).min(raw.len())
        }
        None => i,
    }
}

/// Past a CSI's parameters, intermediates and final byte.
fn skip_csi(raw: &[u8], mut i: usize) -> usize {
    while raw.get(i).is_some_and(|b| (0x20..=0x3f).contains(b)) {
        i += 1;
    }
    (i + 1).min(raw.len())
}

/// Past a string sequence (OSC, DCS, ...): up to BEL, ST or ESC \.
fn skip_string(raw: &[u8], mut i: usize) -> usize {
    while i < raw.len() {
        match raw[i] {
            0x07 | 0x9c => return i + 1,
            0x1b if raw.get(i + 1) == Some(&b'\\') => return i + 2,
            _ => i += 1,
        }
    }
    i
}

impl App {
    fn console_settings(&mut self) -> Settings {
        self.refresh_local();
        self.cfg.console.with_local(&self.local)
    }

    pub fn console_line(&mut self, vm: String, line: String) {
        if !self.cfg.console.enable {
            return;
        }
        if self.console.vm.as_deref() != Some(vm.as_str()) {
            self.console_close();
            self.console.ws = vm_workspace(&self.cfg.vm_registry, &vm);
            self.console.monitor = self.console.ws.and_then(workspace_monitor);
            self.console.vm = Some(vm.clone());
        }
        if !self.console_here() || (self.console.hidden && self.debounce.is_some()) {
            if !self.console_here() && self.console.overlay.is_some() {
                self.console_hide();
            }
            let c = &mut self.console;
            c.vm.get_or_insert(vm);
            c.hidden = true;
            if c.backlog.len() >= MAX_PENDING {
                c.backlog.pop_front();
            }
            c.backlog.push_back(line.to_uppercase());
            self.console_idle();
            return;
        }
        if self.console.hidden {
            self.console_unhide();
        }
        if self.console.overlay.is_none() {
            self.console_open(vm);
        }
        if self.console.layout.is_none() {
            return;
        }
        if let Some(t) = self.console.end.take() {
            self.handle.remove(t);
        }
        self.console.ending = false;
        self.console_idle();

        let text = line.to_uppercase();
        let in_glitch_in = self.console.glitch_in_until.is_some_and(|until| Instant::now() < until);
        let ready = !in_glitch_in
            && self.console.pending.is_empty()
            && self
                .console
                .last_step
                .is_none_or(|t| t.elapsed() >= Duration::from_millis(STEP_MAX_MS));
        if ready {
            self.console_push(text);
        } else {
            if self.console.pending.len() >= MAX_PENDING {
                self.console.pending.pop_front();
            }
            self.console.pending.push_back(text);
            self.console_schedule_pace();
        }
    }

    /// Commits one staged line to the visible block and re-composes it.
    fn console_push(&mut self, text: String) {
        let (Some(l), Some(colors)) = (self.console.layout.as_ref(), self.console.colors.as_ref()) else { return };
        let img = fit(&self.cfg, &text, l.height, l.inner, colors);
        let max_lines = l.lines;
        let c = &mut self.console;
        c.lines.push_back(Line { text, img });
        while c.lines.len() > max_lines {
            c.lines.pop_front();
        }
        c.count += 1;
        c.last_step = Some(Instant::now());
        self.console_compose(true);
    }

    /// Drains `pending` one line per step so bursts scroll smoothly instead of
    /// rendering and jumping in one large chunk.
    fn console_schedule_pace(&mut self) {
        if self.console.pace.is_some() || self.console.pending.is_empty() {
            return;
        }
        let step = Duration::from_millis(step_delay_ms(self.console.pending.len()));
        let mut wait = self
            .console
            .last_step
            .map(|t| step.saturating_sub(t.elapsed()))
            .unwrap_or(Duration::ZERO);
        if let Some(until) = self.console.glitch_in_until {
            wait = wait.max(until.saturating_duration_since(Instant::now()));
        }
        self.console.pace = self
            .handle
            .insert_source(Timer::from_duration(wait), |_, _, app| {
                if let Some(text) = app.console.pending.pop_front() {
                    app.console_push(text);
                    app.console_idle();
                }
                if app.console.pending.is_empty() {
                    app.console.pace = None;
                    if app.console.ending {
                        app.console.ending = false;
                        app.console_arm_end();
                    }
                    TimeoutAction::Drop
                } else {
                    TimeoutAction::ToDuration(Duration::from_millis(step_delay_ms(app.console.pending.len())))
                }
            })
            .ok();
    }

    /// The stream ended: once any staged lines finish scrolling in, the block
    /// stays clean for the indicator's show time, then glitches out.
    pub fn console_end(&mut self, vm: String) {
        if self.console.vm.as_deref() != Some(vm.as_str()) {
            return;
        }
        if self.console.hidden {
            self.console_close();
            return;
        }
        if self.console.overlay.is_none() {
            return;
        }
        if !self.console.pending.is_empty() {
            self.console.ending = true;
            return;
        }
        self.console_arm_end();
    }

    fn console_arm_end(&mut self) {
        if let Some(t) = self.console.idle.take() {
            self.handle.remove(t);
        }
        if let Some(t) = self.console.end.take() {
            self.handle.remove(t);
        }
        self.refresh_local();
        let timer = Timer::from_duration(Duration::from_millis(self.live.show_ms));
        self.console.end = self
            .handle
            .insert_source(timer, |_, _, app| {
                app.console.end = None;
                app.console_close();
                TimeoutAction::Drop
            })
            .ok();
    }

    /// Re-reads wal and border colors for an active console block and repaints
    /// it in place without replaying the glitch-in burst.
    pub fn console_recolor(&mut self) {
        if self.console.overlay.is_none() {
            return;
        }
        let Some(vm) = self.console.vm.as_deref() else { return };
        let colors = self.colors(Some(vm).filter(|v| *v != "host"));
        if self.console.colors.as_ref() == Some(&colors) {
            return;
        }
        self.console.colors = Some(colors);
        if let Some((height, inner)) = self.console.layout.as_ref().map(|l| (l.height, l.inner)) {
            for line in &mut self.console.lines {
                line.img = fit(&self.cfg, &line.text, height, inner, &colors);
            }
        }
        if self.console.lines.is_empty() {
            return;
        }
        self.console_compose(false);
        // Idle on the clean frame (burst timer already dropped): push the new
        // buffer right away. Mid-burst: the running timer picks it up next tick.
        if self.console.timer.is_none() {
            let App { console, pool, .. } = self;
            if let Some(o) = console.overlay.as_ref().filter(|o| o.configured) {
                commit_frame(o, pool, &o.clean, 1.0);
            }
        }
    }

    /// A new block for `vm` on the monitor showing its workspace (the focused
    /// one for keys without a workspace), sized for its lines.
    fn console_open(&mut self, vm: String) {
        self.console_close();
        let set = self.console_settings();
        let monitor = match self.console.ws {
            Some(_) => self.console.monitor.clone(),
            None => active_workspace().map(|(_, m)| m),
        };
        let Some(output::Picked { output, phys_w, phys_h, scale }) = output::pick(&self.outputs, monitor.as_deref()) else { return };
        // "host": the login summary, in the host's colors.
        let colors = self.colors(Some(vm.as_str()).filter(|v| *v != "host"));

        let ph = phys_h as f32;
        let edge = ph * self.cfg.right_ratio;
        let title_h = ph * self.cfg.title_ratio;
        let height = (title_h * set.scale).round().max(1.0);
        let room = (phys_w as f32 - 2.0 * edge) / (1.0 + 2.0 * (glitch::TEAR + glitch::SPLIT));
        let sample = "0".repeat(set.chars.max(1));
        let widest = glitch::render_text(&self.cfg.font, &sample, height, self.cfg.kerning_em, colors.text).w;
        // max_width counts the torn bands' room too, as the block's full width.
        let room = if set.max_width > 0.0 { room.min(phys_w as f32 * set.max_width / (1.0 + 2.0 * (glitch::TEAR + glitch::SPLIT))) } else { room };
        let inner = (widest as f32).min(room).max(1.0) as usize;
        let pad = glitch::pad_for(inner);
        let line_h = (height * (1.0 + LINE_GAP)).ceil() as usize;
        let reserved_top = monitor_reserved(monitor.as_deref())[1];
        let lines = compute_lines(
            ph,
            scale,
            self.cfg.bottom_ratio,
            self.cfg.title_ratio,
            self.live.notify_scale,
            reserved_top,
            line_h,
            set.lines,
            set.max_height,
        );
        let layout = Layout { height, inner, pad, line_h, lines };
        let (w, h) = ((inner + 2 * pad) as u32, (line_h * layout.lines) as u32);

        // Drop any retiring console overlay on this output so rapid workspace bounces never overlap.
        self.leaving.retain(|o| {
            let drop = o.is_console && o.output == output;
            if drop {
                o.viewport.destroy();
            }
            !drop
        });

        let surface = self.compositor.create_surface(&self.qh);
        let level = if set.below { Layer::Bottom } else { Layer::Overlay };
        let layer = self.layer_shell.create_layer_surface(&self.qh, surface, level, Some(NAMESPACE), Some(&output));
        let logical = |px: f32| (px / scale).round() as i32;
        layer.set_size(logical(w as f32).max(1) as u32, logical(h as f32).max(1) as u32);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        layer.set_anchor(Anchor::BOTTOM | Anchor::RIGHT);
        let bottom = ph * self.cfg.bottom_ratio + title_h * (1.0 + ABOVE_TITLE);
        layer.set_margin(0, logical(edge - pad as f32), logical(bottom), 0);
        layer.set_exclusive_zone(-1);
        if let Ok(empty) = Region::new(&self.compositor) {
            layer.wl_surface().set_input_region(Some(empty.wl_region()));
        }
        let viewport = self.viewporter.get_viewport(layer.wl_surface(), &self.qh, ());
        viewport.set_destination(logical(w as f32).max(1), logical(h as f32).max(1));
        layer.commit();

        let tms = self.tick_ms();
        let fade_ms = (self.live.fade_ms as f32 / self.live.speed.clamp(0.25, 4.0)).round() as u64;
        let fade_ticks = ((fade_ms / tms) as u32).max(1);
        let blank = vec![0; (w * h * 4) as usize];
        let c = &mut self.console;
        c.vm = Some(vm);
        c.lines.clear();
        c.pending.clear();
        c.ending = false;
        c.last_step = None;
        c.glitch_in_until = None;
        c.colors = Some(colors);
        c.layout = Some(layout);
        c.content = None;
        c.overlay = Some(Overlay {
            output,
            layer,
            viewport,
            w,
            h,
            burst: Vec::new(),
            clean: blank,
            tick: 0,
            show_ticks: HOLD,
            fade_ticks,
            configured: false,
            is_console: true,
            timer: None,
            source: None,
        });
    }

    /// The lines into the overlay's frames: the newest glitching in at the
    /// bottom, the rest clean and dimmer the older they are. Each line's glyphs
    /// are cached in `Line::img`, and the static older rows are converted to
    /// ARGB once and reused across every burst frame.
    fn console_compose(&mut self, reset_tick: bool) {
        self.refresh_local();
        let bursts = self.live.bursts;
        let App { console: c, cfg, .. } = self;
        let (Some(l), Some(colors), Some(o)) = (c.layout.as_ref(), c.colors.as_ref(), c.overlay.as_mut()) else { return };
        let n = c.lines.len();
        if n == 0 {
            return;
        }
        let y_of = |i: usize| ((l.lines - n + i) * l.line_h) as i64;

        let (w, h) = (o.w as usize, o.h as usize);
        let mut content = Image::new(l.inner, h);
        let mut older = Image::new(w, h);
        for (i, line) in c.lines.iter().enumerate() {
            let alpha = if n <= 1 { 1.0 } else { DIM_OLDEST + (1.0 - DIM_OLDEST) * i as f32 / (n - 1) as f32 };
            let dim = (alpha < 1.0).then(|| glitch::factor(alpha));
            let scale_px = |p| match dim {
                Some(f) => glitch::scale(p, f),
                None => p,
            };
            let row = &line.img;
            content.composite_map(row, l.inner.saturating_sub(row.w) as i64, y_of(i), scale_px);
            if i + 1 < n {
                older.composite_map(row, (l.pad + l.inner) as i64 - row.w as i64, y_of(i), scale_px);
            }
        }
        let older_argb = older.to_argb();
        let newest = &c.lines[n - 1].img;
        let x = (l.pad + l.inner) as i64 - newest.w as i64;
        let y = y_of(n - 1);
        let clean_argb = blit_argb(&older_argb, w, h, newest, x, y);
        o.burst = if bursts {
            glitch::curve(cfg.frames)
                .into_iter()
                .enumerate()
                .map(|(i, k)| {
                    let f = glitch::frame(newest, k, c.count * 7 + i as u64, colors, newest.h, &Spread::NONE);
                    blit_argb(&older_argb, w, h, &f, x - Spread::NONE.pad(newest.w) as i64, y)
                })
                .collect()
        } else {
            vec![clean_argb.clone(); cfg.frames]
        };
        o.clean = clean_argb;
        c.content = Some(content);
        if reset_tick {
            o.tick = 0;
            if o.configured {
                self.console_animate();
            }
        }
    }

    /// Plays the newest line's burst and draws the clean block once, then idles
    /// until the next line.
    fn console_animate(&mut self) {
        if self.console.timer.is_some() {
            return;
        }
        self.console.timer = self
            .handle
            .insert_source(Timer::immediate(), |_, _, app| {
                let tms = app.tick_ms();
                let App { console, cfg, pool, .. } = app;
                let burst_ticks = cfg.frames as u32 * cfg.hold_ticks;
                match console.overlay.as_mut() {
                    Some(o) if o.tick <= burst_ticks => {
                        let delay = paint_step(o, cfg, tms, pool).unwrap_or(Duration::from_millis(tms));
                        if o.tick > burst_ticks {
                            console.timer = None;
                            TimeoutAction::Drop
                        } else {
                            TimeoutAction::ToDuration(delay)
                        }
                    }
                    _ => {
                        console.timer = None;
                        TimeoutAction::Drop
                    }
                }
            })
            .ok();
    }

    fn console_idle(&mut self) {
        if let Some(t) = self.console.idle.take() {
            self.handle.remove(t);
        }
        self.console.idle = self
            .handle
            .insert_source(Timer::from_duration(Duration::from_millis(IDLE_MS)), |_, _, app| {
                app.console.idle = None;
                app.console_close();
                TimeoutAction::Drop
            })
            .ok();
    }

    /// The block glitches out (the whole of it, burst backwards) and fades.
    fn console_close(&mut self) {
        let burst_ticks = self.cfg.frames as u32 * self.cfg.hold_ticks;
        let c = &mut self.console;
        for t in [c.timer.take(), c.pace.take(), c.idle.take(), c.end.take()].into_iter().flatten() {
            self.handle.remove(t);
        }
        c.pending.clear();
        c.ending = false;
        c.last_step = None;
        c.glitch_in_until = None;
        c.hidden = false;
        c.backlog.clear();
        c.vm = None;
        c.lines.clear();
        let Some(mut o) = c.overlay.take() else { return };
        if let (Some(content), Some(colors), Some(l)) = (c.content.take(), c.colors.as_ref(), c.layout.as_ref()) {
            if self.live.bursts {
                o.burst = glitch::curve(self.cfg.frames)
                    .into_iter()
                    .enumerate()
                    .map(|(i, k)| glitch::frame(&content, k, i as u64, colors, l.line_h, &Spread::NONE).to_argb())
                    .collect();
            }
        }
        // Static hold parked o.tick at burst_ticks + HOLD; reset it to the start
        // of the glitch-out/fade phase so leave() plays the reversed burst.
        o.show_ticks = 0;
        o.tick = burst_ticks;
        self.leave(o);
    }

    pub fn console_configured(&mut self, layer: &LayerSurface) -> bool {
        let tms = self.tick_ms();
        let Some(o) = self.console.overlay.as_mut().filter(|o| o.layer == *layer) else { return false };
        if !o.configured {
            o.configured = true;
            if self.console.glitch_in_until.is_some() {
                let burst_ms = self.cfg.frames as u64 * self.cfg.hold_ticks as u64 * tms;
                self.console.glitch_in_until = Some(Instant::now() + Duration::from_millis(burst_ms));
            }
            self.console_animate();
        }
        true
    }

    pub fn console_closed(&mut self, layer: &LayerSurface) -> bool {
        if !self.console.overlay.as_ref().is_some_and(|o| o.layer == *layer) {
            return false;
        }
        let c = &mut self.console;
        for t in [c.timer.take(), c.pace.take(), c.idle.take(), c.end.take()].into_iter().flatten() {
            self.handle.remove(t);
        }
        if let Some(o) = c.overlay.take() {
            o.viewport.destroy();
        }
        c.vm = None;
        c.lines.clear();
        c.pending.clear();
        c.ending = false;
        c.last_step = None;
        c.glitch_in_until = None;
        c.hidden = false;
        c.backlog.clear();
        true
    }

    /// Whether a monitor shows the stream's workspace.
    fn console_here(&self) -> bool {
        self.console.ws.is_none() || self.console.monitor.is_some()
    }

    /// Whether a stream is running, shown or held.
    pub fn console_active(&self) -> bool {
        self.console.vm.is_some()
    }

    /// On a workspace switch: a shown block hides as soon as no monitor shows
    /// its VM's workspace, or another one does; a held one shows only with
    /// `show` (once switching settles), on the monitor showing it.
    pub fn console_follow_workspace(&mut self, show: bool) {
        if self.console.vm.is_none() {
            return;
        }
        let Some(ws) = self.console.ws else { return };
        self.console.monitor = workspace_monitor(ws);
        let here = self.console_here();
        let moved = self.console.overlay.as_ref().is_some_and(|o| {
            self.outputs.info(&o.output).and_then(|i| i.name) != self.console.monitor
        });
        if !self.console.hidden && (!here || moved) && self.console.overlay.is_some() {
            self.console_hide();
        }
        if self.console.hidden && here && show {
            self.console_unhide();
        }
    }

    /// The block goes (glitching out), its stream stays: the lines wait in the
    /// backlog. A stream already ending just closes.
    fn console_hide(&mut self) {
        if self.console.end.is_some() || self.console.ending {
            self.console_close();
            return;
        }
        let c = &mut self.console;
        let backlog: VecDeque<String> = c.lines.iter().map(|l| l.text.clone()).chain(c.pending.drain(..)).collect();
        let (vm, ws, monitor) = (c.vm.clone(), c.ws, c.monitor.clone());
        self.console_close();
        let c = &mut self.console;
        c.vm = vm;
        c.ws = ws;
        c.monitor = monitor;
        c.hidden = true;
        c.backlog = backlog;
        self.console_idle();
    }

    /// A held stream's block opens with its newest lines already in place,
    /// the whole block glitching in; new lines then scroll in as usual.
    fn console_unhide(&mut self) {
        let Some(vm) = self.console.vm.clone() else { return };
        let mut backlog = std::mem::take(&mut self.console.backlog);
        let (ws, monitor) = (self.console.ws, self.console.monitor.clone());
        self.console_open(vm);
        let c = &mut self.console;
        c.ws = ws;
        c.monitor = monitor;
        c.hidden = false;
        if c.layout.is_none() {
            return;
        }
        let keep = c.layout.as_ref().map_or(1, |l| l.lines);
        if backlog.len() > keep {
            backlog.drain(..backlog.len() - keep);
        }
        let App { console: c, cfg, .. } = self;
        if let (Some(l), Some(colors)) = (c.layout.as_ref(), c.colors.as_ref()) {
            for text in backlog {
                let img = fit(cfg, &text, l.height, l.inner, colors);
                c.lines.push_back(Line { text, img });
                c.count += 1;
            }
        }
        c.last_step = Some(Instant::now());
        self.console_compose(false);
        self.console_glitch_in();
        self.console_idle();
    }

    /// The whole block's burst instead of the newest line's, from the start.
    fn console_glitch_in(&mut self) {
        let bursts = self.live.bursts;
        let burst_ms = self.cfg.frames as u64 * self.cfg.hold_ticks as u64 * self.tick_ms();
        let App { console: c, cfg, .. } = self;
        let (Some(content), Some(colors), Some(l), Some(o)) = (c.content.as_ref(), c.colors.as_ref(), c.layout.as_ref(), c.overlay.as_mut()) else { return };
        if bursts {
            o.burst = glitch::curve(cfg.frames)
                .into_iter()
                .enumerate()
                .map(|(i, k)| glitch::frame(content, k, c.count * 7 + i as u64, colors, l.line_h, &Spread::NONE).to_argb())
                .collect();
        }
        o.tick = 0;
        c.glitch_in_until = Some(Instant::now() + Duration::from_millis(burst_ms));
        if o.configured {
            self.console_animate();
        }
    }
}

/// Number of console lines that fit cleanly between the top notification slot
/// (below the bar's exclusive zone) and the bottom title slot. When
/// `requested_lines` is 0, fills the entire available band; otherwise caps at
/// the available band so the block never overlaps the top notification.
pub(crate) fn compute_lines(
    ph: f32,
    scale: f32,
    bottom_ratio: f32,
    title_ratio: f32,
    notify_scale: f32,
    reserved_top_logical: i32,
    line_h: usize,
    requested_lines: usize,
    max_height: f32,
) -> usize {
    let title_h = ph * title_ratio;
    let bottom_clear = ph * bottom_ratio + title_h * (1.0 + ABOVE_TITLE);
    let top_title_h = (ph * title_ratio * notify_scale).round().max(1.0);
    let top_bar_phys = reserved_top_logical.max(0) as f32 * scale;
    let top_clear = top_bar_phys + ph * bottom_ratio + top_title_h * (1.0 + ABOVE_TITLE);
    let avail_h = (ph - bottom_clear - top_clear).max(line_h as f32);
    let fit_lines = (avail_h / line_h as f32).floor().max(1.0) as usize;
    let mut lines = if requested_lines == 0 { fit_lines } else { requested_lines.min(fit_lines) };
    if max_height > 0.0 {
        lines = lines.min(((ph * max_height) / line_h as f32).floor().max(1.0) as usize);
    }
    lines.max(1)
}

/// Delay before showing the next staged line: leisurely for a couple of lines,
/// speeding up toward STEP_MIN_MS as a large burst backs up.
fn step_delay_ms(pending: usize) -> u64 {
    if pending <= 1 {
        return STEP_MAX_MS;
    }
    let t = (pending - 1).min(STEP_FAST_AT) as f32 / STEP_FAST_AT as f32;
    (STEP_MAX_MS as f32 - t * (STEP_MAX_MS - STEP_MIN_MS) as f32).round() as u64
}

/// Copies `base` (pre-encoded ARGB8888 of the static older rows) and blits
/// `src` at `(x0, y0)` into the empty newest-line band.
fn blit_argb(base: &[u8], w: usize, h: usize, src: &Image, x0: i64, y0: i64) -> Vec<u8> {
    let mut out = base.to_vec();
    let xs = (-x0).max(0) as usize;
    let xe = (w as i64 - x0).min(src.w as i64).max(0) as usize;
    if xs >= xe {
        return out;
    }
    for y in 0..src.h {
        let ty = y as i64 + y0;
        if ty < 0 || ty >= h as i64 {
            continue;
        }
        let srow = &src.px[y * src.w + xs..y * src.w + xe];
        let start = (ty as usize * w + (xs as i64 + x0) as usize) * 4;
        for (d, &p) in out[start..start + srow.len() * 4].chunks_exact_mut(4).zip(srow) {
            if p != 0 {
                d.copy_from_slice(&p.to_le_bytes());
            }
        }
    }
    out
}

/// `text` rendered at `height`, cut until it fits `inner` px.
fn fit(cfg: &crate::Config, text: &str, height: f32, inner: usize, colors: &Colors) -> Image {
    let mut text: String = text.to_string();
    loop {
        let row = glitch::render_text(&cfg.font, &text, height, cfg.kerning_em, colors.text);
        if row.w <= inner || text.len() <= 1 {
            return row;
        }
        let keep = ((text.len() * inner) / row.w).min(text.len() - 1).max(1);
        text.truncate(keep);
    }
}

#[cfg(test)]
mod tests {
    use super::sanitize;

    #[test]
    fn sanitize_console_lines() {
        assert_eq!(sanitize(b"[  \x1b[0;32mOK\x1b[0m  ] Started \x1b]0;title\x07Foo.", 72), "[ OK ] Started Foo.");
        assert_eq!(sanitize(b"old line\r\x1b[Knew\tline\r", 72), "new line");
        assert_eq!(sanitize("caf\u{e9} \x00x".as_bytes(), 72), "caf x");
        assert_eq!(sanitize(b"\x1b(Bplain", 72), "plain");
        assert_eq!(sanitize(b"abcdef", 3), "abc");
    }

    #[test]
    fn readable_drops_hex_noise() {
        use super::readable;
        assert_eq!(readable("input_len: 0x0000000000d198a6"), None);
        assert_eq!(readable("trampoline_32bit: 0x0000000000000000"), None);
        assert_eq!(readable("[    0.000000] BIOS-e820: [mem 0x0000000000000000-0x000000000009fbff] usable"), None);
        assert_eq!(readable(""), None);
        assert_eq!(readable("[    0.000000]"), None);
        assert_eq!(readable("[    0.000000] Linux version 7.1.5 (nixbld@localhost)").as_deref(), Some("Linux version 7.1.5 (nixbld@localhost)"));
        assert_eq!(readable("Booting the kernel (entry_offset: 0x00000000029e4130).").as_deref(), Some("Booting the kernel (entry_offset: 0x00000000029e4130)."));
        assert_eq!(readable("[ OK ] Started Foo.").as_deref(), Some("[ OK ] Started Foo."));
        assert_eq!(readable("Physical KASLR using RDRAND RDTSC...").as_deref(), Some("Physical KASLR using RDRAND RDTSC..."));
        // From a real boot: the memory map, gaps included, and terminal replies on the serial line.
        let e820 = sanitize(b"[    0.000000] BIOS-e820: [mem 0x0000000000100000-0x00000000bfffefff]  System RAM", 200);
        assert_eq!(readable(&e820), None);
        let gap = sanitize(b"[    0.000000] BIOS-e820: [gap 0x00000000c0000000-0x00000000feffbfff]", 200);
        assert_eq!(readable(&gap), None);
        let replies = sanitize(b"\x1b[58;1R\x1b[58;127R\x1b[?0u[  OK  ] Finished Cleanup udev Database.", 200);
        assert_eq!(readable(&replies).as_deref(), Some("[ OK ] Finished Cleanup udev Database."));
        let osc = sanitize(b"\x1b]11;rgb:0505/0505/0505\x1b\\\x1b[?6c\x1b[8;58;127t[  OK  ] Started Foo.", 200);
        assert_eq!(readable(&osc).as_deref(), Some("[ OK ] Started Foo."));
        assert_eq!(readable(&sanitize(b"\x1b[58;1R\x1b[58;127R", 200)), None);
        let pci = sanitize(b"\x1bc\x1b[?7l\x1b[2J[    0.539306] PCI: Fatal: No config space access function found", 200);
        assert_eq!(readable(&pci), None);
        assert!(readable("PCI: Fatal: something else").is_some());
    }

    #[test]
    fn pacing_speeds_up_with_backlog() {
        use super::{step_delay_ms, STEP_FAST_AT, STEP_MAX_MS, STEP_MIN_MS};
        assert_eq!(step_delay_ms(0), STEP_MAX_MS);
        assert_eq!(step_delay_ms(1), STEP_MAX_MS);
        assert!(step_delay_ms(4) < STEP_MAX_MS && step_delay_ms(4) > STEP_MIN_MS);
        assert_eq!(step_delay_ms(STEP_FAST_AT + 1), STEP_MIN_MS);
        assert_eq!(step_delay_ms(100), STEP_MIN_MS);
    }

    #[test]
    fn blit_argb_matches_composite() {
        use super::{blit_argb, Image};
        let mut base = Image::new(6, 4);
        base.px[0] = 0xFF11_2233;
        base.px[5] = 0x8044_5566;
        let mut row = Image::new(4, 2);
        row.px = vec![0, 0xFFFF_0000, 0xFF00_FF00, 0xFF00_00FF, 0x8010_2030, 0, 0xFFAA_BBCC, 0];

        let mut expected = base.clone();
        expected.composite(&row, 3, 2);
        let got = blit_argb(&base.to_argb(), base.w, base.h, &row, 3, 2);
        assert_eq!(got, expected.to_argb());

        // Negative x clipping
        let mut expected_neg = base.clone();
        expected_neg.composite(&row, -1, 2);
        let got_neg = blit_argb(&base.to_argb(), base.w, base.h, &row, -1, 2);
        assert_eq!(got_neg, expected_neg.to_argb());
    }

    #[test]
    fn compute_lines_fills_between_top_and_bottom() {
        use super::{compute_lines, ABOVE_TITLE};
        // 1920x1200 @ 1.5x with a 36 logical px top bar (54 phys px).
        let ph: f32 = 1200.0;
        let scale: f32 = 1.5;
        let bottom_ratio: f32 = 0.01;
        let title_ratio: f32 = 172.0 / 1800.0;
        let notify_scale: f32 = 1.0;
        let title_h = ph * title_ratio;
        let line_h = ((title_h * 0.3).round() * 1.3).ceil() as usize; // 45 px

        let auto = compute_lines(ph, scale, bottom_ratio, title_ratio, notify_scale, 36, line_h, 0, 0.0);
        // Must fit cleanly between bottom_clear and top_clear with zero overlap.
        let bottom_clear = ph * bottom_ratio + title_h * (1.0 + ABOVE_TITLE);
        let top_clear = 36.0 * scale + ph * bottom_ratio + title_h.round() * (1.0 + ABOVE_TITLE);
        assert!((auto * line_h) as f32 <= ph - bottom_clear - top_clear);
        assert!(((auto + 1) * line_h) as f32 > ph - bottom_clear - top_clear);
        assert!(auto >= 17 && auto <= 20, "expected ~18-19 lines on 1200p, got {auto}");

        // Explicit cap below auto is honored; explicit count above auto is clamped to auto.
        assert_eq!(compute_lines(ph, scale, bottom_ratio, title_ratio, notify_scale, 36, line_h, 6, 0.0), 6);
        assert_eq!(compute_lines(ph, scale, bottom_ratio, title_ratio, notify_scale, 36, line_h, 80, 0.0), auto);
        // max_height caps further when tighter than the available band.
        assert_eq!(compute_lines(ph, scale, bottom_ratio, title_ratio, notify_scale, 36, line_h, 0, 0.15), 4);
    }
}
