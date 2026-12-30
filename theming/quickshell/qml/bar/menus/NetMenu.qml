import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs
import qs.bar

// WIFI dropdown: the router's WiFi (switch to a network it already knows) and each VM
// network's route: on or off its exit node, or onto another node. Router state comes from
// hydrix-dash-router-stats, which also refreshes the shared snapshot this reads the routes
// from; the exit nodes from the router's NODES.
ColumnLayout {
    id: menu

    required property var theme

    signal closeRequested()

    spacing: 8

    readonly property string routerCache: "/tmp/hydrix-router-all.json"
    property var wifi: ({ current: "", connections: [], pending: 0 })
    // network -> "wg-<node>" | "direct" | "blocked"
    property var routes: ({})
    // "wg-<node>" -> { location, cls }
    property var tunnels: ({})
    property var nodes: []
    property var running: ({})
    // task slot network -> registry key
    property var slotKeys: ({})
    property string expanded: ""
    property string busy: ""

    readonly property var networks: Object.keys(routes).sort()

    function routeLabel(r) {
        if (!r) return "";
        if (r === "direct" || r === "blocked") return r;
        return r.replace(/^wg-/, "");
    }

    function isRunning(net) {
        return Boolean(running[net] || running[slotKeys[net] || ""]);
    }

    function setRoute(net, target) {
        busy = net;
        expanded = "";
        Quickshell.execDetached(["hydrix-dash-vpn-toggle", net, target]);
        busyTimer.restart();
    }

    function refresh() {
        if (!routerProc.running) routerProc.running = true;
    }

    Process {
        id: routerProc
        command: ["hydrix-dash-router-stats"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try { menu.wifi = JSON.parse(text.trim()); } catch (e) {}
                snapshot.reload();
            }
        }
    }

    FileView {
        id: snapshot
        path: menu.routerCache
        preload: true
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            try {
                const all = JSON.parse(text());
                menu.routes = all.vpn || {};
                const t = {};
                const wg = all.wg || [];
                for (let i = 0; i < wg.length; i++) {
                    const h = wg[i].handshake;
                    t[wg[i].iface] = {
                        location: wg[i].location || wg[i].endpoint || "",
                        cls: h < 0 ? "dead" : (h < 180 ? "active" : "stale")
                    };
                }
                menu.tunnels = t;
                menu.busy = "";
            } catch (e) {}
        }
    }

    Process {
        command: ["sh", "-c", "printf 'NODES\\n' | socat -T5 - VSOCK-CONNECT:200:14506"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const n = JSON.parse(text.trim());
                    if (Array.isArray(n)) menu.nodes = n;
                } catch (e) {}
            }
        }
    }

    Process {
        command: ["hydrix-dash-mvm-status"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text.trim());
                    const r = {};
                    const run = d.running || [];
                    for (let i = 0; i < run.length; i++) r[run[i].name] = true;
                    menu.running = r;
                } catch (e) {}
            }
        }
    }

    FileView {
        path: "/etc/hydrix/vm-registry.json"
        preload: true
        onLoaded: {
            try {
                const reg = JSON.parse(text());
                const m = {};
                for (const k in reg) if (reg[k].taskSlot) m[reg[k].taskSlot] = k;
                menu.slotKeys = m;
            } catch (e) {}
        }
    }

    Timer {
        interval: 10000
        running: true
        repeat: true
        onTriggered: menu.refresh()
    }

    // A route change that never shows up in the snapshot stops looking busy.
    Timer {
        id: busyTimer
        interval: 25000
        onTriggered: menu.busy = ""
    }

    // ── WiFi ────────────────────────────────────────────────────────────────
    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        Layout.minimumWidth: 400
        title: "WIFI"
        detail: menu.wifi.current || "not connected"
    }

    Repeater {
        model: menu.wifi.connections || []

        Item {
            id: wrow
            required property var modelData
            readonly property bool current: modelData.ssid === menu.wifi.current
            readonly property bool canSwitch: !current && menu.theme.barWifiUp !== ""

            Layout.fillWidth: true
            implicitWidth: ssidText.implicitWidth + 30
            implicitHeight: ssidText.implicitHeight + 6

            Rectangle {
                anchors.fill: parent
                radius: menu.theme.pillRadius
                color: wrow.canSwitch && wMouse.containsMouse
                    ? Qt.rgba(menu.theme.foreground.r, menu.theme.foreground.g, menu.theme.foreground.b, 0.12)
                    : "transparent"
            }
            Rectangle {
                visible: wrow.current
                anchors.left: parent.left
                anchors.leftMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                width: 3
                height: Math.max(10, menu.theme.fontSizePx)
                radius: 1
                color: menu.theme.color4
            }
            Text {
                id: ssidText
                anchors.left: parent.left
                anchors.leftMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                text: wrow.modelData.ssid
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                font.bold: wrow.current
                color: wrow.current ? menu.theme.color4
                    : (wrow.modelData.connected === false ? menu.theme.color8 : menu.theme.foreground)
            }
            Text {
                anchors.right: parent.right
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                visible: wrow.modelData.connected === false
                text: "never joined"
                font.family: menu.theme.fontFamily
                font.pixelSize: Math.max(9, menu.theme.fontSizePx - 1)
                color: menu.theme.color8
            }
            MouseArea {
                id: wMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: wrow.canSwitch
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    Quickshell.execDetached(["sh", "-c", menu.theme.barWifiUp + ' "$1"', "sh", wrow.modelData.ssid]);
                    menu.closeRequested();
                }
            }
        }
    }

    Text {
        visible: (menu.wifi.pending || 0) > 0
        text: menu.wifi.pending + " unsaved, keep them with: hydrix wifi pull"
        font.family: menu.theme.fontFamily
        font.pixelSize: Math.max(9, menu.theme.fontSizePx - 1)
        color: menu.theme.color1
    }

    // ── Exit nodes ──────────────────────────────────────────────────────────
    Rectangle {
        visible: menu.networks.length > 0
        Layout.fillWidth: true
        implicitHeight: 1
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.22)
    }

    MenuHeader {
        visible: menu.networks.length > 0
        theme: menu.theme
        Layout.fillWidth: true
        title: "EXIT NODES"
        detail: menu.nodes.length > 0 ? menu.nodes.length + " nodes" : ""
    }

    Repeater {
        model: menu.networks

        ColumnLayout {
            id: nrow
            required property var modelData
            readonly property string net: modelData
            readonly property string route: menu.routes[net] || ""
            readonly property bool onNode: /^wg-/.test(route)
            readonly property var tunnel: menu.tunnels[route] || null
            readonly property bool up: menu.isRunning(net)
            readonly property bool isBusy: menu.busy === net

            Layout.fillWidth: true
            spacing: 4

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Rectangle {
                    width: 3
                    height: Math.max(10, menu.theme.fontSizePx)
                    radius: 1
                    color: menu.theme.vmColor(menu.slotKeys[nrow.net] || nrow.net)
                    opacity: nrow.up ? 1.0 : 0.35
                    Layout.alignment: Qt.AlignVCenter
                }
                Text {
                    text: nrow.net
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    font.bold: nrow.up
                    color: nrow.up ? menu.theme.foreground : menu.theme.color8
                    Layout.preferredWidth: netW.width
                    elide: Text.ElideRight
                }
                Text {
                    text: nrow.isBusy ? "switching..."
                        : menu.routeLabel(nrow.route) + (nrow.tunnel && nrow.tunnel.location ? "  " + nrow.tunnel.location : "")
                    font.family: menu.theme.fontFamily
                    font.pixelSize: menu.theme.fontSizePx
                    color: nrow.route === "blocked" ? menu.theme.color1
                        : (nrow.tunnel ? menu.theme.nodeColor(nrow.tunnel.cls) : menu.theme.color8)
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                MenuButton {
                    theme: menu.theme
                    text: "NODE"
                    active: menu.expanded === nrow.net
                    available: menu.nodes.length > 0 && !nrow.isBusy
                    onClicked: menu.expanded = menu.expanded === nrow.net ? "" : nrow.net
                }
                MenuButton {
                    theme: menu.theme
                    text: nrow.onNode ? "ON" : "OFF"
                    active: nrow.onNode
                    available: !nrow.isBusy && nrow.route !== "blocked"
                    onClicked: menu.setRoute(nrow.net, nrow.onNode ? "off" : "on")
                }
            }

            // Node picker: every node the router has, the current one lit.
            Flow {
                visible: menu.expanded === nrow.net
                Layout.fillWidth: true
                Layout.preferredWidth: 380
                Layout.leftMargin: 11
                spacing: 4

                Repeater {
                    model: menu.nodes

                    MenuButton {
                        required property var modelData
                        theme: menu.theme
                        text: modelData.node
                        active: nrow.route === "wg-" + modelData.node
                        textColor: modelData.up === false ? menu.theme.color8 : menu.theme.foreground
                        onClicked: menu.setRoute(nrow.net, modelData.node)
                    }
                }
            }
        }
    }

    TextMetrics { id: netW; font.family: menu.theme.fontFamily; font.pixelSize: menu.theme.fontSizePx; text: "pentest-task1" }
}
