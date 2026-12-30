import QtQuick
import Quickshell
import Quickshell.Io

// Loads Nix-generated dashboard config, live pywal colors (~/.cache/wal/colors.json),
// and runtime glitch state (~/.config/hydrix/glitch.conf).
QtObject {
    id: theme

    readonly property string homeDir: Quickshell.env("HOME") ?? ""
    readonly property string xdgConfig: Quickshell.env("XDG_CONFIG_HOME") || (homeDir + "/.config")
    readonly property string configPath: Quickshell.env("HYDRIX_QS_CONFIG") || Qt.resolvedUrl("config.json").toString().replace(/^file:\/\//, "")

    // Layout & typography (overwritten from config.json)
    property string fontFamily: "Iosevka"
    property int fontSize: 10
    property int gaps: 5
    property int gapsIn: 3
    property int gapsMid: 2
    property int panelRadius: 2
    property real panelOpacity: 0.9
    property int blockPadV: 14
    property int blockPadH: 18
    property int shadowRoom: 3
    property int shadowRoomBottom: 4
    property bool shadowEnabled: true
    property real shadowBlur: 0.35
    property real shadowAlpha: 0.8
    property int shadowOffsetY: 1
    // hydrix.quickshell.dashboard.blocks: [{ name, title }]
    property var blocks: []
    property int graphHeight: 72
    property var workspace: null
    property string monitors: "internal"

    property int borderWidth: 2
    property int fontSizePx: 11
    property bool configLoaded: false

    // Bar config (populated from config.json when running the bar)
    property string barType: "monobar"
    property int barHeight: 33
    property int pillRadius: 2
    property real pillOpacity: 0.9
    property int pillPadTop: 3
    property int pillPadBottom: 2
    property int pillPadH: 10
    property int pillHMargin: 2
    property int pillVMargin: 5
    property real barShadowAlpha: 0.5
    property int barShadowRoom: 4
    // Bar dropdown menus (hydrix.quickshell.bar.menus)
    property bool barMenus: false
    property bool barVmActions: false
    // The audio CLI by store path; empty runs it through `hydrix audio`.
    property string barAudioCmd: ""
    property var barPowerModes: ["powersave", "balanced", "performance"]
    // Command a mode name is appended to; empty: mode switching is off.
    property string barPowerSet: ""
    // Command an SSID is appended to (router: bring up a known network); empty: off.
    property string barWifiUp: ""

    // Notifications config (populated from config.json when running notifications)
    property bool notifyPopups: false
    property int notifyWidth: 300
    property int notifyOffsetX: 10
    property int notifyOffsetY: 4
    property int notifyPanelBottom: 9
    property real notifyOpacity: 0.9
    property int notifyTimeoutLow: 5
    property int notifyTimeoutNormal: 10
    property int notifyTimeoutCritical: 0
    property var vmBorders: ({})
    property var focusDynamicMap: ({
        pentest: "color1",
        surf: "color2",
        comms: "color5",
        dev: "color6",
        tor: "color7"
    })
    property string focusBaseColor: "color4"
    property string focusHostColor: "color3"
    property bool focusOverride: false
    property int walRevision: 0

    // Launcher config (populated from config.json when running the launcher)
    property int launcherWidth: 600
    property int launcherHeight: 400
    property real launcherOpacity: 0.9
    property string launcherTerminal: "alacritty"
    property string fileManager: "ranger"
    // Commands by store path ({ wsApp, colors }) and hydrix.hyprland.actions (popups)
    property var cmds: ({})
    property var actions: ({})
    // Every active Hyprland bind (hydrix.hyprland.bindList): name, keys, does, cmd, ...
    property var binds: []
    property int launcherOpenFramesDeclared: 6
    property int launcherCloseFramesDeclared: 5
    property real launcherStrengthDeclared: 0.5
    property int launcherOpenFrames: 6
    property int launcherCloseFrames: 5
    property real launcherStrength: 0.5

    // Glitch settings (declared defaults from config.json, bursts/speed overridable via glitch.conf)
    property bool glitchDeclaredEnable: false
    property bool glitchDeclaredBursts: true
    property bool glitchBurstsRuntime: true
    property int glitchFrames: 6
    property int glitchFrameMsDeclared: 30
    property real glitchSpeedDeclared: 1.0
    property real glitchSpeed: 1.0
    readonly property int glitchFrameMs: Math.max(10, Math.round(glitchFrameMsDeclared / Math.max(0.25, glitchSpeed)))
    property real glitchStrength: 1.0

    readonly property bool glitchActive: glitchDeclaredEnable && glitchBurstsRuntime && glitchFrames > 0

    // Pywal palette (defaults match colorschemes/hydrix.json)
    property color background: "#050505"
    property color foreground: "#dfdfdf"
    property color color0: "#050505"
    property color color1: "#05AF5A"
    property color color2: "#08B860"
    property color color3: "#02D66C"
    property color color4: "#00FA7D"
    property color color5: "#00FF80"
    property color color6: "#A0A0A0"
    property color color7: "#dfdfdf"
    property color color8: "#9c9c9c"

    readonly property color panelBg: Qt.rgba(color0.r, color0.g, color0.b, panelOpacity)
    readonly property color shadowColor: Qt.rgba(0, 0, 0, shadowAlpha)

    // Glitch burst palette (matches Hydrix theming/glitch wal mapping)
    readonly property color glitchSplit: color4
    readonly property color glitchSplit2: color3
    readonly property color glitchBlock: color2
    readonly property color glitchBlock2: color4

    function parseConfig(raw) {
        if (!raw || !raw.trim()) return;
        try {
            const c = JSON.parse(raw);
            configLoaded = true;
            if (c.fontFamily !== undefined) fontFamily = c.fontFamily;
            if (c.fontSize !== undefined) fontSize = c.fontSize;
            if (c.gaps !== undefined) gaps = c.gaps;
            if (c.gapsIn !== undefined) gapsIn = c.gapsIn;
            if (c.gapsMid !== undefined) gapsMid = c.gapsMid;
            if (c.panelRadius !== undefined) panelRadius = c.panelRadius;
            if (c.panelOpacity !== undefined) panelOpacity = c.panelOpacity;
            if (c.blockPadV !== undefined) blockPadV = c.blockPadV;
            if (c.blockPadH !== undefined) blockPadH = c.blockPadH;
            if (c.shadowRoom !== undefined) shadowRoom = c.shadowRoom;
            if (c.shadowRoomBottom !== undefined) shadowRoomBottom = c.shadowRoomBottom;
            if (c.shadowEnabled !== undefined) shadowEnabled = c.shadowEnabled;
            if (c.shadowBlur !== undefined) shadowBlur = c.shadowBlur;
            if (c.shadowAlpha !== undefined) shadowAlpha = c.shadowAlpha;
            if (c.shadowOffsetY !== undefined) shadowOffsetY = c.shadowOffsetY;
            if (c.blocks !== undefined) blocks = c.blocks;
            if (c.graphHeight !== undefined) graphHeight = c.graphHeight;
            if (c.workspace !== undefined) workspace = c.workspace;
            if (c.monitors !== undefined) monitors = c.monitors;
            if (c.borderWidth !== undefined) borderWidth = c.borderWidth;
            if (c.fontSizePx !== undefined) fontSizePx = c.fontSizePx;
            if (c.fileManager !== undefined) fileManager = c.fileManager;
            if (c.cmds !== undefined) cmds = c.cmds;
            if (c.actions !== undefined) actions = c.actions;
            if (c.binds !== undefined) binds = c.binds;
            if (c.vmBorders !== undefined) vmBorders = c.vmBorders;
            if (c.focusColors) {
                if (c.focusColors.dynamicMap !== undefined) focusDynamicMap = c.focusColors.dynamicMap;
                if (c.focusColors.baseColor !== undefined) focusBaseColor = c.focusColors.baseColor;
                if (c.focusColors.hostColor !== undefined) focusHostColor = c.focusColors.hostColor;
            }
            if (c.bar) {
                if (c.bar.barType !== undefined) barType = c.bar.barType;
                if (c.bar.barHeight !== undefined) barHeight = c.bar.barHeight;
                if (c.bar.pillRadius !== undefined) pillRadius = c.bar.pillRadius;
                if (c.bar.pillOpacity !== undefined) pillOpacity = c.bar.pillOpacity;
                if (c.bar.pillPadTop !== undefined) pillPadTop = c.bar.pillPadTop;
                if (c.bar.pillPadBottom !== undefined) pillPadBottom = c.bar.pillPadBottom;
                if (c.bar.pillPadH !== undefined) pillPadH = c.bar.pillPadH;
                if (c.bar.pillHMargin !== undefined) pillHMargin = c.bar.pillHMargin;
                if (c.bar.pillVMargin !== undefined) pillVMargin = c.bar.pillVMargin;
                if (c.bar.shadowAlpha !== undefined) barShadowAlpha = c.bar.shadowAlpha;
                if (c.bar.shadowRoom !== undefined) barShadowRoom = c.bar.shadowRoom;
            }
            if (c.menus) {
                if (c.menus.enable !== undefined) barMenus = c.menus.enable;
                if (c.menus.vmActions !== undefined) barVmActions = c.menus.vmActions;
                if (c.menus.audio !== undefined) barAudioCmd = c.menus.audio;
                if (c.menus.powerModes !== undefined) barPowerModes = c.menus.powerModes;
                if (c.menus.powerSet !== undefined) barPowerSet = c.menus.powerSet;
                if (c.menus.wifiUp !== undefined) barWifiUp = c.menus.wifiUp;
            }
            if (c.notifications) {
                if (c.notifications.popups !== undefined) notifyPopups = c.notifications.popups;
                if (c.notifications.width !== undefined) notifyWidth = c.notifications.width;
                if (c.notifications.offsetX !== undefined) notifyOffsetX = c.notifications.offsetX;
                if (c.notifications.offsetY !== undefined) notifyOffsetY = c.notifications.offsetY;
                if (c.notifications.panelBottom !== undefined) notifyPanelBottom = c.notifications.panelBottom;
                if (c.notifications.opacity !== undefined) notifyOpacity = c.notifications.opacity;
                if (c.notifications.timeoutLow !== undefined) notifyTimeoutLow = c.notifications.timeoutLow;
                if (c.notifications.timeoutNormal !== undefined) notifyTimeoutNormal = c.notifications.timeoutNormal;
                if (c.notifications.timeoutCritical !== undefined) notifyTimeoutCritical = c.notifications.timeoutCritical;
                if (c.notifications.vmBorders !== undefined) vmBorders = c.notifications.vmBorders;
            }
            if (c.launcher) {
                if (c.launcher.width !== undefined) launcherWidth = c.launcher.width;
                if (c.launcher.height !== undefined) launcherHeight = c.launcher.height;
                if (c.launcher.opacity !== undefined) launcherOpacity = c.launcher.opacity;
                if (c.launcher.terminal !== undefined) launcherTerminal = c.launcher.terminal;
                if (c.launcher.openFrames !== undefined) {
                    launcherOpenFramesDeclared = c.launcher.openFrames;
                    launcherOpenFrames = c.launcher.openFrames;
                }
                if (c.launcher.closeFrames !== undefined) {
                    launcherCloseFramesDeclared = c.launcher.closeFrames;
                    launcherCloseFrames = c.launcher.closeFrames;
                }
                if (c.launcher.strength !== undefined) {
                    launcherStrengthDeclared = c.launcher.strength;
                    launcherStrength = c.launcher.strength;
                }
            }
            if (c.glitch) {
                if (c.glitch.enable !== undefined) glitchDeclaredEnable = c.glitch.enable;
                if (c.glitch.bursts !== undefined) {
                    glitchDeclaredBursts = c.glitch.bursts;
                    glitchBurstsRuntime = c.glitch.bursts;
                }
                if (c.glitch.frames !== undefined) glitchFrames = c.glitch.frames;
                if (c.glitch.frameMs !== undefined) glitchFrameMsDeclared = c.glitch.frameMs;
                if (c.glitch.speed !== undefined) {
                    glitchSpeedDeclared = Math.max(0.25, Math.min(4.0, c.glitch.speed));
                    glitchSpeed = glitchSpeedDeclared;
                }
                if (c.glitch.strength !== undefined) glitchStrength = c.glitch.strength;
            }
        } catch (e) {
            console.warn("quickshell-dashboard: failed to parse config.json:", e);
        }
    }

    function parseWal(raw) {
        if (!raw || !raw.trim()) return;
        try {
            const w = JSON.parse(raw);
            if (w.special) {
                if (w.special.background) background = w.special.background;
                if (w.special.foreground) foreground = w.special.foreground;
            }
            if (w.colors) {
                if (w.colors.color0) color0 = w.colors.color0;
                if (w.colors.color1) color1 = w.colors.color1;
                if (w.colors.color2) color2 = w.colors.color2;
                if (w.colors.color3) color3 = w.colors.color3;
                if (w.colors.color4) color4 = w.colors.color4;
                if (w.colors.color5) color5 = w.colors.color5;
                if (w.colors.color6) color6 = w.colors.color6;
                if (w.colors.color7) color7 = w.colors.color7;
                if (w.colors.color8) color8 = w.colors.color8;
            }
            walRevision = walRevision + 1;
        } catch (e) {
            console.warn("quickshell-dashboard: failed to parse wal colors.json:", e);
        }
    }

    // Parses ~/.config/hydrix/glitch.conf (same key = value format as hydrix-ui/ui/src/local.rs).
    function parseGlitchConf(raw) {
        let bursts = glitchDeclaredBursts;
        let speed = glitchSpeedDeclared;
        let lOpen = launcherOpenFramesDeclared;
        let lClose = launcherCloseFramesDeclared;
        let lStr = launcherStrengthDeclared;
        if (raw) {
            const lines = raw.split(/\r?\n/);
            for (let i = 0; i < lines.length; i++) {
                const clean = lines[i].split("#")[0];
                const eq = clean.indexOf("=");
                if (eq < 0) continue;
                const k = clean.slice(0, eq).trim();
                const v = clean.slice(eq + 1).trim();
                if (k === "bursts") {
                    if (v === "on" || v === "true" || v === "yes" || v === "1") bursts = true;
                    else if (v === "off" || v === "false" || v === "no" || v === "0") bursts = false;
                } else if (k === "speed") {
                    const f = parseFloat(v);
                    if (!isNaN(f)) speed = Math.max(0.25, Math.min(4.0, f));
                } else if (k === "launcher.open_frames") {
                    const n = parseInt(v, 10);
                    if (!isNaN(n)) lOpen = Math.max(1, Math.min(30, n));
                } else if (k === "launcher.close_frames") {
                    const n = parseInt(v, 10);
                    if (!isNaN(n)) lClose = Math.max(0, Math.min(30, n));
                } else if (k === "launcher.strength") {
                    const f = parseFloat(v);
                    if (!isNaN(f)) lStr = Math.max(0.0, Math.min(2.0, f));
                }
            }
        }
        glitchBurstsRuntime = bursts;
        glitchSpeed = speed;
        launcherOpenFrames = lOpen;
        launcherCloseFrames = lClose;
        launcherStrength = lStr;
    }

    function wxColor(cls) {
        switch (cls) {
        case "sun":   return color3;
        case "night": return color7;
        case "cloud": return foreground;
        case "fog":   return color8;
        case "rain":  return color4;
        case "snow":  return color7;
        case "storm": return color5;
        default:      return foreground;
        }
    }

    function gitColor(state) {
        switch (state) {
        case "clean":    return color2;
        case "diverged": return color4;
        case "dirty":    return color3;
        case "conflict": return color1;
        default:         return color8;
        }
    }

    function nodeColor(state) {
        switch (state) {
        case "active":  return color2;
        case "stale":   return color3;
        case "dead":    return color1;
        case "blocked": return color1;
        default:        return color8;
        }
    }

    function walColor(key) {
        switch (key) {
        case "color0":     return color0;
        case "color1":     return color1;
        case "color2":     return color2;
        case "color3":     return color3;
        case "color4":     return color4;
        case "color5":     return color5;
        case "color6":     return color6;
        case "color7":     return color7;
        case "color8":     return color8;
        case "foreground": return foreground;
        case "background": return background;
        default:           return color4;
        }
    }

    function namedColor(raw) {
        const s = String(raw || "").trim();
        switch (s.toLowerCase()) {
        case "red":     return "#ff0000";
        case "orange":  return "#ff8c00";
        case "yellow":  return "#ffff00";
        case "green":   return "#00ff00";
        case "cyan":    return "#00ffff";
        case "blue":    return "#0000ff";
        case "purple":  return "#800080";
        case "pink":    return "#ffc0cb";
        case "magenta": return "#ff00ff";
        case "white":   return "#ffffff";
        case "black":   return "#000000";
        case "gray":
        case "grey":    return "#808080";
        default: {
            const hex = s.replace(/^#/, "");
            if (/^[0-9a-fA-F]{6,8}$/.test(hex)) return "#" + hex.slice(0, 6);
            return walColor(focusBaseColor);
        }
        }
    }

    // Resolves a VM (or "host") color mirroring border-colors.nix & hydrix borders:
    //   - "host" -> focusHostColor wal key
    //   - hydrix borders OFF -> registry focusBorder (named/hex), else dynamic wal
    //   - hydrix borders ON  -> focusDynamicMap wal key, else deterministic wal accent
    function vmColor(vmKey) {
        const _rev = walRevision;
        const override = focusOverride;
        const key = String(vmKey || "");
        if (key === "" || key === "host") return walColor(focusHostColor);

        const baseKey = key.replace(/-task[0-9]+$/, "");
        if (!override && vmBorders) {
            const fixed = vmBorders[key] || vmBorders[baseKey];
            if (fixed) return namedColor(fixed);
        }

        if (focusDynamicMap) {
            const mapped = focusDynamicMap[key] || focusDynamicMap[baseKey];
            if (mapped) return walColor(mapped);
        }

        const palette = [focusBaseColor, "color1", "color2", "color5", "color6", "color7"];
        let hash = 0;
        for (let i = 0; i < baseKey.length; i++) {
            hash = ((hash * 31) + baseKey.charCodeAt(i)) >>> 0;
        }
        return walColor(palette[hash % palette.length]);
    }

    property FileView _focusMarkerFile: FileView {
        path: theme.homeDir + "/.cache/hydrix/focus-override-active"
        preload: true
        onLoaded: theme.focusOverride = true
        onLoadFailed: theme.focusOverride = false
    }

    property FileView _configFile: FileView {
        path: theme.configPath
        preload: true
        blockLoading: true
        onLoaded: theme.parseConfig(text())
    }

    property FileView _walFile: FileView {
        path: theme.homeDir + "/.cache/wal/colors.json"
        preload: true
        blockLoading: true
        watchChanges: true
        onLoaded: theme.parseWal(text())
        onFileChanged: reload()
    }

    property FileView _glitchConfFile: FileView {
        path: theme.xdgConfig + "/hydrix/glitch.conf"
        preload: true
        blockLoading: true
        watchChanges: true
        onLoaded: theme.parseGlitchConf(text())
        onFileChanged: reload()
        onLoadFailed: {
            theme.glitchBurstsRuntime = theme.glitchDeclaredBursts;
            theme.glitchSpeed = theme.glitchSpeedDeclared;
            theme.launcherOpenFrames = theme.launcherOpenFramesDeclared;
            theme.launcherCloseFrames = theme.launcherCloseFramesDeclared;
            theme.launcherStrength = theme.launcherStrengthDeclared;
        }
    }

    Component.onCompleted: {
        const cfg = _configFile.text();
        if (cfg) parseConfig(cfg);
        const wal = _walFile.text();
        if (wal) parseWal(wal);
        const gl = _glitchConfFile.text();
        if (gl) parseGlitchConf(gl);
    }
}
