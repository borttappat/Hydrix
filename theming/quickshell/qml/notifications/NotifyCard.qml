import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import qs

// Notification card matching Hydrix's swaync style: translucent color0 fill,
// per-VM or host accent border, bold color3 summary, wrapped foreground body,
// optional action buttons, and waybar-matched RowGlitch on arrival.
Item {
    id: card

    required property var theme
    required property var itemData
    property bool showDismiss: true
    property bool selected: false
    property bool animateArrival: true

    signal dismissed()
    signal actionTriggered(var actionObj)
    signal hovered()

    implicitWidth: parent ? parent.width : theme.notifyWidth
    implicitHeight: contentCol.implicitHeight + 24

    readonly property color borderColor: {
        const cat = itemData.category || "";
        let vm = "";
        if (cat.indexOf("hydrix-vm-") === 0) {
            vm = cat.slice("hydrix-vm-".length);
        } else {
            const m = /^\[([^\]]+)\]/.exec(itemData.summary || "");
            if (m) vm = m[1];
        }
        if (vm && theme.vmBorders && theme.vmBorders[vm]) {
            const hex = String(theme.vmBorders[vm]).replace(/^#/, "");
            return "#" + hex.slice(0, 6);
        }
        if (itemData.urgency === "critical") return theme.color1;
        return theme.color4;
    }

    readonly property color fillBg: Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.notifyOpacity)

    function relTime(ts) {
        if (!ts) return "";
        const s = Math.max(0, Math.floor((Date.now() - ts) / 1000));
        if (s < 5) return "now";
        if (s < 60) return s + "s";
        if (s < 3600) return Math.floor(s / 60) + "m";
        return Math.floor(s / 3600) + "h";
    }

    property bool dismissing: false

    function requestDismiss() {
        if (dismissing) return;
        dismissing = true;
        cardGlitch.playClose();
    }

    PanelGlitch {
        id: cardGlitch
        anchors.fill: parent
        theme: card.theme
        openFrames: card.theme.glitchFrames
        closeFrames: 4
        strength: Math.min(1.0, card.theme.glitchStrength * 0.75)
        unit: 26
        tear: 0.06
        vsplit: 0.04
        autoOpen: card.animateArrival
        openDelayMs: 16
        onClosed: card.dismissed()

        Item {
            anchors.fill: parent

            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
                onEntered: card.hovered()
            }

            Rectangle {
                anchors.fill: parent
                radius: card.theme.panelRadius
                color: card.fillBg
                border.width: card.theme.borderWidth
                border.color: card.borderColor
                visible: !card.theme.shadowEnabled
            }

            Loader {
                active: card.theme.shadowEnabled
                anchors.fill: parent
                sourceComponent: Item {
                    anchors.fill: parent
                    Rectangle {
                        id: cardSrc
                        anchors.fill: parent
                        radius: card.theme.panelRadius
                        color: card.fillBg
                        border.width: card.theme.borderWidth
                        border.color: card.borderColor
                        layer.enabled: true
                        visible: false
                    }
                    MultiEffect {
                        anchors.fill: cardSrc
                        source: cardSrc
                        shadowEnabled: true
                        shadowColor: Qt.rgba(0, 0, 0, 0.75)
                        shadowBlur: 0.35
                        shadowHorizontalOffset: 0
                        shadowVerticalOffset: 1
                    }
                }
            }

            // Keyboard selection highlight: subtle accent tint + left bar.
            Rectangle {
                visible: card.selected
                anchors.fill: parent
                anchors.margins: card.theme.borderWidth
                radius: Math.max(0, card.theme.panelRadius - 1)
                color: Qt.rgba(card.borderColor.r, card.borderColor.g, card.borderColor.b, 0.14)
            }

            Rectangle {
                visible: card.selected
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.leftMargin: card.theme.borderWidth
                anchors.topMargin: card.theme.borderWidth
                anchors.bottomMargin: card.theme.borderWidth
                width: 3
                color: card.borderColor
            }

            ColumnLayout {
                id: contentCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 12
                spacing: 4

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Text {
                        text: card.itemData.summary || card.itemData.appName || "Notification"
                        font.family: card.theme.fontFamily
                        font.pixelSize: card.theme.fontSizePx
                        font.bold: true
                        color: card.itemData.urgency === "critical" ? card.theme.color1 : card.theme.color3
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        visible: (card.itemData.appName || "") !== "" && card.itemData.appName !== card.itemData.summary
                        text: card.itemData.appName || ""
                        font.family: card.theme.fontFamily
                        font.pixelSize: Math.max(10, card.theme.fontSizePx - 2)
                        color: card.theme.color8
                    }

                    Text {
                        text: card.relTime(card.itemData.timestamp)
                        font.family: card.theme.fontFamily
                        font.pixelSize: Math.max(10, card.theme.fontSizePx - 2)
                        color: card.theme.color8
                    }

                    Text {
                        visible: card.showDismiss
                        text: "×"
                        font.family: card.theme.fontFamily
                        font.pixelSize: card.theme.fontSizePx + 1
                        font.bold: true
                        color: closeMouse.containsMouse ? card.theme.color1 : card.theme.color8

                        MouseArea {
                            id: closeMouse
                            anchors.fill: parent
                            anchors.margins: -4
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: card.requestDismiss()
                        }
                    }
                }

                Text {
                    visible: (card.itemData.body || "") !== ""
                    text: card.itemData.body || ""
                    font.family: card.theme.fontFamily
                    font.pixelSize: card.theme.fontSizePx
                    color: card.theme.foreground
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                }

                Row {
                    visible: Boolean(card.itemData.actions && card.itemData.actions.length > 0)
                    spacing: 6
                    Layout.topMargin: 4

                    Repeater {
                        model: card.itemData.actions || []

                        Rectangle {
                            required property var modelData
                            required property int index
                            readonly property bool primaryFocus: card.selected && index === 0
                            radius: card.theme.panelRadius
                            color: actMouse.containsMouse
                                ? card.theme.color4
                                : (primaryFocus
                                    ? Qt.rgba(card.borderColor.r, card.borderColor.g, card.borderColor.b, 0.28)
                                    : Qt.rgba(card.theme.color8.r, card.theme.color8.g, card.theme.color8.b, 0.2))
                            border.width: primaryFocus ? 1 : 0
                            border.color: card.borderColor
                            implicitWidth: actLbl.implicitWidth + 14
                            implicitHeight: actLbl.implicitHeight + 6

                            Text {
                                id: actLbl
                                anchors.centerIn: parent
                                text: modelData.text || modelData.identifier || "Action"
                                font.family: card.theme.fontFamily
                                font.pixelSize: Math.max(10, card.theme.fontSizePx - 1)
                                color: actMouse.containsMouse ? card.theme.color0 : card.theme.foreground
                            }

                            MouseArea {
                                id: actMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: card.actionTriggered(modelData)
                            }
                        }
                    }
                }
            }
        }
    }
}
