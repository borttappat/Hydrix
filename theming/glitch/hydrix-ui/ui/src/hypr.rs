//! Hyprland's sockets.

use std::{
    env, fs,
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
};

/// The focused workspace's name and its monitor.
pub fn active_workspace() -> Option<(String, String)> {
    let v = request("j/activeworkspace")?;
    Some((v["name"].as_str()?.to_string(), v["monitor"].as_str()?.to_string()))
}

/// The monitor showing workspace `ws`, None while no monitor shows it.
pub fn workspace_monitor(ws: i64) -> Option<String> {
    let list = request("j/monitors")?;
    let m = list.as_array()?.iter().find(|m| m["activeWorkspace"]["id"].as_i64() == Some(ws))?;
    Some(m["name"].as_str()?.to_string())
}

/// Logical reserved edges `[left, top, right, bottom]` of `monitor` (else the
/// focused monitor, else the first), as Hyprland reports them for layer-shell
/// exclusive zones (e.g. top/bottom bars).
pub fn monitor_reserved(monitor: Option<&str>) -> [i32; 4] {
    let Some(list) = request("j/monitors").and_then(|v| v.as_array().cloned()) else {
        return [0; 4];
    };
    let picked = monitor
        .and_then(|name| list.iter().find(|m| m["name"].as_str() == Some(name)))
        .or_else(|| list.iter().find(|m| m["focused"].as_bool() == Some(true)))
        .or_else(|| list.first());
    let Some(r) = picked.and_then(|m| m["reserved"].as_array()) else {
        return [0; 4];
    };
    std::array::from_fn(|i| r.get(i).and_then(|v| v.as_i64()).unwrap_or(0) as i32)
}

/// One request on the command socket, answered as JSON.
pub fn request(cmd: &str) -> Option<serde_json::Value> {
    serde_json::from_str(&command(cmd)?).ok()
}

/// One command on the command socket, its answer as text ("ok" for a keyword).
pub fn command(cmd: &str) -> Option<String> {
    let mut s = UnixStream::connect(socket(".socket.sock")?).ok()?;
    s.write_all(cmd.as_bytes()).ok()?;
    let mut out = String::new();
    s.read_to_string(&mut out).ok()?;
    Some(out)
}

/// Sets one animation leaf (speed in Hyprland's units, a named curve) in the
/// running config's language: `hl.animation` through `eval` for the Lua config
/// (Hyprland 0.57 and later), else a `keyword`, which older ones answer instead.
pub fn set_animation(leaf: &str, speed: f32, bezier: &str) -> bool {
    let ok = |r: Option<String>| r.is_some_and(|r| r.trim() == "ok");
    ok(command(&format!(
        "eval hl.animation({{ leaf = \"{leaf}\", enabled = true, speed = {speed}, bezier = \"{bezier}\" }})"
    ))) || ok(command(&format!("keyword animation {leaf},1,{speed},{bezier}")))
}

/// The instance from HYPRLAND_INSTANCE_SIGNATURE, else the newest one.
pub fn socket(name: &str) -> Option<PathBuf> {
    let base = PathBuf::from(env::var_os("XDG_RUNTIME_DIR")?).join("hypr");
    if let Some(sig) = env::var_os("HYPRLAND_INSTANCE_SIGNATURE") {
        let p = base.join(sig).join(name);
        if p.exists() {
            return Some(p);
        }
    }
    fs::read_dir(&base)
        .ok()?
        .filter_map(Result::ok)
        .map(|e| e.path().join(name))
        .filter(|p| p.exists())
        .max_by_key(|p| fs::metadata(p).and_then(|m| m.modified()).ok())
}
