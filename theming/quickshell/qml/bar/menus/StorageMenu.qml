import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs
import qs.bar

// FS dropdown: where the Hydrix disk space goes, from /run/hydrix-storage/usage.json
// (hydrix-storage-usage, a root service): the filesystem as one stacked bar of the host
// store, tier stores, store views, caches and VM directories, then each VM with its
// generations. Sizes are unique bytes: a hardlinked file counts once, where first seen.
//   {"ts", "fs": {"size","used","avail"}, "parts": [{"id","label","bytes"}],
//    "vms": [{"name","bytes","gens","home"}]}
ColumnLayout {
    id: menu

    required property var theme

    signal closeRequested()

    spacing: 8

    property var info: null
    property bool refreshing: false
    // The measurement time before REFRESH: a newer one ends the refresh.
    property real refreshFrom: 0
    property real now: Date.now() / 1000
    readonly property string refreshPath: "/run/hydrix-storage/refresh"

    readonly property var partColors: [theme.color4, theme.color2, theme.color3, theme.color5, theme.color6, theme.color1, theme.color7]
    readonly property real fsSize: info && info.fs ? info.fs.size : 0
    readonly property real fsUsed: info && info.fs ? info.fs.used : 0
    // The parts, then whatever else is used on the filesystem.
    readonly property var segments: {
        if (!info) return [];
        const parts = info.parts || [];
        const out = [];
        let sum = 0;
        for (let i = 0; i < parts.length; i++) {
            out.push({ label: parts[i].label, bytes: parts[i].bytes, color: partColors[i % partColors.length] });
            sum += parts[i].bytes;
        }
        if (fsUsed > sum) out.push({ label: "other", bytes: fsUsed - sum, color: theme.color8 });
        return out;
    }
    readonly property var vms: info && info.vms ? info.vms.slice().sort((a, b) => b.bytes - a.bytes) : []
    readonly property real vmMax: vms.length > 0 ? Math.max(1, vms[0].bytes) : 1

    function fmt(b) {
        const g = b / 1073741824;
        if (g >= 100) return Math.round(g) + "G";
        if (g >= 1) return g.toFixed(1) + "G";
        return Math.round(b / 1048576) + "M";
    }

    function ago(s) {
        if (s < 90) return "just now";
        if (s < 5400) return Math.round(s / 60) + "m ago";
        return Math.round(s / 3600) + "h ago";
    }

    FileView {
        id: file
        path: "/run/hydrix-storage/usage.json"
        preload: true
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                menu.info = JSON.parse(text());
                if (menu.info.ts > menu.refreshFrom) menu.refreshing = false;
            } catch (e) {}
        }
    }

    // The service replaces the file, which a watch can miss: poll while measuring.
    Timer {
        interval: 3000
        running: menu.refreshing
        repeat: true
        onTriggered: file.reload()
    }

    Timer {
        interval: 30000
        running: true
        repeat: true
        onTriggered: menu.now = Date.now() / 1000
    }

    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        Layout.minimumWidth: 380
        title: "STORAGE"
        detail: menu.fsSize > 0
            ? menu.fmt(menu.fsUsed) + "/" + menu.fmt(menu.fsSize) + " (" + Math.round(menu.fsUsed * 100 / menu.fsSize) + "%)"
            : ""
    }

    Text {
        visible: !menu.info
        text: "no storage data yet"
        font.family: menu.theme.fontFamily
        font.pixelSize: menu.theme.fontSizePx
        color: menu.theme.color8
    }

    // The whole filesystem: one segment per part, free space as the empty track.
    Rectangle {
        visible: menu.fsSize > 0
        Layout.fillWidth: true
        implicitHeight: 10
        radius: 2
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.18)
        clip: true

        Row {
            anchors.fill: parent

            Repeater {
                model: menu.segments

                Rectangle {
                    required property var modelData
                    width: menu.fsSize > 0 ? parent.width * modelData.bytes / menu.fsSize : 0
                    height: parent.height
                    color: modelData.color
                }
            }
        }
    }

    GridLayout {
        visible: menu.segments.length > 0
        Layout.fillWidth: true
        columns: 2
        columnSpacing: 18
        rowSpacing: 2

        Repeater {
            model: menu.segments.concat(menu.fsSize > 0
                ? [{ label: "free", bytes: menu.info.fs.avail, color: "transparent" }] : [])

            RowLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 6

                Rectangle {
                    width: 8
                    height: 8
                    radius: 1
                    color: modelData.color
                    border.width: modelData.label === "free" ? 1 : 0
                    border.color: menu.theme.color8
                    Layout.alignment: Qt.AlignVCenter
                }
                Text {
                    text: modelData.label
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: menu.theme.foreground
                    Layout.fillWidth: true
                }
                Text {
                    text: menu.fmt(modelData.bytes)
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: menu.theme.color8
                }
            }
        }
    }

    Rectangle {
        visible: menu.vms.length > 0
        Layout.fillWidth: true
        implicitHeight: 1
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.22)
    }

    MenuHeader {
        visible: menu.vms.length > 0
        theme: menu.theme
        Layout.fillWidth: true
        title: "MICROVMS"
        detail: menu.vms.length + " dirs"
    }

    TextMetrics { id: nameW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "pentest-task1" }
    TextMetrics { id: sizeW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "100.0G" }
    TextMetrics { id: genW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "99 gens" }

    Repeater {
        model: menu.vms

        RowLayout {
            id: vmRow
            required property var modelData
            Layout.fillWidth: true
            spacing: 8

            Rectangle {
                width: 3
                height: Math.max(10, menu.theme.fontSizePx)
                radius: 1
                color: menu.theme.vmColor(vmRow.modelData.name.replace(/^microvm-/, ""))
                Layout.alignment: Qt.AlignVCenter
            }
            Text {
                text: vmRow.modelData.name.replace(/^microvm-/, "")
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                color: menu.theme.foreground
                elide: Text.ElideRight
                Layout.preferredWidth: nameW.width
            }
            // Size against the largest VM; the encrypted home's share darker.
            Rectangle {
                Layout.fillWidth: true
                Layout.minimumWidth: 80
                implicitHeight: 5
                radius: 2
                color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.18)

                Rectangle {
                    width: parent.width * vmRow.modelData.bytes / menu.vmMax
                    height: parent.height
                    radius: 2
                    color: menu.theme.vmColor(vmRow.modelData.name.replace(/^microvm-/, ""))
                    opacity: 0.85
                }
                Rectangle {
                    visible: (vmRow.modelData.home || 0) > 0
                    width: parent.width * (vmRow.modelData.home || 0) / menu.vmMax
                    height: parent.height
                    radius: 2
                    color: menu.theme.color0
                    opacity: 0.45
                }
            }
            Text {
                text: (vmRow.modelData.gens || 0) + " gens"
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                color: menu.theme.color8
                horizontalAlignment: Text.AlignRight
                Layout.minimumWidth: genW.width
            }
            Text {
                text: menu.fmt(vmRow.modelData.bytes)
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                color: menu.theme.foreground
                horizontalAlignment: Text.AlignRight
                Layout.minimumWidth: sizeW.width
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Text {
            text: menu.refreshing ? "measuring..."
                : (menu.info ? "measured " + menu.ago(menu.now - menu.info.ts) : "not measured yet")
            font.family: menu.theme.fontFamily
            font.pixelSize: Math.max(9, menu.theme.fontSizePx - 1)
            color: menu.theme.color8
            Layout.fillWidth: true
        }
        MenuButton {
            theme: menu.theme
            text: "REFRESH"
            available: !menu.refreshing
            onClicked: {
                menu.refreshFrom = menu.info ? menu.info.ts : 0;
                menu.refreshing = true;
                Quickshell.execDetached(["sh", "-c", 'date +%s > "$1"', "sh", menu.refreshPath]);
            }
        }
    }
}
