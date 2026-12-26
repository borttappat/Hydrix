import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven Wallpaper & Theme Picker (Mod+W).
// Real hi-res Qt Image preview + live pywal palette swatches + wallpaper-only mode + try/revert semantics.
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property string wpDirs: Quickshell.env("HYDRIX_QS_WP_DIRS") || (themeObj.homeDir + "/wallpapers:" + themeObj.homeDir + "/hydrix-config/wallpapers")

    property var allFiles: []
    property string query: ""
    property bool searching: false
    property int selectedIndex: 0
    property bool wallpaperOnly: Quickshell.env("HYDRIX_QS_WP_ONLY") === "1"
    // hydrix colors by store path (config.json cmds.colors)
    readonly property string colors: (themeObj.cmds && themeObj.cmds.colors) || "hydrix colors"
    property string savedWalPath: ""
    property bool savedWalActive: false
    property string savedWallpaper: ""
    property string currentWallpaper: ""
    property bool triedTheme: false
    property bool triedWallpaper: false
    property string statusMsg: ""
    property bool busy: false

    readonly property var filteredFiles: {
        const q = query.trim().toLowerCase();
        if (q === "") return allFiles;
        const terms = q.split(/\s+/);
        const out = [];
        for (let i = 0; i < allFiles.length; i++) {
            const f = allFiles[i];
            const hay = f.name.toLowerCase();
            let ok = true;
            for (let t = 0; t < terms.length; t++) {
                if (hay.indexOf(terms[t]) < 0) { ok = false; break; }
            }
            if (ok) out.push(f);
        }
        return out;
    }

    readonly property var selectedFile: (filteredFiles.length > 0 && selectedIndex >= 0 && selectedIndex < filteredFiles.length)
        ? filteredFiles[selectedIndex] : null

    onFilteredFilesChanged: {
        selectedIndex = 0;
        if (listView) listView.positionViewAtBeginning();
    }

    Process {
        id: scanProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split(/\r?\n/);
                const out = [];
                for (let i = 0; i < lines.length; i++) {
                    const p = lines[i].trim();
                    if (!p) continue;
                    const slash = p.lastIndexOf("/");
                    const name = slash >= 0 ? p.slice(slash + 1) : p;
                    out.push({ path: p, name: name });
                }
                shellRoot.allFiles = out;
                // Jump selection to currently displayed wallpaper if present.
                if (shellRoot.currentWallpaper !== "") {
                    for (let j = 0; j < out.length; j++) {
                        if (out[j].path === shellRoot.currentWallpaper) {
                            shellRoot.selectedIndex = j;
                            listView.positionViewAtIndex(j, ListView.Center);
                            break;
                        }
                    }
                }
            }
        }
    }

    Process {
        id: stateProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split(/\r?\n/);
                shellRoot.savedWalActive = (lines[0] || "").trim() === "1";
                shellRoot.savedWalPath = (lines[1] || "").trim();
                const runningWp = (lines[2] || "").trim();
                shellRoot.savedWallpaper = runningWp !== "" ? runningWp : shellRoot.savedWalPath;
                shellRoot.currentWallpaper = (shellRoot.savedWallpaper === "__BLACK__" || shellRoot.savedWallpaper === "__DEFAULT__")
                    ? ""
                    : shellRoot.savedWallpaper;
                shellRoot.scanWallpapers();
            }
        }
    }

    Process {
        id: applyProc
        running: false
        onExited: {
            shellRoot.busy = false;
        }
    }

    function scanWallpapers() {
        const script = [
            'OLDIFS="$IFS"; IFS=:',
            'for d in $1; do',
            '  [ -n "$d" ] && [ -d "$d" ] && find -L "$d" -maxdepth 2 -type f -iregex ".*\\.\\(jpe?g\\|png\\|webp\\|bmp\\|gif\\)" 2>/dev/null || true',
            'done | sort -u'
        ].join("\n");
        scanProc.command = ["sh", "-c", script, "--", wpDirs];
        scanProc.running = true;
    }

    function toggleWallpaperOnly() {
        wallpaperOnly = !wallpaperOnly;
        statusMsg = wallpaperOnly
            ? "mode: wallpaper only (keeps colors)"
            : "mode: wallpaper + wal theme";
    }

    function applyFile(f, isTry, statusOverride) {
        if (!f || applyProc.running) return;
        busy = true;
        if (wallpaperOnly) {
            if (isTry) {
                triedWallpaper = true;
                statusMsg = statusOverride || ("trying wallpaper " + f.name + " (esc reverts)");
            } else {
                savedWallpaper = f.path;
                currentWallpaper = f.path;
                triedWallpaper = false;
                statusMsg = statusOverride || ("wallpaper only: " + f.name);
            }
            applyProc.command = ["sh", "-c", 'setsid -w ' + colors + ' wallpaper "$1" >/dev/null 2>&1', "--", f.path];
        } else {
            if (isTry) {
                triedTheme = true;
                triedWallpaper = true;
                statusMsg = statusOverride || ("trying " + f.name + " (esc reverts)");
            } else {
                savedWalPath = f.path;
                savedWalActive = true;
                savedWallpaper = f.path;
                currentWallpaper = f.path;
                triedTheme = false;
                triedWallpaper = false;
                statusMsg = statusOverride || ("applied " + f.name);
            }
            applyProc.command = ["sh", "-c", 'setsid -w ' + colors + ' set "$1" >/dev/null 2>&1', "--", f.path];
        }
        applyProc.running = true;
    }

    function applySelected(isTry) {
        applyFile(selectedFile, isTry, "");
    }

    function applyRandom() {
        if (applyProc.running) return;
        const pool = filteredFiles.length > 1 ? filteredFiles : allFiles;
        if (pool.length === 0) {
            if (!wallpaperOnly) {
                busy = true;
                triedTheme = false;
                triedWallpaper = false;
                statusMsg = "random wallpaper...";
                applyProc.command = ["sh", "-c", 'setsid -w ' + colors + ' random >/dev/null 2>&1'];
                applyProc.running = true;
            }
            return;
        }
        let candidates = pool;
        if (pool.length > 1 && currentWallpaper !== "") {
            const others = [];
            for (let i = 0; i < pool.length; i++) {
                if (pool[i].path !== currentWallpaper) others.push(pool[i]);
            }
            if (others.length > 0) candidates = others;
        }
        const pick = candidates[Math.floor(Math.random() * candidates.length)];
        for (let j = 0; j < filteredFiles.length; j++) {
            if (filteredFiles[j].path === pick.path) {
                selectedIndex = j;
                listView.positionViewAtIndex(j, ListView.Center);
                break;
            }
        }
        applyFile(pick, false, (wallpaperOnly ? "random wallpaper: " : "random theme: ") + pick.name);
    }

    function applyBlack() {
        if (applyProc.running) return;
        busy = true;
        savedWallpaper = "__BLACK__";
        currentWallpaper = "";
        triedWallpaper = false;
        statusMsg = "solid black...";
        applyProc.command = ["sh", "-c", "setsid -w wallpaper-black >/dev/null 2>&1"];
        applyProc.running = true;
    }

    function revertIfTried() {
        if (!triedTheme && !triedWallpaper) return;
        if (triedTheme) {
            const restoreCmd = (savedWalActive && savedWalPath !== "")
                ? colors + ' set "$1"'
                : colors + ' restore';
            let postCmd = '';
            if (savedWallpaper === "__BLACK__") {
                postCmd = ' && wallpaper-black';
            } else if (savedWallpaper === "__DEFAULT__") {
                if (savedWalActive) postCmd = ' && ' + colors + ' wallpaper --default';
            } else if (savedWallpaper !== "" && (!savedWalActive || savedWallpaper !== savedWalPath)) {
                postCmd = ' && ' + colors + ' wallpaper "$2"';
            }
            Quickshell.execDetached([
                "sh", "-c",
                'setsid -f sh -c \'' + restoreCmd + postCmd + '\' -- "$1" "$2" >/dev/null 2>&1',
                "--", savedWalPath, savedWallpaper
            ]);
        } else if (triedWallpaper) {
            if (savedWallpaper === "__BLACK__") {
                Quickshell.execDetached(["sh", "-c", "setsid -f wallpaper-black >/dev/null 2>&1"]);
            } else if (savedWallpaper === "__DEFAULT__") {
                Quickshell.execDetached(["sh", "-c", 'setsid -f ' + colors + ' wallpaper --default >/dev/null 2>&1']);
            } else if (savedWallpaper !== "") {
                Quickshell.execDetached(["sh", "-c", 'setsid -f ' + colors + ' wallpaper "$1" >/dev/null 2>&1', "--", savedWallpaper]);
            }
        }
    }

    function moveSel(delta) {
        const len = filteredFiles.length;
        if (len === 0) return;
        const next = Math.max(0, Math.min(len - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        const stateScript = [
            '[ -e "$HOME/.cache/wal/.active" ] && echo 1 || echo 0',
            'cat "$HOME/.cache/wal/wal" 2>/dev/null || echo ""',
            'cur_wp=""',
            'state_file="${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/wallpaper"',
            'if [ -f "$state_file" ]; then',
            '  s=$(head -n 1 "$state_file" 2>/dev/null || true)',
            '  case "$s" in',
            '    black) cur_wp="__BLACK__" ;;',
            '    default) cur_wp="__DEFAULT__" ;;',
            '    *) [ -n "$s" ] && [ -f "$s" ] && cur_wp="$s" ;;',
            '  esac',
            'fi',
            'if [ -z "$cur_wp" ]; then',
            '  for p in /proc/[0-9]*/cmdline; do',
            '    [ -r "$p" ] || continue',
            '    idx=0; found=0; next_i=0; has_c=0; cand=""',
            '    while IFS= read -r arg; do',
            '      if [ "$idx" = 0 ]; then',
            '        case "$arg" in',
            '          swaybg|*/swaybg) found=1 ;;',
            '          *) break ;;',
            '        esac',
            '      elif [ "$next_i" = 1 ]; then',
            '        cand="$arg"; break',
            '      elif [ "$arg" = "-i" ]; then',
            '        next_i=1',
            '      elif [ "$arg" = "-c" ]; then',
            '        has_c=1',
            '      fi',
            '      idx=$((idx + 1))',
            '    done <<EOF',
            '$(tr "\\0" "\\n" < "$p" 2>/dev/null)',
            'EOF',
            '    if [ -n "$cand" ]; then cur_wp="$cand"; break; fi',
            '    if [ "$found" = 1 ] && [ "$has_c" = 1 ]; then cur_wp="__BLACK__"; break; fi',
            '  done',
            'fi',
            'printf "%s\\n" "$cur_wp"'
        ].join("\n");
        stateProc.command = ["sh", "-c", stateScript];
        stateProc.running = true;
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "WALLPAPER"
        subtitle: shellRoot.statusMsg !== "" ? shellRoot.statusMsg : (shellRoot.filteredFiles.length + " images")
        ipcTarget: "wallpaper"
        panelW: 1000
        panelH: 540
        hintText: shellRoot.searching
            ? "type to filter  down/up nav  enter apply  esc back"
            : "j/k nav  f filter  enter apply  t try  w wp-only  r random  b black  esc close"
        onClosingStarted: shellRoot.revertIfTried()
        onClosed: Qt.quit()

        headerActions: [
            Rectangle {
                radius: themeObj.panelRadius
                color: shellRoot.wallpaperOnly
                    ? themeObj.color3
                    : (wpOnlyMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2))
                implicitWidth: wpOnlyLbl.implicitWidth + 12
                implicitHeight: wpOnlyLbl.implicitHeight + 6
                Text {
                    id: wpOnlyLbl
                    anchors.centerIn: parent
                    text: shellRoot.wallpaperOnly ? "Wallpaper Only: ON (w)" : "Wallpaper Only (w)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    font.bold: shellRoot.wallpaperOnly
                    color: (shellRoot.wallpaperOnly || wpOnlyMouse.containsMouse) ? themeObj.color0 : themeObj.foreground
                }
                MouseArea {
                    id: wpOnlyMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.toggleWallpaperOnly()
                }
            },
            Rectangle {
                radius: themeObj.panelRadius
                color: rndMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                implicitWidth: rndLbl.implicitWidth + 12
                implicitHeight: rndLbl.implicitHeight + 6
                Text {
                    id: rndLbl
                    anchors.centerIn: parent
                    text: "Random (r)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    color: rndMouse.containsMouse ? themeObj.color0 : themeObj.foreground
                }
                MouseArea {
                    id: rndMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.applyRandom()
                }
            },
            Rectangle {
                radius: themeObj.panelRadius
                color: blkMouse.containsMouse ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                implicitWidth: blkLbl.implicitWidth + 12
                implicitHeight: blkLbl.implicitHeight + 6
                Text {
                    id: blkLbl
                    anchors.centerIn: parent
                    text: "Black (b)"
                    font.family: themeObj.fontFamily
                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                    color: blkMouse.containsMouse ? themeObj.color0 : themeObj.foreground
                }
                MouseArea {
                    id: blkMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: shellRoot.applyBlack()
                }
            }
        ]

        bodyContent: RowLayout {
            id: rootScope
            anchors.fill: parent
            spacing: 12
            focus: true
            Component.onCompleted: forceActiveFocus()

            Keys.onPressed: event => {
                if (popup.closing || shellRoot.searching) return;
                const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                const shift = Boolean(event.modifiers & Qt.ShiftModifier);

                if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                        || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                    popup.requestClose(); event.accepted = true;
                } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && event.key === Qt.Key_N)) {
                    shellRoot.moveSel(1); event.accepted = true;
                } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && event.key === Qt.Key_P)) {
                    shellRoot.moveSel(-1); event.accepted = true;
                } else if (event.key === Qt.Key_PageDown) {
                    shellRoot.moveSel(10); event.accepted = true;
                } else if (event.key === Qt.Key_PageUp) {
                    shellRoot.moveSel(-10); event.accepted = true;
                } else if ((event.key === Qt.Key_G && !shift) || event.key === Qt.Key_Home) {
                    shellRoot.moveSel(-999999); event.accepted = true;
                } else if ((event.key === Qt.Key_G && shift) || event.key === Qt.Key_End) {
                    shellRoot.moveSel(999999); event.accepted = true;
                } else if (event.key === Qt.Key_F || event.key === Qt.Key_I || event.key === Qt.Key_Slash) {
                    shellRoot.searching = true;
                    searchInput.forceActiveFocus();
                    event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    shellRoot.applySelected(false); event.accepted = true;
                } else if (event.key === Qt.Key_T) {
                    shellRoot.applySelected(true); event.accepted = true;
                } else if (event.key === Qt.Key_W) {
                    shellRoot.toggleWallpaperOnly(); event.accepted = true;
                } else if (event.key === Qt.Key_R) {
                    shellRoot.applyRandom(); event.accepted = true;
                } else if (event.key === Qt.Key_B) {
                    shellRoot.applyBlack(); event.accepted = true;
                }
            }

            // Left column: filter + file list
            ColumnLayout {
                Layout.fillWidth: false
                Layout.minimumWidth: 220
                Layout.preferredWidth: 240
                Layout.maximumWidth: 240
                Layout.fillHeight: true
                spacing: 6

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: searchInput.implicitHeight + 10
                    radius: themeObj.panelRadius
                    color: shellRoot.searching
                        ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                        : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1)
                    border.width: 1
                    border.color: shellRoot.searching ? themeObj.color4 : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.25)

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 6

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: searchInput.implicitHeight

                            Text {
                                visible: searchInput.text === ""
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: "filter..."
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
                                onActiveFocusChanged: { if (activeFocus) shellRoot.searching = true; }

                                cursorDelegate: Rectangle {
                                    width: 1
                                    color: themeObj.foreground
                                    visible: searchInput.activeFocus
                                }

                                Keys.onPressed: event => {
                                    const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                    if (event.key === Qt.Key_Escape) {
                                        if (searchInput.text !== "") searchInput.text = "";
                                        else { shellRoot.searching = false; rootScope.forceActiveFocus(); }
                                        event.accepted = true;
                                    } else if (event.key === Qt.Key_Down || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                        shellRoot.moveSel(1); event.accepted = true;
                                    } else if (event.key === Qt.Key_Up || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                        shellRoot.moveSel(-1); event.accepted = true;
                                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        shellRoot.applySelected(false); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_U) {
                                        searchInput.text = ""; event.accepted = true;
                                    }
                                }
                            }
                        }
                    }
                }

                ListView {
                    id: listView
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    model: shellRoot.filteredFiles
                    currentIndex: shellRoot.selectedIndex
                    spacing: 2
                    clip: true
                    highlightMoveDuration: 0
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: wpRow
                        required property var modelData
                        required property int index
                        readonly property bool isSel: index === shellRoot.selectedIndex
                        readonly property bool isCur: modelData.path === shellRoot.currentWallpaper

                        width: listView.width
                        height: wpLbl.implicitHeight + 10
                        radius: themeObj.panelRadius
                        color: isSel ? themeObj.color4 : (wpMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.14) : "transparent")

                        MouseArea {
                            id: wpMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: shellRoot.selectedIndex = wpRow.index
                            onClicked: {
                                shellRoot.selectedIndex = wpRow.index;
                                shellRoot.applySelected(false);
                            }
                        }

                        Text {
                            id: wpLbl
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            text: wpRow.modelData.name
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(11, themeObj.fontSizePx - 1)
                            font.bold: wpRow.isSel || wpRow.isCur
                            color: wpRow.isSel ? themeObj.color0 : (wpRow.isCur ? themeObj.color2 : themeObj.foreground)
                            elide: Text.ElideRight
                        }
                    }
                }
            }

            // Right column: hi-res image preview + live wal palette strip
            ColumnLayout {
                Layout.fillWidth: true
                Layout.minimumWidth: 320
                Layout.fillHeight: true
                spacing: 8

                Rectangle {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    radius: themeObj.panelRadius
                    color: Qt.rgba(themeObj.color0.r, themeObj.color0.g, themeObj.color0.b, 0.6)
                    border.width: 1
                    border.color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.35)
                    clip: true

                    Image {
                        anchors.fill: parent
                        anchors.margins: 6
                        source: shellRoot.selectedFile ? ("file://" + shellRoot.selectedFile.path) : ""
                        asynchronous: true
                        cache: false
                        smooth: true
                        mipmap: true
                        fillMode: Image.PreserveAspectFit
                        sourceSize.width: 1280
                        sourceSize.height: 720
                    }

                    Text {
                        visible: !shellRoot.selectedFile
                        anchors.centerIn: parent
                        text: "No wallpapers found"
                        font.family: themeObj.fontFamily
                        font.pixelSize: themeObj.fontSizePx
                        color: themeObj.color8
                    }
                }

                // Live wal color swatches
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 4
                    opacity: shellRoot.wallpaperOnly ? 0.35 : 1.0

                    Text {
                        text: shellRoot.wallpaperOnly ? "WAL (kept)" : "WAL"
                        font.family: themeObj.fontFamily
                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                        font.bold: true
                        color: themeObj.color8
                        Layout.rightMargin: 4
                    }

                    Repeater {
                        model: [themeObj.color0, themeObj.color1, themeObj.color2, themeObj.color3, themeObj.color4, themeObj.color5, themeObj.color6, themeObj.color7, themeObj.color8]
                        Rectangle {
                            required property color modelData
                            Layout.fillWidth: true
                            height: 14
                            radius: 2
                            color: modelData
                            border.width: 1
                            border.color: Qt.rgba(themeObj.foreground.r, themeObj.foreground.g, themeObj.foreground.b, 0.18)
                        }
                    }
                }
            }
        }
    }
}
