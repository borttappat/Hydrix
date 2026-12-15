//! hydrix-launcher: a text-only launcher and dmenu for Hyprland, drawn like the
//! Hydrix wofi style (translucent panel, accent selection). It glitches and
//! fades in like the Plymouth title, taking input from the start, and on
//! Escape or a choice hands the keyboard back at once and glitches out while
//! it fades, as notifications do.
//!
//!   hydrix-launcher [style flags] dmenu [--prompt P] [--lines N] [--password]
//!   hydrix-launcher [style flags] drun | run
//!
//! The choice goes to stdout and the exit status is 0; Escape exits 1 with
//! nothing printed. dmenu prints the chosen line, or the typed text when
//! nothing matches (run as well); --password prints the typed text. drun prints
//! the entry's command, run the program name: the caller starts it (Hydrix's
//! hydrix-menu, through `hyprctl dispatch exec`), the launcher never does.
//!
//! A layer-shell surface on the overlay layer, centred on the focused monitor,
//! with the keyboard to itself. Drawn in physical pixels and shown through a
//! viewport, as hydrix-glitch, so text stays sharp at fractional scales.
//!
//! `bursts`, `launcher.strength`, `launcher.open_frames` and
//! `launcher.close_frames` in ~/.config/hydrix/glitch.conf override the flags at
//! every open (hydrix_ui::local). Bursts off: the same fades, drawn clean.

mod menu;

use std::{env, fs, io::Write, process::exit, time::Duration};

use ab_glyph::{Font, FontVec};
use hydrix_ui::{
    glitch::{self, parse_hex, Colors, Image, Rgb, Spread},
    hypr,
    local::Local,
    output,
    paint::{self, Rect, Text},
    wal::Palette,
};
use menu::Item;
use smithay_client_toolkit::{
    compositor::{CompositorHandler, CompositorState, Region},
    delegate_compositor, delegate_keyboard, delegate_layer, delegate_output, delegate_registry, delegate_seat,
    delegate_shm,
    output::{OutputHandler, OutputState},
    reexports::{
        calloop::{
            timer::{TimeoutAction, Timer},
            EventLoop, LoopHandle,
        },
        calloop_wayland_source::WaylandSource,
    },
    registry::{ProvidesRegistryState, RegistryState},
    registry_handlers,
    seat::{
        keyboard::{KeyEvent, KeyboardHandler, Keysym, Modifiers},
        Capability, SeatHandler, SeatState,
    },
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
    protocol::{wl_keyboard, wl_output, wl_seat, wl_shm, wl_surface},
    Connection, QueueHandle,
};
use wayland_protocols::wp::viewporter::client::{wp_viewport::WpViewport, wp_viewporter::WpViewporter};

const TICK_MS: u64 = 20; // 50 per second, the splash's refresh rate
const NAMESPACE: &str = "hydrix-launcher";
// The wofi style's boxes, logical px (Hydrix theming/wm/hyprland/wofi.nix).
const OUTER_PAD: f32 = 8.0; // #outer-box padding
const INPUT_PAD_Y: f32 = 4.0; // #input padding 4px 8px
const INPUT_PAD_X: f32 = 8.0;
const INPUT_GAP: f32 = 4.0; // #input margin-bottom
const INNER_PAD: f32 = 4.0; // #inner-box padding
const ENTRY_PAD_Y: f32 = 6.0; // #entry padding 6px 8px
const ENTRY_PAD_X: f32 = 8.0;
// Torn bands and blocks are sized from this many list rows, so a panel tears
// like a line of the splash title does, not like one giant letter.
const GLITCH_ROWS: f32 = 2.0;
// Vertical movement, as shares of that unit: ghosts offset up and down, and
// column bands shift into the room above and below the panel.
const GLITCH_VSPLIT: f32 = 0.08;
const GLITCH_VTEAR: f32 = 0.35;
// Opening fades in over the first half of its glitch; closing glitches back
// up while it fades out over all its frames (as notifications fade, 200 ms at
// the default 5 frames of 2 ticks).
// Closing frames are seeded apart from the opening ones, so they differ.
const CLOSE_SEED: u64 = 100;

