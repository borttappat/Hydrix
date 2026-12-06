import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import qs

// Keyboard-driven notification center panel (title, Clear button, DND switch,
// selectable scrollable list, and keybind hint footer).
Item {
    id: panel

    required property var theme
    required property var items
    required property bool dnd
    property bool previewControls: false
    property int selectedIndex: 0
    property var seenCardIds: ({})

    signal clearAll()
    signal toggleDnd()
    signal dismissItem(int itemId)
    signal invokeAction(int itemId, var actionObj)
    signal spawnSample()
    signal closeRequested()

    focus: true

    readonly property color fillBg: Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.notifyOpacity)

    function focusPanel() {
        panel.forceActiveFocus();
    }

    function moveSel(delta) {
        const len = items ? items.length : 0;
        if (len === 0) {
            selectedIndex = 0;
            return;
        }
        const next = Math.max(0, Math.min(len - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    function dismissSelected() {
        const len = items ? items.length : 0;
        if (len === 0 || selectedIndex < 0 || selectedIndex >= len) return;
        const cardItem = listView.itemAtIndex(selectedIndex);
        if (cardItem && typeof cardItem.requestDismiss === "function") {
            cardItem.requestDismiss();
        } else {
            panel.dismissItem(items[selectedIndex].id);
        }
    }

    function activateSelected() {
        const len = items ? items.length : 0;
        if (len === 0 || selectedIndex < 0 || selectedIndex >= len) return;
        const item = items[selectedIndex];
        if (item.actions && item.actions.length > 0) {
            panel.invokeAction(item.id, item.actions[0]);
        } else {
            dismissSelected();
        }
    }

    onItemsChanged: {
        const len = items ? items.length : 0;
        if (len === 0) {
            selectedIndex = 0;
        } else if (selectedIndex >= len) {
            selectedIndex = len - 1;
        }
    }

    Keys.onPressed: event => {
        const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
        const shift = Boolean(event.modifiers & Qt.ShiftModifier);

        if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
            panel.closeRequested();
            event.accepted = true;
        } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || event.key === Qt.Key_Tab
                || (ctrl && event.key === Qt.Key_N)) {
            panel.moveSel(1);
            event.accepted = true;
        } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab
                || (ctrl && event.key === Qt.Key_P)) {
            panel.moveSel(-1);
            event.accepted = true;
        } else if (event.key === Qt.Key_PageDown) {
            panel.moveSel(5);
            event.accepted = true;
        } else if (event.key === Qt.Key_PageUp) {
            panel.moveSel(-5);
            event.accepted = true;
        } else if ((event.key === Qt.Key_G && !shift) || event.key === Qt.Key_Home) {
            panel.moveSel(-999999);
            event.accepted = true;
        } else if ((event.key === Qt.Key_G && shift) || event.key === Qt.Key_End) {
            panel.moveSel(999999);
            event.accepted = true;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            panel.activateSelected();
            event.accepted = true;
        } else if (event.key === Qt.Key_X || (event.key === Qt.Key_D && !shift)
                || event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
            panel.dismissSelected();
            event.accepted = true;
        } else if (event.key === Qt.Key_D && shift) {
            panel.toggleDnd();
            event.accepted = true;
        } else if (event.key === Qt.Key_C) {
            panel.clearAll();
            event.accepted = true;
        } else if (panel.previewControls && event.key === Qt.Key_N) {
            panel.spawnSample();
            event.accepted = true;
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: theme.panelRadius
        color: panel.fillBg
        border.width: theme.borderWidth
        border.color: theme.color4
        visible: !theme.shadowEnabled
    }

    Loader {
        active: theme.shadowEnabled
        anchors.fill: parent
        sourceComponent: Item {
            anchors.fill: parent
            Rectangle {
                id: pSrc
                anchors.fill: parent
                radius: theme.panelRadius
                color: panel.fillBg
                border.width: theme.borderWidth
                border.color: theme.color4
                layer.enabled: true
                visible: false
            }
            MultiEffect {
                anchors.fill: pSrc
                source: pSrc
                shadowEnabled: true
                shadowColor: Qt.rgba(0, 0, 0, 0.75)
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

        // Header: Notifications + Clear (+ Sample in preview mode)
        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Text {
                text: "NOTIFICATIONS"
                font.family: theme.fontFamily
                font.pixelSize: theme.fontSizePx
                font.bold: true
                font.letterSpacing: 0.8
                color: theme.color4
                Layout.fillWidth: true
            }

            Rectangle {
                visible: panel.previewControls
                radius: theme.panelRadius
                color: sampleMouse.containsMouse
                    ? theme.color4
                    : Qt.rgba(theme.color4.r, theme.color4.g, theme.color4.b, 0.18)
                implicitWidth: sampleLbl.implicitWidth + 12
                implicitHeight: sampleLbl.implicitHeight + 6

                Text {
                    id: sampleLbl
                    anchors.centerIn: parent
                    text: "+ Sample (n)"
                    font.family: theme.fontFamily
                    font.pixelSize: Math.max(10, theme.fontSizePx - 1)
                    color: sampleMouse.containsMouse ? theme.color0 : theme.color4
                }

                MouseArea {
                    id: sampleMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panel.spawnSample()
                }
            }

            Rectangle {
                radius: theme.panelRadius
                color: clearMouse.containsMouse
                    ? theme.color4
                    : Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.2)
                implicitWidth: clearLbl.implicitWidth + 14
                implicitHeight: clearLbl.implicitHeight + 6

                Text {
                    id: clearLbl
                    anchors.centerIn: parent
                    text: "Clear (c)"
                    font.family: theme.fontFamily
                    font.pixelSize: Math.max(10, theme.fontSizePx - 1)
                    color: clearMouse.containsMouse ? theme.color0 : theme.foreground
                }

                MouseArea {
                    id: clearMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panel.clearAll()
                }
            }
        }

        // Do not disturb toggle row
        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Text {
                text: "Do not disturb (D)"
                font.family: theme.fontFamily
                font.pixelSize: theme.fontSizePx
                color: theme.foreground
                Layout.fillWidth: true
            }

            Rectangle {
                width: 34
                height: 18
                radius: 9
                color: panel.dnd ? theme.color4 : Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.35)

                Rectangle {
                    width: 14
                    height: 14
                    radius: 7
                    y: 2
                    x: panel.dnd ? (parent.width - width - 2) : 2
                    color: panel.dnd ? theme.color0 : theme.foreground
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panel.toggleDnd()
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: 1
            color: Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.25)
        }

        // Keyboard-selectable notification list
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            Text {
                visible: !panel.items || panel.items.length === 0
                anchors.centerIn: parent
                text: "No notifications"
                font.family: theme.fontFamily
                font.pixelSize: theme.fontSizePx
                color: theme.color8
            }

            ListView {
                id: listView
                anchors.fill: parent
                visible: Boolean(panel.items && panel.items.length > 0)
                model: panel.items || []
                currentIndex: panel.selectedIndex
                spacing: 8
                clip: true
                highlightMoveDuration: 0
                boundsBehavior: Flickable.StopAtBounds

                delegate: NotifyCard {
                    required property var modelData
                    required property int index
                    width: listView.width
                    theme: panel.theme
                    itemData: modelData
                    selected: index === panel.selectedIndex
                    animateArrival: !panel.seenCardIds[modelData.id]
                    Component.onCompleted: {
                        panel.seenCardIds[modelData.id] = true;
                    }
                    onHovered: panel.selectedIndex = index
                    onDismissed: panel.dismissItem(modelData.id)
                    onActionTriggered: act => panel.invokeAction(modelData.id, act)
                }
            }
        }

        Rectangle {
            Layout.fillWidth: true
            height: 1
            color: Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.2)
        }

        Text {
            Layout.fillWidth: true
            text: panel.previewControls
                ? "j/k nav  enter act  x dismiss  D dnd  n sample  c clear  esc quit"
                : "j/k nav  enter act  x dismiss  D dnd  c clear  esc close"
            font.family: theme.fontFamily
            font.pixelSize: Math.max(9, theme.fontSizePx - 3)
            color: theme.color8
            elide: Text.ElideRight
        }
    }
}
