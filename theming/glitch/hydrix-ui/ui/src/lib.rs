//! Shared drawing for the Hydrix desktop programs (hydrix-glitch-title,
//! hydrix-launcher): the splash's glitch, text, panels, wal colors, outputs
//! and Hyprland's sockets. Nothing here talks to a surface; each program owns
//! its own Wayland state.

pub mod glitch;
pub mod hypr;
pub mod local;
pub mod output;
pub mod paint;
pub mod png;
pub mod wal;
