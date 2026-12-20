import QtQuick
import QtQuick.Layouts
import QtQuick.Effects

// Card container matching `.block` in modules/eww.nix: rounded translucent fill,
// optional box shadow, bold title + optional aside header, optional scroll body,
// and an optional non-scrolling pinned footer (used for embedded history graphs).
Item {
    id: block

    required property var theme
    property string title: ""
    property string aside: ""
    property bool scrollable: true
    property bool expandFooter: false
    property int fixedContentHeight: -1
    default property alias content: bodyCol.data
    property alias footer: footerCol.data

    readonly property bool hasBody: bodyCol.implicitHeight > 0
    readonly property bool hasFooter: footerCol.children.length > 0 && footerCol.implicitHeight > 0

    readonly property real naturalHeight: Math.ceil(
        headerRow.implicitHeight
        + (hasBody ? (4 + bodyCol.implicitHeight) : 0)
        + (hasFooter ? ((hasBody ? 6 : 4) + footerCol.implicitHeight) : 0)
        + theme.blockPadV * 2
    )

    // Floor height so pinned graph footers (plus a couple body rows) are never crushed.
    readonly property real minHeight: Math.ceil(
        headerRow.implicitHeight
        + (hasFooter
            ? ((hasBody ? (6 + Math.min(bodyCol.implicitHeight, 48)) : 4) + footerCol.implicitHeight)
            : 0)
        + theme.blockPadV * 2
    )

    implicitHeight: fixedContentHeight >= 0
        ? Math.ceil(
            headerRow.implicitHeight
            + (fixedContentHeight > 0 ? (4 + fixedContentHeight) : 0)
            + (hasFooter ? (6 + footerCol.implicitHeight) : 0)
            + theme.blockPadV * 2
          )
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
        spacing: (block.hasBody || block.hasFooter || block.fixedContentHeight > 0) ? 4 : 0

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
            Layout.maximumHeight: (block.expandFooter && block.hasFooter && block.hasBody)
                ? bodyCol.implicitHeight
                : Number.POSITIVE_INFINITY
            Layout.preferredHeight: block.fixedContentHeight >= 0
                ? block.fixedContentHeight
                : ((block.scrollable && !block.expandFooter) ? -1 : bodyCol.implicitHeight)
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

        ColumnLayout {
            id: footerCol
            visible: children.length > 0
            Layout.fillWidth: true
            Layout.fillHeight: block.expandFooter && children.length > 0
            Layout.preferredHeight: implicitHeight
            Layout.minimumHeight: implicitHeight
            Layout.topMargin: (block.hasBody && children.length > 0) ? 2 : 0
            spacing: 6
        }
    }
}
