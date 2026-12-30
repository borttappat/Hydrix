import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Hyprland
import qs
import qs.bar.menus

// Renders either monobar (single top bar), dualbar top, or dualbar bottom.
// The island-pill layout and its color semantics.
Item {
    id: barView

    required property var theme
    required property var barData
    property var hyprMonitor: null
    property int pillHeight: 0
    // "mono", "top", or "bottom"
    property string variant: "mono"

    readonly property bool isMono: variant === "mono"
    readonly property bool isBottom: variant === "bottom"

    // Sorted Hyprland workspaces for the workspaces pill.
    readonly property var sortedWorkspaces: {
        const vals = Hyprland.workspaces ? Hyprland.workspaces.values : [];
        const list = [];
        for (let i = 0; i < vals.length; i++) {
            const w = vals[i];
            if (w && w.id > 0) list.push(w);
        }
        list.sort((a, b) => a.id - b.id);
        return list;
    }

    readonly property int activeWsId: {
        if (hyprMonitor && hyprMonitor.activeWorkspace) return hyprMonitor.activeWorkspace.id;
        if (Hyprland.focusedWorkspace) return Hyprland.focusedWorkspace.id;
        return -1;
    }

    // Dropdown menus (hydrix.quickshell.bar.menus): at most one open per bar window.
    property string openMenu: ""
    property Item menuAnchor: null
    readonly property var hostWindow: QsWindow.window
    readonly property var menuComponents: ({
        shards: shardsMenu,
        cpu: cpuMenu,
        ram: ramMenu,
        vol: volMenu,
        pwr: pwrMenu,
        fs: fsMenu,
        net: netMenu
    })

    // A second click on the open pill closes its menu; another pill's click swaps menus.
    // False when menus are off, so the pill can keep its plain click.
    function toggleMenu(name, item) {
        if (!theme.barMenus) return false;
        if (openMenu === name && !dropdown.closing) {
            dropdown.requestClose();
            return true;
        }
        openMenu = "";
        menuAnchor = null;
        Qt.callLater(() => {
            barView.openMenu = name;
            barView.menuAnchor = item;
        });
        return true;
    }

    BarDropdown {
        id: dropdown
        theme: barView.theme
        barWindow: barView.hostWindow
        anchorItem: barView.menuAnchor
        upward: barView.isBottom
        content: barView.menuComponents[barView.openMenu] || null
        onDismissed: {
            barView.openMenu = "";
            barView.menuAnchor = null;
        }
    }

    Component { id: shardsMenu; ShardsMenu { theme: barView.theme } }
    Component { id: cpuMenu; ResourceMenu { theme: barView.theme; mode: "cpu" } }
    Component { id: ramMenu; ResourceMenu { theme: barView.theme; mode: "ram" } }
    Component { id: volMenu; AudioMenu { theme: barView.theme; barData: barView.barData } }
    Component { id: pwrMenu; PowerMenu { theme: barView.theme; barData: barView.barData } }
    Component { id: fsMenu; StorageMenu { theme: barView.theme } }
    Component { id: netMenu; NetMenu { theme: barView.theme } }

    // Spacer between pill groups (invisible group gap).
    component Sep: Item {
        property bool shown: true
        visible: shown
        implicitWidth: visible ? 10 : 0
        implicitHeight: 1
    }

    RowLayout {
        anchors.fill: parent
        anchors.topMargin: theme.gaps
        anchors.bottomMargin: theme.gaps
        anchors.leftMargin: theme.gaps
        anchors.rightMargin: theme.gaps
        spacing: 0

        // ── LEFT SIDE ───────────────────────────────────────────────────────
        Row {
            visible: !barView.isBottom
            spacing: theme.pillHMargin * 2
            Layout.alignment: Qt.AlignVCenter

            // Workspaces island pill (#workspaces)
            Item {
                id: wsPill
                visible: barView.sortedWorkspaces.length > 0
                implicitWidth: wsRow.implicitWidth
                implicitHeight: wsRow.implicitHeight

                Rectangle {
                    anchors.fill: parent
                    radius: theme.pillRadius
                    color: Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.pillOpacity)
                    visible: !theme.shadowEnabled
                }

                Loader {
                    active: theme.shadowEnabled
                    anchors.fill: parent
                    sourceComponent: Item {
                        anchors.fill: parent
                        Rectangle {
                            id: wsShadowSrc
                            anchors.fill: parent
                            radius: theme.pillRadius
                            color: Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.pillOpacity)
                            layer.enabled: true
                            visible: false
                        }
                        MultiEffect {
                            anchors.fill: wsShadowSrc
                            source: wsShadowSrc
                            shadowEnabled: true
                            shadowColor: Qt.rgba(0, 0, 0, theme.barShadowAlpha)
                            shadowBlur: 0.4
                            shadowHorizontalOffset: 0
                            shadowVerticalOffset: 1
                        }
                    }
                }

                Row {
                    id: wsRow
                    spacing: 0

                    Repeater {
                        model: barView.sortedWorkspaces

                        Item {
                            id: wsBtn
                            required property var modelData
                            required property int index

                            readonly property bool isActive: modelData.id === barView.activeWsId
                            readonly property bool isFirst: index === 0
                            readonly property bool isLast: index === barView.sortedWorkspaces.length - 1

                            implicitWidth: wsLbl.implicitWidth + 24
                            implicitHeight: barView.pillHeight > 0 ? barView.pillHeight : (wsLbl.implicitHeight + theme.pillPadTop + theme.pillPadBottom)

                            Rectangle {
                                anchors.fill: parent
                                radius: (wsBtn.isFirst || wsBtn.isLast) ? theme.pillRadius : 0
                                color: wsMouse.containsMouse
                                    ? Qt.rgba(theme.foreground.r, theme.foreground.g, theme.foreground.b, 0.9)
                                    : "transparent"
                            }

                            Text {
                                id: wsLbl
                                anchors.centerIn: parent
                                text: modelData.name || String(modelData.id)
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                color: wsMouse.containsMouse
                                    ? theme.color0
                                    : (wsBtn.isActive ? theme.color4 : theme.foreground)
                            }

                            Rectangle {
                                visible: !wsBtn.isLast
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 1
                                color: Qt.rgba(theme.foreground.r, theme.foreground.g, theme.foreground.b, 0.2)
                            }

                            MouseArea {
                                id: wsMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: modelData.activate()
                            }
                        }
                    }
                }
            }

            // Host network gate (hydrix isolate), when hostNetwork.enable.
            BarPill {
                readonly property bool online: barView.barData.hostNet === "online"
                theme: barView.theme
                text: barView.barData.hostNet === "" ? "" : (online ? "HOST ONLINE" : "HOST OFFLINE")
                textColor: online ? theme.color4 : theme.foreground
                stateClass: online ? "active" : ""
                demoStamp: barView.barData.demoStamp
                onClicked: barView.barData.runCmd(["hydrix-bar-hostnet", "toggle"])
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.wsDesc
                textColor: theme.color4
                demoStamp: barView.barData.demoStamp
                onClicked: barView.barData.runCmd(["hydrix-bar-ws-desc", "focus"])
            }

            Item {
                visible: barView.barData.wsDesc !== "" && barView.barData.focusText !== ""
                width: 10
                height: 1
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.focusText
                textColor: theme.color4
                stateClass: barView.barData.focusText !== "" ? "active" : ""
                demoStamp: barView.barData.demoStamp
            }
        }

        // Dualbar bottom-left: the focused workspace's VM (the monobar shows these on the right)
        Row {
            visible: barView.isBottom
            spacing: theme.pillHMargin * 2
            Layout.alignment: Qt.AlignVCenter

            BarPill {
                theme: barView.theme
                text: barView.barData.vm.cpu
                textColor: barView.barData.vm.cpuHigh ? theme.color1 : theme.color6
                stateClass: barView.barData.vm.cpuHigh ? "high" : ""
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.vm.ram
                textColor: barView.barData.vm.ramHigh ? theme.color1 : theme.color6
                stateClass: barView.barData.vm.ramHigh ? "high" : ""
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.vm.fsHigh
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.vm.syncdev
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.vm.syncstg
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }
        }

        Item { Layout.fillWidth: true }

        // ── RIGHT SIDE (MONOBAR & DUALBAR TOP) ──────────────────────────────
        Row {
            visible: !barView.isBottom
            spacing: theme.pillHMargin * 2
            Layout.alignment: Qt.AlignVCenter

            BarPill {
                theme: barView.theme
                text: barView.barData.pomoText
                textColor: theme.color4
                stateClass: barView.barData.pomoText !== "" ? "active" : ""
                demoStamp: barView.barData.demoStamp
                onClicked: barView.barData.runCmd(["pomo"])
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.slow.sync
                textColor: theme.color1
                stateClass: barView.barData.slow.sync !== "" ? "active" : ""
                demoStamp: barView.barData.demoStamp
            }

            Sep { shown: barView.barData.pomoText !== "" || barView.barData.slow.sync !== "" }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.slow.gitMono : barView.barData.slow.git
                textColor: (barView.isMono || barView.barData.slow.gitActive) ? theme.color4 : theme.foreground
                stateClass: barView.barData.slow.gitActive ? "active" : ""
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                id: shardsPill
                theme: barView.theme
                text: barView.barData.shardsText
                stateClass: barView.barData.shardsText !== "" ? "active" : ""
                menuOpen: barView.openMenu === "shards"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("shards", shardsPill)
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.vmsText
                demoStamp: barView.barData.demoStamp
            }

            Sep { shown: (barView.isMono ? barView.barData.slow.gitMono : barView.barData.slow.git) !== "" || barView.barData.shardsText !== "" || barView.barData.vmsText !== "" }

            BarPill {
                id: volPill
                theme: barView.theme
                text: barView.barData.volPill
                menuOpen: barView.openMenu === "vol"
                demoStamp: barView.barData.demoStamp
                onClicked: if (!barView.toggleMenu("vol", volPill)) barView.barData.audio(["toggle"])
                onScrollUp: barView.barData.audio(["volume", "+"])
                onScrollDown: barView.barData.audio(["volume", "-"])
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.sys.bt
                textColor: theme.color4
                stateClass: barView.barData.sys.bt !== "" ? "connected" : ""
                demoStamp: barView.barData.demoStamp
            }

            Sep { shown: barView.barData.volPill !== "" || barView.barData.sys.bt !== "" }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.sys.tempMono : barView.barData.sys.temp
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                id: cpuPill
                theme: barView.theme
                text: barView.barData.sys.cpu
                filled: Boolean(barView.barData.sys.cpuHigh)
                fillColor: theme.color1
                stateClass: barView.barData.sys.cpuHigh ? "high" : ""
                menuOpen: barView.openMenu === "cpu"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("cpu", cpuPill)
            }

            BarPill {
                id: ramPill
                theme: barView.theme
                text: barView.barData.sys.mem
                filled: Boolean(barView.barData.sys.memHigh)
                fillColor: theme.color1
                stateClass: barView.barData.sys.memHigh ? "high" : ""
                menuOpen: barView.openMenu === "ram"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("ram", ramPill)
            }

            Sep {}

            BarPill {
                id: fsPill
                theme: barView.theme
                text: barView.barData.sys.disk
                menuOpen: barView.openMenu === "fs"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("fs", fsPill)
            }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.sys.uptimeMono : barView.barData.sys.uptime
                demoStamp: barView.barData.demoStamp
            }

            // Monobar only: the focused VM and the network (the dualbar's bottom bar)
            Sep { shown: barView.isMono && barView.barData.vm.online }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.vm.cpu : ""
                textColor: barView.barData.vm.cpuHigh ? theme.color1 : theme.color6
                stateClass: barView.barData.vm.cpuHigh ? "high" : ""
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.vm.ram : ""
                textColor: barView.barData.vm.ramHigh ? theme.color1 : theme.color6
                stateClass: barView.barData.vm.ramHigh ? "high" : ""
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.vm.fsHigh : ""
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.vm.syncdev : ""
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.vm.syncstg : ""
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }

            BarPill {
                theme: barView.theme
                text: barView.isMono ? barView.barData.vm.tun : ""
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }

            Sep { shown: (barView.isMono && barView.barData.wifi.text !== "") || barView.barData.slow.gc !== "" }

            BarPill {
                id: wifiPillMono
                theme: barView.theme
                text: barView.isMono ? barView.barData.wifi.text : ""
                textColor: barView.barData.wifi.unsaved ? theme.color1 : theme.color6
                stateClass: barView.barData.wifi.unsaved ? "unsaved" : ""
                tooltipText: barView.barData.wifi.tooltip
                menuOpen: barView.openMenu === "net"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("net", wifiPillMono)
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.slow.gc
                textColor: theme.color1
                stateClass: barView.barData.slow.gc !== "" ? "unsaved" : ""
                tooltipText: barView.barData.slow.gcTooltip
                demoStamp: barView.barData.demoStamp
            }

            Sep { shown: barView.barData.pwrPill !== "" }

            BarPill {
                id: pwrPillMono
                theme: barView.theme
                text: barView.barData.pwrPill
                textColor: barView.barData.sys.batteryMonoClass !== "" ? theme.color4 : theme.foreground
                stateClass: barView.barData.sys.batteryMonoClass
                flashing: barView.barData.sys.batteryMonoClass === "flashing"
                menuOpen: barView.openMenu === "pwr"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("pwr", pwrPillMono)
            }

            Sep {}

            BarPill {
                theme: barView.theme
                text: barView.barData.clockText
                demoStamp: barView.barData.demoStamp
                onClicked: barView.barData.runCmd(["hydrix-bar-wlsunset-toggle"])
            }
        }

        // ── RIGHT SIDE (DUALBAR BOTTOM): network ─────────────────────────────
        Row {
            visible: barView.isBottom
            spacing: theme.pillHMargin * 2
            Layout.alignment: Qt.AlignVCenter

            BarPill {
                id: wifiPillBottom
                theme: barView.theme
                text: barView.barData.wifi.text
                textColor: barView.barData.wifi.unsaved ? theme.color1 : theme.color6
                stateClass: barView.barData.wifi.unsaved ? "unsaved" : ""
                tooltipText: barView.barData.wifi.tooltip
                menuOpen: barView.openMenu === "net"
                demoStamp: barView.barData.demoStamp
                onClicked: barView.toggleMenu("net", wifiPillBottom)
            }

            BarPill {
                theme: barView.theme
                text: barView.barData.vm.tun
                textColor: theme.color6
                demoStamp: barView.barData.demoStamp
            }
        }
    }
}
