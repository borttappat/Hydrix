import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

// Shared floating overlay chrome for all QuickShell popups & TUIs:
//   - Centered WlrLayer.Overlay PanelWindow (never tiled by Hyprland)
//   - PanelGlitch open/close animations matching launcher & notifications
//   - Translucent color0 panel, color4 border, drop shadow
//   - Header (title + subtitle + optional headerActions), body slot, hint footer
//   - Built-in IpcHandler so re-pressing the launch keybind toggles the popup closed
PanelWindow {
    id: popupWin

    required property var theme
    required property string ipcTarget
    property string title: ""
    property string subtitle: ""
    property string hintText: "j/k nav  enter select  esc close"
    property int panelW: 640
    property int panelH: 520
    property string layerNamespace: "quickshell-popup"
    property bool closing: false
    property real glitchStrength: theme ? theme.launcherStrength : 0.5
    property real glitchTear: 0.10

    property alias bodyContent: bodyHost.data
    property alias headerActions: headerActionsRow.data

    signal ready()
    signal closingStarted()
    signal closed()

    readonly property int padX: Math.max(44, Math.round(panelW * (glitchTear + 0.025)) + 6)
    readonly property int padY: 22
    readonly property color fillBg: Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.panelOpacity)

    visible: true
    implicitWidth: panelW + 2 * padX
    implicitHeight: panelH + 2 * padY
    exclusionMode: ExclusionMode.Ignore
    exclusiveZone: 0
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: layerNamespace
    WlrLayershell.keyboardFocus: closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
    color: "transparent"

    function requestClose() {
        if (closing) return;
        closing = true;
        closingStarted();
        shellGlitch.playClose();
    }

    IpcHandler {
        target: popupWin.ipcTarget

        function closePanel(): void {
            popupWin.requestClose();
        }
        function togglePanel(): void {
            popupWin.requestClose();
        }
    }

    PanelGlitch {
        id: shellGlitch
        x: popupWin.padX
        y: popupWin.padY
        width: popupWin.panelW
        height: popupWin.panelH
        theme: popupWin.theme
        unit: 48
        tear: popupWin.glitchTear
        openFrames: popupWin.theme ? popupWin.theme.launcherOpenFrames : 6
        closeFrames: popupWin.theme ? popupWin.theme.launcherCloseFrames : 5
        strength: popupWin.glitchStrength
        autoOpen: true
        openDelayMs: 20
        onOpened: popupWin.ready()
        onClosed: popupWin.closed()

        Item {
            anchors.fill: parent

            Rectangle {
                anchors.fill: parent
                radius: popupWin.theme.panelRadius
                color: popupWin.fillBg
                border.width: popupWin.theme.borderWidth
                border.color: popupWin.theme.color4
                visible: !popupWin.theme.shadowEnabled
            }

            Loader {
                active: popupWin.theme.shadowEnabled
                anchors.fill: parent
                sourceComponent: Item {
                    anchors.fill: parent
                    Rectangle {
                        id: pCardSrc
                        anchors.fill: parent
                        radius: popupWin.theme.panelRadius
                        color: popupWin.fillBg
                        border.width: popupWin.theme.borderWidth
                        border.color: popupWin.theme.color4
                        layer.enabled: true
                        visible: false
                    }
                    MultiEffect {
                        anchors.fill: pCardSrc
                        source: pCardSrc
                        shadowEnabled: true
                        shadowColor: Qt.rgba(0, 0, 0, 0.85)
                        shadowBlur: 0.35
                        shadowHorizontalOffset: 0
                        shadowVerticalOffset: 1
                    }
                }
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 14
                spacing: 10

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Text {
                        text: popupWin.title
                        font.family: popupWin.theme.fontFamily
                        font.pixelSize: popupWin.theme.fontSizePx
                        font.bold: true
                        font.letterSpacing: 0.8
                        color: popupWin.theme.color4
                    }

                    Text {
                        visible: popupWin.subtitle !== ""
                        text: popupWin.subtitle
                        font.family: popupWin.theme.fontFamily
                        font.pixelSize: Math.max(10, popupWin.theme.fontSizePx - 2)
                        color: popupWin.theme.color8
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                    }

                    Item {
                        visible: popupWin.subtitle === ""
                        Layout.fillWidth: true
                    }

                    Row {
                        id: headerActionsRow
                        spacing: 6
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    height: 1
                    color: Qt.rgba(popupWin.theme.color8.r, popupWin.theme.color8.g, popupWin.theme.color8.b, 0.25)
                }

                Item {
                    id: bodyHost
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }

                Rectangle {
                    visible: popupWin.hintText !== ""
                    Layout.fillWidth: true
                    height: 1
                    color: Qt.rgba(popupWin.theme.color8.r, popupWin.theme.color8.g, popupWin.theme.color8.b, 0.2)
                }

                Text {
                    visible: popupWin.hintText !== ""
                    Layout.fillWidth: true
                    text: popupWin.hintText
                    font.family: popupWin.theme.fontFamily
                    font.pixelSize: Math.max(9, popupWin.theme.fontSizePx - 3)
                    color: popupWin.theme.color8
                    elide: Text.ElideRight
                }
            }
        }
    }
}
