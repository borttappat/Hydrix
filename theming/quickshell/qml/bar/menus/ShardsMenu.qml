import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs
import qs.bar

// SHARDS dropdown: the running microVMs with their host-side CPU, memory and uptime (as on
// the dashboard). A click on a row focuses its workspace; with the popups suite installed,
// each row also restarts or stops its VM. Its fetchers run only while it is open.
ColumnLayout {
    id: menu

    required property var theme

    signal closeRequested()

    spacing: 6

    property var running: []
    property int stoppedCount: 0
    // Registry key -> { workspace, vmName, label }
    property var registry: ({})
    property var usage: ({})
    property var _prev: null

    function fmtMem(b) {
        if (b === null || b === undefined) return "";
        const m = b / 1048576;
        return m >= 1024 ? (m / 1024).toFixed(1) + "G" : Math.round(m) + "M";
    }

    function fmtUp(s) {
        if (s === null || s === undefined || s < 0) return "";
        const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
        if (d > 0) return d + "d" + h + "h";
        if (h > 0) return h + "h" + m + "m";
        return m + "m";
    }

    function focusVm(key) {
        const r = registry[key];
        if (!r || r.workspace === undefined || r.workspace === null) return;
        Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.focus({ workspace = " + r.workspace + " })"]);
        menu.closeRequested();
    }

    function vmAction(action, key) {
        const r = registry[key] || {};
        Quickshell.execDetached(["hydrix-qs-vm-action", action, key, r.vmName || key, r.label || key]);
        menu.closeRequested();
    }

    FileView {
        path: "/etc/hydrix/vm-registry.json"
        preload: true
        onLoaded: {
            try {
                const raw = JSON.parse(text());
                const out = {};
                for (const k in raw) {
                    out[k] = { workspace: raw[k].workspace, vmName: raw[k].vmName, label: raw[k].label };
                }
                menu.registry = out;
            } catch (e) {}
        }
    }

    Process {
        command: ["hydrix-dash-mvm-status", "--watch"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return;
                try {
                    const d = JSON.parse(line);
                    menu.running = d.running || [];
                    menu.stoppedCount = (d.stopped || []).length;
                    if (!usageProc.running) usageProc.running = true;
                } catch (e) {}
            }
        }
    }

    // CPU is a share of one host core, from the cgroup's CPU time between two samples.
    Process {
        id: usageProc
        command: ["hydrix-dash-vm-usage"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const prev = menu._prev;
                    const next = {};
                    for (const key in data.vms) {
                        const v = data.vms[key];
                        const p = prev && prev.vms[key];
                        const dt = prev ? (data.nowUs - prev.nowUs) * 1000 : 0;
                        let cpu = "", hot = false;
                        if (p && dt > 0 && v.cpuNs !== null && p.cpuNs !== null && v.since === p.since) {
                            const pct = Math.max(0, (v.cpuNs - p.cpuNs) / dt * 100);
                            cpu = Math.round(pct) + "%";
                            hot = pct >= 80;
                        }
                        next[key] = {
                            cpu: cpu,
                            hot: hot,
                            mem: menu.fmtMem(v.memB),
                            up: v.since === null ? "" : menu.fmtUp(Math.floor(data.nowUs / 1000000) - v.since)
                        };
                    }
                    menu._prev = data;
                    menu.usage = next;
                } catch (e) {}
            }
        }
    }

    // A second sample after 1s so CPU shows at once, then one every 3s.
    Timer {
        interval: 1000
        running: true
        onTriggered: if (!usageProc.running) usageProc.running = true
    }

    Timer {
        interval: 3000
        running: true
        repeat: true
        onTriggered: if (!usageProc.running) usageProc.running = true
    }

    TextMetrics { id: cpuW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "100%" }
    TextMetrics { id: memW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "10.0G" }
    TextMetrics { id: upW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "10d23h" }

    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        Layout.minimumWidth: 380
        title: "SHARDS"
        detail: menu.running.length + " running" + (menu.stoppedCount > 0 ? ", " + menu.stoppedCount + " stopped" : "")
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.22)
    }

    Text {
        visible: menu.running.length === 0
        text: "no shards running"
        font.family: menu.theme.fontFamily
        font.pixelSize: menu.theme.fontSizePx
        color: menu.theme.color8
    }

    Repeater {
        model: menu.running

        Item {
            id: row
            required property var modelData
            readonly property string key: modelData.name
            readonly property var use: menu.usage[key] || ({})
            readonly property bool hovered: rowMouse.containsMouse

            Layout.fillWidth: true
            implicitWidth: rowLayout.implicitWidth + 8
            implicitHeight: rowLayout.implicitHeight + 6

            Rectangle {
                anchors.fill: parent
                radius: menu.theme.pillRadius
                color: row.hovered
                    ? Qt.rgba(menu.theme.foreground.r, menu.theme.foreground.g, menu.theme.foreground.b, 0.12)
                    : "transparent"
            }

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: menu.focusVm(row.key)
            }

            RowLayout {
                id: rowLayout
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: 4
                anchors.rightMargin: 4
                spacing: 8

                Rectangle {
                    width: 3
                    height: Math.max(10, menu.theme.fontSizePx)
                    radius: 1
                    color: menu.theme.vmColor(row.key)
                    Layout.alignment: Qt.AlignVCenter
                }
                Text {
                    text: row.key
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    font.bold: true
                    color: menu.theme.foreground
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: row.use.cpu || ""
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: row.use.hot ? menu.theme.color1 : menu.theme.color8
                    horizontalAlignment: Text.AlignRight
                    Layout.minimumWidth: cpuW.width
                }
                Text {
                    text: row.use.mem || ""
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: menu.theme.color8
                    horizontalAlignment: Text.AlignRight
                    Layout.minimumWidth: memW.width
                }
                Text {
                    text: row.use.up || ""
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: menu.theme.color8
                    horizontalAlignment: Text.AlignRight
                    Layout.minimumWidth: upW.width
                }

                Repeater {
                    model: menu.theme.barVmActions ? [
                        { id: "restart", label: "RST" },
                        { id: "stop", label: "STOP" }
                    ] : []

                    Rectangle {
                        id: btn
                        required property var modelData
                        implicitWidth: btnLbl.implicitWidth + 10
                        implicitHeight: btnLbl.implicitHeight + 2
                        radius: menu.theme.pillRadius
                        color: btnMouse.containsMouse
                            ? Qt.rgba(menu.theme.foreground.r, menu.theme.foreground.g, menu.theme.foreground.b, 0.9)
                            : "transparent"
                        border.width: 1
                        border.color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.4)

                        Text {
                            id: btnLbl
                            anchors.centerIn: parent
                            text: btn.modelData.label
                            font.family: menu.theme.fontFamily
                            font.pixelSize: Math.max(9, menu.theme.fontSizePx - 1)
                            color: btnMouse.containsMouse
                                ? menu.theme.color0
                                : (btn.modelData.id === "stop" ? menu.theme.color1 : menu.theme.foreground)
                        }

                        MouseArea {
                            id: btnMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: menu.vmAction(btn.modelData.id, row.key)
                        }
                    }
                }
            }
        }
    }
}
