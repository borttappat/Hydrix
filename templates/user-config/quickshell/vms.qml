import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven VM Control Panel (replaces Mod+M hydrix-tui for quick
// floating VM operations; press `t` to drop into the full terminal hydrix-tui).
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    property var vms: []
    property int selectedIndex: 0
    property string statusMsg: ""
    property var pendingLaunch: null

    readonly property var selectedVm: (vms.length > 0 && selectedIndex >= 0 && selectedIndex < vms.length)
        ? vms[selectedIndex] : null

    Process {
        id: pollProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const list = JSON.parse(text);
                    shellRoot.vms = list;
                    if (list.length === 0) shellRoot.selectedIndex = 0;
                    else if (shellRoot.selectedIndex >= list.length) shellRoot.selectedIndex = list.length - 1;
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

    function moveSel(delta) {
        if (vms.length === 0) return;
        const next = Math.max(0, Math.min(vms.length - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    readonly property bool hyprLua: (Quickshell.env("HYDRIX_QS_HYPR_LUA") || "1") === "1"

    function jumpOrStart() {
        const v = selectedVm;
        if (!v) return;
        if (v.running && v.ws !== null) {
            pendingLaunch = hyprLua
                ? ("hyprctl dispatch \"hl.dsp.focus({ workspace = " + v.ws + " })\"")
                : ("hyprctl dispatch workspace " + v.ws);
            popup.requestClose();
        } else {
            startSelected();
        }
    }

    function startSelected() {
        const v = selectedVm;
        if (!v) return;
        statusMsg = "starting " + v.key + "...";
        Quickshell.execDetached(["shard", "-s", v.key]);
    }

    function stopSelected() {
        const v = selectedVm;
        if (!v) return;
        statusMsg = "stopping " + v.key + "...";
        Quickshell.execDetached(["shard", "-k", v.key]);
    }

    function consoleSelected() {
        const v = selectedVm;
        if (!v) return;
        pendingLaunch = themeObj.launcherTerminal + " --class hypr-float --title '" + v.key + "' -e shard -c '" + v.key + "'";
        popup.requestClose();
    }

    function toggleVpnSelected() {
        const v = selectedVm;
        if (!v) return;
        statusMsg = "toggling VPN for " + v.key + "...";
        Quickshell.execDetached(["hydrix-dash-vpn-toggle", v.key]);
    }

    function openFullTui() {
        pendingLaunch = themeObj.launcherTerminal + " -e hydrix-tui";
        popup.requestClose();
    }

    Timer {
        interval: 3000
        running: true
        repeat: true
        onTriggered: shellRoot.refresh()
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
        panelW: 680
        panelH: 520
        hintText: "j/k nav  enter jump/start  s start  S stop  c console  v vpn  t full tui  r refresh  esc close"
        onClosed: {
            if (shellRoot.pendingLaunch) {
                Quickshell.execDetached(["sh", "-c", shellRoot.pendingLaunch]);
            }
            Qt.quit();
        }

        headerActions: [
            Rectangle {
                radius: themeObj.panelRadius
                color: tuiMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                implicitWidth: tuiLbl.implicitWidth + 12
                implicitHeight: tuiLbl.implicitHeight + 6
                Text {
                    id: tuiLbl
                    anchors.centerIn: parent
                    text: "Full TUI (t)"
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
            anchors.fill: parent
            focus: true
            Component.onCompleted: forceActiveFocus()

            Keys.onPressed: event => {
                if (popup.closing) return;
                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                const shift = Boolean(event.modifiers & Qt.ShiftModifier);

                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                        || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                    popup.requestClose(); event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && event.key === Qt.Key_N)) {
                    shellRoot.moveSel(1); event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && event.key === Qt.Key_P)) {
                    shellRoot.moveSel(-1); event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    shellRoot.jumpOrStart(); event.accepted = true;
                } else if (event.key === Qt.Key_S && !shift) {
                    shellRoot.startSelected(); event.accepted = true;
                } else if (event.key === Qt.Key_S && shift) {
                    shellRoot.stopSelected(); event.accepted = true;
                } else if (event.key === Qt.Key_C) {
                    shellRoot.consoleSelected(); event.accepted = true;
                } else if (event.key === Qt.Key_V) {
                    shellRoot.toggleVpnSelected(); event.accepted = true;
                } else if (event.key === Qt.Key_T) {
                    shellRoot.openFullTui(); event.accepted = true;
                } else if (event.key === Qt.Key_R) {
                    shellRoot.statusMsg = "";
                    shellRoot.refresh();
                    event.accepted = true;
                }
            }

            ListView {
                id: listView
                anchors.fill: parent
                model: shellRoot.vms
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

                    width: listView.width
                    height: vmLay.implicitHeight + 14
                    radius: themeObj.panelRadius
                    color: isSel
                        ? Qt.rgba(vmCol.r, vmCol.g, vmCol.b, 0.16)
                        : (vmMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1) : "transparent")
                    border.width: isSel ? 1 : 0
                    border.color: Qt.rgba(vmCol.r, vmCol.g, vmCol.b, 0.55)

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
                        onEntered: shellRoot.selectedIndex = vmRow.index
                        onClicked: {
                            shellRoot.selectedIndex = vmRow.index;
                            shellRoot.jumpOrStart();
                        }
                    }

                    RowLayout {
                        id: vmLay
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 10

                        Rectangle {
                            width: 8
                            height: 8
                            radius: 4
                            color: vmRow.modelData.running ? vmRow.vmCol : themeObj.color8
                            opacity: vmRow.modelData.running ? 1.0 : 0.4
                        }

                        Text {
                            text: vmRow.modelData.key
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            font.bold: vmRow.modelData.running
                            color: vmRow.modelData.running ? themeObj.foreground : themeObj.color8
                            Layout.preferredWidth: 130
                            elide: Text.ElideRight
                        }

                        Text {
                            text: vmRow.modelData.ws !== null ? ("WS " + vmRow.modelData.ws) : "headless"
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                            color: themeObj.color8
                            Layout.preferredWidth: 74
                        }

                        Text {
                            text: "CID " + vmRow.modelData.cid
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                            color: themeObj.color8
                            Layout.fillWidth: true
                        }

                        Rectangle {
                            radius: themeObj.panelRadius
                            color: vmRow.modelData.running
                                ? Qt.rgba(themeObj.color2.r, themeObj.color2.g, themeObj.color2.b, 0.2)
                                : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.16)
                            implicitWidth: runSt.implicitWidth + 10
                            implicitHeight: runSt.implicitHeight + 4

                            Text {
                                id: runSt
                                anchors.centerIn: parent
                                text: vmRow.modelData.running ? "RUNNING" : "STOPPED"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                font.bold: true
                                color: vmRow.modelData.running ? themeObj.color2 : themeObj.color8
                            }
                        }
                    }
                }
            }
        }
    }
}
