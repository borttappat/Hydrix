import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs

// A pill's dropdown menu: an overlay layer surface under the pill (above it on the dualbar
// bottom bar) with the popups' panel look and open/close glitch. An outside click closes it
// (focus grab over the menu and its bar), as does a second click on the same pill. Mouse
// only. A layer surface, not an xdg popup: Hyprland gives a layer popup no pointer input.
PanelWindow {
    id: dd

    required property var theme
    // The bar window the pills live in, kept in the focus grab so pill clicks still land.
    property var barWindow: null
    property Item anchorItem: null
    property bool upward: false
    // The menu's content; it is created when the dropdown opens and destroyed when it closes.
    property Component content: null
    property bool closing: false

    signal dismissed()

    readonly property int pad: 12
    readonly property real tear: 0.06
    readonly property int panelW: Math.max(120, (body.item ? body.item.implicitWidth : 0) + 2 * pad)
    readonly property int panelH: Math.max(24, (body.item ? body.item.implicitHeight : 0) + 2 * pad)
    readonly property int padX: Math.round(panelW * (tear + 0.025)) + 4
    readonly property int padY: 10
    readonly property color fillBg: Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.panelOpacity)

    function requestClose() {
        if (closing || !visible) return;
        closing = true;
        const g = glitchLoader.item;
        if (g && g.phase !== "hidden" && g.phase !== "closing") g.playClose();
        else dd.dismissed();
    }

    onVisibleChanged: if (visible) closing = false

    visible: anchorItem !== null && content !== null && body.status === Loader.Ready
    color: "transparent"
    implicitWidth: panelW + 2 * padX
    implicitHeight: panelH + 2 * padY

    // Centered under the pill, kept on screen; the bar window spans the screen from x 0,
    // so the pill's window position is its screen position.
    readonly property real pillCenter: {
        if (!anchorItem) return 0;
        const _deps = anchorItem.x + anchorItem.width + (anchorItem.parent ? anchorItem.parent.x : 0);
        return anchorItem.mapToItem(null, anchorItem.width / 2, 0).x;
    }
    readonly property int screenW: screen ? screen.width : 1920
    readonly property int screenH: screen ? screen.height : 1080
    readonly property int barH: barWindow ? barWindow.height : 0

    screen: barWindow ? barWindow.screen : null
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell-bar-menu"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    // Always placed from the top-left corner: a menu whose content grows after it maps then
    // moves with it, above the bottom bar as well as below the top one.
    anchors {
        top: true
        left: true
    }
    margins {
        left: Math.max(0, Math.min(dd.screenW - dd.implicitWidth, Math.round(dd.pillCenter - dd.implicitWidth / 2)))
        top: dd.upward
            ? Math.max(0, dd.screenH - dd.barH + dd.padY - dd.implicitHeight)
            : Math.max(0, Math.min(dd.screenH - dd.implicitHeight, dd.barH - dd.padY))
    }

    HyprlandFocusGrab {
        active: dd.visible && !dd.closing
        windows: dd.barWindow ? [dd, dd.barWindow] : [dd]
        onCleared: dd.requestClose()
    }

    Loader {
        id: glitchLoader
        active: dd.visible
        x: dd.padX
        y: dd.padY
        width: dd.panelW
        height: dd.panelH

        sourceComponent: PanelGlitch {
            theme: dd.theme
            unit: 40
            tear: dd.tear
            autoOpen: true
            onClosed: dd.dismissed()

            Item {
                anchors.fill: parent

                Rectangle {
                    anchors.fill: parent
                    radius: dd.theme.panelRadius
                    color: dd.fillBg
                    border.width: dd.theme.borderWidth
                    border.color: dd.theme.color4
                    visible: !dd.theme.shadowEnabled
                }

                Loader {
                    active: dd.theme.shadowEnabled
                    anchors.fill: parent
                    sourceComponent: Item {
                        anchors.fill: parent
                        Rectangle {
                            id: cardSrc
                            anchors.fill: parent
                            radius: dd.theme.panelRadius
                            color: dd.fillBg
                            border.width: dd.theme.borderWidth
                            border.color: dd.theme.color4
                            layer.enabled: true
                            visible: false
                        }
                        MultiEffect {
                            anchors.fill: cardSrc
                            source: cardSrc
                            shadowEnabled: true
                            shadowColor: Qt.rgba(0, 0, 0, 0.85)
                            shadowBlur: 0.35
                            shadowHorizontalOffset: 0
                            shadowVerticalOffset: 1
                        }
                    }
                }
            }
        }
    }

    // The content sits outside the glitch so its size is known before the panel opens;
    // it fades with the panel.
    Loader {
        id: body
        active: dd.anchorItem !== null && dd.content !== null
        sourceComponent: dd.content
        x: dd.padX + dd.pad
        y: dd.padY + dd.pad
        opacity: glitchLoader.item ? glitchLoader.item.panelAlpha : 0
    }

    Connections {
        target: body.item
        ignoreUnknownSignals: true
        function onCloseRequested() { dd.requestClose(); }
    }
}
