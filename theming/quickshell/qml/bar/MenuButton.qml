import QtQuick

// A small text button for dropdown menus: outlined, filled on hover, lit while `active`.
Rectangle {
    id: btn

    required property var theme
    property string text: ""
    property bool active: false
    property bool available: true
    property color textColor: theme.foreground

    signal clicked()

    readonly property bool lit: available && (mouse.containsMouse || active)

    implicitWidth: lbl.implicitWidth + 12
    implicitHeight: lbl.implicitHeight + 4
    radius: theme.pillRadius
    color: lit
        ? Qt.rgba(theme.foreground.r, theme.foreground.g, theme.foreground.b, mouse.containsMouse ? 0.9 : 0.75)
        : "transparent"
    border.width: 1
    border.color: Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.4)
    opacity: available ? 1.0 : 0.4

    Text {
        id: lbl
        anchors.centerIn: parent
        text: btn.text
        font.family: btn.theme.fontFamily
        font.pixelSize: Math.max(9, btn.theme.fontSizePx - 1)
        color: btn.lit ? btn.theme.color0 : btn.textColor
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: btn.available ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: if (btn.available) btn.clicked()
    }
}
