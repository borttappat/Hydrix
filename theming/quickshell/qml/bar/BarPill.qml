import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import qs

// Island pill: translucent color0 fill, shadow, hover invert,
// state-driven text/fill colors, and RowGlitch on appear, state
// transitions, hover, and critical battery flash.
Item {
    id: pill

    required property var theme
    property string text: ""
    property color textColor: theme.foreground
    property bool filled: false
    property color fillColor: theme.color1
    property string stateClass: ""
    property bool flashing: false
    property string tooltipText: ""
    property real demoStamp: 0
    property int pillHeight: 0
    // Its dropdown menu is open: shown like a hover.
    property bool menuOpen: false

    signal clicked()
    signal scrollUp()
    signal scrollDown()

    visible: text !== ""
    implicitWidth: visible ? (lbl.implicitWidth + theme.pillPadH * 2) : 0
    implicitHeight: visible ? (pillHeight > 0 ? pillHeight : (lbl.implicitHeight + theme.pillPadTop + theme.pillPadBottom)) : 0

    property real _glitchStamp: 0
    property bool _flashAlert: false
    property string _lastClass: ""
    property bool _wasVisible: false

    function triggerGlitch() {
        _glitchStamp = Date.now();
    }

    onVisibleChanged: {
        if (visible && !_wasVisible) triggerGlitch();
        _wasVisible = visible;
    }

    onStateClassChanged: {
        if (visible && stateClass !== _lastClass) triggerGlitch();
        _lastClass = stateClass;
    }

    onDemoStampChanged: {
        if (visible && demoStamp > 0) _glitchStamp = demoStamp;
    }

    Timer {
        running: pill.visible && pill.flashing
        interval: 1000
        repeat: true
        onTriggered: {
            pill._flashAlert = !pill._flashAlert;
            pill.triggerGlitch();
        }
        onRunningChanged: {
            if (!running) pill._flashAlert = false;
        }
    }

    readonly property bool isAlertFill: filled || (flashing && _flashAlert)
    readonly property bool lit: mouse.containsMouse || menuOpen
    readonly property color activeBg: lit
        ? Qt.rgba(theme.foreground.r, theme.foreground.g, theme.foreground.b, 0.9)
        : (isAlertFill
            ? fillColor
            : Qt.rgba(theme.color0.r, theme.color0.g, theme.color0.b, theme.pillOpacity))
    readonly property color activeFg: (lit || isAlertFill) ? theme.color0 : textColor

    RowGlitch {
        anchors.fill: parent
        theme: pill.theme
        changeStamp: pill._glitchStamp
        strength: pill.isAlertFill ? (pill.theme.glitchStrength * 1.5) : pill.theme.glitchStrength

        Item {
            width: pill.width
            height: pill.height

            Rectangle {
                anchors.fill: parent
                radius: pill.theme.pillRadius
                color: pill.activeBg
                visible: !pill.theme.shadowEnabled
            }

            Loader {
                active: pill.theme.shadowEnabled
                anchors.fill: parent
                sourceComponent: Item {
                    anchors.fill: parent
                    Rectangle {
                        id: shSrc
                        anchors.fill: parent
                        radius: pill.theme.pillRadius
                        color: pill.activeBg
                        layer.enabled: true
                        visible: false
                    }
                    MultiEffect {
                        anchors.fill: shSrc
                        source: shSrc
                        shadowEnabled: true
                        shadowColor: Qt.rgba(0, 0, 0, pill.theme.barShadowAlpha)
                        shadowBlur: 0.4
                        shadowHorizontalOffset: 0
                        shadowVerticalOffset: 1
                    }
                }
            }

            Text {
                id: lbl
                anchors.left: parent.left
                anchors.leftMargin: pill.theme.pillPadH
                anchors.verticalCenter: parent.verticalCenter
                anchors.verticalCenterOffset: (pill.theme.pillPadTop - pill.theme.pillPadBottom) * 0.5
                text: pill.text
                font.family: pill.theme.fontFamily
                font.pixelSize: pill.theme.fontSizePx
                color: pill.activeFg
            }
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: pill.triggerGlitch()
        onExited: pill.triggerGlitch()
        onClicked: pill.clicked()
        onWheel: wheel => {
            if (wheel.angleDelta.y > 0) pill.scrollUp();
            else if (wheel.angleDelta.y < 0) pill.scrollDown();
        }

        ToolTip.visible: containsMouse && !pill.menuOpen && pill.tooltipText !== ""
        ToolTip.delay: 300
        ToolTip.text: pill.tooltipText
    }
}
