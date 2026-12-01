//! Windows glitch like the launcher: when one opens (--windows-open), when it
//! takes focus (--windows-focus) and when it fills the space a closed window
//! leaves (--windows-fill).
//!
//! Opening glitches the window's border by default (--windows-open-style
//! border): its ring, drawn from the window's own border size, rounding and
//! gradient (hyprctl getprop), bursts over the real one, and only what the
//! glitch moves or adds is drawn, so the window, its border and what shows
//! through it stay as they are, and the window opens with the session's own
//! animation. No capture is needed.
//!
//! Focus, and opening with --windows-open-style window, glitch the whole
//! window. Hyprland's toplevel export captures the window
//! (without its border, rounding, opacity or the blur behind it), and a layer
//! surface over it plays the launcher's burst of that capture, with the empty
//! input region the indicator has, so clicks reach the window at once. To look
//! like the window, the capture gets its corners rounded as Hyprland rounds
//! them and is drawn at the window's opacity; for a whole window Hyprland blurs
//! behind the surface (a layerrule where the session's config is).
//!
//! A whole window opening: the overlay fades in over the first half of the burst while the
//! window itself stays nearly transparent under it (Hyprland's fadeIn curve,
//! set where the session's animations are), then hands over. Focus plays a
//! shorter burst over the visible window and draws only the pixels the glitch
//! changes (no scanlines), so a translucent window's background stays as it is.
//! Only a change of the focused window counts: Hyprland repeats
//! `activewindowv2` on every title change. A focus change that a workspace
//! switch brings is left out: the windows are still sliding, and the
//! indicator plays. So is focus moving to a window on another workspace
//! (another monitor's).
//!
//! Filling: at `closewindow` the tiled windows on that workspace are compared
//! with where they were (a layout kept from the last open, focus change or
//! move); those that grew or moved get the border burst once Hyprland's move
//! animation is over, so the ring lands on the settled window. That animation
//! is set to --window-move-ms here (`hyprctl keyword`, again after every config
//! reload), so the space is taken back quickly. A focus change a close brings
//! is left to the fill.
//!
//! Bursts adapt to the window's size. A small window glitches at its own scale,
//! as the launcher does; a large one keeps the launcher's grain (torn bands and
//! blocks at most --window-unit logical px), tears sideways only as far as a
//! launcher-wide panel would, and gets blocks per area like the launcher
//! (times --window-density). --window-spread scales all movement.
//!
//! Strengths, the focus frames, spread, unit, density and the move time can be changed at runtime in
//! ~/.config/hydrix/glitch.conf (`windows.*`, hydrix_ui::local), read again
//! whenever it changes. With `bursts` off the border and focus bursts, which
//! draw only the glitch, show nothing; the whole-window opening plays its fade
//! with the clean capture.
//!
//! A capture Hyprland never answers (the window closed, a permission prompt) is
//! dropped after CAPTURE_TIMEOUT_MS.

use std::{
    collections::HashMap,
    time::{Duration, Instant},
};

use hydrix_ui::{
    glitch::{self, Image, Spread},
    hypr,
    local::Local,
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
    shm::slot::Buffer,
};
use wayland_client::{protocol::wl_shm, Connection, Dispatch, Proxy, QueueHandle, WEnum};
use wayland_protocols::wp::viewporter::client::wp_viewport::WpViewport;

use crate::{App, TICK_MS};

pub mod export {
    #![allow(dead_code, non_camel_case_types, unused_unsafe, unused_variables)]
    #![allow(non_upper_case_globals, non_snake_case, unused_imports, missing_docs, clippy::all)]
    use wayland_client;
    use wayland_client::protocol::*;
    use wayland_protocols_wlr::foreign_toplevel::v1::client::*;

    pub mod __interfaces {
        use wayland_client::protocol::__interfaces::*;
        use wayland_protocols_wlr::foreign_toplevel::v1::client::__interfaces::*;
        wayland_scanner::generate_interfaces!("protocols/hyprland-toplevel-export-v1.xml");
    }
    use self::__interfaces::*;

    wayland_scanner::generate_client_code!("protocols/hyprland-toplevel-export-v1.xml");
}

use export::{
    hyprland_toplevel_export_frame_v1::{self as frame_v1, HyprlandToplevelExportFrameV1},
    hyprland_toplevel_export_manager_v1::HyprlandToplevelExportManagerV1,
};

// Bursts drawn only where they change something (focus, the border) and whole
// windows (opening with --windows-open-style window) are told apart, since only
// a whole window wants Hyprland's blur behind it.
const NAMESPACE: &str = "hydrix-glitch-window";
const NAMESPACE_WHOLE: &str = "hydrix-glitch-window-whole";
const MAX_WINDOWS: usize = 4; // bursts at once; further windows open plainly
const MIN_SIZE: i64 = 32; // logical px; smaller windows are skipped
const CAPTURE_TIMEOUT_MS: u64 = 300;
const FOCUS_DEBOUNCE_MS: u64 = 60; // a run of focus changes plays once, for the last
const SWITCH_QUIET_MS: u64 = 450; // focus changes this soon after a workspace switch are left out
// The glitch unit (torn band and block size) as a share of the window's height,
// at most Settings::unit, and the launcher's vertical movement in it.
const UNIT_SHARE: f32 = 0.08;
// The launcher's panel in its own units (two list rows): a window tears sideways
// at most as far as a panel this wide would, and gets blocks per area as the
// panel does.
const PANEL_W_UNITS: f32 = 13.0;
const PANEL_AREA_UNITS: f32 = 90.0;
const MAX_DENSITY: f32 = 16.0;
const VSPLIT: f32 = 0.08;
const VTEAR: f32 = 0.35;

#[derive(Clone, Copy, PartialEq)]
pub enum Kind {
    Open,
    Focus,
    Fill,
}

