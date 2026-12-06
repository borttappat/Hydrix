import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven Bluetooth Manager (replaces bluetui on Mod+Shift+B).
// Talks directly to bluetoothctl (BlueZ).
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    property bool powered: false
    property bool scanning: false
    property var devices: []
    property int selectedIndex: 0
    property string statusMsg: ""
    property bool busy: false

    readonly property var selectedDevice: (devices.length > 0 && selectedIndex >= 0 && selectedIndex < devices.length)
        ? devices[selectedIndex] : null

    Process {
        id: pollProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    shellRoot.powered = Boolean(d.powered);
                    shellRoot.scanning = Boolean(d.discovering);
                    shellRoot.devices = d.devices || [];
                    if (shellRoot.devices.length === 0) shellRoot.selectedIndex = 0;
                    else if (shellRoot.selectedIndex >= shellRoot.devices.length) shellRoot.selectedIndex = shellRoot.devices.length - 1;
                } catch (e) {}
            }
        }
    }

    Process {
        id: actProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                shellRoot.busy = false;
                const line = text.trim().split(/\r?\n/).pop() || "";
                if (line) shellRoot.statusMsg = line;
                shellRoot.refresh();
            }
        }
    }

    Process {
        id: scanProc
        running: false
    }

    function refresh() {
        if (pollProc.running) return;
        const script = [
            'show=$(bluetoothctl show 2>/dev/null || true)',
            'powered=false; echo "$show" | grep -q "Powered: yes" && powered=true',
            'disc=false; echo "$show" | grep -q "Discovering: yes" && disc=true',
            'conn=$(bluetoothctl devices Connected 2>/dev/null || true)',
            'paired=$(bluetoothctl devices Paired 2>/dev/null || true)',
            'all=$(bluetoothctl devices 2>/dev/null || true)',
            'items="[]"',
            'while IFS= read -r line; do',
            '  [ -z "$line" ] && continue',
            '  mac=$(printf "%s" "$line" | cut -d" " -f2)',
            '  name=$(printf "%s" "$line" | cut -d" " -f3-)',
            '  [ -n "$mac" ] || continue',
            '  c=false; echo "$conn" | grep -qF "$mac" && c=true',
            '  p=false; echo "$paired" | grep -qF "$mac" && p=true',
            '  info=$(bluetoothctl info "$mac" 2>/dev/null || true)',
            '  t=false; echo "$info" | grep -q "Trusted: yes" && t=true',
            '  bat=$(echo "$info" | sed -n "s/.*Battery Percentage:.*(\\([0-9]*\\)).*/\\1/p" | head -n1)',
            '  icon=$(echo "$info" | sed -n "s/.*Icon: *//p" | head -n1)',
            '  items=$(jq -cn --argjson arr "$items" --arg mac "$mac" --arg name "$name" --argjson c "$c" --argjson p "$p" --argjson t "$t" --arg bat "$bat" --arg icon "$icon" \'$arr + [{mac:$mac,name:$name,connected:$c,paired:$p,trusted:$t,battery:$bat,icon:$icon}]\')',
            'done <<< "$all"',
            'jq -cn --argjson powered "$powered" --argjson discovering "$disc" --argjson devices "$items" \'{powered:$powered,discovering:$discovering,devices:($devices | sort_by([(.connected | not), (.paired | not), (.name | ascii_downcase)]))}\''
        ].join("\n");
        pollProc.command = ["sh", "-c", script];
        pollProc.running = true;
    }

    function runBtAction(label, cmd) {
        if (actProc.running) return;
        busy = true;
        statusMsg = label;
        actProc.command = ["sh", "-c", cmd];
        actProc.running = true;
    }

    function togglePower() {
        runBtAction(powered ? "Powering off..." : "Powering on...",
            powered ? "bluetoothctl power off" : "bluetoothctl power on");
    }

    function toggleScan() {
        if (scanProc.running) {
            scanProc.running = false;
            scanning = false;
            statusMsg = "Scan stopped";
            refresh();
        } else {
            scanning = true;
            statusMsg = "Scanning (20s)...";
            scanProc.command = ["bluetoothctl", "--timeout", "20", "scan", "on"];
            scanProc.running = true;
        }
    }

    function toggleConnect() {
        const d = selectedDevice;
        if (!d) return;
        if (d.connected) {
            runBtAction("Disconnecting " + d.name + "...", "bluetoothctl disconnect '" + d.mac + "'");
        } else {
            runBtAction("Connecting " + d.name + "...", "bluetoothctl connect '" + d.mac + "'");
        }
    }

    function pairSelected() {
        const d = selectedDevice;
        if (!d) return;
        runBtAction("Pairing " + d.name + "...",
            "bluetoothctl pair '" + d.mac + "' && bluetoothctl trust '" + d.mac + "' && bluetoothctl connect '" + d.mac + "'");
    }

    function toggleTrust() {
        const d = selectedDevice;
        if (!d) return;
        runBtAction((d.trusted ? "Untrusting " : "Trusting ") + d.name + "...",
            "bluetoothctl " + (d.trusted ? "untrust" : "trust") + " '" + d.mac + "'");
    }

    function removeSelected() {
        const d = selectedDevice;
        if (!d) return;
        runBtAction("Removing " + d.name + "...", "bluetoothctl remove '" + d.mac + "'");
    }

    function moveSel(delta) {
        if (devices.length === 0) return;
        const next = Math.max(0, Math.min(devices.length - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    Timer {
        interval: 3000
        running: shellRoot.scanning || shellRoot.busy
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
        title: "BLUETOOTH"
        subtitle: shellRoot.statusMsg !== "" ? shellRoot.statusMsg : (shellRoot.powered ? (shellRoot.devices.length + " devices") : "adapter off")
        ipcTarget: "bluetooth"
        panelW: 620
        panelH: 480
        hintText: "j/k nav  enter connect  p pair  t trust  x remove  s scan  P power  r refresh  esc close"
        onClosingStarted: {
            if (scanProc.running) scanProc.running = false;
        }
        onClosed: Qt.quit()

        headerActions: [
            Rectangle {
                radius: themeObj.panelRadius
                color: shellRoot.scanning
                    ? themeObj.color3
                    : (scanBtnMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2))
                implicitWidth: scanLbl.implicitWidth + 12
                implicitHeight: scanLbl.implicitHeight + 6

                Text {
                    id: scanLbl
                    anchors.centerIn: parent
                    text: shellRoot.scanning ? "Scanning (s)" : "Scan (s)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    color: (shellRoot.scanning || scanBtnMouse.containsMouse) ? themeObj.color0 : themeObj.foreground
                }

                MouseArea {
                    id: scanBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.toggleScan()
                }
            },
            Rectangle {
                radius: themeObj.panelRadius
                color: shellRoot.powered ? themeObj.color2 : themeObj.color1
                implicitWidth: pwrLbl.implicitWidth + 12
                implicitHeight: pwrLbl.implicitHeight + 6

                Text {
                    id: pwrLbl
                    anchors.centerIn: parent
                    text: shellRoot.powered ? "ON (P)" : "OFF (P)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    font.bold: true
                    color: themeObj.color0
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.togglePower()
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
                    popup.requestClose();
                    event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && event.key === Qt.Key_N)) {
                    shellRoot.moveSel(1); event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && event.key === Qt.Key_P)) {
                    shellRoot.moveSel(-1); event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space || event.key === Qt.Key_C) {
                    shellRoot.toggleConnect(); event.accepted = true;
                } else if (event.key === Qt.Key_P && shift) {
                    shellRoot.togglePower(); event.accepted = true;
                } else if (event.key === Qt.Key_P && !shift) {
                    shellRoot.pairSelected(); event.accepted = true;
                } else if (event.key === Qt.Key_T) {
                    shellRoot.toggleTrust(); event.accepted = true;
                } else if (event.key === Qt.Key_X || event.key === Qt.Key_Delete) {
                    shellRoot.removeSelected(); event.accepted = true;
                } else if (event.key === Qt.Key_S) {
                    shellRoot.toggleScan(); event.accepted = true;
                } else if (event.key === Qt.Key_R) {
                    shellRoot.statusMsg = "Refreshing...";
                    shellRoot.refresh();
                    event.accepted = true;
                }
            }

            Text {
                visible: shellRoot.devices.length === 0
                anchors.centerIn: parent
                text: shellRoot.powered ? "No devices found (press s to scan)" : "Bluetooth is off (press P to power on)"
                font.family: themeObj.fontFamily
                font.pixelSize: themeObj.fontSizePx
                color: themeObj.color8
            }

            ListView {
                id: listView
                anchors.fill: parent
                visible: shellRoot.devices.length > 0
                model: shellRoot.devices
                currentIndex: shellRoot.selectedIndex
                spacing: 4
                clip: true
                highlightMoveDuration: 0
                boundsBehavior: Flickable.StopAtBounds

                delegate: Rectangle {
                    id: devRow
                    required property var modelData
                    required property int index

                    readonly property bool isSel: index === shellRoot.selectedIndex
                    readonly property color stateCol: modelData.connected ? themeObj.color2 : (modelData.paired ? themeObj.color4 : themeObj.color8)

                    width: listView.width
                    height: devLay.implicitHeight + 14
                    radius: themeObj.panelRadius
                    color: isSel
                        ? Qt.rgba(stateCol.r, stateCol.g, stateCol.b, 0.16)
                        : (devMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1) : "transparent")
                    border.width: isSel ? 1 : 0
                    border.color: Qt.rgba(stateCol.r, stateCol.g, stateCol.b, 0.5)

                    Rectangle {
                        visible: devRow.isSel
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 3
                        radius: 1
                        color: devRow.stateCol
                    }

                    MouseArea {
                        id: devMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: shellRoot.selectedIndex = devRow.index
                        onClicked: {
                            shellRoot.selectedIndex = devRow.index;
                            shellRoot.toggleConnect();
                        }
                    }

                    RowLayout {
                        id: devLay
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 10

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: devRow.modelData.name || devRow.modelData.mac
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                font.bold: devRow.modelData.connected
                                color: devRow.modelData.connected ? themeObj.color2 : themeObj.foreground
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }

                            Text {
                                text: devRow.modelData.mac + (devRow.modelData.trusted ? " · trusted" : "")
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                color: themeObj.color8
                            }
                        }

                        Text {
                            visible: Boolean(devRow.modelData.battery && devRow.modelData.battery !== "")
                            text: devRow.modelData.battery + "%"
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                            font.bold: true
                            color: themeObj.color3
                        }

                        Rectangle {
                            radius: themeObj.panelRadius
                            color: Qt.rgba(devRow.stateCol.r, devRow.stateCol.g, devRow.stateCol.b, 0.2)
                            implicitWidth: stLbl.implicitWidth + 10
                            implicitHeight: stLbl.implicitHeight + 4

                            Text {
                                id: stLbl
                                anchors.centerIn: parent
                                text: devRow.modelData.connected ? "CONNECTED" : (devRow.modelData.paired ? "PAIRED" : "NEW")
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                font.bold: true
                                color: devRow.stateCol
                            }
                        }
                    }
                }
            }
        }
    }
}
