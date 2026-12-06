import QtQuick

// 2-minute bar history graph matching `history-graph` in modules/eww.nix.
Item {
    id: graph

    required property var theme
    property var values: []

    implicitHeight: theme.graphHeight + 4
    height: implicitHeight

    Row {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: theme.graphHeight
        spacing: 1

        readonly property int count: Math.max(1, graph.values ? graph.values.length : 0)
        readonly property real barWidth: Math.max(1, (width - (count - 1)) / count)

        Repeater {
            model: graph.values || []

            Item {
                required property var modelData
                width: parent.barWidth
                height: theme.graphHeight

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: Math.max(0, Math.min(theme.graphHeight, Number(parent.modelData) || 0))
                    color: height > 0 ? theme.color4 : "transparent"
                }
            }
        }
    }
}