#[derive(Clone, Copy)]
pub struct Settings {
    pub open: bool,
    pub open_border: bool, // opening glitches the border, not the whole window
    pub focus: bool,
    pub fill: bool,
    pub strength: f32,
    pub focus_strength: f32,
    pub focus_frames: usize,
    pub fill_strength: f32,
    pub reach: f32,   // how far bursts spread, as a share of the launcher's (sized from the width)
    pub unit: f32,    // largest glitch grain (band and block size), logical px
    pub density: f32, // corrupted blocks, times the launcher's per area
    pub move_ms: u32, // Hyprland's windowsMove animation; 0: left as configured
}

impl Settings {
    /// These, with the local file's overrides; what is switched on stays as declared.
    pub fn with_local(&self, l: &Local) -> Settings {
        Settings {
            strength: l.num_or("windows.strength", self.strength, 0.0, 1.0),
            focus_strength: l.num_or("windows.focus_strength", self.focus_strength, 0.0, 1.0),
            focus_frames: l.num_or("windows.focus_frames", self.focus_frames as f32, 1.0, 30.0) as usize,
            fill_strength: l.num_or("windows.fill_strength", self.fill_strength, 0.0, 1.0),
            reach: l.num_or("windows.spread", self.reach, 0.05, 1.0),
            unit: l.num_or("windows.unit", self.unit, 8.0, 400.0),
            density: l.num_or("windows.density", self.density, 0.0, 8.0),
            move_ms: l.num_or("windows.move_ms", self.move_ms as f32, 0.0, 2000.0) as u32,
            ..*self
        }
    }
}

/// A window's place in the layout: workspace, floating, logical x, y, w, h.
#[derive(Clone, Copy, PartialEq)]
struct Slot {
    ws: i64,
    floating: bool,
    rect: [i64; 4],
}

/// Where every mapped window sits (its goal, when it is moving).
fn layout() -> Option<HashMap<u64, Slot>> {
    let clients = hypr::request("j/clients")?;
    let slots = clients
        .as_array()?
        .iter()
        .filter_map(|c| {
            let addr = c["address"].as_str().and_then(parse_addr)?;
            let n = |v: &serde_json::Value| v.as_i64();
            let rect = [n(&c["at"][0])?, n(&c["at"][1])?, n(&c["size"][0])?, n(&c["size"][1])?];
            Some((addr, Slot { ws: c["workspace"]["id"].as_i64()?, floating: c["floating"].as_bool().unwrap_or(false), rect }))
        })
        .collect();
    Some(slots)
}

/// Tiled windows on `workspaces` that sit elsewhere in `after` than in `before`.
fn moved(before: &HashMap<u64, Slot>, after: &HashMap<u64, Slot>, workspaces: &[i64]) -> Vec<u64> {
    let mut v: Vec<u64> = after
        .iter()
        .filter(|(a, s)| !s.floating && workspaces.contains(&s.ws) && before.get(a).is_some_and(|b| b.rect != s.rect))
        .map(|(a, _)| *a)
        .collect();
    v.sort_unstable();
    v
}

/// A fill waiting for the move animation: the layout before the first close
/// and the workspaces closes left space on.
pub struct Fill {
    before: HashMap<u64, Slot>,
    workspaces: Vec<i64>,
    timer: RegistrationToken,
}

/// Where a window is, in its monitor's physical pixels, and which monitor.
struct Place {
    monitor: String,
    scale: f32,
    opacity: f32,  // the window's, rules included
    rounding: f32, // corner radius, physical px
    rounding_power: f32,
    border: i64, // border width, physical px
    gradient: Vec<u32>, // the active border's colors, 0xAARRGGBB
    angle: f32,         // and its angle, radians
    w: i64,             // the window's size, physical
    h: i64,
    mon_w: i64, // physical
    mon_h: i64,
    x: i64, // the window's origin on the monitor, physical
    y: i64,
}

enum Stage {
    Pending,
    Capturing {
        frame: HyprlandToplevelExportFrameV1,
        buffer: Option<(Buffer, wl_shm::Format, i32, i32, i32)>, // buffer, format, w, h, stride
        y_invert: bool,
    },
    Playing {
        layer: LayerSurface,
        viewport: WpViewport,
        frames: Vec<Vec<u8>>, // each frame as the surface's Argb8888 buffer, at the window's opacity
        fade_in: bool,        // over the first half, as the whole window opening
        shown: Option<(usize, u32)>, // the frame and fade on screen
        tick: u32,
        timer: Option<RegistrationToken>,
        configured: bool,
        size: (i32, i32), // the surface's buffer, physical
    },
}

pub struct Win {
    addr: u64,
    kind: Kind,
    vm: Option<String>,
    place: Place,
    stage: Stage,
}

pub struct Windows {
    pub manager: Option<HyprlandToplevelExportManagerV1>,
    pub list: Vec<Win>,
    pub focus_debounce: Option<RegistrationToken>,
    pub last_switch: Option<Instant>,
    pub last_focus: Option<u64>,
    pub set: Settings, // the declared settings with the local file's overrides
    layout: HashMap<u64, Slot>,
    fill: Option<Fill>,
}

impl Windows {
    pub fn new(declared: Settings, local: &Local) -> Windows {
        Windows {
            manager: None,
            list: Vec::new(),
            focus_debounce: None,
            last_switch: None,
            last_focus: None,
            set: declared.with_local(local),
            layout: HashMap::new(),
            fill: None,
        }
    }
}

/// "0x55d0c8a1b2c0" from socket2 or hyprctl.
pub fn parse_addr(s: &str) -> Option<u64> {
    u64::from_str_radix(s.trim().trim_start_matches("0x"), 16).ok().filter(|a| *a != 0)
}

