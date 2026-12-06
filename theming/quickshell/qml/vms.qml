import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven VM Control Deck (Mod+M).
// Left pane: filterable VM list (f to filter).
// Right pane: contextual VM actions whose output is sent straight to
// hydrix-glitch notifications and the Mod+Shift+N notification center.
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property bool hyprLua: (Quickshell.env("HYDRIX_QS_HYPR_LUA") || "1") === "1"
    readonly property string vmActionBin: Quickshell.env("HYDRIX_QS_VM_ACTION") || "hydrix-qs-vm-action"

    property var vms: []
    property string query: ""
    property bool filtering: false
    property bool promptingApp: false
    property string appInput: ""
    // 0 = VM list, 1 = Action deck
    property int activePane: 0
    property int selectedIndex: 0
    property int actionIndex: 0
    property string selectedKey: ""
    property string statusMsg: ""
    property var pendingLaunch: null

    readonly property var filteredVms: {
        const q = query.trim().toLowerCase();
        if (q === "") return vms;
        const out = [];
        for (let i = 0; i < vms.length; i++) {
            const v = vms[i];
            const hay = (v.key + " " + v.label + " " + v.vmName + (v.ws !== null ? (" ws" + v.ws) : "")).toLowerCase();
            if (hay.indexOf(q) >= 0) out.push(v);
        }
        return out;
    }

    readonly property var selectedVm: (filteredVms.length > 0 && selectedIndex >= 0 && selectedIndex < filteredVms.length)
        ? filteredVms[selectedIndex] : null

    readonly property var vmActions: {
        const v = selectedVm;
        if (!v) return [];
        const vpnNext = v.vpn === "on" ? "off" : "on";
        const vpnDesc = v.vpn === "on"
            ? "Route direct (currently VPN on)"
            : (v.vpn === "off" ? "Route via exit node (currently direct)" : "Toggle exit-node routing");

        if (v.running) {
            const list = [];
            if (v.ws !== null) {
                list.push({ id: "focus", key: "Enter", name: "Focus workspace", desc: "Jump to WS " + v.ws, tone: "accent" });
            }
            list.push({ id: "terminal", key: "a", name: "Launch terminal", desc: "shard app " + v.key + " " + themeObj.launcherTerminal, tone: "ok" });
            list.push({ id: "app", key: "A", name: "Run custom app...", desc: "Prompt for command via shard app", tone: "ok" });
            list.push({ id: "stop", key: "S", name: "Stop VM", desc: "shard stop (output -> notify)", tone: "danger" });
            list.push({ id: "restart", key: "R", name: "Restart VM", desc: "shard restart (output -> notify)", tone: "warn" });
            list.push({ id: "rebuild", key: "u", name: "Rebuild & switch", desc: "shard rebuild (output -> notify)", tone: "accent" });
            list.push({ id: "switch", key: "w", name: "Live switch", desc: "shard switch (output -> notify)", tone: "accent" });
            list.push({ id: "status", key: "i", name: "Status & diff", desc: "shard status + switch-status -> notify", tone: "muted" });
            list.push({ id: "logs", key: "l", name: "Recent logs", desc: "Last 25 journal lines -> notify", tone: "muted" });
            list.push({ id: "vpn", key: "v", name: "VPN -> " + vpnNext, desc: vpnDesc, tone: "warn" });
            list.push({ id: "console", key: "c", name: "Serial console", desc: "Attach floating terminal", tone: "muted" });
            list.push({ id: "backup", key: "B", name: "Create backup", desc: "shard backup create -> notify", tone: "muted" });
            list.push({ id: "generations", key: "g", name: "Generations", desc: "List VM builds -> notify", tone: "muted" });
            return list;
        }
        return [
            { id: "start", key: "s", name: "Start VM", desc: "shard start (output -> notify)", tone: "ok" },
            { id: "build", key: "b", name: "Build image", desc: "shard build (output -> notify)", tone: "accent" },
            { id: "rebuild", key: "u", name: "Rebuild & switch", desc: "shard rebuild (output -> notify)", tone: "accent" },
            { id: "status", key: "i", name: "Status", desc: "shard status -> notify", tone: "muted" },
            { id: "logs", key: "l", name: "Recent logs", desc: "Last 25 journal lines -> notify", tone: "muted" },
            { id: "vpn", key: "v", name: "VPN -> " + vpnNext, desc: vpnDesc, tone: "warn" },
            { id: "backup", key: "B", name: "Create backup", desc: "shard backup create -> notify", tone: "muted" },
            { id: "generations", key: "g", name: "Generations", desc: "List VM builds -> notify", tone: "muted" }
        ];
    }

    onSelectedVmChanged: {
        if (selectedVm) selectedKey = selectedVm.key;
        if (actionIndex >= vmActions.length) actionIndex = Math.max(0, vmActions.length - 1);
    }

    onFilteredVmsChanged: {
        if (filteredVms.length === 0) {
            selectedIndex = 0;
            return;
        }
        if (selectedKey !== "") {
            for (let i = 0; i < filteredVms.length; i++) {
                if (filteredVms[i].key === selectedKey) {
                    selectedIndex = i;
                    return;
                }
            }
        }
        if (selectedIndex >= filteredVms.length) selectedIndex = filteredVms.length - 1;
    }

    Process {
        id: pollProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const list = JSON.parse(text);
                    shellRoot.vms = list;
                } catch (e) {}
            }
        }
    }

    function refresh() {
        if (pollProc.running) return;
        const script = [
            'REG=/etc/hydrix/vm-registry.json',
            '[ -r "$REG" ] || { echo "[]"; exit 0; }',
            'running=$( {',
            '  for p in /run/systemd/units/invocation:microvm@*.service; do',
            '    [ -L "$p" ] || continue',
            '    n="${p##*invocation:microvm@}"; printf "%s\\n" "${n%.service}"',
            '  done',
            '  systemctl list-units --type=service --state=active --plain --no-legend "microvm@*.service" 2>/dev/null | awk \'{ sub(/^microvm@/, "", $1); sub(/[.]service$/, "", $1); print $1 }\'',
            '} | sort -u )',
            'vpn_json="{}"',
            '[ -r /tmp/hydrix-eww-router-all.json ] && vpn_json=$(jq -c ".vpn // {}" /tmp/hydrix-eww-router-all.json 2>/dev/null || echo "{}")',
            'jq -cn --slurpfile r "$REG" --arg run "$running" --argjson vpn "$vpn_json" \'',
            '  ($run | split("\n") | map(select(. != ""))) as $up',
            '  | [ $r[0] | to_entries[] | .value.vmName as $vn | {',
            '      key: .key,',
            '      vmName: $vn,',
            '      label: (.value.label // .key),',
            '      cid: (.value.cid // 0),',
            '      ws: (.value.workspace // null),',
            '      color: (.value.focusBorder // ""),',
            '      running: (any($up[]; . == $vn)),',
            '      vpn: ($vpn[.key] // null)',
            '    } ] | sort_by([(.running | not), (.ws // 999), .cid])',
            '\''
        ].join("\n");
        pollProc.command = ["sh", "-c", script];
        pollProc.running = true;
    }

    function moveVm(delta) {
        if (filteredVms.length === 0) return;
        const next = Math.max(0, Math.min(filteredVms.length - 1, selectedIndex + delta));
        selectedIndex = next;
        selectedKey = filteredVms[next].key;
        vmListView.positionViewAtIndex(next, ListView.Contain);
    }

    function moveAction(delta) {
        if (vmActions.length === 0) return;
        const next = Math.max(0, Math.min(vmActions.length - 1, actionIndex + delta));
        actionIndex = next;
        actionListView.positionViewAtIndex(next, ListView.Contain);
    }

    function runNotifyAction(actionId, extra, labelText) {
        const v = selectedVm;
        if (!v) return;
        const args = [vmActionBin, actionId, v.key, v.vmName, v.label];
        if (extra !== undefined && extra !== null && String(extra) !== "") {
            args.push(String(extra));
        }
        statusMsg = v.label + ": " + labelText + " (output -> notifications)";
        statusClearTimer.restart();
        quickRefreshTimer.restart();
        Quickshell.execDetached(args);
    }

    function performAction(actionId) {
        const v = selectedVm;
        if (!v) return;
        if (actionId === "focus") {
            if (v.running && v.ws !== null) {
                pendingLaunch = hyprLua
                    ? ("hyprctl dispatch \"hl.dsp.focus({ workspace = " + v.ws + " })\"")
                    : ("hyprctl dispatch workspace " + v.ws);
                popup.requestClose();
            } else {
                runNotifyAction("start", "", "starting");
            }
        } else if (actionId === "start") {
            runNotifyAction("start", "", "starting");
        } else if (actionId === "stop") {
            runNotifyAction("stop", "", "stopping");
        } else if (actionId === "restart") {
            runNotifyAction("restart", "", "restarting");
        } else if (actionId === "rebuild") {
            runNotifyAction("rebuild", "", "rebuilding");
        } else if (actionId === "build") {
            runNotifyAction("build", "", "building");
        } else if (actionId === "switch") {
            runNotifyAction("switch", "", "switching");
        } else if (actionId === "status") {
            runNotifyAction("status", "", "checking status");
        } else if (actionId === "logs") {
            runNotifyAction("logs", "", "fetching logs");
        } else if (actionId === "vpn") {
            const target = v.vpn === "on" ? "off" : "on";
            runNotifyAction("vpn", target, "VPN -> " + target);
        } else if (actionId === "backup") {
            runNotifyAction("backup", "", "backing up");
        } else if (actionId === "generations") {
            runNotifyAction("generations", "", "listing generations");
        } else if (actionId === "terminal") {
            runNotifyAction("terminal", "", "launching " + themeObj.launcherTerminal);
            popup.requestClose();
        } else if (actionId === "app") {
            promptingApp = true;
            filtering = false;
            appInput = "";
            appField.forceActiveFocus();
        } else if (actionId === "console") {
            pendingLaunch = themeObj.launcherTerminal + " --class hypr-float --title '" + v.key + "' -e shard console '" + v.key + "'";
            popup.requestClose();
        }
    }

    function submitCustomApp() {
        const cmd = appInput.trim();
        promptingApp = false;
        appInput = "";
        mainFocus.forceActiveFocus();
        if (cmd === "") return;
        runNotifyAction("app", cmd, "launching " + cmd);
    }

    function openNotifications() {
        pendingLaunch = "hydrix-qs-notify-panel";
        popup.requestClose();
    }

    function openFullTui() {
        pendingLaunch = themeObj.launcherTerminal + " -e hydrix-tui";
        popup.requestClose();
    }

    function toneColor(tone) {
        if (tone === "ok") return themeObj.color2;
        if (tone === "warn") return themeObj.color3;
        if (tone === "danger") return themeObj.color1;
        if (tone === "accent") return themeObj.color4;
        return themeObj.color8;
    }

    Timer {
        interval: 2500
        running: true
        repeat: true
        onTriggered: shellRoot.refresh()
    }

    Timer {
        id: quickRefreshTimer
        interval: 1200
        repeat: false
        onTriggered: shellRoot.refresh()
    }

    Timer {
        id: statusClearTimer
        interval: 5000
        repeat: false
        onTriggered: shellRoot.statusMsg = ""
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        refresh();
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "VMS"
        subtitle: {
            if (shellRoot.statusMsg !== "") return shellRoot.statusMsg;
            let up = 0;
            for (let i = 0; i < shellRoot.vms.length; i++) if (shellRoot.vms[i].running) up++;
            return up + " / " + shellRoot.vms.length + " running";
        }
        ipcTarget: "vms"
        panelW: 780
        panelH: 540
        hintText: "j/k nav  tab pane  enter run  s/S/R start/stop/restart  u rebuild  i status  l logs  v vpn  a/A app  f filter  n notify  esc close"
        onClosed: {
            if (shellRoot.pendingLaunch) {
                Quickshell.execDetached(["sh", "-c", shellRoot.pendingLaunch]);
            }
            Qt.quit();
        }

        headerActions: [
            Rectangle {
                radius: themeObj.panelRadius
                color: notifyMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                implicitWidth: notifyLbl.implicitWidth + 12
                implicitHeight: notifyLbl.implicitHeight + 6
                Text {
                    id: notifyLbl
                    anchors.centerIn: parent
                    text: "Notify (n)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    color: notifyMouse.containsMouse ? themeObj.color0 : themeObj.foreground
                }
                MouseArea {
                    id: notifyMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.openNotifications()
                }
            },
            Rectangle {
                radius: themeObj.panelRadius
                color: tuiMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                implicitWidth: tuiLbl.implicitWidth + 12
                implicitHeight: tuiLbl.implicitHeight + 6
                Text {
                    id: tuiLbl
                    anchors.centerIn: parent
                    text: "TUI (t)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    color: tuiMouse.containsMouse ? themeObj.color0 : themeObj.foreground
                }
                MouseArea {
                    id: tuiMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.openFullTui()
                }
            }
        ]

        bodyContent: Item {
            id: mainFocus
            anchors.fill: parent
            focus: true
            Component.onCompleted: forceActiveFocus()

            Keys.onPressed: event => {
                if (popup.closing || shellRoot.filtering || shellRoot.promptingApp) return;
                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                const shift = Boolean(event.modifiers & Qt.ShiftModifier);

                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                        || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                    if (shellRoot.query !== "") {
                        shellRoot.query = "";
                    } else {
                        popup.requestClose();
                    }
                    event.accepted = true;
                } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                    shellRoot.activePane = shellRoot.activePane === 0 ? 1 : 0;
                    event.accepted = true;
                } else if (event.key === Qt.Key_Right) {
                    shellRoot.activePane = 1;
                    event.accepted = true;
                } else if (event.key === Qt.Key_Left || event.key === Qt.Key_H) {
                    shellRoot.activePane = 0;
                    event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || (ctrl && event.key === Qt.Key_N)) {
                    if (shellRoot.activePane === 0) shellRoot.moveVm(1);
                    else shellRoot.moveAction(1);
                    event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || (ctrl && event.key === Qt.Key_P)) {
                    if (shellRoot.activePane === 0) shellRoot.moveVm(-1);
                    else shellRoot.moveAction(-1);
                    event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    if (shellRoot.activePane === 1 && shellRoot.vmActions.length > 0) {
                        shellRoot.performAction(shellRoot.vmActions[shellRoot.actionIndex].id);
                    } else {
                        shellRoot.performAction("focus");
                    }
                    event.accepted = true;
                } else if (event.key === Qt.Key_F) {
                    shellRoot.filtering = true;
                    filterField.forceActiveFocus();
                    event.accepted = true;
                } else if (event.key === Qt.Key_S && !shift) {
                    shellRoot.performAction("start"); event.accepted = true;
                } else if (event.key === Qt.Key_S && shift) {
                    shellRoot.performAction("stop"); event.accepted = true;
                } else if (event.key === Qt.Key_R && shift) {
                    shellRoot.performAction("restart"); event.accepted = true;
                } else if (event.key === Qt.Key_R && !shift) {
                    shellRoot.statusMsg = "";
                    shellRoot.refresh();
                    event.accepted = true;
                } else if (event.key === Qt.Key_U) {
                    shellRoot.performAction("rebuild"); event.accepted = true;
                } else if (event.key === Qt.Key_B && !shift) {
                    shellRoot.performAction("build"); event.accepted = true;
                } else if (event.key === Qt.Key_B && shift) {
                    shellRoot.performAction("backup"); event.accepted = true;
                } else if (event.key === Qt.Key_W) {
                    shellRoot.performAction("switch"); event.accepted = true;
                } else if (event.key === Qt.Key_I) {
                    shellRoot.performAction("status"); event.accepted = true;
                } else if (event.key === Qt.Key_L) {
                    shellRoot.performAction("logs"); event.accepted = true;
                } else if (event.key === Qt.Key_V) {
                    shellRoot.performAction("vpn"); event.accepted = true;
                } else if (event.key === Qt.Key_A && !shift) {
                    shellRoot.performAction("terminal"); event.accepted = true;
                } else if (event.key === Qt.Key_A && shift) {
                    shellRoot.performAction("app"); event.accepted = true;
                } else if (event.key === Qt.Key_C) {
                    shellRoot.performAction("console"); event.accepted = true;
                } else if (event.key === Qt.Key_G) {
                    shellRoot.performAction("generations"); event.accepted = true;
                } else if (event.key === Qt.Key_N) {
                    shellRoot.openNotifications(); event.accepted = true;
                } else if (event.key === Qt.Key_T) {
                    shellRoot.openFullTui(); event.accepted = true;
                }
            }

            RowLayout {
                anchors.fill: parent
                spacing: 12

                // ── Left pane: VM list ──────────────────────────────────────
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredWidth: 54
                    spacing: 8

                    // Inline filter input (activated with `f`)
                    Rectangle {
                        visible: shellRoot.filtering || shellRoot.query !== ""
                        Layout.fillWidth: true
                        implicitHeight: filterField.implicitHeight + 12
                        radius: themeObj.panelRadius
                        color: Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.14)
                        border.width: shellRoot.filtering ? 1 : 0
                        border.color: themeObj.color4

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 6

                            Text {
                                text: "filter:"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                color: themeObj.color4
                            }

                            TextInput {
                                id: filterField
                                Layout.fillWidth: true
                                text: shellRoot.query
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                color: themeObj.foreground
                                selectionColor: themeObj.color4
                                selectedTextColor: themeObj.color0
                                clip: true
                                onTextChanged: shellRoot.query = text
                                Keys.onEscapePressed: {
                                    shellRoot.filtering = false;
                                    shellRoot.query = "";
                                    mainFocus.forceActiveFocus();
                                }
                                Keys.onReturnPressed: {
                                    shellRoot.filtering = false;
                                    mainFocus.forceActiveFocus();
                                }
                                Keys.onEnterPressed: {
                                    shellRoot.filtering = false;
                                    mainFocus.forceActiveFocus();
                                }
                            }
                        }
                    }

                    ListView {
                        id: vmListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        model: shellRoot.filteredVms
                        currentIndex: shellRoot.selectedIndex
                        spacing: 4
                        clip: true
                        highlightMoveDuration: 0
                        boundsBehavior: Flickable.StopAtBounds

                        delegate: Rectangle {
                            id: vmRow
                            required property var modelData
                            required property int index

                            readonly property bool isSel: index === shellRoot.selectedIndex
                            readonly property color vmCol: {
                                const raw = String(modelData.color || "").replace(/^#/, "");
                                if (raw.length >= 6) return "#" + raw.slice(0, 6);
                                return modelData.running ? themeObj.color2 : themeObj.color4;
                            }

                            width: vmListView.width
                            height: vmLay.implicitHeight + 12
                            radius: themeObj.panelRadius
                            color: isSel
                                ? Qt.rgba(vmCol.r, vmCol.g, vmCol.b, shellRoot.activePane === 0 ? 0.18 : 0.10)
                                : (vmMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.10) : "transparent")
                            border.width: isSel ? 1 : 0
                            border.color: Qt.rgba(vmCol.r, vmCol.g, vmCol.b, shellRoot.activePane === 0 ? 0.65 : 0.30)

                            Rectangle {
                                visible: vmRow.isSel
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 3
                                radius: 1
                                color: vmRow.vmCol
                            }

                            MouseArea {
                                id: vmMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    shellRoot.activePane = 0;
                                    shellRoot.selectedIndex = vmRow.index;
                                    shellRoot.selectedKey = vmRow.modelData.key;
                                }
                                onDoubleClicked: {
                                    shellRoot.selectedIndex = vmRow.index;
                                    shellRoot.selectedKey = vmRow.modelData.key;
                                    shellRoot.performAction("focus");
                                }
                            }

                            RowLayout {
                                id: vmLay
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                spacing: 8

                                Rectangle {
                                    width: 8
                                    height: 8
                                    radius: 4
                                    color: vmRow.modelData.running ? vmRow.vmCol : themeObj.color8
                                    opacity: vmRow.modelData.running ? 1.0 : 0.45
                                }

                                Text {
                                    text: vmRow.modelData.label
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx
                                    font.bold: vmRow.modelData.running
                                    color: vmRow.modelData.running ? themeObj.foreground : themeObj.color8
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }

                                Rectangle {
                                    visible: vmRow.modelData.ws !== null
                                    radius: Math.max(2, themeObj.panelRadius - 2)
                                    color: Qt.rgba(vmRow.vmCol.r, vmRow.vmCol.g, vmRow.vmCol.b, 0.18)
                                    implicitWidth: wsLbl.implicitWidth + 8
                                    implicitHeight: wsLbl.implicitHeight + 2
                                    Text {
                                        id: wsLbl
                                        anchors.centerIn: parent
                                        text: "WS " + vmRow.modelData.ws
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                                        color: vmRow.vmCol
                                    }
                                }

                                Rectangle {
                                    visible: vmRow.modelData.vpn !== null
                                    radius: Math.max(2, themeObj.panelRadius - 2)
                                    color: vmRow.modelData.vpn === "on"
                                        ? Qt.rgba(themeObj.color2.r, themeObj.color2.g, themeObj.color2.b, 0.18)
                                        : Qt.rgba(themeObj.color3.r, themeObj.color3.g, themeObj.color3.b, 0.18)
                                    implicitWidth: vpnLbl.implicitWidth + 8
                                    implicitHeight: vpnLbl.implicitHeight + 2
                                    Text {
                                        id: vpnLbl
                                        anchors.centerIn: parent
                                        text: vmRow.modelData.vpn === "on" ? "VPN" : "direct"
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                                        color: vmRow.modelData.vpn === "on" ? themeObj.color2 : themeObj.color3
                                    }
                                }

                                Text {
                                    text: vmRow.modelData.running ? "up" : "off"
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                    color: vmRow.modelData.running ? themeObj.color2 : themeObj.color8
                                }
                            }
                        }
                    }
                }

                // Vertical divider
                Rectangle {
                    Layout.fillHeight: true
                    Layout.preferredWidth: 1
                    color: Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.25)
                }

                // ── Right pane: Actions for selected VM ─────────────────────
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.preferredWidth: 46
                    spacing: 8

                    // Selected VM summary header
                    Rectangle {
                        visible: shellRoot.selectedVm !== null
                        Layout.fillWidth: true
                        implicitHeight: vmMetaCol.implicitHeight + 14
                        radius: themeObj.panelRadius
                        color: Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.12)

                        ColumnLayout {
                            id: vmMetaCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 2

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 6

                                Text {
                                    text: shellRoot.selectedVm ? shellRoot.selectedVm.label : ""
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx + 1
                                    font.bold: true
                                    color: themeObj.foreground
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }

                                Text {
                                    text: shellRoot.selectedVm && shellRoot.selectedVm.running ? "RUNNING" : "STOPPED"
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                                    font.bold: true
                                    color: shellRoot.selectedVm && shellRoot.selectedVm.running ? themeObj.color2 : themeObj.color8
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: {
                                    const v = shellRoot.selectedVm;
                                    if (!v) return "";
                                    const parts = [v.key];
                                    if (v.cid) parts.push("cid " + v.cid);
                                    if (v.ws !== null) parts.push("ws " + v.ws);
                                    if (v.vpn !== null) parts.push("vpn " + v.vpn);
                                    return parts.join(" · ");
                                }
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                color: themeObj.color8
                                elide: Text.ElideRight
                            }
                        }
                    }

                    // Inline custom app command prompt (activated with `A`)
                    Rectangle {
                        visible: shellRoot.promptingApp
                        Layout.fillWidth: true
                        implicitHeight: appField.implicitHeight + 12
                        radius: themeObj.panelRadius
                        color: Qt.rgba(themeObj.color2.r, themeObj.color2.g, themeObj.color2.b, 0.12)
                        border.width: 1
                        border.color: themeObj.color2

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 6

                            Text {
                                text: "app:"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                font.bold: true
                                color: themeObj.color2
                            }

                            TextInput {
                                id: appField
                                Layout.fillWidth: true
                                text: shellRoot.appInput
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                color: themeObj.foreground
                                selectionColor: themeObj.color2
                                selectedTextColor: themeObj.color0
                                clip: true
                                onTextChanged: shellRoot.appInput = text
                                Keys.onEscapePressed: {
                                    shellRoot.promptingApp = false;
                                    shellRoot.appInput = "";
                                    mainFocus.forceActiveFocus();
                                }
                                Keys.onReturnPressed: shellRoot.submitCustomApp()
                                Keys.onEnterPressed: shellRoot.submitCustomApp()
                            }
                        }
                    }

                    ListView {
                        id: actionListView
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        model: shellRoot.vmActions
                        currentIndex: shellRoot.actionIndex
                        spacing: 4
                        clip: true
                        highlightMoveDuration: 0
                        boundsBehavior: Flickable.StopAtBounds

                        delegate: Rectangle {
                            id: actRow
                            required property var modelData
                            required property int index

                            readonly property bool isSel: shellRoot.activePane === 1 && index === shellRoot.actionIndex
                            readonly property color accent: shellRoot.toneColor(modelData.tone)

                            width: actionListView.width
                            height: actLay.implicitHeight + 10
                            radius: themeObj.panelRadius
                            color: isSel
                                ? Qt.rgba(accent.r, accent.g, accent.b, 0.20)
                                : (actMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.14) : "transparent")
                            border.width: isSel ? 1 : 0
                            border.color: Qt.rgba(accent.r, accent.g, accent.b, 0.65)

                            MouseArea {
                                id: actMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: {
                                    shellRoot.activePane = 1;
                                    shellRoot.actionIndex = actRow.index;
                                }
                                onClicked: {
                                    shellRoot.activePane = 1;
                                    shellRoot.actionIndex = actRow.index;
                                    shellRoot.performAction(actRow.modelData.id);
                                }
                            }

                            RowLayout {
                                id: actLay
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                spacing: 8

                                Rectangle {
                                    radius: Math.max(2, themeObj.panelRadius - 2)
                                    color: Qt.rgba(actRow.accent.r, actRow.accent.g, actRow.accent.b, 0.20)
                                    Layout.minimumWidth: 38
                                    implicitWidth: Math.max(38, keyLbl.implicitWidth + 10)
                                    implicitHeight: keyLbl.implicitHeight + 4
                                    Text {
                                        id: keyLbl
                                        anchors.centerIn: parent
                                        text: actRow.modelData.key
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                                        font.bold: true
                                        color: actRow.accent
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Text {
                                        text: actRow.modelData.name
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: themeObj.fontSizePx
                                        font.bold: actRow.isSel
                                        color: themeObj.foreground
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        text: actRow.modelData.desc
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                                        color: themeObj.color8
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
