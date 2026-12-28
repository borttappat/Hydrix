import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven File & PDF Browser (Mod+O).
// Instant live search directly inside QuickShell (full pywal theme, no TUI):
//   - VM tab: lists relative paths under the active workspace VM's $HOME via
//     vm-transfer-agent (vsock:14506 LIST, filenames only) and opens selections
//     directly inside the VM via `shard run hydrix-file-open` (PDFs/docs in
//     zathura, text in floating $EDITOR, images/media in imv/mpv).
//   - Host tab: live search across host $HOME with identical opening & shortcuts.
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    // 0 = VM, 1 = Host
    property int tabIndex: 0
    property string activeVm: ""
    property string activeVmName: ""
    property int activeVmCid: 0
    property bool activeVmRunning: false

    property string query: ""
    property bool docsOnly: false
    property var vmFiles: []
    property var hostFiles: []
    property bool scanningVm: false
    property bool scanningHost: false
    property string vmScanError: ""
    property bool vmScanNeedsUpdate: false
    property int selectedIndex: 0
    property var pendingLaunch: null
    // hypr-ws-app by store path (config.json cmds.wsApp)
    readonly property string wsApp: (themeObj.cmds && themeObj.cmds.wsApp) || "shard run"

    readonly property var activeFiles: tabIndex === 0 ? vmFiles : hostFiles
    readonly property bool isScanning: tabIndex === 0 ? scanningVm : scanningHost

    function isZathuraDoc(path) {
        return /\.(pdf|djvu?|e?ps|epub|cb[rz]|o?xps)$/i.test(path);
    }

    function toBase64(str) {
        const bin = encodeURIComponent(str).replace(/%([0-9A-F]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16)));
        return Qt.btoa(bin);
    }

    readonly property var filteredFiles: {
        const files = activeFiles;
        const q = query.trim().toLowerCase();
        const docs = docsOnly;
        const terms = q === "" ? [] : q.split(/\s+/);
        const nameMatches = [];
        const pathMatches = [];

        for (let i = 0; i < files.length; i++) {
            const p = files[i];
            if (docs && !isZathuraDoc(p)) continue;
            if (terms.length === 0) {
                nameMatches.push(p);
                if (nameMatches.length >= 200) break;
                continue;
            }
            const low = p.toLowerCase();
            let ok = true;
            for (let t = 0; t < terms.length; t++) {
                if (low.indexOf(terms[t]) < 0) { ok = false; break; }
            }
            if (!ok) continue;

            const slash = low.lastIndexOf("/");
            const base = slash >= 0 ? low.slice(slash + 1) : low;
            let inBase = true;
            for (let t = 0; t < terms.length; t++) {
                if (base.indexOf(terms[t]) < 0) { inBase = false; break; }
            }
            if (inBase) {
                nameMatches.push(p);
                if (nameMatches.length >= 200) break;
            } else if (pathMatches.length < 200) {
                pathMatches.push(p);
            }
        }
        return nameMatches.concat(pathMatches).slice(0, 200);
    }

    onFilteredFilesChanged: {
        selectedIndex = 0;
        if (fileList) fileList.positionViewAtBeginning();
    }

    Process {
        id: wsProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    shellRoot.activeVm = d.key || "";
                    shellRoot.activeVmName = d.vm || "";
                    shellRoot.activeVmCid = Number(d.cid || 0);
                    shellRoot.activeVmRunning = Boolean(d.running);
                    if (shellRoot.activeVm !== "" && shellRoot.activeVmRunning && shellRoot.activeVmCid > 0) {
                        shellRoot.tabIndex = 0;
                        shellRoot.scanVm(shellRoot.activeVmCid);
                    } else {
                        shellRoot.tabIndex = 1;
                    }
                } catch (e) {
                    shellRoot.tabIndex = 1;
                }
                Qt.callLater(() => searchInput.forceActiveFocus());
            }
        }
    }

    Process {
        id: vmScanProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                shellRoot.scanningVm = false;
                const trimmed = text.trim();
                if (trimmed.indexOf("ERROR:") === 0) {
                    const needsUpd = trimmed.indexOf("unknown command") >= 0;
                    shellRoot.vmScanNeedsUpdate = needsUpd;
                    shellRoot.vmScanError = needsUpd
                        ? ("VM needs update for live file search: shard -r " + shellRoot.activeVm)
                        : ("Could not list files in " + shellRoot.activeVm + " (" + trimmed.replace(/^ERROR:\s*/, "") + ")");
                    shellRoot.vmFiles = [];
                    return;
                }
                shellRoot.vmScanNeedsUpdate = false;
                shellRoot.vmScanError = "";
                const lines = text.split(/\r?\n/);
                const out = [];
                for (let i = 0; i < lines.length; i++) {
                    if (lines[i]) out.push(lines[i]);
                }
                shellRoot.vmFiles = out;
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
        const detectBin = Quickshell.env("HYDRIX_QS_FILES_DETECT") || "hydrix-qs-files-detect";
        wsProc.command = [detectBin];
        wsProc.running = true;
    }

    function scanVm(cid) {
        if (vmScanProc.running || cid <= 0) return;
        scanningVm = true;
        vmScanNeedsUpdate = false;
        vmScanError = "";
        const listBin = Quickshell.env("HYDRIX_QS_FILES_LIST") || "hydrix-qs-files-list";
        vmScanProc.command = [listBin, String(cid)];
        vmScanProc.running = true;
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

    function openSelected(inEditor) {
        if (filteredFiles.length === 0 || selectedIndex < 0 || selectedIndex >= filteredFiles.length) return;
        const rel = filteredFiles[selectedIndex];
        const b64 = toBase64(rel);
        const edFlag = inEditor ? " --editor" : "";

        if (tabIndex === 0) {
            if (!activeVmRunning) return;
            // Single space-free tokens so waypipe-launch (`read -r -a ARGS`)
            // delivers the path intact into the VM without splitting on spaces.
            pendingLaunch = wsApp + " hydrix-file-open" + edFlag + " --path-b64 " + b64;
        } else {
            pendingLaunch = "hydrix-file-open" + edFlag + " --path-b64 " + b64;
        }
        popup.requestClose();
    }

    function launchFileManager() {
        const fm = themeObj.fileManager || "ranger";
        if (tabIndex === 0 && activeVmRunning) {
            pendingLaunch = wsApp + " " + themeObj.launcherTerminal + " -e " + fm;
        } else {
            pendingLaunch = themeObj.launcherTerminal + " -e " + fm;
        }
        popup.requestClose();
    }

    function copySelectedPath() {
        if (filteredFiles.length === 0 || selectedIndex < 0 || selectedIndex >= filteredFiles.length) return;
        const rel = filteredFiles[selectedIndex];
        const path = (tabIndex === 0) ? ("~/" + rel) : (themeObj.homeDir + "/" + rel);
        Quickshell.execDetached(["sh", "-c", 'printf "%s" "$1" | wl-copy && notify-send -a files -t 1500 "Path copied" "$1"', "--", path]);
        popup.requestClose();
    }

    function switchTab(target) {
        const next = (target === undefined) ? ((tabIndex === 0) ? 1 : 0) : target;
        tabIndex = next;
        selectedIndex = 0;
        if (fileList) fileList.positionViewAtBeginning();
        Qt.callLater(() => searchInput.forceActiveFocus());
    }

    function moveSel(delta) {
        const len = filteredFiles.length;
        if (len === 0) return;
        const next = Math.max(0, Math.min(len - 1, selectedIndex + delta));
        selectedIndex = next;
        fileList.positionViewAtIndex(next, ListView.Contain);
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        detectWorkspaceVm();
        scanHost();
        Qt.callLater(() => searchInput.forceActiveFocus());
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "FILES"
        subtitle: {
            if (shellRoot.tabIndex === 0) {
                if (shellRoot.activeVm === "") return "no VM on workspace";
                if (!shellRoot.activeVmRunning) return "vm: " + shellRoot.activeVm + " (stopped)";
                if (shellRoot.scanningVm) return "scanning " + shellRoot.activeVm + "...";
                if (shellRoot.vmScanError !== "") return "vm: " + shellRoot.activeVm + (shellRoot.vmScanNeedsUpdate ? " (update needed)" : " (scan error)");
                return shellRoot.activeVm + ": " + shellRoot.filteredFiles.length + (shellRoot.docsOnly ? " docs" : " files");
            }
            if (shellRoot.scanningHost) return "scanning ~...";
            return "host: " + shellRoot.filteredFiles.length + (shellRoot.docsOnly ? " docs" : " files");
        }
        ipcTarget: "files"
        panelW: 720
        panelH: 520
        hintText: "tab vm/host  ctrl-d pdf/docs  enter open (zathura for pdf)  ctrl-e editor  ctrl-y copy  ctrl-r " + themeObj.fileManager + "  esc close"
        onClosed: {
            if (shellRoot.pendingLaunch) {
                Quickshell.execDetached(["sh", "-c", shellRoot.pendingLaunch]);
            }
            Qt.quit();
        }

        bodyContent: ColumnLayout {
            anchors.fill: parent
            spacing: 8

            // VM / Host tab switcher + Docs filter chip
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Repeater {
                    model: [
                        shellRoot.activeVm !== "" ? ("VM: " + shellRoot.activeVm) : "VM (none)",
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
                            onClicked: shellRoot.switchTab(index)
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                Rectangle {
                    radius: themeObj.panelRadius
                    color: shellRoot.docsOnly
                        ? themeObj.color2
                        : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.16)
                    implicitWidth: docsChipLbl.implicitWidth + 14
                    implicitHeight: docsChipLbl.implicitHeight + 6

                    Text {
                        id: docsChipLbl
                        anchors.centerIn: parent
                        text: shellRoot.docsOnly ? "PDF/Docs: ON" : "PDF/Docs"
                        font.family: themeObj.fontFamily
                        font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                        font.bold: shellRoot.docsOnly
                        color: shellRoot.docsOnly ? themeObj.color0 : themeObj.foreground
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            shellRoot.docsOnly = !shellRoot.docsOnly;
                            searchInput.forceActiveFocus();
                        }
                    }
                }
            }

            // Unified live search input (focused immediately on open)
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: searchInput.implicitHeight + 12
                radius: themeObj.panelRadius
                color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                border.width: 1
                border.color: themeObj.color4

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
                            text: {
                                const target = (shellRoot.tabIndex === 0 && shellRoot.activeVm !== "")
                                    ? shellRoot.activeVm
                                    : "host ~";
                                return "search " + (shellRoot.docsOnly ? "PDFs/docs" : "files") + " in " + target + "...";
                            }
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

                            cursorDelegate: Rectangle {
                                width: 1
                                color: themeObj.foreground
                                visible: searchInput.activeFocus
                            }

                            Keys.onPressed: event => {
                                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                                    popup.requestClose(); event.accepted = true;
                                } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                                    shellRoot.switchTab(); event.accepted = true;
                                } else if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                    shellRoot.moveSel(1); event.accepted = true;
                                } else if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                    shellRoot.moveSel(-1); event.accepted = true;
                                } else if (event.key === Qt.Key_PageDown) {
                                    shellRoot.moveSel(10); event.accepted = true;
                                } else if (event.key === Qt.Key_PageUp) {
                                    shellRoot.moveSel(-10); event.accepted = true;
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    shellRoot.openSelected(false); event.accepted = true;
                                } else if (ctrl && event.key === Qt.Key_D) {
                                    shellRoot.docsOnly = !shellRoot.docsOnly; event.accepted = true;
                                } else if (ctrl && event.key === Qt.Key_E) {
                                    shellRoot.openSelected(true); event.accepted = true;
                                } else if (ctrl && event.key === Qt.Key_Y) {
                                    shellRoot.copySelectedPath(); event.accepted = true;
                                } else if (ctrl && event.key === Qt.Key_R) {
                                    shellRoot.launchFileManager(); event.accepted = true;
                                } else if (ctrl && event.key === Qt.Key_U) {
                                    searchInput.text = ""; event.accepted = true;
                                }
                            }
                        }
                    }
                }
            }

            // Live file list (or status message when empty/unavailable)
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ListView {
                    id: fileList
                    anchors.fill: parent
                    visible: shellRoot.filteredFiles.length > 0
                    model: shellRoot.filteredFiles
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

                        width: fileList.width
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
                                shellRoot.openSelected(false);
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

                Text {
                    visible: shellRoot.filteredFiles.length === 0
                    anchors.centerIn: parent
                    width: parent.width - 32
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    font.family: themeObj.fontFamily
                    font.pixelSize: themeObj.fontSizePx
                    color: themeObj.color8
                    text: {
                        if (shellRoot.tabIndex === 0) {
                            if (shellRoot.activeVm === "") return "No VM assigned to this workspace.\nPress Tab to search Host (~).";
                            if (!shellRoot.activeVmRunning) return "VM " + shellRoot.activeVm + " is not running.\nPress Tab to search Host (~).";
                            if (shellRoot.scanningVm) return "Scanning " + shellRoot.activeVm + "...";
                            if (shellRoot.vmScanError !== "") return shellRoot.vmScanError + "\n(Ctrl+R for " + themeObj.fileManager + ")";
                        } else if (shellRoot.scanningHost) {
                            return "Scanning host ~...";
                        }
                        return shellRoot.docsOnly ? "No matching PDFs/documents." : "No matching files.";
                    }
                }
            }
        }
    }
}