/// The window and its monitor from hyprctl, if it shows on a visible workspace
/// and is large enough; with the VM from its title's "[key] " prefix.
fn locate(addr: u64) -> Option<(Place, Option<String>)> {
    let clients = hypr::request("j/clients")?;
    let w = clients.as_array()?.iter().find(|c| c["address"].as_str().and_then(parse_addr) == Some(addr))?;
    if w["hidden"].as_bool() == Some(true) || w["mapped"].as_bool() == Some(false) {
        return None;
    }
    let (x, y) = (w["at"][0].as_i64()?, w["at"][1].as_i64()?);
    let (ww, wh) = (w["size"][0].as_i64()?, w["size"][1].as_i64()?);
    if ww < MIN_SIZE || wh < MIN_SIZE {
        return None;
    }
    let ws = w["workspace"]["id"].as_i64()?;
    let monitors = hypr::request("j/monitors")?;
    let m = monitors.as_array()?.iter().find(|m| m["id"].as_i64() == w["monitor"].as_i64())?;
    if m["activeWorkspace"]["id"].as_i64() != Some(ws) && m["specialWorkspace"]["id"].as_i64() != Some(ws) {
        return None;
    }
    let scale = m["scale"].as_f64()? as f32;
    let (mx, my) = (m["x"].as_i64()?, m["y"].as_i64()?);
    let phys = |v: i64| (v as f32 * scale).round() as i64;
    // Width and height are the mode's, before the transform.
    let (mut mon_w, mut mon_h) = (m["width"].as_i64()?, m["height"].as_i64()?);
    if m["transform"].as_i64().unwrap_or(0) % 2 == 1 {
        std::mem::swap(&mut mon_w, &mut mon_h);
    }
    let vm = w["title"]
        .as_str()
        .and_then(|t| t.strip_prefix('['))
        .and_then(|t| t.split_once("] "))
        .map(|(k, _)| k.to_string());
    // A rule's opacity replaces the default only when it overrides it.
    let prop = |name: &str| hypr::request(&format!("j/getprop address:0x{addr:x} {name}")).map(|v| v[name].clone());
    let option = |name: &str| hypr::request(&format!("j/getoption {name}"));
    let rule = prop("opacity").and_then(|v| v.as_f64()).unwrap_or(1.0);
    let opacity = if prop("opacity_override").and_then(|v| v.as_bool()).unwrap_or(false) {
        rule
    } else {
        rule * option("decoration:active_opacity").and_then(|v| v["float"].as_f64()).unwrap_or(1.0)
    };
    // Rule or config value each; Hyprland scales the radius by power / 2 so a
    // squarer corner reads as round as a circular one.
    let num = |name: &str| prop(name).and_then(|v| v.as_f64());
    let rounding_power = num("rounding_power").unwrap_or(2.0).clamp(1.0, 10.0) as f32;
    let rounding = num("rounding").unwrap_or(0.0) as f32 * rounding_power / 2.0 * scale;
    let fullscreen = w["fullscreen"].as_i64().unwrap_or(0) != 0;
    let border = if fullscreen { 0 } else { phys(num("border_size").unwrap_or(0.0) as i64) };
    let (gradient, angle) = prop("active_border_color").and_then(|v| v.as_str().map(parse_gradient)).unwrap_or_default();
    let place = Place {
        monitor: m["name"].as_str()?.to_string(),
        scale,
        opacity: opacity.clamp(0.0, 1.0) as f32,
        rounding,
        rounding_power,
        border,
        gradient,
        angle,
        w: phys(ww),
        h: phys(wh),
        mon_w,
        mon_h,
        x: phys(x - mx),
        y: phys(y - my),
    };
    Some((place, vm))
}

/// "ff7aa2f7 ff1a1b26 45deg" (getprop active_border_color): the colors and the angle.
fn parse_gradient(s: &str) -> (Vec<u32>, f32) {
    let mut colors = Vec::new();
    let mut angle = 0.0;
    for tok in s.split_whitespace() {
        if let Some(deg) = tok.strip_suffix("deg") {
            angle = deg.parse::<f32>().unwrap_or(0.0).to_radians();
        } else if let Ok(c) = u32::from_str_radix(tok, 16) {
            colors.push(if tok.len() <= 6 { c | 0xFF00_0000 } else { c });
        }
    }
    (colors, angle)
}

/// How much of the pixel centred at (x, y) lies inside a w x h box at (x0, y0)
/// with superellipse corners of `r` and `power`, anti-aliased over a pixel.
fn coverage(x: f32, y: f32, (x0, y0, w, h): (f32, f32, f32, f32), r: f32, power: f32) -> f32 {
    let edge = (x - x0).min(x0 + w - x).min(y - y0).min(y0 + h - y);
    let mut cov = (edge + 0.5).clamp(0.0, 1.0);
    let r = r.min(w / 2.0).min(h / 2.0);
    if r >= 1.0 && cov > 0.0 {
        let dx = ((x0 + r - x).max(x - (x0 + w - r))).max(0.0) / r;
        let dy = ((y0 + r - y).max(y - (y0 + h - r))).max(0.0) / r;
        if dx > 0.0 && dy > 0.0 {
            let d = (dx.powf(power) + dy.powf(power)).powf(1.0 / power);
            cov = cov.min(((1.0 - d) * r + 0.5).clamp(0.0, 1.0));
        }
    }
    cov
}