#[derive(Clone, Copy, PartialEq)]
enum Mode {
    Dmenu,
    Drun,
    Run,
}

struct Config {
    mode: Mode,
    font: FontVec,
    font_size: f32, // logical px, CSS font-size
    width: f32,
    height: f32,
    lines: Option<usize>, // dmenu --lines: size the panel to that many rows
    radius: f32,
    shadow_blur: f32,
    shadow_alpha: f32,
    opacity: f32,
    prompt: String,
    password: bool,
    terminal: String,
    frames: usize,       // opening glitch frames
    close_frames: usize, // closing glitch frames, 0: close at once
    frame_ms: u64,       // declared ms per glitch frame at speed = 1.0
    hold_ticks: u32,     // ticks each glitch frame shows
    speed: f32,          // global glitch speed multiplier
    tick_ms: u64,        // effective tick interval in ms
    strength: f32,       // glitch strength, times the splash's curve
    bursts: bool,        // off: frames are the clean panel
    defaults: [Rgb; 3],  // background, foreground, accent without wal
}

struct Palette3 {
    bg: Rgb,
    fg: Rgb,
    accent: Rgb,
    burst: Colors,
}

/// Layout in physical px, from the logical sizes times the output scale.
struct Layout {
    scale: f32,
    w: usize, // panel image (window) size, shadow room included
    h: usize,
    panel: Rect,
    line_h: f32,
    input: Rect,
    list_y: f32,
    row_h: f32,
    rows: usize, // visible rows
}

struct App {
    cfg: Config,
    registry: RegistryState,
    outputs: OutputState,
    seat: SeatState,
    compositor: CompositorState,
    layer_shell: LayerShell,
    viewporter: WpViewporter,
    shm: Shm,
    pool: SlotPool,
    handle: LoopHandle<'static, App>,
    layer: Option<LayerSurface>,
    viewport: Option<WpViewport>,
    keyboard: Option<wl_keyboard::WlKeyboard>,
    mods: Modifiers,
    layout: Option<Layout>,
    colors: Palette3,
    base: Option<Image>, // shadow and panel fill, drawn once
    unit: usize,         // glitch unit, px
    spread: Spread,      // vertical room and movement of the glitch
    phase: Phase,
    tick: u32,
    animating: bool,        // the tick timer runs
    snapshot: Option<Image>, // the panel the running glitch is made from
    cur: Option<(usize, Image)>, // the glitch frame on screen, by number
    menu: Menu,
}

/// Opening: glitch in and fade in, input already taken. Live: frames follow
/// the input. Closing: glitch out and fade out, then print `out` and exit.
enum Phase {
    Opening,
    Live,
    Closing(Option<String>),
}

/// What is listed and typed.
struct Menu {
    items: Vec<Item>,
    query: String,
    shown: Vec<usize>, // indices into items, best match first
    sel: usize,
    top: usize, // first visible row
}

