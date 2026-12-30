import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs
import qs.bar

// CPU or RAM dropdown: the dashboard's 2-minute history graph (host total behind, one line
// per VM) and the current value of each. Frames come from the dashboard's collector through
// $XDG_RUNTIME_DIR/hydrix-graph-history.json; without a fresh one (dashboard off) the menu
// runs its own collector while open.
ColumnLayout {
    id: menu

    required property var theme
    // "cpu" or "ram"
    property string mode: "cpu"

    signal closeRequested()

    spacing: 6

    property var hist: ({})
    property bool ownCollector: false
    property string loadavg: ""
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
    readonly property bool isCpu: mode === "cpu"

    readonly property var rawSeries: (isCpu ? hist.cpu_series : hist.ram_series) || []
    readonly property var series: {
        const _rev = theme.walRevision;
        const _ov = theme.focusOverride;
        const out = [];
        for (let i = 0; i < rawSeries.length; i++) {
            const s = rawSeries[i];
            out.push({ id: s.id, color: theme.vmColor(s.id), values: s.values || [], cur: s.cur_fmt || "" });
        }
        return out;
    }

    function fresh(d) {
        return d && d.ts !== undefined && (Date.now() / 1000 - d.ts) < 10;
    }

    FileView {
        id: frameFile
        path: menu.runtimeDir + "/hydrix-graph-history.json"
        preload: true
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            if (menu.ownCollector) return;
            try {
                const d = JSON.parse(text());
                if (menu.fresh(d)) menu.hist = d;
            } catch (e) {}
        }
    }

    // Falls back to its own collector once the shared frame goes missing or stale.
    Timer {
        interval: 2500
        running: !menu.ownCollector
        repeat: true
        triggeredOnStart: false
        onTriggered: if (!menu.fresh(menu.hist)) menu.ownCollector = true
    }

    Process {
        command: ["env", "HYDRIX_GRAPH_OUT=", "hydrix-dash-graph-history"]
        running: menu.ownCollector
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return;
                try { menu.hist = JSON.parse(line); } catch (e) {}
            }
        }
    }

    FileView {
        id: loadFile
        path: "/proc/loadavg"
        preload: menu.isCpu
        onLoaded: {
            const p = text().trim().split(/\s+/);
            menu.loadavg = p.length >= 3 ? p.slice(0, 3).join(" ") : "";
        }
    }

    Timer {
        interval: 5000
        running: menu.isCpu
        repeat: true
        onTriggered: loadFile.reload()
    }

    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        title: menu.isCpu ? "CPU" : "RAM"
        detail: menu.isCpu
            ? ((menu.loadavg !== "" ? "load " + menu.loadavg + "  " : "")
               + (menu.hist.cpu_avg !== undefined ? menu.hist.cpu_avg + "%" : "")
               + "  pk " + (menu.hist.cpu_peak_fmt || "20%"))
            : ((menu.hist.ram_used_fmt || "0M") + "/" + (menu.hist.ram_total_fmt || "0M")
               + " (" + (menu.hist.ram_pct || 0) + "%)")
    }

    HistoryGraph {
        theme: menu.theme
        Layout.fillWidth: true
        Layout.preferredWidth: 400
        Layout.preferredHeight: menu.theme.graphHeight + 4
        totalValues: (menu.isCpu ? menu.hist.cpu_total : menu.hist.ram_total) || []
        series: menu.series
    }

    Text {
        visible: menu.hist.ts === undefined && !menu.ownCollector
        text: "waiting for samples"
        font.family: menu.theme.fontFamily
        font.pixelSize: menu.theme.fontSizePx
        color: menu.theme.color8
    }

    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 1
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.22)
    }

    // Host first, then each graphed VM with its current value.
    GridLayout {
        Layout.fillWidth: true
        columns: 2
        columnSpacing: 18
        rowSpacing: 2

        Repeater {
            model: [{ id: "host", color: menu.theme.vmColor("host"),
                      cur: (menu.isCpu ? menu.hist.host_cpu_fmt : menu.hist.ram_host_fmt) || "" }]
                .concat(menu.series)

            RowLayout {
                required property var modelData
                Layout.fillWidth: true
                spacing: 6

                Rectangle {
                    width: 3
                    height: Math.max(10, menu.theme.fontSizePx)
                    radius: 1
                    color: modelData.color
                    Layout.alignment: Qt.AlignVCenter
                }
                Text {
                    text: modelData.id
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    font.bold: modelData.id === "host"
                    color: menu.theme.foreground
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: modelData.cur
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: menu.theme.color8
                    horizontalAlignment: Text.AlignRight
                }
            }
        }
    }
}
