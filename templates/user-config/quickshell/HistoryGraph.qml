import QtQuick
import QtQuick.Shapes

// 2-minute history as a line graph over a fading fill. `values` are heights in
// px (0..graphHeight), oldest first, spread evenly across the width.
Item {
    id: graph

    required property var theme
    property var values: []
    property real lineWidth: 1.5

    implicitHeight: theme.graphHeight + 4
    height: implicitHeight

    // Points of the line, kept a half line width inside the graph so the
    // stroke is never clipped at the top or bottom.
    readonly property var linePoints: {
        const v = graph.values || [];
        const n = v.length;
        const h = theme.graphHeight;
        if (n < 2 || h <= 0 || width <= 0) return [];
        const half = lineWidth / 2;
        const bottom = height - half;
        const span = h - lineWidth;
        const pts = [];
        for (let i = 0; i < n; i++) {
            const y = Math.max(0, Math.min(h, Number(v[i]) || 0));
            pts.push(Qt.point(i * width / (n - 1), bottom - y * span / h));
        }
        return pts;
    }

    readonly property var fillPoints: linePoints.length < 2 ? [] : linePoints.concat([
        Qt.point(width, height),
        Qt.point(0, height),
        linePoints[0]
    ])

    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        visible: graph.linePoints.length >= 2

        ShapePath {
            strokeColor: "transparent"
            strokeWidth: -1
            fillGradient: LinearGradient {
                x1: 0
                y1: graph.height - graph.theme.graphHeight
                x2: 0
                y2: graph.height
                GradientStop {
                    position: 0
                    color: Qt.rgba(graph.theme.color4.r, graph.theme.color4.g, graph.theme.color4.b, 0.35)
                }
                GradientStop {
                    position: 1
                    color: Qt.rgba(graph.theme.color4.r, graph.theme.color4.g, graph.theme.color4.b, 0.04)
                }
            }
            PathPolyline { path: graph.fillPoints }
        }

        ShapePath {
            fillColor: "transparent"
            strokeColor: graph.theme.color4
            strokeWidth: graph.lineWidth
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            PathPolyline { path: graph.linePoints }
        }
    }
}