/// The window's border as Hyprland draws it (CHyprBorderDecoration): `border`
/// px outside the window, its inner corners the window's, its outer ones
/// rounding + border, filled with the gradient along `angle`.
fn ring(p: &Place) -> Image {
    let b = p.border as f32;
    let (w, h) = (p.w as f32 + 2.0 * b, p.h as f32 + 2.0 * b);
    let mut img = Image::new(w as usize, h as usize);
    let power = p.rounding_power;
    let correction = b * (std::f32::consts::SQRT_2 - 1.0) * (2.0 - power).max(0.0);
    let outer_r = p.rounding + b - correction;
    let (outer, inner) = ((0.0, 0.0, w, h), (b, b, p.w as f32, p.h as f32));
    let stops: Vec<[f32; 4]> = p
        .gradient
        .iter()
        .map(|c| [(c >> 24) as f32, ((c >> 16) & 0xFF) as f32, ((c >> 8) & 0xFF) as f32, (c & 0xFF) as f32].map(|v| v / 255.0))
        .collect();
    let (ca, sa) = (p.angle.cos(), p.angle.sin());
    for y in 0..img.h {
        for x in 0..img.w {
            let (fx, fy) = (x as f32 + 0.5, y as f32 + 0.5);
            // Only the band near the edges can be border.
            if fx > 2.0 * b + p.rounding + 1.0 && fx < w - 2.0 * b - p.rounding - 1.0 && fy > 2.0 * b + p.rounding + 1.0 && fy < h - 2.0 * b - p.rounding - 1.0 {
                continue;
            }
            let a = coverage(fx, fy, outer, outer_r, power) * (1.0 - coverage(fx, fy, inner, p.rounding, power));
            if a <= 0.0 || stops.is_empty() {
                continue;
            }
            // Position along the angle, 0 at one corner, 1 at the opposite one.
            let t = (((fx / w - 0.5) * ca + (fy / h - 0.5) * sa) / (ca.abs() + sa.abs()).max(1e-3) + 0.5).clamp(0.0, 1.0);
            let pos = t * (stops.len() - 1) as f32;
            let j = (pos.floor() as usize).min(stops.len().saturating_sub(2));
            let f = if stops.len() > 1 { pos - j as f32 } else { 0.0 };
            let (c0, c1) = (stops[j], stops[(j + 1).min(stops.len() - 1)]);
            let mix = |k: usize| c0[k] * (1.0 - f) + c1[k] * f;
            img.px[y * img.w + x] = glitch::premul([mix(1), mix(2), mix(3)], a * mix(0));
        }
    }
    img
}

/// Clears what lies outside Hyprland's rounded corners: a superellipse of
/// `power` (2: a circle) and `radius` px in each corner, anti-aliased over a
/// pixel.
fn round_corners(img: &mut Image, radius: f32, power: f32) {
    let r = radius.min(img.w as f32 / 2.0).min(img.h as f32 / 2.0);
    if r < 1.0 {
        return;
    }
    let n = r.ceil() as usize;
    let power = power.max(1.0);
    for cy in 0..n {
        for cx in 0..n {
            // Distance past the curve from the corner's centre, at pixel centres.
            let (dx, dy) = ((r - cx as f32 - 0.5) / r, (r - cy as f32 - 0.5) / r);
            if dx <= 0.0 || dy <= 0.0 {
                continue;
            }
            let d = (dx.powf(power) + dy.powf(power)).powf(1.0 / power);
            let keep = ((1.0 - d) * r + 0.5).clamp(0.0, 1.0);
            if keep >= 1.0 {
                continue;
            }
            let f = glitch::factor(keep);
            for (x, y) in [(cx, cy), (img.w - 1 - cx, cy), (cx, img.h - 1 - cy), (img.w - 1 - cx, img.h - 1 - cy)] {
                let p = &mut img.px[y * img.w + x];
                *p = glitch::scale(*p, f);
            }
        }
    }
}

impl App {
    /// Hyprland's window move animation at the fill's pace: at start, after
    /// every config reload (which resets it) and when the local file changes it.
    pub fn windows_animation(&mut self) {
        let ms = self.windows.set.move_ms;
        if self.cfg.windows.fill && ms > 0 {
            let _ = hypr::command(&format!("keyword animation windowsMove,1,{},default", ms as f32 / 100.0));
        }
    }

    /// Where windows sit now, for the next close (and focus change) to compare with.
    pub fn windows_layout(&mut self) {
        if self.cfg.windows.fill || self.cfg.windows.focus {
            if let Some(l) = layout() {
                self.windows.layout = l;
            }
        }
    }

    /// socket2 `openwindow`.
    pub fn window_opened(&mut self, addr: u64) {
        self.refresh_local();
        if self.cfg.windows.open {
            self.glitch_window(addr, Kind::Open);
        }
        self.windows_layout();
    }

    /// socket2 `closewindow`: the windows filling its space glitch once they
    /// have moved there.
    pub fn window_gone(&mut self, addr: u64) {
        if !self.cfg.windows.fill {
            return;
        }
        self.refresh_local();
        let Some(ws) = self.windows.layout.get(&addr).filter(|s| !s.floating).map(|s| s.ws) else { return };
        if self.windows.set.fill_strength <= 0.0 {
            return;
        }
        let before = match self.windows.fill.take() {
            Some(f) => {
                self.handle.remove(f.timer);
                let mut workspaces = f.workspaces;
                workspaces.push(ws);
                (f.before, workspaces)
            }
            None => (self.windows.layout.clone(), vec![ws]),
        };
        let delay = (self.windows.set.move_ms as u64).max(FOCUS_DEBOUNCE_MS);
        let Ok(timer) = self.handle.insert_source(Timer::from_duration(Duration::from_millis(delay)), |_, _, app| {
            app.windows_filled();
            TimeoutAction::Drop
        }) else {
            return;
        };
        self.windows.fill = Some(Fill { before: before.0, workspaces: before.1, timer });
    }

    fn windows_filled(&mut self) {
        let Some(fill) = self.windows.fill.take() else { return };
        let Some(after) = layout() else { return };
        for addr in moved(&fill.before, &after, &fill.workspaces) {
            self.glitch_window(addr, Kind::Fill);
        }
        self.windows.layout = after;
    }