fn main() {
    let cfg = parse_args().unwrap_or_else(|e| {
        eprintln!("hydrix-launcher: {e}");
        exit(2);
    });
    let items = if cfg.password {
        Vec::new()
    } else {
        match cfg.mode {
            Mode::Dmenu => menu::stdin_items(),
            Mode::Drun => menu::desktop_items(&cfg.terminal),
            Mode::Run => menu::path_items(),
        }
    };

    let conn = Connection::connect_to_env().unwrap_or_else(|_| {
        eprintln!("hydrix-launcher: no Wayland display");
        exit(2)
    });
    let (globals, mut queue) = registry_queue_init(&conn).expect("registry");
    let qh = queue.handle();
    let mut event_loop: EventLoop<App> = EventLoop::try_new().expect("event loop");
    let shm = Shm::bind(&globals, &qh).expect("wl_shm");
    let colors = load_colors(&cfg.defaults);
    let shown = (0..items.len()).collect();
    let mut app = App {
        cfg,
        registry: RegistryState::new(&globals),
        outputs: OutputState::new(&globals, &qh),
        seat: SeatState::new(&globals, &qh),
        compositor: CompositorState::bind(&globals, &qh).expect("wl_compositor"),
        layer_shell: LayerShell::bind(&globals, &qh).expect("layer shell"),
        viewporter: globals.bind(&qh, 1..=1, ()).expect("wp_viewporter"),
        pool: SlotPool::new(1 << 22, &shm).expect("shm pool"),
        shm,
        handle: event_loop.handle(),
        layer: None,
        viewport: None,
        keyboard: None,
        mods: Modifiers::default(),
        layout: None,
        colors,
        base: None,
        unit: 1,
        spread: Spread::NONE,
        phase: Phase::Opening,
        tick: 0,
        animating: false,
        snapshot: None,
        cur: None,
        menu: Menu { items, query: String::new(), shown, sel: 0, top: 0 },
    };
    // Output names and sizes (xdg-output) arrive over the first roundtrips.
    queue.roundtrip(&mut app).expect("roundtrip");
    queue.roundtrip(&mut app).expect("roundtrip");
    app.open(&qh);
    WaylandSource::new(conn.clone(), queue).insert(event_loop.handle()).expect("wayland source");
    loop {
        event_loop.dispatch(None, &mut app).expect("dispatch");
        // A protocol error leaves the loop spinning on the dead socket: give up.
        if let Some(e) = conn.protocol_error() {
            eprintln!("hydrix-launcher: Wayland connection lost: {e}");
            std::process::exit(1);
        }
    }
}

fn load_colors(d: &[Rgb; 3]) -> Palette3 {
    let wal = Palette::load(false);
    let get = |n: &str, f: Rgb| wal.as_ref().and_then(|p| p.get(n)).unwrap_or(f);
    let (bg, fg, accent) = (get("color0", d[0]), get("color7", d[1]), get("color4", d[2]));
    // hydrix-glitch's burst colors: ghosts color4/color3, blocks color2/color4.
    let burst = Colors { text: fg, split: accent, split2: get("color3", fg), block: get("color2", accent), block2: accent };
    Palette3 { bg, fg, accent, burst }
}

impl App {
    fn open(&mut self, qh: &QueueHandle<App>) {
        let monitor = hypr::active_workspace().map(|(_, m)| m);
        let Some(out) = output::pick(&self.outputs, monitor.as_deref()) else {
            eprintln!("hydrix-launcher: no output");
            exit(2);
        };
        let layout = layout_for(&self.cfg, out.scale);
        let unit = (layout.row_h * GLITCH_ROWS) as usize;
        let spread = Spread::new(unit, GLITCH_VSPLIT, GLITCH_VTEAR);
        let pad = glitch::pad_for(layout.w);
        let (bw, bh) = (layout.w + 2 * pad, layout.h + 2 * spread.vpad);
        let logical = |px: f32| ((px / out.scale).round() as i32).max(1);

        let surface = self.compositor.create_surface(qh);
        let layer = self.layer_shell.create_layer_surface(qh, surface, Layer::Overlay, Some(NAMESPACE), Some(&out.output));
        layer.set_anchor(Anchor::empty());
        layer.set_size(logical(bw as f32) as u32, logical(bh as f32) as u32);
        layer.set_keyboard_interactivity(KeyboardInteractivity::Exclusive);
        layer.set_exclusive_zone(-1);
        // Clicks land on the panel only, not on the room torn bands need.
        if let Ok(region) = Region::new(&self.compositor) {
            let p = layout.panel;
            let top = logical(spread.vpad as f32 + p.y) - 1;
            region.add(logical(pad as f32 + p.x) - 1, top, logical(p.w), logical(p.h));
            layer.wl_surface().set_input_region(Some(region.wl_region()));
        }
        let viewport = self.viewporter.get_viewport(layer.wl_surface(), qh, ());
        viewport.set_destination(logical(bw as f32), logical(bh as f32));
        layer.commit();

        let base = draw_base(&self.cfg, &layout, &self.colors);
        self.snapshot = Some(draw_panel(&self.cfg, &layout, &self.colors, &base, &self.menu));
        self.unit = unit;
        self.spread = spread;
        self.layout = Some(layout);
        self.base = Some(base);
        self.layer = Some(layer);
        self.viewport = Some(viewport);
    }

