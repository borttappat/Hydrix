//! Picking an output and its scale. Surfaces are drawn in physical pixels and
//! shown through a viewport, so text stays sharp at fractional scales.

use smithay_client_toolkit::output::OutputState;
use wayland_client::protocol::wl_output;

pub struct Picked {
    pub output: wl_output::WlOutput,
    pub phys_w: i32,
    pub phys_h: i32,
    pub scale: f32,
}

/// The output Hyprland calls `monitor`, else the first one.
pub fn pick(outputs: &OutputState, monitor: Option<&str>) -> Option<Picked> {
    let mut first = None;
    for o in outputs.outputs() {
        let Some(info) = outputs.info(&o) else { continue };
        let Some(mode) = info.modes.iter().find(|m| m.current) else { continue };
        let (mut pw, mut ph) = mode.dimensions;
        use wl_output::Transform::*;
        if matches!(info.transform, _90 | _270 | Flipped90 | Flipped270) {
            std::mem::swap(&mut pw, &mut ph);
        }
        let scale = match info.logical_size {
            Some((lw, _)) if lw > 0 => pw as f32 / lw as f32,
            _ => info.scale_factor.max(1) as f32,
        };
        let entry = Picked { output: o.clone(), phys_w: pw, phys_h: ph, scale };
        if monitor.is_some() && info.name.as_deref() == monitor {
            return Some(entry);
        }
        first.get_or_insert(entry);
    }
    if let Some(m) = monitor {
        let names: Vec<_> = outputs.outputs().filter_map(|o| outputs.info(&o)?.name).collect();
        eprintln!("monitor {m} not among outputs {names:?}, using the first");
    }
    first
}
