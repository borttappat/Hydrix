import QtQuick
import QtQuick.Effects

// Whole-panel glitch + fade animation matching hydrix-launcher / hydrix-glitch
// (Hydrix theming/glitch/hydrix-ui/ui/src/glitch.rs & launcher/src/main.rs).
//
// - Opening: fades in over the first half of openFrames while playing the
//   tapered burst curve (ghosts in color4/color3, horizontal torn bands,
//   corrupted blocks in color2/color4, 2-of-4 scanlines).
// - Closing: reverses the tapered curve (glitches harder as it fades 1 -> 0)
//   over closeFrames, then emits closed().
// - When bursts are off (!theme.glitchActive): keeps the exact same smooth
//   fade-in and fade-out with zero glitch artifacts.
//
// Give the enclosing window at least padX horizontally and padY vertically of
// transparent room around this Item so torn bands and ghosts never clip.
Item {
    id: pg

    required property var theme
    default property alias content: body.data

    property int openFrames: theme ? theme.launcherOpenFrames : 6
    property int closeFrames: theme ? theme.launcherCloseFrames : 5
    property int frameMs: theme ? theme.glitchFrameMs : 30
    property real strength: theme ? theme.launcherStrength : 0.5
    property real unit: 52
    property real tear: 0.12
    property real splitShare: 0.025
    property real vsplit: 0.08
    property real scanlines: 0.45
    property bool autoOpen: true
    property int openDelayMs: 15

    signal opened()
    signal closed()

    readonly property var curve: [1.0, 0.45, 0.85, 0.3, 0.12]
    readonly property int holdTicks: frameMs >= 16 ? Math.max(2, Math.round(frameMs / 16)) : 1
    readonly property int tickMs: Math.max(8, Math.round(frameMs / holdTicks))
    readonly property int effectiveOpenDelayMs: Math.max(8, Math.round(openDelayMs / Math.max(0.25, theme ? theme.glitchSpeed : 1.0)))

    readonly property int padX: Math.round(Math.max(width, implicitWidth) * (tear + splitShare)) + 2
    readonly property int padY: Math.ceil(Math.max(1, unit) * vsplit) + 2

    // "hidden" | "opening" | "live" | "closing"
    property string phase: autoOpen ? "hidden" : "live"
    property int tick: 0
    property int curFrame: -1
    property bool fxActive: false
    property real panelAlpha: autoOpen ? 0.0 : 1.0
    property real k: 0.0
    property var bands: []
    property var blocks: []

    readonly property bool animating: phase === "opening" || phase === "closing"
    readonly property real ghostShiftX: Math.max(1, Math.round(width * splitShare * k))
    readonly property real ghostShiftY: Math.round(Math.max(1, unit) * vsplit * k)
    readonly property real ghostOpacity: 0.8 * Math.min(1.0, k)

    function rnd(lo, hi) {
        if (hi <= lo) return lo;
        return lo + Math.floor(Math.random() * (hi - lo + 1));
    }

    function curveAt(i, n) {
        const denom = Math.max(1, Math.max(n, 2) - 1);
        const idx = Math.round(i * (curve.length - 1) / denom);
        return curve[Math.max(0, Math.min(curve.length - 1, idx))];
    }

    function taper(j, n) {
        return (n - j) / Math.max(1, n);
    }

    function buildGlitchFrame(frameStrength) {
        k = frameStrength;
        const w = Math.max(1, Math.round(width));
        const h = Math.max(1, Math.ceil(height));
        const u = Math.max(1, unit);

        const lo = Math.max(1, Math.round(u * 0.06));
        const hi = Math.max(2, Math.round(u * 0.25));
        const b = [];
        let y = 0;
        while (y < h) {
            const y2 = Math.min(h, y + rnd(lo, hi));
            const dx = Math.random() < 0.45 * k
                ? Math.round((Math.random() * 2 - 1) * w * tear * k)
                : 0;
            b.push({ y: y, h: y2 - y, dx: dx });
            y = y2;
        }

        const bl = [];
        const count = rnd(0, Math.round(6 * k));
        const b1 = theme ? theme.glitchBlock : "#08B860";
        const b2 = theme ? theme.glitchBlock2 : "#00FA7D";
        for (let j = 0; j < count; j++) {
            const bw = rnd(Math.max(2, Math.round(u * 0.4)), Math.max(3, Math.round(u * 1.4)));
            const bh = rnd(Math.max(1, Math.round(u * 0.08)), Math.max(2, Math.round(u * 0.2)));
            bl.push({
                x: rnd(0, Math.max(0, w - bw)),
                y: rnd(0, Math.max(0, h - bh)),
                w: bw,
                h: bh,
                c: Math.random() < 0.5 ? b1 : b2
            });
        }

        bands = b;
        blocks = bl;
    }

    function stepAnim() {
        const closing = (phase === "closing");
        const frames = closing ? closeFrames : openFrames;
        const total = frames * holdTicks;
        const t = tick;
        tick = t + 1;

        if (frames <= 0 || t >= total) {
            tickTimer.stop();
            fxActive = false;
            curFrame = -1;
            if (closing) {
                phase = "hidden";
                panelAlpha = 0.0;
                closed();
            } else {
                phase = "live";
                panelAlpha = 1.0;
                opened();
            }
            return;
        }

        if (closing) {
            panelAlpha = Math.max(0.0, 1.0 - (t + 1) / total);
        } else {
            const fadeIn = Math.max(1, Math.floor(total / 2));
            panelAlpha = Math.min(1.0, (t + 1) / fadeIn);
        }

        const burstsOn = Boolean(theme && theme.glitchActive && strength > 0 && width > 0 && height > 0);
        if (burstsOn) {
            const frameIdx = Math.floor(t / holdTicks);
            if (frameIdx !== curFrame) {
                const j = closing ? (frames - 1 - frameIdx) : frameIdx;
                const frameK = curveAt(j, frames) * taper(j, frames) * strength;
                buildGlitchFrame(frameK);
                curFrame = frameIdx;
            }
            fxActive = true;
        } else {
            fxActive = false;
        }
    }

    function playOpen() {
        openDelayTimer.stop();
        tickTimer.stop();
        if (openFrames <= 0) {
            phase = "live";
            fxActive = false;
            panelAlpha = 1.0;
            opened();
            return;
        }
        phase = "opening";
        tick = 0;
        curFrame = -1;
        panelAlpha = 0.0;
        stepAnim();
        if (phase === "opening") tickTimer.restart();
    }

    function playClose() {
        if (phase === "closing" || phase === "hidden") return;
        openDelayTimer.stop();
        tickTimer.stop();
        if (closeFrames <= 0) {
            phase = "hidden";
            fxActive = false;
            panelAlpha = 0.0;
            closed();
            return;
        }
        phase = "closing";
        tick = 0;
        curFrame = -1;
        panelAlpha = 1.0;
        stepAnim();
        if (phase === "closing") tickTimer.restart();
    }

    Timer {
        id: openDelayTimer
        interval: pg.effectiveOpenDelayMs
        repeat: false
        onTriggered: {
            if (pg.width > 0 && pg.height > 0) {
                pg.playOpen();
            } else {
                // Retry once more if layout has not settled yet.
                interval = pg.effectiveOpenDelayMs;
                restart();
            }
        }
    }

    Timer {
        id: tickTimer
        interval: pg.tickMs
        repeat: true
        onTriggered: pg.stepAnim()
    }

    Component.onCompleted: {
        if (autoOpen) {
            openDelayTimer.restart();
        }
    }

    Item {
        id: body
        anchors.fill: parent
        visible: true
        opacity: (pg.phase === "hidden") ? 0.0 : (pg.fxActive ? 1.0 : pg.panelAlpha)
    }

    ShaderEffectSource {
        id: src
        sourceItem: body
        hideSource: pg.fxActive
        live: true
        visible: false
        width: body.width
        height: body.height
    }

    Item {
        id: fx
        visible: pg.fxActive
        opacity: pg.panelAlpha
        x: -pg.padX
        y: -pg.padY
        width: pg.width + 2 * pg.padX
        height: pg.height + 2 * pg.padY

        // Two color-split ghosts behind the panel (faded with k, offset in x and y).
        MultiEffect {
            source: src
            x: pg.padX - pg.ghostShiftX
            y: pg.padY + pg.ghostShiftY
            width: pg.width
            height: pg.height
            brightness: 1.0
            colorization: 1.0
            colorizationColor: pg.theme ? pg.theme.glitchSplit : "#00FA7D"
            opacity: pg.ghostOpacity
        }

        MultiEffect {
            source: src
            x: pg.padX + pg.ghostShiftX
            y: pg.padY - pg.ghostShiftY
            width: pg.width
            height: pg.height
            brightness: 1.0
            colorization: 1.0
            colorizationColor: pg.theme ? pg.theme.glitchSplit2 : "#02D66C"
            opacity: pg.ghostOpacity
        }

        // Horizontally torn bands across the panel.
        Repeater {
            model: pg.bands
            Item {
                required property var modelData
                x: 0
                y: pg.padY + modelData.y
                width: fx.width
                height: modelData.h
                clip: true

                ShaderEffect {
                    property variant source: src
                    x: pg.padX + modelData.dx
                    y: -modelData.y
                    width: pg.width
                    height: pg.height
                }
            }
        }

        // Corrupted accent blocks.
        Repeater {
            model: pg.blocks
            Rectangle {
                required property var modelData
                x: pg.padX + modelData.x
                y: pg.padY + modelData.y
                width: modelData.w
                height: modelData.h
                color: modelData.c
            }
        }

        // Scanlines: 2 dimmed rows out of every 4 across the panel bounds.
        Repeater {
            model: pg.height > 0 ? Math.ceil(pg.height / 4) : 0
            Rectangle {
                required property int index
                x: pg.padX
                y: pg.padY + index * 4
                width: pg.width
                height: Math.min(2, pg.height - index * 4)
                color: "#000000"
                opacity: pg.scanlines * pg.k
            }
        }
    }
}
