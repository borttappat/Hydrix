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

    property var allItems: buildItems()
    property var categories: ["All", "Popups", "Launcher", "VMs", "Window", "Workspaces", "Media", "System", "Other"]
    property int catIndex: 0
    property string query: ""
    property bool searching: false
    property int selectedIndex: 0
    property var pendingLaunch: null

    // A named action's command (hydrix.hyprland.actions, from config.json), "" when unknown.
    function act(name) {
        return (themeObj.actions && themeObj.actions[name]) || "";
    }

    // Curated entries name their binds (hydrix.hyprland.binds); the keys shown are the live
    // ones from config.json, so a rebind shows up here. Binds no entry names go under Other.
    function defaultItems() {
        return [
            { cat: "Popups", binds: ["help"], name: "Tools & Bindings Helper", desc: "Search all popups, tools, and Hyprland bindings", cmd: "" },
            { cat: "Popups", binds: ["todo"], name: "Todo List", desc: "Floating todo manager synced with dashboard and todo.txt", cmd: act("todo") },
            { cat: "Popups", binds: ["notifyPanel"], name: "Notification Center", desc: "Notification history and do not disturb", cmd: act("notifyPanel") },
            { cat: "Popups", binds: ["vault"], name: "Vault Credentials", desc: "Credential picker (copies after refocusing the previous window)", cmd: act("vault") },
            { cat: "Popups", binds: ["bluetooth"], name: "Bluetooth Manager", desc: "Floating BlueZ adapter, scan, pair, connect, battery", cmd: act("bluetooth") },
            { cat: "Popups", binds: ["audioPanel"], name: "Audio Mixer", desc: "Floating PipeWire outputs, inputs, app streams, quick switch", cmd: act("audioPanel") },
            { cat: "Popups", binds: ["wallpaper"], name: "Wallpaper & Theme Picker", desc: "Image previews, wallpaper-only toggle, try/revert, random & black", cmd: act("wallpaper") },
            { cat: "Popups", binds: ["vmMenu"], name: "VM Control Deck", desc: "VM start/stop/restart/rebuild/logs/status/VPN/backup with notification output", cmd: act("vmMenu") },
            { cat: "Popups", binds: ["files"], name: "File & PDF Browser", desc: "VM and host file/PDF search (opens PDFs in zathura)", cmd: act("files") },
            { cat: "Popups", binds: ["powerMenu"], name: "Power & Session Menu", desc: "Lock, suspend, logout, reboot, shutdown", cmd: act("powerMenu") },
            { cat: "Launcher", binds: ["apps"], name: "App Launcher", desc: "Apps in the workspace's VM, else the host", cmd: act("apps") },
            { cat: "Launcher", binds: ["hostApps"], name: "Host App Launcher", desc: "Launch graphical apps directly on host", cmd: act("hostApps") },
            { cat: "Launcher", binds: ["focusMenu"], name: "Focus Mode", desc: "Switch focus profile (restrict distractions & border theme)", cmd: act("focusMenu") },
            { cat: "Launcher", binds: ["vmSelect"], name: "VM Selector", desc: "Switch active VM bound to the current workspace", cmd: act("vmSelect") },
            { cat: "VMs", binds: ["terminal", "hostTerminal"], name: "Terminal", desc: "Terminal in the workspace's VM (second: on the host)", cmd: act("terminal") },
            { cat: "VMs", binds: ["browser"], name: "VM Browser", desc: "Browser in the workspace's VM", cmd: act("browser") },
            { cat: "VMs", binds: ["routerConsole"], name: "Router Console", desc: "Attach to router VM console in floating terminal", cmd: act("routerConsole") },
            { cat: "VMs", binds: ["fileManager"], name: "File Manager", desc: "Open " + themeObj.fileManager + " in current workspace VM", cmd: act("fileManager") },
            { cat: "Media", binds: ["mute", "volumeDown", "volumeUp"], name: "Volume Mute / - / +", desc: "Mute toggle and 5% volume steps", cmd: act("audioPanel") },
            { cat: "Media", binds: ["brightnessDown", "brightnessUp"], name: "Brightness - / +", desc: "Screen brightness", cmd: "" },
            { cat: "Media", binds: ["vibrancyDown", "vibrancyUp"], name: "Vibrancy - / +", desc: "Color vibrancy", cmd: "" },
            { cat: "Media", binds: ["screenshot"], name: "Region Screenshot", desc: "grim + slurp saved into ~/screenshots", cmd: "" },
            { cat: "Media", binds: ["wallpaperBlack"], name: "Solid Black Wallpaper", desc: "Set solid black wallpaper without changing colors", cmd: act("wallpaperBlack") },
            { cat: "Window", binds: ["close"], name: "Close Window", desc: "Close active window", cmd: "" },
            { cat: "Window", binds: ["focusLeft", "focusDown", "focusUp", "focusRight"], name: "Focus Window", desc: "Move focus left, down, up, right", cmd: "" },
            { cat: "Window", binds: ["fullscreen"], name: "Fullscreen", desc: "Toggle fullscreen", cmd: "" },
            { cat: "Window", binds: ["float"], name: "Float", desc: "Toggle floating for the active window", cmd: "" },
            { cat: "Window", binds: ["resizeMode"], name: "Resize Mode", desc: "Resize with arrows or h/j/k/l, Esc or Return to leave", cmd: "" },
            { cat: "Window", binds: ["toggleSpecial", "moveToSpecial"], name: "Scratchpad", desc: "Show the scratchpad workspace (second: move the window there)", cmd: "" },
            { cat: "Window", binds: ["mouseMove", "mouseResize"], name: "Mouse Move / Resize", desc: "Drag to move or resize a window", cmd: "" },
            { cat: "Window", binds: ["floatTerminal"], name: "Floating Terminal", desc: "Open quick floating host terminal", cmd: act("floatTerminal") },
            { cat: "Window", binds: ["toggleMouseFocus"], name: "Mouse Focus", desc: "Toggle focus following the mouse", cmd: act("toggleMouseFocus") },
            { cat: "Window", binds: ["gapsInnerUp", "gapsInnerDown", "gapsOuterUp", "gapsOuterDown"], name: "Gaps", desc: "Inner gaps up/down, outer gaps up/down", cmd: "" },
            { cat: "Workspaces", binds: range("workspace", 1, 10), name: "Workspace 1-10", desc: "Go to a workspace", cmd: "" },
            { cat: "Workspaces", binds: range("moveToWorkspace", 1, 10), name: "Move to Workspace 1-10", desc: "Move the active window to a workspace", cmd: "" },
            { cat: "Workspaces", binds: ["workspaceNext", "workspacePrev"], name: "Next / Previous Workspace", desc: "Scroll through workspaces", cmd: "" },
            { cat: "System", binds: ["monitorLayout"], name: "Monitor Layout", desc: "Drag-and-drop monitor arrangement GUI", cmd: act("monitorLayout") },
            { cat: "System", binds: ["lock"], name: "Lock Screen", desc: "Lock the session", cmd: "" },
            { cat: "System", binds: ["suspend"], name: "Suspend", desc: "Suspend machine immediately", cmd: "" },
            { cat: "System", binds: ["exit"], name: "Exit Hyprland", desc: "Stop waypipe sessions and exit Hyprland", cmd: "" }
        ];
    }

    function range(prefix, from, to) {
        const out = [];
        for (let i = from; i <= to; i++) out.push(prefix + i);
        return out;
    }

    // "fooBarBaz" -> "Foo bar baz", for binds without a description.
    function humanize(name) {
        const s = name.replace(/([a-z0-9])([A-Z])/g, "$1 $2").toLowerCase();
        return s.charAt(0).toUpperCase() + s.slice(1);
    }

    // The keys of the named binds that exist: all of them up to three, else first and last.
    function keysOf(names, byName) {
        const keys = [];
        for (let i = 0; i < names.length; i++) {
            if (byName[names[i]]) keys.push(byName[names[i]].keys);
        }
        return keys.length > 3 ? keys[0] + " ... " + keys[keys.length - 1] : keys.join(" / ");
    }

    function buildItems() {
        const binds = themeObj.binds || [];
        const byName = {};
        for (let i = 0; i < binds.length; i++) {
            if (!binds[i].submap) byName[binds[i].name] = binds[i];
        }
        const used = {};
        const out = [];
        const curated = defaultItems();
        for (let i = 0; i < curated.length; i++) {
            const it = curated[i];
            for (let j = 0; j < it.binds.length; j++) used[it.binds[j]] = true;
            const key = keysOf(it.binds, byName);
            // Its binds are gone and there is nothing to run: leave it out.
            if (it.binds.length > 0 && key === "" && !it.cmd) continue;
            out.push({ cat: it.cat, key: key, name: it.name, desc: it.desc, cmd: it.cmd });
        }
        for (let i = 0; i < binds.length; i++) {
            const b = binds[i];
            if (b.submap || used[b.name]) continue;
            out.push({ cat: "Other", key: b.keys, name: b.description || humanize(b.name), desc: b.does, cmd: b.cmd || "" });
        }
        return out;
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