    /// socket2 `activewindowv2`: debounced, then the window focused by then.
    pub fn window_focused(&mut self, addr: u64) {
        let prev = self.windows.last_focus.replace(addr);
        if prev == Some(addr) {
            return;
        }
        let ws = |app: &App, a: Option<u64>| a.and_then(|a| app.windows.layout.get(&a)).map(|s| s.ws);
        let from = ws(self, prev);
        self.windows_layout();
        // Focus moving to another workspace's window (another monitor) is a
        // workspace change, not a window's.
        if !self.cfg.windows.focus || from.is_some_and(|f| Some(f) != ws(self, Some(addr))) {
            if let Some(t) = self.windows.focus_debounce.take() {
                self.handle.remove(t);
            }
            return;
        }
        self.refresh_local();
        if let Some(t) = self.windows.focus_debounce.take() {
            self.handle.remove(t);
        }
        let switched = self.windows.last_switch.is_some_and(|t| t.elapsed() < Duration::from_millis(SWITCH_QUIET_MS));
        if switched {
            return;
        }
        let timer = Timer::from_duration(Duration::from_millis(FOCUS_DEBOUNCE_MS));
        self.windows.focus_debounce = self
            .handle
            .insert_source(timer, move |_, _, app| {
                app.windows.focus_debounce = None;
                let switched = app.windows.last_switch.is_some_and(|t| t.elapsed() < Duration::from_millis(SWITCH_QUIET_MS));
                // Opening plays already: a new window takes focus as it maps;
                // a close moves focus to a window the fill glitches.
                let opening = app.windows.list.iter().any(|w| w.addr == addr && w.kind == Kind::Open);
                if !switched && !opening && app.windows.fill.is_none() {
                    app.glitch_window(addr, Kind::Focus);
                }
                TimeoutAction::Drop
            })
            .ok();
    }

    /// A workspace switch: focus changes it brings are left out, and running
    /// bursts stop, since their windows move.
    pub fn windows_switched(&mut self) {
        self.windows.last_switch = Some(Instant::now());
        if let Some(t) = self.windows.focus_debounce.take() {
            self.handle.remove(t);
        }
        if let Some(f) = self.windows.fill.take() {
            self.handle.remove(f.timer);
        }
        for addr in self.windows.list.iter().map(|w| w.addr).collect::<Vec<_>>() {
            self.drop_window(addr);
        }
    }

    fn glitch_window(&mut self, addr: u64, kind: Kind) {
        self.drop_window(addr);
        let border = kind == Kind::Fill || (kind == Kind::Open && self.cfg.windows.open_border);
        // Bursts off: only the whole-window opening draws anything (its fade).
        if self.windows.list.len() >= MAX_WINDOWS || (!self.live.bursts && (border || kind == Kind::Focus)) {
            return;
        }
        if border {
            let Some((mut place, vm)) = locate(addr) else { return };
            if place.border < 1 || place.gradient.is_empty() {
                return;
            }
            let snap = ring(&place);
            place.x -= place.border;
            place.y -= place.border;
            self.windows.list.push(Win { addr, kind, vm, place, stage: Stage::Pending });
            let i = self.windows.list.len() - 1;
            return self.show_window(i, snap, true);
        }
        let Some(manager) = self.windows.manager.clone() else { return };
        let Some((place, vm)) = locate(addr) else { return };
        // The handle is the address's low 32 bits (Hyprland's getWindowFromHandle).
        let frame = manager.capture_toplevel(0, addr as u32, &self.qh, addr);
        self.windows.list.push(Win { addr, kind, vm, place, stage: Stage::Capturing { frame, buffer: None, y_invert: false } });
        let timer = Timer::from_duration(Duration::from_millis(CAPTURE_TIMEOUT_MS));
        let _ = self.handle.insert_source(timer, move |_, _, app| {
            if app.windows.list.iter().any(|w| w.addr == addr && matches!(w.stage, Stage::Capturing { .. })) {
                app.drop_window(addr);
            }
            TimeoutAction::Drop
        });
    }

    fn drop_window(&mut self, addr: u64) {
        let Some(i) = self.windows.list.iter().position(|w| w.addr == addr) else { return };
        match self.windows.list.swap_remove(i).stage {
            Stage::Pending => {}
            Stage::Capturing { frame, .. } => frame.destroy(),
            Stage::Playing { viewport, timer, .. } => {
                if let Some(t) = timer {
                    self.handle.remove(t);
                }
                viewport.destroy();
            }
        }
    }

    fn win_mut(&mut self, addr: u64) -> Option<&mut Win> {
        self.windows.list.iter_mut().find(|w| w.addr == addr)
    }

    /// The capture is in: decode it and put the overlay up.
    fn captured(&mut self, addr: u64) {
        let Some(i) = self.windows.list.iter().position(|w| w.addr == addr) else { return };
        let Stage::Capturing { buffer: Some((buffer, format, w, h, stride)), y_invert, .. } = &self.windows.list[i].stage else { return };
        let (format, w, h, stride, y_invert) = (*format, *w as usize, *h as usize, *stride as usize, *y_invert);
        let Some(bytes) = buffer.canvas(&mut self.pool) else { return self.drop_window(addr) };
        let Some(mut snap) = decode(bytes, format, w, h, stride, y_invert) else { return self.drop_window(addr) };
        let p = &self.windows.list[i].place;
        round_corners(&mut snap, p.rounding, p.rounding_power);
        if let Stage::Capturing { frame, .. } = &self.windows.list[i].stage {
            frame.destroy();
        }
        let diff = self.windows.list[i].kind == Kind::Focus;
        self.show_window(i, snap, diff);
    }

