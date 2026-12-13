import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Searchable floating Tools & Keybindings Helper + interactive Command Palette.
// Reads structured entries from HYDRIX_QS_HELP_JSON (or falls back to built-ins).
// Pressing Enter on any launchable entry closes with PanelGlitch and runs it.
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property string helpJsonPath: Quickshell.env("HYDRIX_QS_HELP_JSON") || ""

    property var allItems: defaultItems()
    property var categories: ["All", "Popups", "Launcher", "VMs", "Window", "Media", "System"]
    property int catIndex: 0
    property string query: ""
    property bool searching: false
    property int selectedIndex: 0
    property var pendingLaunch: null

    function defaultItems() {
        return [
            { cat: "Popups", key: "Mod+I", name: "Tools & Bindings Helper", desc: "Search all popups, tools, and Hyprland bindings", cmd: "" },
            { cat: "Popups", key: "Mod+Shift+T", name: "Todo List", desc: "Floating todo manager synced with dashboard and todo.txt", cmd: "hydrix-qs-todo" },
            { cat: "Popups", key: "Mod+Shift+N", name: "Notification Center", desc: "Floating hydrix-glitch notification history and DND", cmd: "hydrix-qs-notify-panel" },
            { cat: "Popups", key: "Mod+P", name: "Vault Credentials", desc: "Floating KeePassXC vault picker (VM-isolated copy)", cmd: "hydrix-qs-vault" },
            { cat: "Popups", key: "Mod+Shift+B", name: "Bluetooth Manager", desc: "Floating BlueZ adapter, scan, pair, connect, battery", cmd: "hydrix-qs-bluetooth" },
            { cat: "Popups", key: "Mod+Shift+A", name: "Audio Mixer", desc: "Floating PipeWire outputs, inputs, app streams, quick switch", cmd: "hydrix-qs-audio" },
            { cat: "Popups", key: "Mod+W", name: "Wallpaper & Theme Picker", desc: "Image previews, wallpaper-only toggle, try/revert, random & black", cmd: "hydrix-qs-wallpaper" },
            { cat: "Popups", key: "Mod+M", name: "VM Control Deck", desc: "VM start/stop/restart/rebuild/logs/status/VPN/backup with notification output", cmd: "hydrix-qs-vms" },
            { cat: "Popups", key: "Mod+O", name: "File & PDF Browser", desc: "Instant VM & Host file/PDF search inside QuickShell (opens PDFs in zathura)", cmd: "hydrix-qs-files" },
            { cat: "Popups", key: "Mod+Shift+Q", name: "Power & Session Menu", desc: "Lock, suspend, logout, reboot, shutdown", cmd: "hydrix-qs-power" },
            { cat: "Launcher", key: "Mod+D", name: "App Launcher", desc: "Context-aware VM/host launcher (hydrix-qs-launcher)", cmd: "hydrix-apps" },
            { cat: "Launcher", key: "Mod+Shift+D", name: "Host App Launcher", desc: "Launch graphical apps directly on host", cmd: "hydrix-apps --host" },
            { cat: "Launcher", key: "Mod+F4", name: "Focus Mode", desc: "Switch focus profile (restrict distractions & border theme)", cmd: "focus-menu" },
            { cat: "Launcher", key: "Mod+Shift+M", name: "VM Selector", desc: "Switch active VM bound to the current workspace", cmd: "vm-select" },
            { cat: "VMs", key: "Mod+Return", name: "VM Terminal", desc: "Open Alacritty in current workspace VM (Shift: host)", cmd: "hypr-ws-app alacritty" },
            { cat: "VMs", key: "Mod+B", name: "VM Browser", desc: "Open Firefox in current workspace VM", cmd: "hypr-ws-app firefox" },
            { cat: "VMs", key: "Mod+Shift+R", name: "Router Console", desc: "Attach to router VM console in floating terminal", cmd: "alacritty --class hypr-float -e shard -c router" },
            { cat: "VMs", key: "Mod+Shift+P", name: "Cross-VM Clipboard Bridge", desc: "One-shot clipboard handoff across VM boundaries", cmd: "vm-clip-bridge" },
            { cat: "VMs", key: "Mod+Shift+F", name: "File Manager", desc: "Open Joshuto file manager in current workspace VM", cmd: "hypr-ws-app alacritty -e joshuto" },
            { cat: "Media", key: "Mod+F1 / F2 / F3", name: "Volume Mute / - / +", desc: "Audio CLI mute toggle and 5% volume steps", cmd: "hydrix-qs-audio" },
            { cat: "Media", key: "Mod+F7 / F8", name: "Brightness - / +", desc: "Screen brightness (Shift: color vibrancy)", cmd: "" },
            { cat: "Media", key: "Mod+F12", name: "Region Screenshot", desc: "grim + slurp saved into ~/screenshots", cmd: "" },
            { cat: "Media", key: "Mod+Shift+W", name: "Solid Black Wallpaper", desc: "Set solid black wallpaper without changing colors", cmd: "wallpaper-black" },
            { cat: "Window", key: "Mod+Q", name: "Close Window", desc: "Close active window", cmd: "" },
            { cat: "Window", key: "Mod+H/J/K/L", name: "Focus / Move Window", desc: "Focus direction (Shift: move window, Mod+R: resize mode)", cmd: "" },
            { cat: "Window", key: "Mod+F / V / C", name: "Fullscreen / Split", desc: "Toggle fullscreen, split right (V), or split down (C)", cmd: "" },
            { cat: "Window", key: "Mod+Space", name: "Cycle / Dock Window", desc: "Cycle next window (Shift: dock right)", cmd: "" },
            { cat: "Window", key: "Mod+S", name: "Floating Terminal", desc: "Open quick floating host terminal", cmd: "hypr-float-terminal" },
            { cat: "System", key: "Mod+F9", name: "Monitor Layout", desc: "Drag-and-drop monitor arrangement GUI", cmd: "monitor-layout gui" },
            { cat: "System", key: "Mod+Shift+U", name: "System Monitor", desc: "Open htop in current workspace", cmd: "hypr-ws-app alacritty -e htop" },
            { cat: "System", key: "Mod+Shift+G", name: "Config Git Status", desc: "Open fish shell in ~/hydrix-config with git status", cmd: "" },
            { cat: "System", key: "Mod+Shift+E", name: "Lock Screen", desc: "Lock session with hyprlock", cmd: "" },
            { cat: "System", key: "Mod+Shift+S", name: "Suspend", desc: "Suspend machine immediately", cmd: "" },
            { cat: "System", key: "Mod+Ctrl+Shift+E", name: "Exit Wayland", desc: "Gracefully stop waypipe sessions and exit Hyprland", cmd: "" }
        ];
    }

    FileView {
        id: helpFile
        path: shellRoot.helpJsonPath
        preload: shellRoot.helpJsonPath !== ""
        blockLoading: shellRoot.helpJsonPath !== ""
        onLoaded: {
            try {
                const parsed = JSON.parse(text());
                if (Array.isArray(parsed) && parsed.length > 0) shellRoot.allItems = parsed;
            } catch (e) {}
        }
    }

    readonly property var filteredItems: {
        const cat = categories[catIndex];
        const q = query.trim().toLowerCase();
        const out = [];
        for (let i = 0; i < allItems.length; i++) {
            const it = allItems[i];
            if (cat !== "All" && it.cat !== cat) continue;
            if (q !== "") {
                const hay = (it.key + " " + it.name + " " + it.desc + " " + it.cat).toLowerCase();
                const terms = q.split(/\s+/);
                let ok = true;
                for (let t = 0; t < terms.length; t++) {
                    if (hay.indexOf(terms[t]) < 0) { ok = false; break; }
                }
                if (!ok) continue;
            }
            out.push(it);
        }
        return out;
    }

    onFilteredItemsChanged: {
        selectedIndex = 0;
        if (listView) listView.positionViewAtBeginning();
    }

    function moveSel(delta) {
        const len = filteredItems.length;
        if (len === 0) { selectedIndex = 0; return; }
        const next = Math.max(0, Math.min(len - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    function launchSelected() {
        if (filteredItems.length === 0 || selectedIndex < 0 || selectedIndex >= filteredItems.length) return;
        const it = filteredItems[selectedIndex];
        if (!it.cmd || it.cmd === "") return;
        pendingLaunch = it.cmd;
        popup.requestClose();
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        if (helpJsonPath !== "") {
            try {
                const raw = helpFile.text();
                if (raw) {
                    const parsed = JSON.parse(raw);
                    if (Array.isArray(parsed) && parsed.length > 0) allItems = parsed;
                }
            } catch (e) {}
        }
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "TOOLS & BINDINGS"
        subtitle: shellRoot.filteredItems.length + " entries"
        ipcTarget: "help"
        panelW: 740
        panelH: 580
        hintText: shellRoot.searching
            ? "type to filter  down/up nav  enter launch  esc back"
            : "j/k nav  tab category  f search  enter launch tool  esc close"
        onClosed: {
            if (shellRoot.pendingLaunch) {
                Quickshell.execDetached(["sh", "-c", shellRoot.pendingLaunch]);
            }
            Qt.quit();
        }

        bodyContent: ColumnLayout {
            id: rootScope
            anchors.fill: parent
            spacing: 8
            focus: true

            Component.onCompleted: forceActiveFocus()

            Keys.onPressed: event => {
                if (popup.closing || shellRoot.searching) return;
                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                const shift = Boolean(event.modifiers & Qt.ShiftModifier);

                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                        || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                    popup.requestClose();
                    event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || (ctrl && event.key === Qt.Key_N)) {
                    shellRoot.moveSel(1);
                    event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || (ctrl && event.key === Qt.Key_P)) {
                    shellRoot.moveSel(-1);
                    event.accepted = true;
                } else if (event.key === Qt.Key_PageDown) {
                    shellRoot.moveSel(8);
                    event.accepted = true;
                } else if (event.key === Qt.Key_PageUp) {
                    shellRoot.moveSel(-8);
                    event.accepted = true;
                } else if ((event.key === Qt.Key_G && !shift) || event.key === Qt.Key_Home) {
                    shellRoot.moveSel(-999999);
                    event.accepted = true;
                } else if ((event.key === Qt.Key_G && shift) || event.key === Qt.Key_End) {
                    shellRoot.moveSel(999999);
                    event.accepted = true;
                } else if (event.key === Qt.Key_Tab) {
                    shellRoot.catIndex = (shellRoot.catIndex + 1) % shellRoot.categories.length;
                    event.accepted = true;
                } else if (event.key === Qt.Key_Backtab) {
                    shellRoot.catIndex = (shellRoot.catIndex - 1 + shellRoot.categories.length) % shellRoot.categories.length;
                    event.accepted = true;
                } else if (event.key === Qt.Key_F || event.key === Qt.Key_I || event.key === Qt.Key_Slash) {
                    shellRoot.searching = true;
                    searchInput.forceActiveFocus();
                    event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    shellRoot.launchSelected();
                    event.accepted = true;
                }
            }

            // Category pills
            Row {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: shellRoot.categories

                    Rectangle {
                        required property string modelData
                        required property int index
                        readonly property bool active: index === shellRoot.catIndex
                        radius: themeObj.panelRadius
                        color: active
                            ? themeObj.color4
                            : (tabMouse.containsMouse
                                ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.22)
                                : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.16))
                        implicitWidth: tabLbl.implicitWidth + 14
                        implicitHeight: tabLbl.implicitHeight + 6

                        Text {
                            id: tabLbl
                            anchors.centerIn: parent
                            text: modelData
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                            font.bold: parent.active
                            color: parent.active ? themeObj.color0 : themeObj.foreground
                        }

                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: shellRoot.catIndex = index
                        }
                    }
                }
            }

            // Search bar
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: searchInput.implicitHeight + 12
                radius: themeObj.panelRadius
                color: shellRoot.searching
                    ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                    : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1)
                border.width: 1
                border.color: shellRoot.searching
                    ? themeObj.color4
                    : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.25)

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8

                    Text {
                        text: ">"
                        font.family: themeObj.fontFamily
                        font.pixelSize: themeObj.fontSizePx
                        font.bold: true
                        color: shellRoot.searching ? themeObj.color4 : themeObj.color8
                    }

                    Item {
                        Layout.fillWidth: true
                        implicitHeight: searchInput.implicitHeight

                        Text {
                            visible: searchInput.text === ""
                            anchors.fill: parent
                            verticalAlignment: Text.AlignVCenter
                            text: "filter tools or keybinds..."
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            color: themeObj.foreground
                            opacity: 0.45
                        }

                        TextInput {
                            id: searchInput
                            anchors.fill: parent
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            color: themeObj.foreground
                            selectionColor: themeObj.color4
                            selectedTextColor: themeObj.color0
                            clip: true
                            onTextChanged: shellRoot.query = text
                            onActiveFocusChanged: {
                                if (activeFocus) shellRoot.searching = true;
                            }

                            cursorDelegate: Rectangle {
                                width: 1
                                color: themeObj.foreground
                                visible: searchInput.activeFocus
                            }

                            Keys.onPressed: event => {
                                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                if (event.key === Qt.Key_Escape) {
                                    if (searchInput.text !== "") {
                                        searchInput.text = "";
                                    } else {
                                        shellRoot.searching = false;
                                        rootScope.forceActiveFocus();
                                    }
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                    shellRoot.moveSel(1);
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                    shellRoot.moveSel(-1);
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    shellRoot.launchSelected();
                                    event.accepted = true;
                                } else if (event.key === Qt.Key_Tab) {
                                    shellRoot.catIndex = (shellRoot.catIndex + 1) % shellRoot.categories.length;
                                    event.accepted = true;
                                } else if (ctrl && event.key === Qt.Key_U) {
                                    searchInput.text = "";
                                    event.accepted = true;
                                }
                            }
                        }
                    }
                }
            }

            // Entry list
            ListView {
                id: listView
                Layout.fillWidth: true
                Layout.fillHeight: true
                model: shellRoot.filteredItems
                currentIndex: shellRoot.selectedIndex
                spacing: 4
                clip: true
                highlightMoveDuration: 0
                boundsBehavior: Flickable.StopAtBounds

                delegate: Rectangle {
                    id: rowCard
                    required property var modelData
                    required property int index

                    readonly property bool isSel: index === shellRoot.selectedIndex
                    readonly property bool runnable: Boolean(modelData.cmd && modelData.cmd !== "")

                    width: listView.width
                    height: rowLay.implicitHeight + 12
                    radius: themeObj.panelRadius
                    color: isSel
                        ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.14)
                        : (rowMouse.containsMouse
                            ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1)
                            : "transparent")
                    border.width: isSel ? 1 : 0
                    border.color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.45)

                    Rectangle {
                        visible: rowCard.isSel
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 3
                        radius: 1
                        color: themeObj.color4
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: rowCard.runnable ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onEntered: shellRoot.selectedIndex = rowCard.index
                        onClicked: {
                            shellRoot.selectedIndex = rowCard.index;
                            if (rowCard.runnable) shellRoot.launchSelected();
                        }
                    }

                    RowLayout {
                        id: rowLay
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 10

                        // Keybind badge
                        Rectangle {
                            Layout.preferredWidth: 138
                            implicitHeight: keyLbl.implicitHeight + 4
                            radius: themeObj.panelRadius
                            color: rowCard.isSel
                                ? themeObj.color4
                                : Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.16)

                            Text {
                                id: keyLbl
                                anchors.centerIn: parent
                                text: rowCard.modelData.key
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                font.bold: true
                                color: rowCard.isSel ? themeObj.color0 : themeObj.color4
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: rowCard.modelData.name
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                font.bold: true
                                color: themeObj.foreground
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }

                            Text {
                                text: rowCard.modelData.desc
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                color: themeObj.color8
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                        }

                        Rectangle {
                            visible: rowCard.runnable
                            radius: themeObj.panelRadius
                            color: Qt.rgba(themeObj.color2.r, themeObj.color2.g, themeObj.color2.b, 0.18)
                            implicitWidth: runLbl.implicitWidth + 10
                            implicitHeight: runLbl.implicitHeight + 4

                            Text {
                                id: runLbl
                                anchors.centerIn: parent
                                text: "run"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                color: themeObj.color2
                            }
                        }
                    }
                }
            }
        }
    }
}
