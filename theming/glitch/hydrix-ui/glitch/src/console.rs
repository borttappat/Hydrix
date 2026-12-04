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
    hypr::active_workspace,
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

use crate::{control_socket, paint, valid_vm, App, Overlay, TICK_MS};

const NAMESPACE: &str = "hydrix-glitch-console";
const IDLE_MS: u64 = 40_000; // a stream this quiet ends (the tunnel wait is up to 30 s)
const MAX_RATE: usize = 25; // lines per second, more are dropped
const MAX_BYTES: usize = 512; // the CLI's cut; the daemon cuts to `chars`
const LINE_GAP: f32 = 0.3; // between lines, as a share of the text height
const ABOVE_TITLE: f32 = 0.15; // gap to the title, as a share of its height
const DIM_OLDEST: f32 = 0.4; // the oldest line's opacity, the newest is 1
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
    /// `console.max_width`.
    pub fn with_local(self, l: &Local) -> Settings {
        Settings {
            lines: l.num_or("console.lines", self.lines as f32, 1.0, 20.0) as usize,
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

#[derive(Default)]
pub struct Console {
    vm: Option<String>,
    lines: VecDeque<String>,
    colors: Option<Colors>,
    layout: Option<Layout>,
    content: Option<Image>, // the lines, clean and unpadded: the glitch-out's source
    overlay: Option<Overlay>,
    timer: Option<RegistrationToken>,
    idle: Option<RegistrationToken>,
    end: Option<RegistrationToken>,
    recent: VecDeque<Instant>,
    count: u64,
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
/// cut off, and None for an empty line or one that is mostly hex (the kernel
/// decompressor's `input_len: 0x...`, the memory map's `[mem 0x...-0x...]`).
pub fn readable(line: &str) -> Option<String> {
    let line = match line.strip_prefix('[').and_then(|r| r.split_once(']')) {
        Some((stamp, rest)) if !stamp.trim().is_empty() && stamp.trim().bytes().all(|b| b.is_ascii_digit() || b == b'.') => rest.trim_start(),
        _ => line,
    };
    let total = line.bytes().filter(|b| !b.is_ascii_whitespace()).count();
    if total == 0 {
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
        let now = Instant::now();
        let recent = &mut self.console.recent;
        while recent.front().is_some_and(|t| now.duration_since(*t) >= Duration::from_secs(1)) {
            recent.pop_front();
        }
        if recent.len() >= MAX_RATE {
            return;
        }
        recent.push_back(now);

        if self.console.vm.as_deref() != Some(vm.as_str()) || self.console.overlay.is_none() {
            self.console_open(vm);
        }
        let Some(lines) = self.console.layout.as_ref().map(|l| l.lines) else { return };
        let c = &mut self.console;
        if let Some(t) = c.end.take() {
            self.handle.remove(t);
        }
        c.lines.push_back(line.to_uppercase());
        while c.lines.len() > lines {
            c.lines.pop_front();
        }
        c.count += 1;
        self.console_render();
        self.console_idle();
    }

    /// The stream ended: the block stays clean for the indicator's show time,
    /// then glitches out.
    pub fn console_end(&mut self, vm: String) {
        if self.console.vm.as_deref() != Some(vm.as_str()) || self.console.overlay.is_none() {
            return;
        }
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

    /// A new block for `vm` on the focused monitor, sized for its lines.
    fn console_open(&mut self, vm: String) {
        self.console_close();
        let set = self.console_settings();
        let monitor = active_workspace().map(|(_, m)| m);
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
        let mut lines = set.lines.max(1);
        if set.max_height > 0.0 {
            lines = lines.min(((ph * set.max_height) / line_h as f32).floor().max(1.0) as usize);
        }
        let layout = Layout { height, inner, pad, line_h, lines };
        let (w, h) = ((inner + 2 * pad) as u32, (line_h * layout.lines) as u32);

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

        let fade_ticks = ((self.live.fade_ms / TICK_MS) as u32).max(1);
        let blank = vec![0; (w * h * 4) as usize];
        let c = &mut self.console;
        c.vm = Some(vm);
        c.lines.clear();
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
            timer: None,
        });
    }

    /// The lines into the overlay's frames: the newest glitching in at the
    /// bottom, the rest clean and dimmer the older they are.
    fn console_render(&mut self) {
        self.refresh_local();
        let bursts = self.live.bursts;
        let App { console: c, cfg, .. } = self;
        let (Some(l), Some(colors), Some(o)) = (c.layout.as_ref(), c.colors.as_ref(), c.overlay.as_mut()) else { return };
        let n = c.lines.len();
        let rows: Vec<Image> = c
            .lines
            .iter()
            .enumerate()
            .map(|(i, text)| {
                let mut row = fit(cfg, text, l.height, l.inner, colors);
                let alpha = if n <= 1 { 1.0 } else { DIM_OLDEST + (1.0 - DIM_OLDEST) * i as f32 / (n - 1) as f32 };
                if alpha < 1.0 {
                    let f = glitch::factor(alpha);
                    row.px.iter_mut().for_each(|p| *p = glitch::scale(*p, f));
                }
                row
            })
            .collect();
        let y_of = |i: usize| ((l.lines - n + i) * l.line_h) as i64;

        let (w, h) = (o.w as usize, o.h as usize);
        let mut content = Image::new(l.inner, h);
        let mut older = Image::new(w, h);
        for (i, row) in rows.iter().enumerate() {
            content.composite(row, l.inner.saturating_sub(row.w) as i64, y_of(i));
            if i + 1 < n {
                older.composite(row, (l.pad + l.inner) as i64 - row.w as i64, y_of(i));
            }
        }
        let mut clean = older.clone();
        let newest = &rows[n - 1];
        let x = (l.pad + l.inner) as i64 - newest.w as i64;
        clean.composite(newest, x, y_of(n - 1));
        o.burst = if bursts {
            glitch::curve(cfg.frames)
                .into_iter()
                .enumerate()
                .map(|(i, k)| {
                    let f = glitch::frame(newest, k, c.count * 7 + i as u64, colors, newest.h, &Spread::NONE);
                    let mut frame = older.clone();
                    frame.composite(&f, x - Spread::NONE.pad(newest.w) as i64, y_of(n - 1));
                    frame.to_argb()
                })
                .collect()
        } else {
            vec![clean.to_argb(); cfg.frames]
        };
        o.clean = clean.to_argb();
        o.tick = 0;
        c.content = Some(content);
        if o.configured {
            self.console_animate();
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
                let App { console, cfg, pool, .. } = app;
                let burst_ticks = cfg.frames as u32 * cfg.hold_ticks;
                match console.overlay.as_mut() {
                    Some(o) if o.tick <= burst_ticks => {
                        paint(o, cfg, pool);
                        TimeoutAction::ToDuration(Duration::from_millis(TICK_MS))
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
        let c = &mut self.console;
        for t in [c.timer.take(), c.idle.take(), c.end.take()].into_iter().flatten() {
            self.handle.remove(t);
        }
        let Some(mut o) = c.overlay.take() else { return };
        c.vm = None;
        c.lines.clear();
        if let (Some(content), Some(colors), Some(l)) = (c.content.take(), c.colors.as_ref(), c.layout.as_ref()) {
            if self.live.bursts {
                o.burst = glitch::curve(self.cfg.frames)
                    .into_iter()
                    .enumerate()
                    .map(|(i, k)| glitch::frame(&content, k, i as u64, colors, l.line_h, &Spread::NONE).to_argb())
                    .collect();
            }
        }
        o.show_ticks = 0;
        self.leave(o);
    }

    pub fn console_configured(&mut self, layer: &LayerSurface) -> bool {
        let Some(o) = self.console.overlay.as_mut().filter(|o| o.layer == *layer) else { return false };
        if !o.configured {
            o.configured = true;
            self.console_animate();
        }
        true
    }

    pub fn console_closed(&mut self, layer: &LayerSurface) -> bool {
        if !self.console.overlay.as_ref().is_some_and(|o| o.layer == *layer) {
            return false;
        }
        let c = &mut self.console;
        for t in [c.timer.take(), c.idle.take(), c.end.take()].into_iter().flatten() {
            self.handle.remove(t);
        }
        if let Some(o) = c.overlay.take() {
            o.viewport.destroy();
        }
        c.vm = None;
        c.lines.clear();
        true
    }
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
    }
}