    /// `img` on the surface, every pixel times `alpha`.
    fn present(&mut self, img: &Image, alpha: f32) {
        let Some(layer) = self.layer.as_ref() else { return };
        let (w, h) = (img.w as i32, img.h as i32);
        let Ok((buffer, canvas)) = self.pool.create_buffer(w, h, w * 4, wl_shm::Format::Argb8888) else { return };
        img.write_argb(canvas, alpha);
        let surface = layer.wl_surface();
        if buffer.attach_to(surface).is_err() {
            return;
        }
        surface.damage_buffer(0, 0, w, h);
        surface.commit();
    }

    fn redraw(&mut self) {
        if matches!(self.phase, Phase::Live) {
            let frame = glitch::padded_spread(&self.current_panel(), &self.spread);
            self.present(&frame, 1.0);
        }
    }

    fn current_panel(&self) -> Image {
        let (l, base) = (self.layout.as_ref().unwrap(), self.base.as_ref().unwrap());
        draw_panel(&self.cfg, l, &self.colors, base, &self.menu)
    }

    /// Ticks every 20 ms while opening or closing, like hydrix-glitch.
    fn animate(&mut self) {
        if self.animating {
            return;
        }
        self.animating = true;
        let _ = self.handle.insert_source(Timer::immediate(), |_, _, app| {
            if app.step() {
                TimeoutAction::ToDuration(Duration::from_millis(app.cfg.tick_ms))
            } else {
                app.animating = false;
                TimeoutAction::Drop
            }
        });
    }

    /// One tick; false once the animation is over.
    fn step(&mut self) -> bool {
        let t = self.tick;
        self.tick += 1;
        let hold = self.cfg.hold_ticks;
        let (frames, closing) = match self.phase {
            Phase::Opening => (self.cfg.frames, false),
            Phase::Closing(_) => (self.cfg.close_frames, true),
            Phase::Live => return false,
        };
        let total = frames as u32 * hold;
        if t >= total {
            if closing {
                let Phase::Closing(out) = std::mem::replace(&mut self.phase, Phase::Live) else { unreachable!() };
                self.finish(out);
            }
            self.phase = Phase::Live;
            self.snapshot = None;
            self.cur = None;
            self.redraw();
            return false;
        }
        // The pattern changes every `hold` ticks, the fade every tick.
        let i = (t / hold) as usize;
        if self.cur.as_ref().map(|(n, _)| *n) != Some(i) {
            // The workspace burst's curve, tapered towards the clean panel so the
            // last frame is nearly clean and the hand-off does not show. Closing
            // runs it backwards: it glitches harder as it fades.
            let curve = glitch::curve(frames);
            let taper = |j: usize| (frames - j) as f32 / frames as f32;
            let (k, seed) = if closing {
                (curve[frames - 1 - i] * taper(frames - 1 - i), CLOSE_SEED + i as u64)
            } else {
                (curve[i] * taper(i), i as u64)
            };
            let snap = self.snapshot.as_ref().unwrap();
            let img = if self.cfg.bursts {
                glitch::frame(snap, k * self.cfg.strength, seed, &self.colors.burst, self.unit, &self.spread)
            } else {
                glitch::padded_spread(snap, &self.spread)
            };
            self.cur = Some((i, img));
        }
        let alpha = if closing {
            1.0 - (t + 1) as f32 / total as f32
        } else {
            let fade_in = (total / 2).max(1);
            ((t + 1) as f32 / fade_in as f32).min(1.0)
        };
        let (_, img) = self.cur.take().unwrap();
        self.present(&img, alpha);
        self.cur = Some((i, img));
        true
    }

