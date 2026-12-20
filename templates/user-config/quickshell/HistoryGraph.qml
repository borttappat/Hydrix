import QtQuick
import QtQuick.Shapes

// 2-minute history as overlaid multi-series line graphs with translucent fills.
// `series` is an array of { id, color, values } where `values` are heights in
// px (0..graphHeight), oldest first, spread evenly across the width.
// Scales smoothly when stretched taller than `implicitHeight` by a parent layout.
// Backward-compatible with a single `values` array when `series` is empty.
Item {
    id: graph

    required property var theme
    property var series: []
    property var values: []
    property var totalValues: []
    property color totalColor: theme.foreground
    property real graphHeight: theme.graphHeight
    property real lineWidth: 1.5

    implicitHeight: graphHeight + 4

    readonly property real drawHeight: Math.max(10, height - 4)

    readonly property var effectiveSeries: {
        if (graph.series && graph.series.length > 0) return graph.series;
        if (graph.values && graph.values.length >= 2) {
            return [{ id: "default", color: graph.theme.color4, values: graph.values }];
        }
        return [];
    }

    readonly property real fillTopAlpha: effectiveSeries.length > 3 ? 0.08 : (effectiveSeries.length > 1 ? 0.14 : 0.35)
    readonly property real fillBotAlpha: effectiveSeries.length > 3 ? 0.00 : (effectiveSeries.length > 1 ? 0.01 : 0.04)

    // Subtle mid-level and baseline guides so overlaid lines are readable even when idle.
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        y: Math.round(graph.height - graph.drawHeight * 0.5)
        height: 1
        color: Qt.rgba(graph.theme.color8.r, graph.theme.color8.g, graph.theme.color8.b, 0.14)
    }

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        y: Math.max(0, Math.round(graph.height - 1))
        height: 1
        color: Qt.rgba(graph.theme.color8.r, graph.theme.color8.g, graph.theme.color8.b, 0.22)
    }

    // Faded total backdrop graph drawn behind per-VM series (CPU / RAM total).
    Shape {
        id: totalShape
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer

        readonly property var linePoints: {
            const v = graph.totalValues || [];
            const n = v.length;
            const maxIn = Math.max(1, graph.graphHeight);
            const drawH = graph.drawHeight;
            if (n < 2 || drawH <= 0 || width <= 0) return [];
            const half = 0.5;
            const bottom = height - half;
            const span = Math.max(1, drawH - 1.0);
            const pts = [];
            for (let i = 0; i < n; i++) {
                const yNorm = Math.max(0, Math.min(maxIn, Number(v[i]) || 0)) / maxIn;
                pts.push(Qt.point(i * width / (n - 1), bottom - yNorm * span));
            }
            return pts;
        }

        readonly property var fillPoints: linePoints.length < 2 ? [] : linePoints.concat([
            Qt.point(width, height),
            Qt.point(0, height),
            linePoints[0]
        ])

        visible: linePoints.length >= 2

        ShapePath {
            strokeColor: "transparent"
            strokeWidth: -1
            fillGradient: LinearGradient {
                x1: 0
                y1: graph.height - graph.drawHeight
                x2: 0
                y2: graph.height
                GradientStop {
                    position: 0
                    color: Qt.rgba(graph.totalColor.r, graph.totalColor.g, graph.totalColor.b, 0.09)
                }
                GradientStop {
                    position: 1
                    color: Qt.rgba(graph.totalColor.r, graph.totalColor.g, graph.totalColor.b, 0.01)
                }
            }
            PathPolyline { path: totalShape.fillPoints }
        }

        ShapePath {
            fillColor: "transparent"
            strokeColor: Qt.rgba(graph.totalColor.r, graph.totalColor.g, graph.totalColor.b, 0.30)
            strokeWidth: 1.0
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            PathPolyline { path: totalShape.linePoints }
        }
    }

    Repeater {
        model: graph.effectiveSeries

        Shape {
            id: seriesShape
            required property var modelData
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer

            readonly property color lineCol: (modelData && modelData.color !== undefined) ? modelData.color : graph.theme.color4

            readonly property var linePoints: {
                const v = (modelData && modelData.values) ? modelData.values : [];
                const n = v.length;
                const maxIn = Math.max(1, graph.graphHeight);
                const drawH = graph.drawHeight;
                if (n < 2 || drawH <= 0 || width <= 0) return [];
                const half = graph.lineWidth / 2;
                const bottom = height - half;
                const span = Math.max(1, drawH - graph.lineWidth);
                const pts = [];
                for (let i = 0; i < n; i++) {
                    const yNorm = Math.max(0, Math.min(maxIn, Number(v[i]) || 0)) / maxIn;
                    pts.push(Qt.point(i * width / (n - 1), bottom - yNorm * span));
                }
                return pts;
            }

            readonly property var fillPoints: linePoints.length < 2 ? [] : linePoints.concat([
                Qt.point(width, height),
                Qt.point(0, height),
                linePoints[0]
            ])

            visible: linePoints.length >= 2

            ShapePath {
                strokeColor: "transparent"
                strokeWidth: -1
                fillGradient: LinearGradient {
                    x1: 0
                    y1: graph.height - graph.drawHeight
                    x2: 0
                    y2: graph.height
                    GradientStop {
                        position: 0
                        color: Qt.rgba(seriesShape.lineCol.r, seriesShape.lineCol.g, seriesShape.lineCol.b, graph.fillTopAlpha)
                    }
                    GradientStop {
                        position: 1
                        color: Qt.rgba(seriesShape.lineCol.r, seriesShape.lineCol.g, seriesShape.lineCol.b, graph.fillBotAlpha)
                    }
                }
                PathPolyline { path: seriesShape.fillPoints }
            }

            ShapePath {
                fillColor: "transparent"
                strokeColor: seriesShape.lineCol
                strokeWidth: graph.lineWidth
                joinStyle: ShapePath.RoundJoin
                capStyle: ShapePath.RoundCap
                PathPolyline { path: seriesShape.linePoints }
            }
        }
    }
}
