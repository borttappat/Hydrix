import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven File & Document Browser (Mod+O).
// Two tabs (Tab / Shift+Tab):
//   - VM (<active-vm>): launches `hydrix-file-search` (all files or PDFs/docs in zathura)
//     or ranger/joshuto strictly inside the active workspace's VM via `hypr-ws-app`.
//   - Host: live searchable file list across $HOME with Enter (PDFs/docs in zathura,
//     others via xdg-open), Ctrl+D (docs filter), Ctrl+E ($EDITOR), Ctrl+Y (copy path).
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    // 0 = VM, 1 = Host
    property int tabIndex: 0
    property string activeVm: ""
    property bool activeVmRunning: false
    property string hostQuery: ""
    property bool hostDocsOnly: false
    property string vmQuery: ""
    property var hostFiles: []
    property bool scanningHost: false
    property int selectedIndex: 0
    property int vmActionIndex: 0
    property var pendingLaunch: null

    readonly property var vmActions: [
        { key: "enter", label: "Fuzzy File Search (fzf)", desc: "Search VM files (PDFs/docs open in zathura, text in editor)", action: "fzf" },
        { key: "d", label: "Documents & PDFs (zathura)", desc: "Search PDF/DjVu/EPUB/PS/CBZ/CBR inside VM and open in zathura", action: "docs" },
        { key: "r", label: "Ranger File Manager", desc: "Browse VM files in ranger", action: "ranger" },
        { key: "j", label: "Joshuto File Manager", desc: "Browse VM files in joshuto", action: "joshuto" }
    ]

    function isZathuraDoc(path) {
        return /\.(pdf|djvu?|e?ps|epub|cb[rz]|o?xps)$/i.test(path);
    }

    function toBase64(str) {
        const bin = encodeURIComponent(str).replace(/%([0-9A-F]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16)));
        return Qt.btoa(bin);
    }

    readonly property var filteredHostFiles: {
        const q = hostQuery.trim().toLowerCase();
        const docsOnly = hostDocsOnly;
        const terms = q === "" ? [] : q.split(/\s+/);
        const out = [];
        for (let i = 0; i < hostFiles.length; i++) {
            const p = hostFiles[i];
            if (docsOnly && !isZathuraDoc(p)) continue;
            if (terms.length > 0) {
                const hay = p.toLowerCase();
                let ok = true;
                for (let t = 0; t < terms.length; t++) {
                    if (hay.indexOf(terms[t]) < 0) { ok = false; break; }
                }
                if (!ok) continue;
            }
            out.push(p);
            if (out.length >= 200) break;
        }
        return out;
    }

    onFilteredHostFilesChanged: {
        selectedIndex = 0;
        if (hostList) hostList.positionViewAtBeginning();
    }

    Process {
        id: wsProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    shellRoot.activeVm = d.key || "";
                    shellRoot.activeVmRunning = Boolean(d.running);
                    // Default to Host tab when on WS1 / host workspace with no running VM.
                    shellRoot.tabIndex = (shellRoot.activeVm !== "" && shellRoot.activeVmRunning) ? 0 : 1;
                    Qt.callLater(() => {
                        if (shellRoot.tabIndex === 0) vmSearchInput.forceActiveFocus();
                        else hostSearchInput.forceActiveFocus();
                    });
                } catch (e) {
                    shellRoot.tabIndex = 1;
                    Qt.callLater(() => hostSearchInput.forceActiveFocus());
                }
            }
        }
    }

    Process {
        id: hostScanProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                shellRoot.scanningHost = false;
                const lines = text.split(/\r?\n/);
                const out = [];
                for (let i = 0; i < lines.length; i++) {
                    if (lines[i]) out.push(lines[i]);
                }
                shellRoot.hostFiles = out;
            }
        }
    }

    function detectWorkspaceVm() {
        const script = [
            'REG=/etc/hydrix/vm-registry.json',
            'ws=$(hyprctl activeworkspace -j 2>/dev/null | jq -r ".id // 1" || echo 1)',
            'key=""; vm=""',
            'if [ -f "$HOME/.cache/hydrix/focus-mode" ] && [ -r "$REG" ]; then',
            '  f=$(cat "$HOME/.cache/hydrix/focus-mode")',
            '  vm=$(jq -r --arg k "$f" ".[$k].vmName // empty" "$REG" 2>/dev/null || true)',
            '  [ -n "$vm" ] && key="$f"',
            'fi',
            'if [ -z "$key" ] && [ -r "$REG" ]; then',
            '  row=$(jq -r --argjson w "$ws" \'first(to_entries[] | select(.value.workspace == $w) | "\(.key)\t\(.value.vmName)") // empty\' "$REG" 2>/dev/null || true)',
            '  if [ -n "$row" ]; then key="${row%%	*}"; vm="${row#*	}"; fi',
            'fi',
            'running=false',
            'if [ -n "$vm" ] && { [ -L "/run/systemd/units/invocation:microvm@${vm}.service" ] || systemctl is-active --quiet "microvm@${vm}.service" 2>/dev/null; }; then',
            '  running=true',
            'fi',
            'jq -cn --arg key "$key" --argjson running "$running" \'{key:$key,running:$running}\''
        ].join("\n");
        wsProc.command = ["sh", "-c", script];
        wsProc.running = true;
    }

    function scanHost() {
        if (hostScanProc.running) return;
        scanningHost = true;
        const script = [
            'cd "$HOME" || exit 0',
            'if command -v fd >/dev/null 2>&1; then',
            '  fd --type f --hidden --follow --max-depth 6 --exclude .git --exclude .cache --exclude node_modules --exclude .local/share/Trash --exclude .mozilla . 2>/dev/null | head -n 4000',
            'else',
            '  find . -maxdepth 6 \\( -name .git -o -name .cache -o -name node_modules -o -name .mozilla -o -path "./.local/share/Trash" \\) -prune -o -type f -printf "%P\\n" 2>/dev/null | head -n 4000',
            'fi'
        ].join("\n");
        hostScanProc.command = ["sh", "-c", script];
        hostScanProc.running = true;
    }

    function launchVmTool(action) {
        const q = vmQuery.trim();
        if (action === "ranger") {
            pendingLaunch = "hypr-ws-app alacritty -e ranger";
        } else if (action === "joshuto") {
            pendingLaunch = "hypr-ws-app alacritty -e joshuto";
        } else {
            // Single space-free argv tokens so waypipe-launch (`read -r -a ARGS`)
            // forwards everything cleanly into the VM without splitting on spaces.
            let cmd = "hypr-ws-app alacritty --class hypr-float --title files -e hydrix-file-search";
            if (action === "docs") cmd += " --docs";
            if (q !== "") cmd += " --query-b64 " + toBase64(q);
            pendingLaunch = cmd;
        }
        popup.requestClose();
    }

    function openHostFile(inEditor) {
        if (filteredHostFiles.length === 0 || selectedIndex < 0 || selectedIndex >= filteredHostFiles.length) return;
        const rel = filteredHostFiles[selectedIndex];
        const full = themeObj.homeDir + "/" + rel;
        const esc = full.replace(/'/g, "'\\''");
        if (inEditor) {
            pendingLaunch = themeObj.launcherTerminal + " --class hypr-float -e sh -c 'exec \"${EDITOR:-vim}\" \"$1\"' -- '" + esc + "'";
        } else if (isZathuraDoc(rel)) {
            pendingLaunch = "zathura '" + esc + "'";
        } else {
            pendingLaunch = "xdg-open '" + esc + "' >/dev/null 2>&1 || " + themeObj.launcherTerminal + " --class hypr-float -e sh -c 'exec \"${EDITOR:-vim}\" \"$1\"' -- '" + esc + "'";
        }
        popup.requestClose();
    }

    function copyHostPath() {
        if (filteredHostFiles.length === 0 || selectedIndex < 0 || selectedIndex >= filteredHostFiles.length) return;
        const full = themeObj.homeDir + "/" + filteredHostFiles[selectedIndex];
        Quickshell.execDetached(["sh", "-c", 'printf "%s" "$1" | wl-copy && notify-send -a files -t 1500 "Path copied" "$1"', "--", full]);
        popup.requestClose();
    }

    function switchTab() {
        tabIndex = (tabIndex === 0) ? 1 : 0;
        Qt.callLater(() => {
            if (tabIndex === 0) vmSearchInput.forceActiveFocus();
            else hostSearchInput.forceActiveFocus();
        });
    }

    function moveHostSel(delta) {
        const len = filteredHostFiles.length;
        if (len === 0) return;
        const next = Math.max(0, Math.min(len - 1, selectedIndex + delta));
        selectedIndex = next;
        hostList.positionViewAtIndex(next, ListView.Contain);
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        detectWorkspaceVm();
        scanHost();
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "FILES"
        subtitle: shellRoot.tabIndex === 0
            ? (shellRoot.activeVm !== "" ? ("vm: " + shellRoot.activeVm + (shellRoot.activeVmRunning ? "" : " (stopped)")) : "no VM on workspace")
            : (shellRoot.scanningHost ? "scanning ~..." : (shellRoot.filteredHostFiles.length + (shellRoot.hostDocsOnly ? " host docs" : " host files")))
        ipcTarget: "files"
        panelW: 720
        panelH: 520
        hintText: shellRoot.tabIndex === 0
            ? "tab host/vm  enter fzf  d/ctrl-d docs (zathura)  r ranger  j joshuto  esc close"
            : "tab host/vm  ctrl-d docs filter  enter open (pdf->zathura)  ctrl-e editor  ctrl-y copy  esc close"
        onClosed: {
            if (shellRoot.pendingLaunch) {
                Quickshell.execDetached(["sh", "-c", shellRoot.pendingLaunch]);
            }
            Qt.quit();
        }

        bodyContent: ColumnLayout {
            anchors.fill: parent
            spacing: 8

            // VM / Host tab switcher + Host Docs filter toggle
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: [
                        shellRoot.activeVm !== "" ? ("VM: " + shellRoot.activeVm) : "VM (active workspace)",
                        "Host (~)"
                    ]

                    Rectangle {
                        required property string modelData
                        required property int index
                        readonly property bool active: index === shellRoot.tabIndex
                        radius: themeObj.panelRadius
                        color: active ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.16)
                        implicitWidth: tabLbl.implicitWidth + 16
                        implicitHeight: tabLbl.implicitHeight + 6

                        Text {
                            id: tabLbl
                            anchors.centerIn: parent
                            text: modelData
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                            font.bold: parent.active
                            color: parent.active ? themeObj.color0 : themeObj.foreground
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                shellRoot.tabIndex = index;
                                Qt.callLater(() => {
                                    if (index === 0) vmSearchInput.forceActiveFocus();
                                    else hostSearchInput.forceActiveFocus();
                                });
                            }
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                Rectangle {
                    visible: shellRoot.tabIndex === 1
                    radius: themeObj.panelRadius
                    color: shellRoot.hostDocsOnly
                        ? themeObj.color2
                        : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.16)
                    implicitWidth: docsChipLbl.implicitWidth + 14
                    implicitHeight: docsChipLbl.implicitHeight + 6

                    Text {
                        id: docsChipLbl
                        anchors.centerIn: parent
                        text: shellRoot.hostDocsOnly ? "PDF/Docs: ON" : "PDF/Docs"
                        font.family: themeObj.fontFamily
                        font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                        font.bold: shellRoot.hostDocsOnly
                        color: shellRoot.hostDocsOnly ? themeObj.color0 : themeObj.foreground
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            shellRoot.hostDocsOnly = !shellRoot.hostDocsOnly;
                            hostSearchInput.forceActiveFocus();
                        }
                    }
                }
            }

            // ── Tab 0: VM File Searcher Launcher ────────────────────────────
            ColumnLayout {
                visible: shellRoot.tabIndex === 0
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 8

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: vmSearchInput.implicitHeight + 12
                    radius: themeObj.panelRadius
                    color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                    border.width: 1
                    border.color: themeObj.color4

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
                            color: themeObj.color4
                        }

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: vmSearchInput.implicitHeight

                            Text {
                                visible: vmSearchInput.text === ""
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: "optional initial search query for VM fzf..."
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                color: themeObj.foreground
                                opacity: 0.45
                            }

                            TextInput {
                                id: vmSearchInput
                                anchors.fill: parent
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                color: themeObj.foreground
                                selectionColor: themeObj.color4
                                selectedTextColor: themeObj.color0
                                clip: true
                                onTextChanged: shellRoot.vmQuery = text

                                cursorDelegate: Rectangle {
                                    width: 1
                                    color: themeObj.foreground
                                    visible: vmSearchInput.activeFocus
                                }

                                Keys.onPressed: event => {
                                    const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                    if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                                        popup.requestClose(); event.accepted = true;
                                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                        shellRoot.switchTab(); event.accepted = true;
                                    } else if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                        shellRoot.vmActionIndex = (shellRoot.vmActionIndex + 1) % shellRoot.vmActions.length; event.accepted = true;
                                    } else if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                        shellRoot.vmActionIndex = (shellRoot.vmActionIndex - 1 + shellRoot.vmActions.length) % shellRoot.vmActions.length; event.accepted = true;
                                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        shellRoot.launchVmTool(shellRoot.vmActions[shellRoot.vmActionIndex].action); event.accepted = true;
                                    } else if ((ctrl && event.key === Qt.Key_D) || (vmSearchInput.text === "" && event.key === Qt.Key_D)) {
                                        shellRoot.launchVmTool("docs"); event.accepted = true;
                                    } else if (vmSearchInput.text === "" && event.key === Qt.Key_R) {
                                        shellRoot.launchVmTool("ranger"); event.accepted = true;
                                    } else if (vmSearchInput.text === "" && event.key === Qt.Key_J) {
                                        shellRoot.launchVmTool("joshuto"); event.accepted = true;
                                    }
                                }
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Repeater {
                        model: shellRoot.vmActions

                        Rectangle {
                            id: vmActRow
                            required property var modelData
                            required property int index
                            readonly property bool isSel: index === shellRoot.vmActionIndex

                            Layout.fillWidth: true
                            implicitHeight: vmActLay.implicitHeight + 16
                            radius: themeObj.panelRadius
                            color: isSel
                                ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.16)
                                : (vmActMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1) : "transparent")
                            border.width: isSel ? 1 : 0
                            border.color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.5)

                            Rectangle {
                                visible: vmActRow.isSel
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                width: 3
                                radius: 1
                                color: themeObj.color4
                            }

                            MouseArea {
                                id: vmActMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: shellRoot.vmActionIndex = vmActRow.index
                                onClicked: shellRoot.launchVmTool(vmActRow.modelData.action)
                            }

                            RowLayout {
                                id: vmActLay
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                spacing: 10

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2

                                    Text {
                                        text: vmActRow.modelData.label
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: themeObj.fontSizePx
                                        font.bold: true
                                        color: themeObj.foreground
                                    }

                                    Text {
                                        text: vmActRow.modelData.desc
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                        color: themeObj.color8
                                    }
                                }

                                Rectangle {
                                    radius: themeObj.panelRadius
                                    color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.18)
                                    implicitWidth: kLbl.implicitWidth + 12
                                    implicitHeight: kLbl.implicitHeight + 4

                                    Text {
                                        id: kLbl
                                        anchors.centerIn: parent
                                        text: vmActRow.modelData.key
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 2)
                                        font.bold: true
                                        color: themeObj.color4
                                    }
                                }
                            }
                        }
                    }
                }

                Item { Layout.fillHeight: true }
            }

            // ── Tab 1: Live Host File Searcher ──────────────────────────────
            ColumnLayout {
                visible: shellRoot.tabIndex === 1
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 8

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: hostSearchInput.implicitHeight + 12
                    radius: themeObj.panelRadius
                    color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                    border.width: 1
                    border.color: themeObj.color4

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
                            color: themeObj.color4
                        }

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: hostSearchInput.implicitHeight

                            Text {
                                visible: hostSearchInput.text === ""
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: shellRoot.hostDocsOnly ? "search host PDFs/docs in ~..." : "search host files in ~..."
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                color: themeObj.foreground
                                opacity: 0.45
                            }

                            TextInput {
                                id: hostSearchInput
                                anchors.fill: parent
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                color: themeObj.foreground
                                selectionColor: themeObj.color4
                                selectedTextColor: themeObj.color0
                                clip: true
                                onTextChanged: shellRoot.hostQuery = text

                                cursorDelegate: Rectangle {
                                    width: 1
                                    color: themeObj.foreground
                                    visible: hostSearchInput.activeFocus
                                }

                                Keys.onPressed: event => {
                                    const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                    if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                                        popup.requestClose(); event.accepted = true;
                                    } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                        shellRoot.switchTab(); event.accepted = true;
                                    } else if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                        shellRoot.moveHostSel(1); event.accepted = true;
                                    } else if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                        shellRoot.moveHostSel(-1); event.accepted = true;
                                    } else if (event.key === Qt.Key_PageDown) {
                                        shellRoot.moveHostSel(10); event.accepted = true;
                                    } else if (event.key === Qt.Key_PageUp) {
                                        shellRoot.moveHostSel(-10); event.accepted = true;
                                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        shellRoot.openHostFile(false); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_D) {
                                        shellRoot.hostDocsOnly = !shellRoot.hostDocsOnly; event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_E) {
                                        shellRoot.openHostFile(true); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_Y) {
                                        shellRoot.copyHostPath(); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_U) {
                                        hostSearchInput.text = ""; event.accepted = true;
                                    }
                                }
                            }
                        }
                    }
                }

                ListView {
                    id: hostList
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    model: shellRoot.filteredHostFiles
                    currentIndex: shellRoot.selectedIndex
                    spacing: 2
                    clip: true
                    highlightMoveDuration: 0
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: fRow
                        required property string modelData
                        required property int index
                        readonly property bool isSel: index === shellRoot.selectedIndex
                        readonly property bool isDoc: shellRoot.isZathuraDoc(modelData)

                        width: hostList.width
                        height: fLbl.implicitHeight + 10
                        radius: themeObj.panelRadius
                        color: isSel
                            ? themeObj.color4
                            : (fMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.14) : "transparent")

                        MouseArea {
                            id: fMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: shellRoot.selectedIndex = fRow.index
                            onClicked: {
                                shellRoot.selectedIndex = fRow.index;
                                shellRoot.openHostFile(false);
                            }
                        }

                        RowLayout {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 8

                            Text {
                                id: fLbl
                                Layout.fillWidth: true
                                text: fRow.modelData
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                color: fRow.isSel ? themeObj.color0 : themeObj.foreground
                                elide: Text.ElideMiddle
                            }

                            Rectangle {
                                visible: fRow.isDoc
                                radius: themeObj.panelRadius
                                color: fRow.isSel
                                    ? Qt.rgba(themeObj.color0.r, themeObj.color0.g, themeObj.color0.b, 0.22)
                                    : Qt.rgba(themeObj.color2.r, themeObj.color2.g, themeObj.color2.b, 0.18)
                                implicitWidth: docTag.implicitWidth + 10
                                implicitHeight: docTag.implicitHeight + 2

                                Text {
                                    id: docTag
                                    anchors.centerIn: parent
                                    text: "zathura"
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                    font.bold: true
                                    color: fRow.isSel ? themeObj.color0 : themeObj.color2
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