    /// Escape or a choice: hands the keyboard back at once, then glitches out.
    fn close(&mut self, out: Option<String>) {
        if matches!(self.phase, Phase::Closing(_)) {
            return;
        }
        if self.cfg.close_frames == 0 {
            self.finish(out);
        }
        if let Some(layer) = self.layer.as_ref() {
            layer.set_keyboard_interactivity(KeyboardInteractivity::None);
            layer.commit();
        }
        if let Some(k) = self.keyboard.take() {
            k.release();
        }
        self.snapshot = Some(self.current_panel());
        self.cur = None;
        self.tick = 0;
        self.phase = Phase::Closing(out);
        self.animate();
    }

    fn refilter(&mut self) {
        self.menu.shown = menu::filter(&self.menu.items, &self.menu.query);
        self.menu.sel = 0;
        self.menu.top = 0;
    }

    fn move_sel(&mut self, delta: i64) {
        if self.menu.shown.is_empty() {
            return;
        }
        let last = self.menu.shown.len() as i64 - 1;
        self.menu.sel = (self.menu.sel as i64 + delta).clamp(0, last) as usize;
        let rows = self.layout.as_ref().map_or(1, |l| l.rows.max(1));
        if self.menu.sel < self.menu.top {
            self.menu.top = self.menu.sel;
        } else if self.menu.sel >= self.menu.top + rows {
            self.menu.top = self.menu.sel + 1 - rows;
        }
    }

    fn key(&mut self, ev: KeyEvent) {
        if matches!(self.phase, Phase::Closing(_)) {
            return;
        }
        let ctrl = self.mods.ctrl;
        let rows = self.layout.as_ref().map_or(1, |l| l.rows.max(1)) as i64;
        match ev.keysym {
            Keysym::Escape => return self.close(None),
            Keysym::Return | Keysym::KP_Enter => return self.accept(),
            Keysym::BackSpace if ctrl => self.delete_word(),
            Keysym::BackSpace => {
                self.menu.query.pop();
                self.refilter();
            }
            Keysym::Up | Keysym::ISO_Left_Tab => self.move_sel(-1),
            Keysym::Down | Keysym::Tab => self.move_sel(1),
            Keysym::Page_Up => self.move_sel(-rows),
            Keysym::Page_Down => self.move_sel(rows),
            Keysym::Home if ctrl => self.move_sel(i64::MIN / 2),
            Keysym::End if ctrl => self.move_sel(i64::MAX / 2),
            k if ctrl => match k {
                Keysym::c | Keysym::g | Keysym::bracketleft => return self.close(None),
                Keysym::p | Keysym::k => self.move_sel(-1),
                Keysym::n | Keysym::j => self.move_sel(1),
                Keysym::w => self.delete_word(),
                Keysym::u => {
                    self.menu.query.clear();
                    self.refilter();
                }
                _ => return,
            },
            _ => {
                let Some(t) = ev.utf8.filter(|t| !self.mods.alt && t.chars().all(|c| !c.is_control())) else { return };
                if t.is_empty() {
                    return;
                }
                self.menu.query.push_str(&t);
                self.refilter();
            }
        }
        self.redraw();
    }

    fn delete_word(&mut self) {
        let trimmed = self.menu.query.trim_end().len();
        self.menu.query.truncate(trimmed);
        let cut = self.menu.query.rfind(char::is_whitespace).map_or(0, |i| i + 1);
        self.menu.query.truncate(cut);
        self.refilter();
    }

    fn accept(&mut self) {
        if self.cfg.password {
            // The prompt glitches out with dots, not the password.
            let q = self.menu.query.clone();
            return self.close((!q.is_empty()).then_some(q));
        }
        if let Some(&i) = self.menu.shown.get(self.menu.sel) {
            if let Some(id) = &self.menu.items[i].id {
                menu::count_use(id);
            }
            let v = self.menu.items[i].value.clone();
            return self.close(Some(v));
        }
        // Nothing matches: dmenu and run take what was typed, drun has nothing to start.
        let typed = self.menu.query.trim().to_string();
        let keep = self.cfg.mode != Mode::Drun && !typed.is_empty();
        self.close(keep.then_some(typed));
    }