    /// `diff`: draw only what the glitch changes in `snap`, over the real thing.
    fn show_window(&mut self, i: usize, snap: Image, diff: bool) {
        let colors = self.colors(self.windows.list[i].vm.as_deref());
        let set = self.windows.set;
        let (n, strength) = match self.windows.list[i].kind {
            Kind::Open => (self.cfg.frames, set.strength),
            Kind::Focus => (set.focus_frames, set.focus_strength),
            Kind::Fill => (self.cfg.frames, set.fill_strength),
        };
        let win = &self.windows.list[i];
        let addr = win.addr;
        let Some(out) = hydrix_ui::output::pick(&self.outputs, Some(&win.place.monitor)) else { return self.drop_window(addr) };
        let p = &win.place;
        // A small window glitches at its own size; a large one at the
        // launcher's grain, as far sideways as a panel would, with more blocks.
        let unit = ((snap.h as f32 * UNIT_SHARE).min(set.unit * p.scale) as usize).max(8);
        let u = unit as f32;
        let r = set.reach;
        let reach = r * (PANEL_W_UNITS * u / snap.w.max(1) as f32).min(1.0);
        let density = ((snap.w * snap.h) as f32 / (u * u * PANEL_AREA_UNITS)).clamp(1.0, MAX_DENSITY) * set.density;
        let spread = Spread { scanlines: !diff, opaque_ghosts: diff, reach, density, ..Spread::new(unit, VSPLIT * r, VTEAR * r) };
        let pad = spread.pad(snap.w) as i64;
        let vpad = spread.vpad as i64;

        // The padded frame on the monitor, clipped to it.
        let (fx, fy) = (p.x - pad, p.y - vpad);
        let (fw, fh) = (snap.w as i64 + 2 * pad, snap.h as i64 + 2 * vpad);
        let (cx0, cy0) = (fx.max(0), fy.max(0));
        let (cx1, cy1) = ((fx + fw).min(p.mon_w), (fy + fh).min(p.mon_h));
        if cx1 - cx0 < 1 || cy1 - cy0 < 1 {
            return self.drop_window(addr);
        }
        // Logical placement; the physical surface starts where that lands.
        let scale = p.scale.max(0.1);
        let (lx, ly) = ((cx0 as f32 / scale).floor() as i32, (cy0 as f32 / scale).floor() as i32);
        let (sx, sy) = ((lx as f32 * scale).round() as i64, (ly as f32 * scale).round() as i64);
        let lw = (((cx1 - sx) as f32 / scale).ceil() as i32).max(1);
        let lh = (((cy1 - sy) as f32 / scale).ceil() as i32).max(1);
        let size = (((lw as f32 * scale).round() as i32).max(1), ((lh as f32 * scale).round() as i32).max(1));

        let surface = self.compositor.create_surface(&self.qh);
        let namespace = if diff { NAMESPACE } else { NAMESPACE_WHOLE };
        let layer = self.layer_shell.create_layer_surface(&self.qh, surface, Layer::Overlay, Some(namespace), Some(&out.output));
        layer.set_anchor(Anchor::TOP | Anchor::LEFT);
        layer.set_margin(ly, 0, 0, lx);
        layer.set_size(lw as u32, lh as u32);
        layer.set_exclusive_zone(-1);
        layer.set_keyboard_interactivity(KeyboardInteractivity::None);
        if let Ok(empty) = Region::new(&self.compositor) {
            layer.wl_surface().set_input_region(Some(empty.wl_region()));
        }
        let viewport = self.viewporter.get_viewport(layer.wl_surface(), &self.qh, ());
        viewport.set_destination(lw, lh);
        layer.commit();

        // Every frame now, in parallel, down to the surface's bytes: glitching and
        // copying a window sized image takes longer than a frame shows, so the
        // ticks only copy them. The launcher's curve, tapered towards the clean image.
        let base = diff.then(|| glitch::padded_spread(&snap, &spread));
        let bursts = self.live.bursts;
        let curve = glitch::curve(n);
        let (origin, opacity) = ((fx - sx, fy - sy), p.opacity);
        let frames: Vec<Vec<u8>> = std::thread::scope(|scope| {
            let jobs: Vec<_> = (0..n)
                .map(|j| {
                    let (snap, base, colors, spread, curve) = (&snap, &base, &colors, &spread, &curve);
                    scope.spawn(move || {
                        let k = curve[j] * (n - j) as f32 / n as f32;
                        let mut img = if bursts {
                            glitch::frame(snap, k * strength, addr.rotate_left(17) ^ j as u64, colors, unit, spread)
                        } else {
                            glitch::padded_spread(snap, spread)
                        };
                        if let Some(base) = base {
                            for (p, b) in img.px.iter_mut().zip(&base.px) {
                                if p == b {
                                    *p = 0;
                                }
                            }
                        }
                        let mut canvas = vec![0; size.0 as usize * size.1 as usize * 4];
                        blit(&mut canvas, size.0 as usize, size.1 as usize, &img, origin, opacity);
                        canvas
                    })
                })
                .collect();
            jobs.into_iter().map(|j| j.join().unwrap_or_default()).collect()
        });
        let fade_in = !diff && self.windows.list[i].kind == Kind::Open;
        self.windows.list[i].stage = Stage::Playing { layer, viewport, frames, fade_in, shown: None, tick: 0, timer: None, configured: false, size };
    }

    /// The overlay's first configure: start its ticks.
    pub fn window_configured(&mut self, layer: &LayerSurface) -> bool {
        let Some(w) = self.windows.list.iter_mut().find(|w| matches!(&w.stage, Stage::Playing { layer: l, .. } if l == layer)) else { return false };
        let addr = w.addr;
        let Stage::Playing { configured, .. } = &mut w.stage else { return true };
        if std::mem::replace(configured, true) {
            return true;
        }
        let token = self
            .handle
            .insert_source(Timer::immediate(), move |_, _, app| {
                if app.window_step(addr) {
                    TimeoutAction::ToDuration(Duration::from_millis(TICK_MS))
                } else {
                    if let Some(Win { stage: Stage::Playing { timer, .. }, .. }) = app.win_mut(addr) {
                        *timer = None;
                    }
                    app.drop_window(addr);
                    TimeoutAction::Drop
                }
            })
            .ok();
        if let Some(Win { stage: Stage::Playing { timer, .. }, .. }) = self.win_mut(addr) {
            *timer = token;
        }
        true
    }

