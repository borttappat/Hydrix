import QtQuick
import QtQuick.Layouts

// A dropdown section's title line: the title in color4 on the left, a summary on the right.
RowLayout {
    id: hdr

    required property var theme
    property string title: ""
    property string detail: ""

    spacing: 10

    Text {
        text: hdr.title
        font.family: hdr.theme.fontFamily
        font.pixelSize: hdr.theme.fontSizePx
        font.bold: true
        font.letterSpacing: hdr.theme.fontSizePx * 0.06
        color: hdr.theme.color4
    }

    Text {
        text: hdr.detail
        font.family: hdr.theme.fontFamily
        font.pixelSize: hdr.theme.fontSizePx
        font.bold: true
        color: hdr.theme.foreground
        horizontalAlignment: Text.AlignRight
        elide: Text.ElideRight
        Layout.fillWidth: true
    }
}