    /// Unmaps, then prints the choice and exits: 0 with one, 1 without.
    fn finish(&mut self, out: Option<String>) -> ! {
        if let Some(layer) = self.layer.take() {
            drop(layer);
        }
        if let Some(k) = self.keyboard.take() {
            k.release();
        }
        let code = match out {
            Some(s) => {
                let mut o = std::io::stdout().lock();
                let _ = writeln!(o, "{s}");
                let _ = o.flush();
                0
            }
            None => 1,
        };
        exit(code)
    }
}

fn layout_for(c: &Config, scale: f32) -> Layout {
    let s = |v: f32| (v * scale).round();
    let text = Text::new(&c.font, c.font_size * scale);
    let line_h = text.line_height().ceil();
    let room = s(c.shadow_blur);
    let room_bottom = if c.shadow_blur > 0.0 { s(c.shadow_blur + 1.0) } else { 0.0 };
    let input_h = line_h + 2.0 * s(INPUT_PAD_Y);
    let row_h = line_h + 2.0 * s(ENTRY_PAD_Y);
    let w = s(c.width).max(4.0 * row_h);
    // Fixed rows: dmenu --lines, a password prompt (none), else from --height.
    let fixed = if c.password { Some(0) } else { c.lines };
    let chrome = room + s(OUTER_PAD) + input_h + s(INPUT_GAP) + s(OUTER_PAD) + room_bottom;
    let (h, rows) = match fixed {
        Some(0) => (chrome - s(INPUT_GAP), 0),
        Some(n) => (chrome + 2.0 * s(INNER_PAD) + n as f32 * row_h, n),
        None => {
            let h = s(c.height).max(chrome + 2.0 * s(INNER_PAD) + row_h);
            (h, ((h - chrome - 2.0 * s(INNER_PAD)) / row_h).floor().max(1.0) as usize)
        }
    };
    let panel = Rect { x: room, y: room, w: w - 2.0 * room, h: h - room - room_bottom };
    let input = Rect { x: panel.x + s(OUTER_PAD), y: panel.y + s(OUTER_PAD), w: panel.w - 2.0 * s(OUTER_PAD), h: input_h };
    let list_y = input.y + input_h + s(INPUT_GAP) + s(INNER_PAD);
    Layout { scale, w: w as usize, h: h as usize, panel, line_h, input, list_y, row_h, rows }
}

fn draw_base(c: &Config, l: &Layout, col: &Palette3) -> Image {
    let mut img = Image::new(l.w, l.h);
    let rad = c.radius * l.scale;
    paint::shadow(&mut img, l.panel, rad, c.shadow_blur * l.scale, l.scale.round(), c.shadow_alpha);
    paint::fill_rounded(&mut img, l.panel, rad, col.bg, c.opacity);
    img
}

/// The panel as it is now: input line, then the visible rows.
fn draw_panel(c: &Config, l: &Layout, col: &Palette3, base: &Image, m: &Menu) -> Image {
    let mut img = base.clone();
    let text = Text::new(&c.font, c.font_size * l.scale);
    let s = |v: f32| (v * l.scale).round();

    // #input: transparent, the prompt as placeholder (no underline).
    let tx = l.input.x + s(INPUT_PAD_X);
    let ty = l.input.y + s(INPUT_PAD_Y);
    let max_w = l.input.w - 2.0 * s(INPUT_PAD_X);
    let caret_x = if m.query.is_empty() {
        text.draw(&mut img, tx, ty, &c.prompt, col.fg, 0.5, max_w);
        tx
    } else if c.password {
        let dot = if c.font.glyph_id('•').0 != 0 { "•" } else { "*" };
        text.draw(&mut img, tx, ty, &dot.repeat(m.query.chars().count()), col.fg, 1.0, max_w)
    } else {
        text.draw(&mut img, tx, ty, &m.query, col.fg, 1.0, max_w)
    };
    let line = s(1.0).max(1.0);
    paint::fill_rounded(&mut img, Rect { x: caret_x, y: ty, w: line, h: l.line_h }, 0.0, col.fg, 1.0);

    // #entry rows; the selected one filled with the accent, text in the background color.
    let x0 = l.input.x + s(INNER_PAD);
    let row_w = l.input.w - 2.0 * s(INNER_PAD);
    for (r, &i) in m.shown.iter().skip(m.top).take(l.rows).enumerate() {
        let y = l.list_y + r as f32 * l.row_h;
        let selected = m.top + r == m.sel;
        if selected {
            let rect = Rect { x: x0, y, w: row_w, h: l.row_h };
            paint::fill_rounded(&mut img, rect, c.radius * l.scale, col.accent, 1.0);
        }
        let fg = if selected { col.bg } else { col.fg };
        let label = m.items[i].label.replace(['\t', '\n'], " ");
        text.draw(&mut img, x0 + s(ENTRY_PAD_X), y + s(ENTRY_PAD_Y), &label, fg, 1.0, row_w - 2.0 * s(ENTRY_PAD_X));
    }
    img
}


