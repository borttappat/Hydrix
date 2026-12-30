import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs
import qs.bar

// VOL dropdown: a volume slider, mute, and the outputs to switch to. Level and output come
// from the bar's own audio stream; the outputs from `audio outputs`
// (kind<TAB>label<TAB>active), or a fixed list when the audio CLI has no such command.
ColumnLayout {
    id: menu

    required property var theme
    required property var barData

    signal closeRequested()

    spacing: 8

    readonly property bool muted: /MUTED/.test(barData.volumeText)
    readonly property int level: {
        const m = /(\d+)%/.exec(barData.volumeText);
        return m ? parseInt(m[1], 10) : 0;
    }
    // "AUD HP" -> headphones, for the fixed list
    readonly property string activeKind: {
        const t = barData.audioText.replace(/^AUD /, "");
        return ({ SPKR: "speakers", HP: "headphones", BT: "bluetooth", HDMI: "hdmi", USB: "usb" })[t] || "";
    }
    readonly property var fallbackOutputs: [
        { kind: "speakers", label: "Speakers" },
        { kind: "headphones", label: "Headphones" },
        { kind: "bluetooth", label: "Bluetooth" }
    ]
    property var outputs: []
    property bool listed: false
    // The slider's own level while dragging and until the bar reports the new one, -1 otherwise
    property int dragLevel: -1
    property int sentLevel: -1
    property bool dragging: false

    function sendLevel() {
        if (dragLevel < 0 || dragLevel === sentLevel) return;
        sentLevel = dragLevel;
        barData.audio(["volume", String(dragLevel)]);
    }

    // Applied while dragging, at most every 120ms.
    Timer {
        interval: 120
        running: menu.dragging
        repeat: true
        onTriggered: menu.sendLevel()
    }

    // After the drag the slider keeps its level until the bar's level catches up.
    Timer {
        id: holdTimer
        interval: 1500
        onTriggered: menu.dragLevel = -1
    }

    function refresh() {
        if (!outputsProc.running) outputsProc.running = true;
    }

    Process {
        id: outputsProc
        command: (menu.theme.barAudioCmd !== "" ? [menu.theme.barAudioCmd] : ["hydrix", "audio"]).concat(["outputs"])
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                const out = [];
                const lines = text.split("\n");
                for (let i = 0; i < lines.length; i++) {
                    const f = lines[i].split("\t");
                    if (f.length >= 2 && /^[a-z]+$/.test(f[0])) {
                        out.push({ kind: f[0], label: f[1] || f[0], active: f[2] === "1" });
                    }
                }
                menu.outputs = out;
                menu.listed = out.length > 0;
            }
        }
    }

    // The output list follows output changes the bar sees.
    Connections {
        target: menu.barData
        function onAudioTextChanged() { menu.refresh(); }
        function onVolumeTextChanged() { if (!menu.dragging && !holdTimer.running) menu.dragLevel = -1; }
    }

    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        Layout.minimumWidth: 300
        title: "VOLUME"
        detail: menu.muted ? "MUTED" : (menu.dragLevel >= 0 ? menu.dragLevel : menu.level) + "%"
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 10

        // Slider: a click sets the level, a drag follows the pointer.
        Item {
            id: slider
            Layout.fillWidth: true
            implicitHeight: Math.max(14, menu.theme.fontSizePx)

            readonly property real frac: (menu.dragLevel >= 0 ? menu.dragLevel : menu.level) / 100

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                height: 4
                radius: 2
                color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.3)
            }
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(0, Math.min(1, slider.frac)) * parent.width
                height: 4
                radius: 2
                color: menu.muted ? menu.theme.color8 : menu.theme.color4
            }
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                x: Math.max(0, Math.min(1, slider.frac)) * (parent.width - width)
                width: 8
                height: parent.height
                radius: 2
                color: menu.muted ? menu.theme.color8 : menu.theme.foreground
            }

            MouseArea {
                id: sliderMouse
                // Taller than the track so a drag that drifts off it keeps going.
                anchors.fill: parent
                anchors.topMargin: -6
                anchors.bottomMargin: -6
                preventStealing: true
                cursorShape: Qt.PointingHandCursor
                function levelAt(x) { return Math.round(Math.max(0, Math.min(1, x / width)) * 100); }
                onPressed: mouse => {
                    holdTimer.stop();
                    menu.dragging = true;
                    menu.dragLevel = levelAt(mouse.x);
                    menu.sendLevel();
                }
                onPositionChanged: mouse => {
                    if (sliderMouse.pressed) menu.dragLevel = levelAt(mouse.x);
                }
                onReleased: {
                    menu.dragging = false;
                    menu.sendLevel();
                    holdTimer.restart();
                }
                onCanceled: {
                    menu.dragging = false;
                    menu.sendLevel();
                    holdTimer.restart();
                }
                onWheel: wheel => menu.barData.audio(["volume", wheel.angleDelta.y > 0 ? "+" : "-"])
            }
        }

        MenuButton {
            theme: menu.theme
            text: menu.muted ? "UNMUTE" : "MUTE"
            active: menu.muted
            onClicked: menu.barData.audio([menu.muted ? "unmute" : "mute"])
        }
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.22)
    }

    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        title: "OUTPUT"
        detail: menu.barData.audioText.replace(/^AUD /, "")
    }

    Repeater {
        model: menu.listed ? menu.outputs : menu.fallbackOutputs

        Item {
            id: row
            required property var modelData
            readonly property bool current: menu.listed ? Boolean(modelData.active) : modelData.kind === menu.activeKind

            Layout.fillWidth: true
            implicitWidth: rowText.implicitWidth + 16
            implicitHeight: rowText.implicitHeight + 6

            Rectangle {
                anchors.fill: parent
                radius: menu.theme.pillRadius
                color: rowMouse.containsMouse
                    ? Qt.rgba(menu.theme.foreground.r, menu.theme.foreground.g, menu.theme.foreground.b, 0.12)
                    : "transparent"
            }

            Rectangle {
                visible: row.current
                anchors.left: parent.left
                anchors.leftMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                width: 3
                height: Math.max(10, menu.theme.fontSizePx)
                radius: 1
                color: menu.theme.color4
            }

            Text {
                id: rowText
                anchors.left: parent.left
                anchors.leftMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                text: row.modelData.label
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                font.bold: row.current
                color: row.current ? menu.theme.color4 : menu.theme.foreground
            }

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    menu.barData.audio([row.modelData.kind]);
                    menu.refresh();
                }
            }
        }
    }
}
