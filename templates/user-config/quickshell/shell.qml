import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io

// Entry point for the QuickShell dashboard.
// HYDRIX_QS_MODE:
//   "layer"  (default) -> WlrLayershell PanelWindow per monitor, matching eww's dashboard
//   "window"           -> FloatingWindow preview (Esc/q closes, g triggers a demo row glitch)
ShellRoot {
    id: shellRoot

    readonly property string mode: Quickshell.env("HYDRIX_QS_MODE") || "layer"
    readonly property bool manageGaps: (Quickshell.env("HYDRIX_QS_MANAGE_GAPS") || "") === "1"

    Theme {
        id: themeObj
    }

    DataStore {
        id: storeObj
        theme: themeObj
    }

    // Syncs WS1 left gaps_out when QuickShell owns the dashboard (HYDRIX_QS_MANAGE_GAPS=1).
    Process {
        id: gapsSyncProc
        command: ["quickshell-dashboard-sync-gaps"]
        running: false
    }

    Timer {
        id: gapsDebounce
        interval: 300
        repeat: false
        onTriggered: {
            if (shellRoot.manageGaps && !gapsSyncProc.running) {
                gapsSyncProc.running = true;
            }
        }
    }

    // Track floating windows and special workspaces (scratchpad) per monitor
    // so the dashboard drops to Bottom while any is open on its workspace.
    property int hyprRev: 0
    property var specialByMon: ({})

    Timer {
        id: toplevelSettleTimer
        interval: 80
        repeat: false
        onTriggered: shellRoot.hyprRev = shellRoot.hyprRev + 1
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            const name = event.name;
            if (name === "activespecial" || name === "activespecialv2") {
                const parts = String(event.data || "").split(",");
                const wsName = name === "activespecialv2" ? (parts[1] || "") : (parts[0] || "");
                const monName = name === "activespecialv2" ? (parts[2] || "") : (parts[1] || "");
                if (monName) {
                    const next = Object.assign({}, shellRoot.specialByMon);
                    next[monName] = wsName !== "";
                    shellRoot.specialByMon = next;
                }
                Hyprland.refreshMonitors();
            } else if (
                name === "openwindow"
                || name === "closewindow"
                || name === "movewindow"
                || name === "movewindowv2"
                || name === "changefloatingmode"
                || name === "pin"
                || name === "workspace"
                || name === "workspacev2"
                || name === "focusedmon"
                || name === "focusedmonv2"
                || name === "fullscreen"
            ) {
                Hyprland.refreshToplevels();
                shellRoot.hyprRev = shellRoot.hyprRev + 1;
                toplevelSettleTimer.restart();
            }
        }
    }

    Connections {
        target: Quickshell
        function onScreensChanged() {
            if (shellRoot.manageGaps) gapsDebounce.restart();
        }
    }

    Component.onCompleted: {
        if (shellRoot.manageGaps) gapsDebounce.restart();
        Hyprland.refreshToplevels();
        Hyprland.refreshMonitors();
        toplevelSettleTimer.restart();
    }

    // ── Layer-shell mode (live desktop dashboard) ───────────────────────────
    Variants {
        model: shellRoot.mode === "layer" ? Quickshell.screens : []

        PanelWindow {
            required property ShellScreen modelData
            screen: modelData

            readonly property HyprlandMonitor hyprMon: Hyprland.monitorFor(modelData)
            readonly property bool monEligible: themeObj.workspace !== null
                || themeObj.monitors === "all"
                || /^(eDP|LVDS|DSI)-/.test(modelData.name)
            readonly property bool wsActive: themeObj.workspace === null
                || (hyprMon !== null && hyprMon.activeWorkspace !== null && hyprMon.activeWorkspace.id === themeObj.workspace)

            visible: monEligible && wsActive

            anchors {
                top: true
                bottom: true
                left: true
            }
            margins {
                top: -themeObj.shadowRoom
                bottom: themeObj.gaps - themeObj.shadowRoomBottom
                left: themeObj.gaps - themeObj.shadowRoom
            }

            // Left half of the monitor, matching modules/eww.nix (with gapsMid = gaps - gapsIn
            // so the center gap to WS1 tiled windows equals `gaps`).
            implicitWidth: Math.max(200, Math.floor(modelData.width / 2) - themeObj.gaps - themeObj.gapsMid + 2 * themeObj.shadowRoom)

            readonly property bool hasFloatingOrSpecial: {
                const _rev = shellRoot.hyprRev;
                const mon = hyprMon;
                const monIpc = mon ? mon.lastIpcObject : null;
                const trackedSpecial = shellRoot.specialByMon[modelData.name];
                if (trackedSpecial !== undefined) {
                    if (trackedSpecial) return true;
                } else if (monIpc && monIpc.specialWorkspace && monIpc.specialWorkspace.name) {
                    return true;
                }
                if (!mon || !mon.activeWorkspace) return false;
                const activeWsId = mon.activeWorkspace.id;
                const vals = Hyprland.toplevels ? Hyprland.toplevels.values : [];
                for (let i = 0; i < vals.length; i++) {
                    const t = vals[i];
                    if (!t) continue;
                    const ipc = t.lastIpcObject;
                    if (!ipc || !ipc.floating || ipc.hidden) continue;
                    const wsId = (t.workspace && t.workspace.id !== undefined)
                        ? t.workspace.id
                        : (ipc.workspace && ipc.workspace.id !== undefined ? ipc.workspace.id : null);
                    if (wsId === activeWsId) return true;
                    if (ipc.pinned && ipc.monitor === mon.id) return true;
                }
                return false;
            }

            // Sit on Top when only tiled windows are on WS1 so Hyprland does not
            // route pointer input in gaps_out to tiled windows; drop to Bottom
            // whenever a floating window or special workspace is visible so it
            // always renders above the dashboard cards.
            WlrLayershell.layer: hasFloatingOrSpecial ? WlrLayer.Bottom : WlrLayer.Top
            WlrLayershell.namespace: "quickshell-dashboard"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            exclusionMode: ExclusionMode.Normal
            exclusiveZone: 0
            color: "transparent"

            DashboardView {
                anchors.fill: parent
                theme: themeObj
                store: storeObj
            }
        }
    }

    // ── Windowed preview mode (safe side-by-side test without stopping eww) ─
    Variants {
        model: shellRoot.mode === "window" ? [true] : []

        FloatingWindow {
            property var modelData
            id: previewWin
            visible: true
            title: "hydrix-qs-dashboard-preview (g: glitch, Esc: quit)"
            color: "transparent"

            readonly property int screenW: (Quickshell.screens && Quickshell.screens.length > 0) ? Quickshell.screens[0].width : 1920
            readonly property int screenH: (Quickshell.screens && Quickshell.screens.length > 0) ? Quickshell.screens[0].height : 1200

            implicitWidth: Math.max(600, Math.floor(screenW / 2) - themeObj.gaps - themeObj.gapsMid + 2 * themeObj.shadowRoom)
            implicitHeight: Math.max(500, screenH - 80)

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
                        storeObj.triggerDemoGlitch();
                    }
                }

                DashboardView {
                    anchors.fill: parent
                    theme: themeObj
                    store: storeObj
                }
            }
        }
    }
}