fn parse_args() -> Result<Config, String> {
    let args: Vec<String> = env::args().skip(1).collect();
    let path = args
        .iter()
        .position(|a| a == "--font")
        .and_then(|i| args.get(i + 1))
        .ok_or("--font is required")?;
    let bytes = fs::read(path).map_err(|e| format!("{path}: {e}"))?;
    let font = FontVec::try_from_vec(bytes).map_err(|e| format!("{path}: {e}"))?;

    let mut cfg = Config {
        mode: Mode::Dmenu,
        font,
        font_size: 13.0,
        width: 600.0,
        height: 400.0,
        lines: None,
        radius: 2.0,
        shadow_blur: 2.0,
        shadow_alpha: 0.9,
        opacity: 0.9,
        prompt: String::new(),
        password: false,
        terminal: "alacritty".into(),
        frames: 6,
        close_frames: 5,
        frame_ms: 30,
        hold_ticks: 2,
        speed: 1.0,
        tick_ms: 15,
        strength: 0.75,
        bursts: true,
        defaults: [[0.05, 0.05, 0.05], [0.85, 0.87, 0.91], [0.48, 0.64, 0.97]],
    };
    let mut mode = None;
    let mut a = args.iter().cloned();
    while let Some(flag) = a.next() {
        let mut val = || a.next().ok_or(format!("{flag} needs a value"));
        let num = |s: String| s.parse::<f32>().map_err(|e| format!("{flag}: {e}"));
        match flag.as_str() {
            "dmenu" | "--dmenu" => mode = Some(Mode::Dmenu),
            "drun" => mode = Some(Mode::Drun),
            "run" => mode = Some(Mode::Run),
            "--font" => drop(val()?),
            "--font-size" => cfg.font_size = num(val()?)?.max(1.0),
            "--width" => cfg.width = num(val()?)?,
            "--height" => cfg.height = num(val()?)?,
            "--lines" => cfg.lines = Some(num(val()?)?.max(0.0) as usize),
            "--radius" => cfg.radius = num(val()?)?.max(0.0),
            "--shadow-blur" => cfg.shadow_blur = num(val()?)?.max(0.0),
            "--shadow-alpha" => cfg.shadow_alpha = num(val()?)?.clamp(0.0, 1.0),
            "--opacity" => cfg.opacity = num(val()?)?.clamp(0.0, 1.0),
            "--prompt" | "-p" => cfg.prompt = val()?,
            "--password" => cfg.password = true,
            "--terminal" => cfg.terminal = val()?,
            "--frames" => cfg.frames = num(val()?)?.max(1.0) as usize,
            "--frame-ms" => cfg.frame_ms = num(val()?)?.clamp(10.0, 1000.0) as u64,
            "--speed" => cfg.speed = num(val()?)?.clamp(0.25, 4.0),
            "--frame-ticks" => {
                let h = num(val()?)?.max(1.0) as u32;
                cfg.hold_ticks = h;
                cfg.frame_ms = h as u64 * TICK_MS;
            }
            "--close-frames" => cfg.close_frames = num(val()?)?.max(0.0) as usize,
            "--strength" => cfg.strength = num(val()?)?.clamp(0.0, 2.0),
            "--bursts" => {
                cfg.bursts = match val()?.as_str() {
                    "on" => true,
                    "off" => false,
                    v => return Err(format!("--bursts: on or off, not {v}")),
                }
            }
            // Matching is always case-insensitive; accepted so wofi flags carry over.
            "--insensitive" | "-i" => {}
            "--colors" => {
                // background,foreground,accent without wal
                let v: Vec<_> = val()?.split(',').map(parse_hex).collect::<Option<_>>().ok_or("--colors: three #rrggbb")?;
                cfg.defaults = v.try_into().map_err(|_| "--colors: three #rrggbb")?;
            }
            _ => return Err(format!("unknown argument {flag}")),
        }
    }
    cfg.mode = mode.ok_or("no mode: dmenu, drun or run")?;
    let local = Local::load();
    cfg.bursts = local.flag_or("bursts", cfg.bursts);
    cfg.speed = local.num_or("speed", cfg.speed, 0.25, 4.0);
    let eff_frame = (cfg.frame_ms as f32 / cfg.speed).round().max(10.0);
    cfg.tick_ms = (eff_frame / cfg.hold_ticks.max(1) as f32).round().max(5.0) as u64;
    cfg.strength = local.num_or("launcher.strength", cfg.strength, 0.0, 2.0);
    cfg.frames = local.num_or("launcher.open_frames", cfg.frames as f32, 1.0, 30.0) as usize;
    cfg.close_frames = local.num_or("launcher.close_frames", cfg.close_frames as f32, 0.0, 30.0) as usize;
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
    fn new_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {}
    fn update_output(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {}
    fn output_destroyed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_output::WlOutput) {}
}

