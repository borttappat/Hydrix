import QtQuick
import QtQuick.Layouts
import Quickshell
import qs
import qs.bar

// PWR dropdown: the power modes (hydrix.quickshell.bar.power.modes, switched through
// power.setCommand) and the battery: charge, state and time left.
ColumnLayout {
    id: menu

    required property var theme
    required property var barData

    signal closeRequested()

    spacing: 8

    readonly property var shortNames: ({
        performance: "PERF",
        balanced: "BAL",
        powersave: "SAVE",
        "power-saver": "SAVE",
        cooldown: "COOL"
    })
    readonly property string current: (barData.sys.power || "").replace(/^PWR /, "")
    readonly property bool canSet: theme.barPowerSet !== ""
    readonly property string battery: barData.sys.battery || ""
    readonly property string timeLeft: {
        const i = battery.indexOf(" - ");
        return i >= 0 ? battery.slice(i + 3) : "";
    }
    readonly property string batteryState: {
        if (battery === "") return "";
        if (barData.charging) return "charging";
        return barData.sys.batteryClass === "full" ? "full" : "on battery";
    }

    function shortName(mode) {
        return shortNames[mode] || mode.toUpperCase();
    }

    MenuHeader {
        theme: menu.theme
        Layout.fillWidth: true
        Layout.minimumWidth: 260
        title: "POWER"
        detail: menu.current
    }

    Repeater {
        model: menu.theme.barPowerModes

        Item {
            id: row
            required property var modelData
            readonly property bool isCurrent: menu.shortName(modelData) === menu.current

            Layout.fillWidth: true
            implicitWidth: modeText.implicitWidth + modeShort.implicitWidth + 40
            implicitHeight: modeText.implicitHeight + 6

            Rectangle {
                anchors.fill: parent
                radius: menu.theme.pillRadius
                color: menu.canSet && rowMouse.containsMouse
                    ? Qt.rgba(menu.theme.foreground.r, menu.theme.foreground.g, menu.theme.foreground.b, 0.12)
                    : "transparent"
            }

            Rectangle {
                visible: row.isCurrent
                anchors.left: parent.left
                anchors.leftMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                width: 3
                height: Math.max(10, menu.theme.fontSizePx)
                radius: 1
                color: menu.theme.color4
            }

            Text {
                id: modeText
                anchors.left: parent.left
                anchors.leftMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                text: row.modelData
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                font.bold: row.isCurrent
                color: row.isCurrent ? menu.theme.color4 : menu.theme.foreground
                opacity: menu.canSet || row.isCurrent ? 1.0 : 0.5
            }

            Text {
                id: modeShort
                anchors.right: parent.right
                anchors.rightMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                text: menu.shortName(row.modelData)
                font.family: menu.theme.fontFamily
                font.pixelSize: menu.theme.fontSizePx
                color: menu.theme.color8
            }

            MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: menu.canSet
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    Quickshell.execDetached(["sh", "-c", menu.theme.barPowerSet + ' "$1"', "sh", row.modelData]);
                    menu.closeRequested();
                }
            }
        }
    }

    Text {
        visible: !menu.canSet
        text: "mode switching is off (power.setCommand)"
        font.family: menu.theme.fontFamily
        font.pixelSize: Math.max(9, menu.theme.fontSizePx - 1)
        color: menu.theme.color8
    }

    Rectangle {
        visible: menu.battery !== ""
        Layout.fillWidth: true
        implicitHeight: 1
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.22)
    }

    MenuHeader {
        visible: menu.battery !== ""
        theme: menu.theme
        Layout.fillWidth: true
        title: "BATTERY"
        detail: menu.barData.batteryPct + "  " + menu.batteryState
            + (menu.timeLeft !== "" ? "  " + menu.timeLeft + (menu.barData.charging ? " to full" : " left") : "")
    }

    // Charge bar, in the pill's alert color below 20%.
    Rectangle {
        visible: menu.battery !== ""
        Layout.fillWidth: true
        implicitHeight: 6
        radius: 2
        color: Qt.rgba(menu.theme.color8.r, menu.theme.color8.g, menu.theme.color8.b, 0.3)

        Rectangle {
            readonly property int pct: parseInt(menu.barData.batteryPct, 10) || 0
            width: parent.width * Math.max(0, Math.min(100, pct)) / 100
            height: parent.height
            radius: 2
            color: pct < 20 && !menu.barData.charging ? menu.theme.color1 : menu.theme.color4
        }
    }
}
