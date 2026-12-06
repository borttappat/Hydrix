import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.bar

// Entry point for the QuickShell status bar (replaces waybar).
// HYDRIX_QS_BAR_MODE:
//   "layer"  (default) -> WlrLayershell PanelWindow per monitor
//   "window"           -> FloatingWindow preview (g: glitch, m: mono/dual, Esc: quit)
ShellRoot {
    id: shellRoot

    readonly property string mode: Quickshell.env("HYDRIX_QS_BAR_MODE") || "layer"
    property string overrideType: Quickshell.env("HYDRIX_QS_BAR_TYPE") || ""
    readonly property string effectiveBarType: overrideType !== "" ? overrideType : themeObj.barType

    Theme {
        id: themeObj
    }

    FontMetrics {
        id: barFontMetrics
        font.family: themeObj.fontFamily
        font.pixelSize: themeObj.fontSizePx
    }

    // Exact waybar gap invariant (matches modules/hyprland.nix gaps_out.top = 0):
    //   pillH         = actual rendered pill height
    //   barH          = pillH + 2 * gaps
    //   screen -> top = gaps, pill -> tiled window = gaps, left/right = gaps
    readonly property int pillH: Math.ceil(barFontMetrics.height || (themeObj.fontSizePx * 1.5)) + themeObj.pillPadTop + themeObj.pillPadBottom
    readonly property int barH: pillH + 2 * themeObj.gaps

    BarData {
        id: barDataObj
        theme: themeObj
        dualbar: shellRoot.effectiveBarType === "dualbar"
    }

    // ── Top bar (monobar or dualbar top) ────────────────────────────────────
    Variants {
        model: shellRoot.mode === "layer" ? Quickshell.screens : []

        PanelWindow {
            required property ShellScreen modelData
            screen: modelData

            anchors {
                top: true
                left: true
                right: true
            }
            margins {
                top: 0
                left: 0
                right: 0
            }

            implicitHeight: shellRoot.barH
            exclusionMode: ExclusionMode.Normal
            exclusiveZone: shellRoot.barH
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.namespace: "quickshell-bar"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            color: "transparent"

            BarView {
                anchors.fill: parent
                theme: themeObj
                barData: barDataObj
                pillHeight: shellRoot.pillH
                hyprMonitor: Hyprland.monitorFor(modelData)
                variant: shellRoot.effectiveBarType === "monobar" ? "mono" : "top"
            }
        }
    }

    // ── Bottom bar (dualbar only) ───────────────────────────────────────────
    Variants {
        model: (shellRoot.mode === "layer" && shellRoot.effectiveBarType === "dualbar") ? Quickshell.screens : []

        PanelWindow {
            required property ShellScreen modelData
            screen: modelData

            anchors {
                bottom: true
                left: true
                right: true
            }
            margins {
                bottom: 0
                left: 0
                right: 0
            }

            implicitHeight: shellRoot.barH
            exclusionMode: ExclusionMode.Normal
            exclusiveZone: shellRoot.barH
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.namespace: "quickshell-bar"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            color: "transparent"

            BarView {
                anchors.fill: parent
                theme: themeObj
                barData: barDataObj
                pillHeight: shellRoot.pillH
                hyprMonitor: Hyprland.monitorFor(modelData)
                variant: "bottom"
            }
        }
    }

    // ── Windowed preview mode (safe test without stopping waybar) ───────────
    Variants {
        model: shellRoot.mode === "window" ? [true] : []

        FloatingWindow {
            property var modelData
            visible: true
            title: "hydrix-qs-bar-preview (g: glitch, m: mono/dual, Esc: quit)"
            color: "transparent"

            readonly property int screenW: (Quickshell.screens && Quickshell.screens.length > 0) ? Quickshell.screens[0].width : 1920
            implicitWidth: Math.min(screenW - 40, 1880)
            implicitHeight: shellRoot.effectiveBarType === "dualbar"
                ? (shellRoot.barH * 2 + 12)
                : (shellRoot.barH + 8)

            onVisibleChanged: {
                if (!visible) Qt.quit();
            }

            Item {
                anchors.fill: parent
                focus: true

                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q) {
                        Qt.quit();
                    } else if (event.key === Qt.Key_G) {
                        barDataObj.triggerDemoGlitch();
                    } else if (event.key === Qt.Key_M) {
                        shellRoot.overrideType = shellRoot.effectiveBarType === "monobar" ? "dualbar" : "monobar";
                    }
                }

                Column {
                    anchors.fill: parent
                    spacing: 6

                    BarView {
                        width: parent.width
                        height: shellRoot.barH
                        theme: themeObj
                        barData: barDataObj
                        pillHeight: shellRoot.pillH
                        hyprMonitor: (Quickshell.screens && Quickshell.screens.length > 0)
                            ? Hyprland.monitorFor(Quickshell.screens[0]) : null
                        variant: shellRoot.effectiveBarType === "monobar" ? "mono" : "top"
                    }

                    BarView {
                        visible: shellRoot.effectiveBarType === "dualbar"
                        width: parent.width
                        height: shellRoot.barH
                        theme: themeObj
                        barData: barDataObj
                        pillHeight: shellRoot.pillH
                        hyprMonitor: (Quickshell.screens && Quickshell.screens.length > 0)
                            ? Hyprland.monitorFor(Quickshell.screens[0]) : null
                        variant: "bottom"
                    }
                }
            }
        }
    }
}