impl LayerShellHandler for App {
    fn closed(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &LayerSurface) {
        self.finish(None);
    }
    fn configure(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &LayerSurface, _: LayerSurfaceConfigure, _: u32) {
        if matches!(self.phase, Phase::Opening) && self.tick == 0 {
            self.animate();
        }
    }
}

impl SeatHandler for App {
    fn seat_state(&mut self) -> &mut SeatState {
        &mut self.seat
    }
    fn new_seat(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_seat::WlSeat) {}
    fn new_capability(&mut self, _: &Connection, qh: &QueueHandle<Self>, seat: wl_seat::WlSeat, cap: Capability) {
        if cap == Capability::Keyboard && self.keyboard.is_none() {
            let repeat = Box::new(|app: &mut App, _: &wl_keyboard::WlKeyboard, ev: KeyEvent| app.key(ev));
            self.keyboard = self.seat.get_keyboard_with_repeat(qh, &seat, None, self.handle.clone(), repeat).ok();
        }
    }
    fn remove_capability(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_seat::WlSeat, _: Capability) {}
    fn remove_seat(&mut self, _: &Connection, _: &QueueHandle<Self>, _: wl_seat::WlSeat) {}
}

impl KeyboardHandler for App {
    #[allow(clippy::too_many_arguments)]
    fn enter(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_keyboard::WlKeyboard, _: &wl_surface::WlSurface, _: u32, _: &[u32], _: &[Keysym]) {}
    fn leave(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_keyboard::WlKeyboard, _: &wl_surface::WlSurface, _: u32) {}
    fn press_key(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_keyboard::WlKeyboard, _: u32, ev: KeyEvent) {
        self.key(ev);
    }
    fn release_key(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_keyboard::WlKeyboard, _: u32, _: KeyEvent) {}
    fn update_modifiers(&mut self, _: &Connection, _: &QueueHandle<Self>, _: &wl_keyboard::WlKeyboard, _: u32, mods: Modifiers, _: u32) {
        self.mods = mods;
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
    registry_handlers![OutputState, SeatState];
}

delegate_compositor!(App);
delegate_output!(App);
delegate_shm!(App);
delegate_seat!(App);
delegate_keyboard!(App);
delegate_layer!(App);
delegate_registry!(App);
delegate_noop!(App: WpViewporter);
delegate_noop!(App: WpViewport);