    pub fn window_closed(&mut self, layer: &LayerSurface) -> bool {
        let found = self.windows.list.iter().find(|w| matches!(&w.stage, Stage::Playing { layer: l, .. } if l == layer)).map(|w| w.addr);
        if let Some(addr) = found {
            self.drop_window(addr);
        }
        found.is_some()
    }

    /// One tick of the launcher's opening: the burst curve tapered towards the
    /// clean capture. Opening fades in over the first half; both fade out over
    /// the last frame, onto the window itself. False once it is over.
    fn window_step(&mut self, addr: u64) -> bool {
        let hold = self.cfg.hold_ticks;
        let Some(w) = self.windows.list.iter_mut().find(|w| w.addr == addr) else { return false };
        let Stage::Playing { layer, frames, fade_in, shown, tick, size, .. } = &mut w.stage else { return false };
        let total = frames.len() as u32 * hold;
        let t = *tick;
        *tick += 1;
        if t >= total {
            return false;
        }
        let i = (t / hold) as usize;
        let last = total.saturating_sub(hold);
        let alpha = if t >= last {
            1.0 - (t - last + 1) as f32 / (hold + 1) as f32
        } else if *fade_in {
            ((t + 1) as f32 / (total / 2).max(1) as f32).min(1.0)
        } else {
            1.0
        };
        // Committed only when the frame or its fade changes.
        let key = (i, glitch::factor(alpha));
        if *shown == Some(key) {
            return true;
        }
        let (cw, ch) = *size;
        let src = &frames[i];
        let Ok((buffer, canvas)) = self.pool.create_buffer(cw, ch, cw * 4, wl_shm::Format::Argb8888) else { return true };
        // The pool rounds slots up, so the canvas can be longer than the frame.
        let canvas = &mut canvas[..src.len()];
        if key.1 >= 256 {
            canvas.copy_from_slice(src);
        } else {
            for (d, s) in canvas.iter_mut().zip(src) {
                *d = ((*s as u32 * key.1) >> 8) as u8;
            }
        }
        let surface = layer.wl_surface();
        if buffer.attach_to(surface).is_err() {
            return true;
        }
        surface.damage_buffer(0, 0, cw, ch);
        surface.commit();
        *shown = Some(key);
        true
    }
}

/// `img` at `origin` into a `w` x `h` Argb8888 canvas, clipped, times `alpha`.
fn blit(canvas: &mut [u8], w: usize, h: usize, img: &Image, origin: (i64, i64), alpha: f32) {
    let canvas = &mut canvas[..w * h * 4];
    canvas.fill(0);
    let f = glitch::factor(alpha);
    let xs = (-origin.0).max(0) as usize;
    let xe = (w as i64 - origin.0).min(img.w as i64).max(0) as usize;
    if xs >= xe {
        return;
    }
    for y in 0..img.h {
        let ty = y as i64 + origin.1;
        if ty < 0 || ty >= h as i64 {
            continue;
        }
        let src = &img.px[y * img.w + xs..y * img.w + xe];
        let start = (ty as usize * w + (xs as i64 + origin.0) as usize) * 4;
        for (d, &p) in canvas[start..start + src.len() * 4].chunks_exact_mut(4).zip(src) {
            let p = if f >= 256 { p } else { glitch::scale(p, f) };
            d.copy_from_slice(&p.to_le_bytes());
        }
    }
}

/// A capture as premultiplied 0xAARRGGBB; None for a format it does not read.
fn decode(bytes: &[u8], format: wl_shm::Format, w: usize, h: usize, stride: usize, y_invert: bool) -> Option<Image> {
    use wl_shm::Format::*;
    let (opaque, swap) = match format {
        Argb8888 => (false, false),
        Xrgb8888 => (true, false),
        Abgr8888 => (false, true),
        Xbgr8888 => (true, true),
        _ => return None,
    };
    if stride < w * 4 || bytes.len() < stride * h {
        return None;
    }
    let mut img = Image::new(w, h);
    for y in 0..h {
        let row = &bytes[(if y_invert { h - 1 - y } else { y }) * stride..][..w * 4];
        for (d, s) in img.px[y * w..(y + 1) * w].iter_mut().zip(row.chunks_exact(4)) {
            let mut p = u32::from_le_bytes([s[0], s[1], s[2], s[3]]);
            if swap {
                p = (p & 0xFF00_FF00) | ((p >> 16) & 0xFF) | ((p & 0xFF) << 16);
            }
            if opaque {
                p |= 0xFF00_0000;
            }
            *d = p;
        }
    }
    Some(img)
}

impl Dispatch<HyprlandToplevelExportManagerV1, ()> for App {
    fn event(_: &mut Self, _: &HyprlandToplevelExportManagerV1, _: <HyprlandToplevelExportManagerV1 as Proxy>::Event, _: &(), _: &Connection, _: &QueueHandle<Self>) {}
}

