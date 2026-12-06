import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven Audio Mixer & Output Switcher (replaces pavucontrol).
// Uses pactl + the machine's `audio` CLI.
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property string audioCmd: Quickshell.env("HYDRIX_QS_AUDIO_CMD") || "audio"
    readonly property var tabs: ["Outputs", "Inputs", "Streams"]

    property int tabIndex: 0
    property var sinks: []
    property var sources: []
    property var streams: []
    property string defaultSink: ""
    property string defaultSource: ""
    property string activeKind: ""
    property int selectedIndex: 0

    readonly property var currentList: {
        if (tabIndex === 0) return sinks;
        if (tabIndex === 1) return sources;
        return streams;
    }

    readonly property var selectedEntry: (currentList.length > 0 && selectedIndex >= 0 && selectedIndex < currentList.length)
        ? currentList[selectedIndex] : null

    Process {
        id: pollProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    shellRoot.sinks = d.sinks || [];
                    shellRoot.sources = d.sources || [];
                    shellRoot.streams = d.streams || [];
                    shellRoot.defaultSink = d.defaultSink || "";
                    shellRoot.defaultSource = d.defaultSource || "";
                    shellRoot.activeKind = d.activeKind || "";
                    if (shellRoot.currentList.length === 0) shellRoot.selectedIndex = 0;
                    else if (shellRoot.selectedIndex >= shellRoot.currentList.length) shellRoot.selectedIndex = shellRoot.currentList.length - 1;
                } catch (e) {}
            }
        }
    }

    Process {
        id: mutProc
        running: false
        onExited: shellRoot.refresh()
    }

    function refresh() {
        if (pollProc.running) return;
        const script = [
            'ds=$(pactl get-default-sink 2>/dev/null || true)',
            'dsrc=$(pactl get-default-source 2>/dev/null || true)',
            'kind=$("$1" output 2>/dev/null || true)',
            'sinks=$(pactl -f json list sinks 2>/dev/null | jq -c --arg d "$ds" \'[.[] | {id:(.index|tostring),name:.name,label:(.description // .name),vol:((.volume | to_entries | .[0].value.value_percent // "0%") | sub("%$";"") | tonumber),mute:(.mute // false),isDefault:(.name == $d)}]\' || echo "[]")',
            'sources=$(pactl -f json list sources 2>/dev/null | jq -c --arg d "$dsrc" \'[.[] | select((.monitor_of // "") == "") | {id:(.index|tostring),name:.name,label:(.description // .name),vol:((.volume | to_entries | .[0].value.value_percent // "0%") | sub("%$";"") | tonumber),mute:(.mute // false),isDefault:(.name == $d)}]\' || echo "[]")',
            'streams=$(pactl -f json list sink-inputs 2>/dev/null | jq -c \'[.[] | {id:(.index|tostring),name:(.index|tostring),label:((.properties["application.name"] // "Stream") + (if (.properties["media.name"] // "") != "" then " - " + .properties["media.name"] else "" end)),vol:((.volume | to_entries | .[0].value.value_percent // "0%") | sub("%$";"") | tonumber),mute:(.mute // false),isDefault:false}]\' || echo "[]")',
            'jq -cn --arg ds "$ds" --arg dsrc "$dsrc" --arg kind "$kind" --argjson sinks "$sinks" --argjson sources "$sources" --argjson streams "$streams" \'{defaultSink:$ds,defaultSource:$dsrc,activeKind:$kind,sinks:$sinks,sources:$sources,streams:$streams}\''
        ].join("\n");
        pollProc.command = ["sh", "-c", script, "--", audioCmd];
        pollProc.running = true;
    }

    function runCmd(argv) {
        if (mutProc.running) return;
        mutProc.command = argv;
        mutProc.running = true;
    }

    function quickOutput(which) {
        runCmd([audioCmd, which]);
    }

    function adjustVol(delta) {
        const it = selectedEntry;
        if (!it) return;
        const target = Math.max(0, Math.min(150, it.vol + delta));
        if (tabIndex === 0) runCmd(["pactl", "set-sink-volume", it.name, target + "%"]);
        else if (tabIndex === 1) runCmd(["pactl", "set-source-volume", it.name, target + "%"]);
        else runCmd(["pactl", "set-sink-input-volume", it.id, target + "%"]);
    }

    function toggleMute() {
        const it = selectedEntry;
        if (!it) return;
        if (tabIndex === 0) runCmd(["pactl", "set-sink-mute", it.name, "toggle"]);
        else if (tabIndex === 1) runCmd(["pactl", "set-source-mute", it.name, "toggle"]);
        else runCmd(["pactl", "set-sink-input-mute", it.id, "toggle"]);
    }

    function setDefault() {
        const it = selectedEntry;
        if (!it) return;
        if (tabIndex === 0) runCmd(["pactl", "set-default-sink", it.name]);
        else if (tabIndex === 1) runCmd(["pactl", "set-default-source", it.name]);
    }

    function moveSel(delta) {
        if (currentList.length === 0) return;
        const next = Math.max(0, Math.min(currentList.length - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    onTabIndexChanged: selectedIndex = 0

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        refresh();
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "AUDIO"
        subtitle: shellRoot.activeKind
        ipcTarget: "audio"
        panelW: 640
        panelH: 480
        hintText: "j/k nav  h/l vol ±5%  m mute  enter default  tab section  1/2/3 spkr/hp/bt  esc close"
        onClosed: Qt.quit()

        headerActions: [
            Repeater {
                model: [
                    { k: "1", lbl: "SPKR", arg: "speakers" },
                    { k: "2", lbl: "HP", arg: "headphones" },
                    { k: "3", lbl: "BT", arg: "bluetooth" }
                ]
                Rectangle {
                    required property var modelData
                    readonly property bool active: shellRoot.activeKind.indexOf(modelData.lbl) >= 0
                    radius: themeObj.panelRadius
                    color: active
                        ? themeObj.color4
                        : (qMouse.containsMouse ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.25) : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2))
                    implicitWidth: qLbl.implicitWidth + 12
                    implicitHeight: qLbl.implicitHeight + 6

                    Text {
                        id: qLbl
                        anchors.centerIn: parent
                        text: modelData.lbl + " (" + modelData.k + ")"
                        font.family: themeObj.fontFamily
                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                        font.bold: parent.active
                        color: parent.active ? themeObj.color0 : themeObj.foreground
                    }

                    MouseArea {
                        id: qMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: shellRoot.quickOutput(modelData.arg)
                    }
                }
            }
        ]

        bodyContent: ColumnLayout {
            anchors.fill: parent
            spacing: 8
            focus: true
            Component.onCompleted: forceActiveFocus()

            Keys.onPressed: event => {
                if (popup.closing) return;
                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                const shift = Boolean(event.modifiers & Qt.ShiftModifier);

                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                        || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                    popup.requestClose(); event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || (ctrl && event.key === Qt.Key_N)) {
                    shellRoot.moveSel(1); event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || (ctrl && event.key === Qt.Key_P)) {
                    shellRoot.moveSel(-1); event.accepted = true;
                } else if (event.key === Qt.Key_L || event.key === Qt.Key_Right || event.key === Qt.Key_Plus || event.key === Qt.Key_Equal) {
                    shellRoot.adjustVol(shift ? 1 : 5); event.accepted = true;
                } else if (event.key === Qt.Key_H || event.key === Qt.Key_Left || event.key === Qt.Key_Minus) {
                    shellRoot.adjustVol(shift ? -1 : -5); event.accepted = true;
                } else if (event.key === Qt.Key_M) {
                    shellRoot.toggleMute(); event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                    shellRoot.setDefault(); event.accepted = true;
                } else if (event.key === Qt.Key_Tab) {
                    shellRoot.tabIndex = (shellRoot.tabIndex + 1) % shellRoot.tabs.length; event.accepted = true;
                } else if (event.key === Qt.Key_Backtab) {
                    shellRoot.tabIndex = (shellRoot.tabIndex - 1 + shellRoot.tabs.length) % shellRoot.tabs.length; event.accepted = true;
                } else if (event.key === Qt.Key_1) {
                    shellRoot.quickOutput("speakers"); event.accepted = true;
                } else if (event.key === Qt.Key_2) {
                    shellRoot.quickOutput("headphones"); event.accepted = true;
                } else if (event.key === Qt.Key_3) {
                    shellRoot.quickOutput("bluetooth"); event.accepted = true;
                } else if (event.key === Qt.Key_R) {
                    shellRoot.refresh(); event.accepted = true;
                }
            }

            Row {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: shellRoot.tabs

                    Rectangle {
                        required property string modelData
                        required property int index
                        readonly property bool active: index === shellRoot.tabIndex
                        readonly property int cnt: index === 0 ? shellRoot.sinks.length : (index === 1 ? shellRoot.sources.length : shellRoot.streams.length)
                        radius: themeObj.panelRadius
                        color: active ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.16)
                        implicitWidth: tLbl.implicitWidth + 14
                        implicitHeight: tLbl.implicitHeight + 6

                        Text {
                            id: tLbl
                            anchors.centerIn: parent
                            text: modelData + " (" + parent.cnt + ")"
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                            font.bold: parent.active
                            color: parent.active ? themeObj.color0 : themeObj.foreground
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: shellRoot.tabIndex = index
                        }
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                Text {
                    visible: shellRoot.currentList.length === 0
                    anchors.centerIn: parent
                    text: "No " + shellRoot.tabs[shellRoot.tabIndex].toLowerCase()
                    font.family: themeObj.fontFamily
                    font.pixelSize: themeObj.fontSizePx
                    color: themeObj.color8
                }

                ListView {
                    id: listView
                    anchors.fill: parent
                    visible: shellRoot.currentList.length > 0
                    model: shellRoot.currentList
                    currentIndex: shellRoot.selectedIndex
                    spacing: 6
                    clip: true
                    highlightMoveDuration: 0
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: audRow
                        required property var modelData
                        required property int index

                        readonly property bool isSel: index === shellRoot.selectedIndex
                        readonly property color barCol: modelData.mute ? themeObj.color1 : (modelData.isDefault ? themeObj.color2 : themeObj.color4)

                        width: listView.width
                        height: audLay.implicitHeight + 16
                        radius: themeObj.panelRadius
                        color: isSel
                            ? Qt.rgba(barCol.r, barCol.g, barCol.b, 0.15)
                            : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.08)
                        border.width: isSel ? 1 : 0
                        border.color: Qt.rgba(barCol.r, barCol.g, barCol.b, 0.5)

                        Rectangle {
                            visible: audRow.isSel
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: 3
                            radius: 1
                            color: audRow.barCol
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true
                            onEntered: shellRoot.selectedIndex = audRow.index
                            onClicked: {
                                shellRoot.selectedIndex = audRow.index;
                                shellRoot.setDefault();
                            }
                            onWheel: wheel => {
                                shellRoot.selectedIndex = audRow.index;
                                shellRoot.adjustVol(wheel.angleDelta.y > 0 ? 5 : -5);
                            }
                        }

                        ColumnLayout {
                            id: audLay
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 6

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Text {
                                    visible: audRow.modelData.isDefault
                                    text: "●"
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx
                                    color: themeObj.color2
                                }

                                Text {
                                    text: audRow.modelData.label
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx
                                    font.bold: audRow.modelData.isDefault
                                    color: audRow.modelData.mute ? themeObj.color8 : themeObj.foreground
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }

                                Text {
                                    text: audRow.modelData.mute ? "MUTED" : (audRow.modelData.vol + "%")
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx
                                    font.bold: true
                                    color: audRow.modelData.mute ? themeObj.color1 : themeObj.color4
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 6
                                radius: 2
                                color: Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.25)

                                Rectangle {
                                    width: parent.width * Math.min(1.0, audRow.modelData.vol / 100.0)
                                    height: parent.height
                                    radius: 2
                                    color: audRow.barCol
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
