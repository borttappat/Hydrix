import QtQuick
import QtQuick.Layouts
import QtQuick.Effects

// Card container matching `.block` in modules/eww.nix: rounded translucent fill,
// optional box shadow, bold title + optional aside header, and optional scroll body.
Item {
    id: block

    required property var theme
    property string title: ""
    property string aside: ""
    property bool scrollable: true
    property int fixedContentHeight: -1
    default property alias content: bodyCol.data

    readonly property bool hasBody: bodyCol.implicitHeight > 0
    readonly property real naturalHeight: Math.ceil(
        headerRow.implicitHeight
        + (hasBody ? (4 + bodyCol.implicitHeight) : 0)
        + theme.blockPadV * 2
    )

    implicitHeight: fixedContentHeight >= 0
        ? Math.ceil(headerRow.implicitHeight + (fixedContentHeight > 0 ? (4 + fixedContentHeight) : 0) + theme.blockPadV * 2)
        : naturalHeight

    Rectangle {
        id: cardBg
        anchors.fill: parent
        radius: theme.panelRadius
        color: theme.panelBg
        visible: !theme.shadowEnabled
    }

    Loader {
        active: theme.shadowEnabled
        anchors.fill: parent
        sourceComponent: Item {
            anchors.fill: parent
            Rectangle {
                id: shadowSource
                anchors.fill: parent
                radius: theme.panelRadius
                color: theme.panelBg
                layer.enabled: true
                visible: false
            }
            MultiEffect {
                anchors.fill: shadowSource
                source: shadowSource
                shadowEnabled: true
                shadowColor: theme.shadowColor
                shadowBlur: theme.shadowBlur
                shadowHorizontalOffset: 0
                shadowVerticalOffset: theme.shadowOffsetY
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: theme.blockPadV
        anchors.bottomMargin: theme.blockPadV
        anchors.leftMargin: theme.blockPadH
        anchors.rightMargin: theme.blockPadH
        spacing: (block.hasBody || block.fixedContentHeight > 0) ? 4 : 0

        RowLayout {
            id: headerRow
            Layout.fillWidth: true
            spacing: 6

            Text {
                text: block.title
                font.family: theme.fontFamily
                font.pixelSize: theme.fontSizePx
                font.bold: true
                font.letterSpacing: theme.fontSizePx * 0.06
                color: theme.color4
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignLeft
            }

            Text {
                visible: block.aside !== ""
                text: block.aside
                font.family: theme.fontFamily
                font.pixelSize: theme.fontSizePx
                font.bold: true
                color: theme.foreground
                elide: Text.ElideRight
                Layout.maximumWidth: Math.max(0, (block.width - theme.blockPadH * 2) * 0.78)
            }
        }

        Flickable {
            id: scroller
            Layout.fillWidth: true
            Layout.fillHeight: block.scrollable && block.fixedContentHeight < 0
            Layout.minimumHeight: 0
            Layout.preferredHeight: block.fixedContentHeight >= 0
                ? block.fixedContentHeight
                : (block.scrollable ? -1 : bodyCol.implicitHeight)
            contentWidth: width
            contentHeight: bodyCol.implicitHeight
            clip: true
            interactive: block.scrollable && contentHeight > height
            boundsBehavior: Flickable.StopAtBounds

            onContentHeightChanged: {
                const maxY = Math.max(0, contentHeight - height);
                if (contentY > maxY) contentY = maxY;
            }
            onHeightChanged: {
                const maxY = Math.max(0, contentHeight - height);
                if (contentY > maxY) contentY = maxY;
            }

            Column {
                id: bodyCol
                width: scroller.width
                spacing: 0
            }
        }
    }
}