impl Dispatch<HyprlandToplevelExportFrameV1, u64> for App {
    fn event(app: &mut Self, frame: &HyprlandToplevelExportFrameV1, event: frame_v1::Event, addr: &u64, _: &Connection, _: &QueueHandle<Self>) {
        let addr = *addr;
        // Events of a frame already dropped (replaced, timed out) go nowhere.
        let current = app.windows.list.iter().any(|w| matches!(&w.stage, Stage::Capturing { frame: f, .. } if f == frame));
        if !current {
            return;
        }
        match event {
            frame_v1::Event::Buffer { format: WEnum::Value(format), width, height, stride } => {
                let (w, h, s) = (width as i32, height as i32, stride as i32);
                // The first shm format offered; later ones are ignored.
                let ok = matches!(app.win_mut(addr), Some(Win { stage: Stage::Capturing { buffer: None, .. }, .. }));
                if !ok || w <= 0 || h <= 0 {
                    return;
                }
                match app.pool.create_buffer(w, h, s, format) {
                    Ok((buffer, _)) => {
                        if let Some(Win { stage: Stage::Capturing { buffer: b, .. }, .. }) = app.win_mut(addr) {
                            *b = Some((buffer, format, w, h, s));
                        }
                    }
                    Err(_) => app.drop_window(addr),
                }
            }
            frame_v1::Event::Flags { flags: WEnum::Value(f) } => {
                if let Some(Win { stage: Stage::Capturing { y_invert, .. }, .. }) = app.win_mut(addr) {
                    *y_invert = f.contains(frame_v1::Flags::YInvert);
                }
            }
            frame_v1::Event::BufferDone => {
                let Some(Win { stage: Stage::Capturing { buffer: Some((buffer, ..)), .. }, .. }) = app.win_mut(addr) else {
                    return app.drop_window(addr);
                };
                frame.copy(buffer.wl_buffer(), 1);
            }
            frame_v1::Event::Ready { .. } => app.captured(addr),
            frame_v1::Event::Failed => app.drop_window(addr),
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_captures() {
        // One pixel each, little endian: B, G, R, A for Argb8888, R, G, B, X for Xbgr8888.
        let argb = decode(&[0x10, 0x20, 0x30, 0x80], wl_shm::Format::Argb8888, 1, 1, 4, false).unwrap();
        assert_eq!(argb.px, [0x8030_2010]);
        let xbgr = decode(&[0x30, 0x20, 0x10, 0x00], wl_shm::Format::Xbgr8888, 1, 1, 4, false).unwrap();
        assert_eq!(xbgr.px, [0xFF30_2010]);
        // Rows flip with y_invert; the stride's padding is skipped.
        let rows = [1, 0, 0, 0xFF, 9, 9, 2, 0, 0, 0xFF, 9, 9];
        let img = decode(&rows, wl_shm::Format::Argb8888, 1, 2, 6, true).unwrap();
        assert_eq!(img.px, [0xFF00_0002, 0xFF00_0001]);
        assert!(decode(&rows, wl_shm::Format::Rgb565, 1, 2, 6, false).is_none());
    }

    #[test]
    fn rounds_corners() {
        let mut img = Image { w: 16, h: 16, px: vec![0xFF00_0000; 256] };
        round_corners(&mut img, 4.0, 2.0);
        // Each corner pixel cleared; the middle, the edges past the corners and
        // the pixel inside the curve kept.
        for (x, y) in [(0, 0), (15, 0), (0, 15), (15, 15)] {
            assert_eq!(img.px[y * 16 + x], 0);
        }
        for (x, y) in [(8, 8), (8, 0), (0, 8), (15, 8), (3, 3)] {
            assert_eq!(img.px[y * 16 + x], 0xFF00_0000);
        }
    }

    #[test]
    fn parses_gradients() {
        assert_eq!(parse_gradient("ff7aa2f7 801a1b26 90deg"), (vec![0xFF7A_A2F7, 0x801A_1B26], 90f32.to_radians()));
        assert_eq!(parse_gradient("7aa2f7 0deg"), (vec![0xFF7A_A2F7], 0.0));
    }

    #[test]
    fn draws_the_ring() {
        let place = Place {
            monitor: String::new(),
            scale: 1.0,
            opacity: 1.0,
            rounding: 0.0,
            rounding_power: 2.0,
            border: 2,
            gradient: vec![0xFFFF_0000],
            angle: 0.0,
            w: 20,
            h: 10,
            mon_w: 100,
            mon_h: 100,
            x: 0,
            y: 0,
        };
        let img = ring(&place);
        assert_eq!((img.w, img.h), (24, 14));
        // The border all around, nothing inside. Its outer corners round by
        // rounding + border, as Hyprland's do, so the very corner is partial.
        for (x, y) in [(1, 1), (22, 12), (12, 0), (0, 7), (23, 7), (12, 13)] {
            assert_eq!(img.px[y * img.w + x], 0xFFFF_0000, "({x}, {y})");
        }
        let corner = img.px[0] >> 24;
        assert!(corner > 0 && corner < 255);
        for (x, y) in [(2, 2), (12, 7), (21, 11)] {
            assert_eq!(img.px[y * img.w + x], 0, "({x}, {y})");
        }
    }

    #[test]
    fn finds_the_filling_windows() {
        let slot = |ws, floating, x| Slot { ws, floating, rect: [x, 0, 100, 100] };
        let before = HashMap::from([(1, slot(1, false, 0)), (2, slot(1, false, 100)), (3, slot(1, true, 0)), (4, slot(2, false, 0)), (5, slot(1, false, 200))]);
        // 2 grew left into 1's space; floating 3 and 4 on another workspace moved too.
        let mut after = before.clone();
        after.remove(&1);
        after.insert(2, slot(1, false, 0));
        after.insert(3, slot(1, true, 50));
        after.insert(4, slot(2, false, 50));
        assert_eq!(moved(&before, &after, &[1]), [2]);
        assert_eq!(moved(&before, &after, &[1, 2]), [2, 4]);
    }

    #[test]
    fn blits_clipped() {
        let img = Image { w: 2, h: 2, px: vec![0xFF00_0001; 4] };
        let mut canvas = vec![0xAA; 3 * 3 * 4];
        blit(&mut canvas, 3, 3, &img, (-1, 2), 1.0);
        let px: Vec<u32> = canvas.chunks_exact(4).map(|c| u32::from_le_bytes([c[0], c[1], c[2], c[3]])).collect();
        assert_eq!(px, [0, 0, 0, 0, 0, 0, 0xFF00_0001, 0, 0]);
    }
}
