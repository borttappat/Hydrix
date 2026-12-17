import QtQuick
import QtQuick.Effects

// hydrix-glitch's burst (Hydrix theming/glitch/hydrix-ui/ui/src/glitch.rs,
// frame()) drawn live over this item's children, so text that changes (the
// clock) glitches without pre-rendered frames: two ghosts in the split colors,
// sideways tears in uneven bands, corrupted blocks, scanlines in scanColor.
//
// Size the item to its content. burst() plays one burst; with `every` > 0 it
// bursts on its own every every +- jitter ms, the first after `phase`.
// show()/hide() glitch the content in and out (hide plays the burst backwards,
// faintest frame first, then hides it). frames = 0: no bursts, show and hide
// at once.
Item {
    id: g
    default property alias content: body.data

    property int frames: 6
    property int frameMs: 40
    property int every: 0
    property int jitter: 0
    property int phase: 0
    property real strength: 1.0
    property real unit: height
    property real pixelScale: 1.0
    property color split: "#00FA7D"
    property color split2: "#02D66C"
    property color block: "#08B860"
    property color block2: "#00FA7D"
    // scanlines are drawn in this color over the burst (the screen's backdrop)
    property color scanColor: "black"

    property bool shown: true
    signal hidden()

    // glitch.rs constants
    readonly property real tear: 0.12
    readonly property real splitShare: 0.025
    readonly property real scanlines: 0.45
    readonly property var curve: [1.0, 0.45, 0.85, 0.3, 0.12]

    property int step: -1
    property bool reverse: false
    property bool hideAfter: false
    property real k: 0
    property var bands: []
    property var blocks: []
    readonly property real pad: Math.round(width * (tear + splitShare)) + 2
    readonly property real ghostShift: Math.max(1, Math.round(width * splitShare * k))

    function strengthAt(i) {
        var n = Math.max(frames, 2) - 1
        return curve[Math.round(i * (curve.length - 1) / n)] * strength
    }
    function rnd(lo, hi) { return lo + Math.floor(Math.random() * (hi - lo + 1)) }

    function draw(i) {
        k = strengthAt(reverse ? frames - 1 - i : i)
        var u = Math.max(1, unit), h = Math.ceil(height), w = width
        var lo = Math.max(1, Math.round(u * 0.06)), hi = Math.max(2, Math.round(u * 0.25))
        var b = [], y = 0
        while (y < h) {
            var y2 = Math.min(h, y + rnd(lo, hi))
            var dx = Math.random() < 0.45 * k ? Math.round((Math.random() * 2 - 1) * w * tear * k) : 0
            b.push({ y: y, h: y2 - y, dx: dx })
            y = y2
        }
        var bl = [], n = rnd(0, Math.round(6 * k))
        for (var j = 0; j < n; j++) {
            var bw = rnd(Math.max(2, Math.round(u * 0.4)), Math.max(3, Math.round(u * 1.4)))
            var bh = rnd(Math.max(1, Math.round(u * 0.08)), Math.max(2, Math.round(u * 0.2)))
            bl.push({ x: rnd(0, Math.max(0, Math.round(w - bw))), y: rnd(0, Math.max(0, h - bh)),
                      w: bw, h: bh, c: Math.random() < 0.5 ? block : block2 })
        }
        bands = b
        blocks = bl
        step = i
    }

    function burst() {
        if (step >= 0 || !shown || frames < 1) return
        reverse = false
        hideAfter = false
        draw(0)
        frameTimer.restart()
    }
    function show() {
        frameTimer.stop()
        shown = true
        if (frames < 1) return
        reverse = false
        hideAfter = false
        draw(0)
        frameTimer.restart()
    }
    function hide() {
        if (!shown) return
        frameTimer.stop()
        if (frames < 1) { shown = false; hidden(); return }
        reverse = true
        hideAfter = true
        draw(0)
        frameTimer.restart()
    }

    Timer {
        id: frameTimer
        interval: g.frameMs
        repeat: true
        onTriggered: {
            if (g.step + 1 < g.frames) { g.draw(g.step + 1); return }
            stop()
            g.step = -1
            if (g.hideAfter) { g.shown = false; g.hidden() }
        }
    }

    Timer {
        id: gapTimer
        running: g.every > 0 && g.frames > 0 && g.shown && g.visible
        interval: g.phase > 0 ? g.phase : g.nextGap()
        onTriggered: {
            g.burst()
            interval = g.nextGap()
            restart()
        }
    }
    function nextGap() { return Math.max(g.frameMs * g.frames, g.every - g.jitter + Math.random() * 2 * g.jitter) }

    Item {
        id: body
        anchors.fill: parent
        visible: g.shown || g.step >= 0
    }

    ShaderEffectSource {
        id: src
        sourceItem: body
        hideSource: g.step >= 0
        live: true
        visible: false
        width: body.width
        height: body.height
    }

    // Ghosts composited under the content before tearing, so bands tear both
    // together like glitch.rs.
    Item {
        id: withGhosts
        visible: false
        width: g.width + 2 * g.pad
        height: g.height

        Repeater {
            model: [ { c: g.split, d: -1 }, { c: g.split2, d: 1 } ]
            MultiEffect {
                required property var modelData
                source: src
                x: g.pad + modelData.d * g.ghostShift
                width: g.width
                height: g.height
                brightness: 1.0
                colorization: 1.0
                colorizationColor: modelData.c
                opacity: 0.8
            }
        }

        ShaderEffect {
            property variant source: src
            x: g.pad
            width: g.width
            height: g.height
        }
    }

    ShaderEffectSource {
        id: compSrc
        sourceItem: withGhosts
        live: g.step >= 0
        visible: false
        width: withGhosts.width
        height: withGhosts.height
    }

    // The burst frame: ghosts + content torn together in bands, blocks on top,
    // then rows 0-1 of every 4 dimmed by 0.45k, like glitch.rs.
    Item {
        id: fx
        visible: g.step >= 0
        x: -g.pad
        width: g.width + 2 * g.pad
        height: g.height

        Repeater {
            model: g.bands
            Item {
                required property var modelData
                y: modelData.y
                width: fx.width
                height: modelData.h
                clip: true
                ShaderEffect {
                    property variant source: compSrc
                    x: modelData.dx
                    y: -modelData.y
                    width: fx.width
                    height: g.height
                }
            }
        }

        Repeater {
            model: g.blocks
            Rectangle {
                required property var modelData
                x: g.pad + modelData.x
                y: modelData.y
                width: modelData.w
                height: modelData.h
                color: modelData.c
            }
        }

        Repeater {
            model: g.step >= 0 && g.pixelScale > 0 ? Math.ceil(fx.height / (4 * g.pixelScale)) : 0
            Rectangle {
                required property int index
                y: index * 4 * g.pixelScale
                width: fx.width
                height: Math.min(2 * g.pixelScale, fx.height - y)
                color: g.scanColor
                opacity: g.scanlines * g.k
            }
        }
    }
}
