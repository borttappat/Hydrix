import QtQuick
import QtQuick.Layouts
import Quickshell

// Floating keyboard-driven Session & Power Menu using PopupShell + PanelGlitch.
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property var actions: [
        { key: "l", label: "Lock Screen", desc: "Lock session with hyprlock", cmd: "hyprlock", danger: false },
        { key: "s", label: "Suspend", desc: "Suspend machine to RAM", cmd: "systemctl suspend", danger: false },
        { key: "e", label: "Logout", desc: "Stop waypipe sessions and exit Hyprland", cmd: "hydrix session exit", danger: true },
        { key: "r", label: "Reboot", desc: "Restart the machine", cmd: "systemctl reboot", danger: true },
        { key: "p", label: "Shutdown", desc: "Power off the machine", cmd: "systemctl poweroff", danger: true }
    ]

    property int selectedIndex: 0
    property int confirmIndex: -1
    property string pendingCmd: ""

    function triggerIndex(idx) {
        if (idx < 0 || idx >= actions.length) return;
        const a = actions[idx];
        selectedIndex = idx;
        if (a.danger && confirmIndex !== idx) {
            confirmIndex = idx;
            return;
        }
        pendingCmd = a.cmd;
        popup.requestClose();
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "SESSION"
        subtitle: shellRoot.confirmIndex >= 0 ? ("confirm " + shellRoot.actions[shellRoot.confirmIndex].label.toLowerCase() + "?") : ""
        ipcTarget: "power"
        panelW: 440
        panelH: 340
        hintText: shellRoot.confirmIndex >= 0
            ? "y / enter confirm  n / esc cancel"
            : "j/k nav  enter select  l/s/e/r/p hotkey  esc close"
        onClosed: {
            if (shellRoot.pendingCmd !== "") {
                Quickshell.execDetached(["sh", "-c", shellRoot.pendingCmd]);
            }
            Qt.quit();
        }

        bodyContent: ColumnLayout {
            anchors.fill: parent
            spacing: 6
            focus: true

            Component.onCompleted: forceActiveFocus()

            Keys.onPressed: event => {
                if (popup.closing) return;
                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);

                if (shellRoot.confirmIndex >= 0) {
                    if (event.key === Qt.Key_Y || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        shellRoot.triggerIndex(shellRoot.confirmIndex);
                    } else if (event.key === Qt.Key_N || event.key === Qt.Key_Escape) {
                        shellRoot.confirmIndex = -1;
                    }
                    event.accepted = true;
                    return;
                }

                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                        || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                    popup.requestClose();
                    event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || event.key === Qt.Key_Tab) {
                    shellRoot.selectedIndex = (shellRoot.selectedIndex + 1) % shellRoot.actions.length;
                    event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab) {
                    shellRoot.selectedIndex = (shellRoot.selectedIndex - 1 + shellRoot.actions.length) % shellRoot.actions.length;
                    event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                    shellRoot.triggerIndex(shellRoot.selectedIndex);
                    event.accepted = true;
                } else if (event.key === Qt.Key_L) {
                    shellRoot.triggerIndex(0); event.accepted = true;
                } else if (event.key === Qt.Key_S) {
                    shellRoot.triggerIndex(1); event.accepted = true;
                } else if (event.key === Qt.Key_E) {
                    shellRoot.triggerIndex(2); event.accepted = true;
                } else if (event.key === Qt.Key_R) {
                    shellRoot.triggerIndex(3); event.accepted = true;
                } else if (event.key === Qt.Key_P) {
                    shellRoot.triggerIndex(4); event.accepted = true;
                }
            }

            Repeater {
                model: shellRoot.actions

                Rectangle {
                    id: actRow
                    required property var modelData
                    required property int index

                    readonly property bool isSel: index === shellRoot.selectedIndex
                    readonly property bool isConfirm: index === shellRoot.confirmIndex
                    readonly property color accent: isConfirm ? themeObj.color1 : (modelData.danger ? themeObj.color3 : themeObj.color4)

                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: themeObj.panelRadius
                    color: isConfirm
                        ? Qt.rgba(themeObj.color1.r, themeObj.color1.g, themeObj.color1.b, 0.24)
                        : (isSel
                            ? Qt.rgba(accent.r, accent.g, accent.b, 0.16)
                            : (rowMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1) : "transparent"))
                    border.width: (isSel || isConfirm) ? 1 : 0
                    border.color: accent

                    Rectangle {
                        visible: actRow.isSel || actRow.isConfirm
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 3
                        radius: 1
                        color: actRow.accent
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: {
                            if (shellRoot.confirmIndex < 0) shellRoot.selectedIndex = actRow.index;
                        }
                        onClicked: shellRoot.triggerIndex(actRow.index)
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 12

                        Rectangle {
                            implicitWidth: 26
                            implicitHeight: 24
                            radius: themeObj.panelRadius
                            color: actRow.isSel ? actRow.accent : Qt.rgba(actRow.accent.r, actRow.accent.g, actRow.accent.b, 0.18)

                            Text {
                                anchors.centerIn: parent
                                text: actRow.modelData.key
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                font.bold: true
                                color: actRow.isSel ? themeObj.color0 : actRow.accent
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: actRow.isConfirm ? ("Confirm " + actRow.modelData.label + "?") : actRow.modelData.label
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                font.bold: true
                                color: actRow.isConfirm ? themeObj.color1 : themeObj.foreground
                            }

                            Text {
                                text: actRow.isConfirm ? "Press Enter or y to proceed, Esc to cancel" : actRow.modelData.desc
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                color: themeObj.color8
                            }
                        }
                    }
                }
            }
        }
    }
}
