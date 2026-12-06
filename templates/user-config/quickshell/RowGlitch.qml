import QtQuick
import QtQuick.Effects

// Per-row glitch burst matching Hydrix's waybar pill glitch
// (Hydrix theming/glitch/waybar.nix):
//   - 6 discrete frames (frameMs each, hard cuts)
//   - color4 / color2 chromatic ghosts behind the text with x/y jitter
//   - alternating left/right inset accent bars (color4 / color2)
//   - fine 1px-on / 1px-off horizontal scanlines
//   - subtle opacity flicker
//
// Zero idle overhead: ShaderEffectSource and overlay items are only created
// while a burst is playing (step >= 0). When theme.glitchActive is false,
// burst() is a no-op and rows render completely plain.
Item {
    id: g
    default property alias content: body.data

    required property var theme
    // Per-row change timestamp from DataStore (ms since epoch); 0 = unchanged.
    property real changeStamp: 0

    property real strength: theme.glitchStrength
    property int frameMs: theme.glitchFrameMs

    implicitWidth: body.implicitWidth
    implicitHeight: body.implicitHeight
    opacity: step >= 0 ? frameOp : 1.0

    // Exact frame table from Hydrix theming/glitch/waybar.nix:
    //   k:  strength
    //   gx: text ghost horizontal offset (px)
    //   bx: inset edge bar width (px)
    //   d:  alternating direction (+1 / -1)
    //   gy: text ghost vertical jitter (px)
    //   op: row opacity
    readonly property var frames: [
        { k: 1.00, gx: 3, bx: 4, d:  1, gy: -1, op: 0.85 },
        { k: 0.45, gx: 1, bx: 2, d: -1, gy:  0, op: 1.00 },
        { k: 0.85, gx: 3, bx: 3, d: -1, gy:  1, op: 0.80 },
        { k: 0.85, gx: 2, bx: 3, d:  1, gy:  0, op: 0.95 },
        { k: 0.30, gx: 1, bx: 1, d:  1, gy:  0, op: 1.00 },
        { k: 0.12, gx: 1, bx: 0, d: -1, gy:  0, op: 1.00 }
    ]

    property int step: -1
    property real firedStamp: 0

    readonly property var cur: (step >= 0 && step < frames.length) ? frames[step] : null
    readonly property real k: cur ? cur.k : 0
    readonly property int gx: cur ? Math.round(cur.gx * strength) : 0
    readonly property int bx: cur ? Math.round(cur.bx * strength) : 0
    readonly property int dir: cur ? cur.d : 1
    readonly property int gy: cur ? Math.round(cur.gy * strength) : 0
    readonly property real frameOp: cur ? cur.op : 1.0

    function burst() {
        if (!theme.glitchActive || theme.glitchFrames < 1 || !visible || width <= 0 || height <= 0) return;
        step = 0;
        frameTimer.restart();
    }

    function maybeTrigger() {
        if (changeStamp <= 0 || changeStamp === firedStamp) return;
        if (Date.now() - changeStamp > 450) {
            firedStamp = changeStamp;
            return;
        }
        if (width <= 0 || height <= 0) return;
        firedStamp = changeStamp;
        Qt.callLater(burst);
    }

    onChangeStampChanged: maybeTrigger()
    onWidthChanged: maybeTrigger()
    onHeightChanged: maybeTrigger()
    Component.onCompleted: maybeTrigger()

    Timer {
        id: frameTimer
        interval: g.frameMs
        repeat: true
        onTriggered: {
            const limit = Math.min(g.frames.length, g.theme.glitchFrames);
            if (g.step + 1 < limit) {
                g.step = g.step + 1;
                return;
            }
            stop();
            g.step = -1;
        }
    }

    // Chromatic text ghosts behind the sharp native content (matches CSS text-shadow).
    Loader {
        id: ghostLoader
        active: g.step >= 0 && g.width > 0 && g.height > 0
        anchors.fill: parent
        z: 0

        sourceComponent: Item {
            anchors.fill: parent

            ShaderEffectSource {
                id: src
                sourceItem: body
                hideSource: false
                live: true
                visible: false
                width: body.width
                height: body.height
            }

            MultiEffect {
                source: src
                x: -g.dir * g.gx
                y: g.gy
                width: g.width
                height: g.height
                brightness: 1.0
                colorization: 1.0
                colorizationColor: g.theme.color4
                opacity: 0.8
            }

            MultiEffect {
                source: src
                x: g.dir * g.gx
                y: -g.gy
                width: g.width
                height: g.height
                brightness: 1.0
                colorization: 1.0
                colorizationColor: g.theme.color2
                opacity: 0.8
            }
        }
    }

    Item {
        id: body
        z: 1
        width: g.width
        implicitWidth: childrenRect.width
        implicitHeight: childrenRect.height
        height: implicitHeight
    }

    // Inset edge bars + 1px horizontal scanlines over the row (matches CSS box-shadow + gradient).
    Loader {
        id: overlayLoader
        active: g.step >= 0 && g.width > 0 && g.height > 0
        anchors.fill: parent
        z: 2

        sourceComponent: Item {
            anchors.fill: parent
            clip: true

            Rectangle {
                visible: g.bx > 0
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: g.bx
                color: g.dir > 0 ? g.theme.color4 : g.theme.color2
                opacity: 0.8 * g.k
            }

            Rectangle {
                visible: g.bx > 0
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: g.bx
                color: g.dir > 0 ? g.theme.color2 : g.theme.color4
                opacity: 0.8 * g.k
            }

            Repeater {
                model: Math.ceil(g.height / 2)
                Rectangle {
                    required property int index
                    x: 0
                    y: index * 2
                    width: g.width
                    height: 1
                    color: "black"
                    opacity: 0.45 * g.k
                }
            }
        }
    }
}
