import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// QuickShell launcher & dmenu using the unified PopupShell + PanelGlitch chrome:
//   - XDG desktop-entry scanning + ~/.cache/hydrix-launcher/drun usage sorting
//   - Exact label-only substring + fuzzy scorer
//   - PopupShell floating chrome: color4 accent border, translucent color0 fill,
//     drop shadow, header + item count, bordered search bar, accent-bordered
//     selection rows with left indicator bar, and keybind hint footer
//   - Whole-panel tapered open/close glitch + fade animation (clean fade when bursts off)
//
// Controlled via env vars set by hydrix-qs-launcher / hydrix-qs-launcher-preview:
//   HYDRIX_QS_LAUNCHER_MODE      "drun" | "run" | "dmenu"
//   HYDRIX_QS_LAUNCHER_ITEMS     path to pre-built items file
//   HYDRIX_QS_LAUNCHER_OUT       path to write chosen line before quitting
//   HYDRIX_QS_LAUNCHER_PROMPT    optional header/prompt label
//   HYDRIX_QS_LAUNCHER_LINES     optional fixed visible rows (dmenu --lines)
//   HYDRIX_QS_LAUNCHER_WIDTH     optional width override (dmenu --width)
//   HYDRIX_QS_LAUNCHER_PASSWORD  "1" for masked input (dmenu --password)
//   HYDRIX_QS_LAUNCHER_NO_COUNT  "1" to skip updating drun usage counts
ShellRoot {
    id: shellRoot

    readonly property string mode: Quickshell.env("HYDRIX_QS_LAUNCHER_MODE") || "drun"
    readonly property string itemsPath: Quickshell.env("HYDRIX_QS_LAUNCHER_ITEMS") || ""
    readonly property string outPath: Quickshell.env("HYDRIX_QS_LAUNCHER_OUT") || ""
    readonly property string promptText: Quickshell.env("HYDRIX_QS_LAUNCHER_PROMPT") || ""
    readonly property int linesOverride: parseInt(Quickshell.env("HYDRIX_QS_LAUNCHER_LINES") || "0", 10) || 0
    readonly property int widthOverride: parseInt(Quickshell.env("HYDRIX_QS_LAUNCHER_WIDTH") || "0", 10) || 0
    readonly property bool passwordMode: (Quickshell.env("HYDRIX_QS_LAUNCHER_PASSWORD") || "") === "1"
    readonly property bool noCount: (Quickshell.env("HYDRIX_QS_LAUNCHER_NO_COUNT") || "") === "1"
    readonly property bool showTerminalApps: (Quickshell.env("HYDRIX_QS_LAUNCHER_TERMINAL_APPS") || "0") === "1"
    readonly property string excludeIds: {
        const v = Quickshell.env("HYDRIX_QS_LAUNCHER_EXCLUDE");
        return (v !== null && v !== undefined && v !== "") ? v : "gvim.desktop:kitty.desktop:kitty-open.desktop";
    }

    property var allEntries: []
    property string query: ""
    property int currentIndex: 0
    property bool closing: false
    property var pendingOut: null
    property string pendingId: ""

    Theme {
        id: themeObj
    }

    FontMetrics {
        id: fontMetrics
        font.family: themeObj.fontFamily
        font.pixelSize: themeObj.fontSizePx
    }

    readonly property int lineH: Math.max(themeObj.fontSizePx + 2, Math.ceil(fontMetrics.height))
    readonly property int inputH: lineH + 12
    readonly property int rowH: lineH + 12
    readonly property int rowSpacing: 4
    readonly property int hintH: Math.max(12, Math.ceil(fontMetrics.height) - 2)
    // PopupShell vertical chrome: 2*14 margins + header + 2*1px dividers + 4*10px spacings + hint + 2*borderWidth
    readonly property int shellChrome: 28 + lineH + 2 + 40 + hintH + 2 * themeObj.borderWidth
    readonly property int listChrome: shellChrome + inputH + 8

    readonly property int panelW: Math.max(180, widthOverride > 0 ? widthOverride : themeObj.launcherWidth)
    readonly property int panelH: {
        if (passwordMode) return shellChrome + inputH;
        if (linesOverride > 0) {
            return listChrome + linesOverride * rowH + Math.max(0, linesOverride - 1) * rowSpacing;
        }
        return Math.max(themeObj.launcherHeight, listChrome + rowH);
    }
    readonly property int visibleRows: {
        if (passwordMode) return 0;
        if (linesOverride > 0) return linesOverride;
        const avail = Math.max(rowH, panelH - listChrome);
        return Math.max(1, Math.floor((avail + rowSpacing) / (rowH + rowSpacing)));
    }

    readonly property string headerTitle: {
        if (promptText !== "") {
            const cleaned = promptText.replace(/[:>\s]+$/, "").trim();
            if (cleaned !== "") return cleaned.toUpperCase();
        }
        if (passwordMode) return "PASSWORD";
        if (mode === "drun") return "APPS";
        if (mode === "run") return "RUN";
        return "MENU";
    }

    readonly property string headerSubtitle: {
        if (passwordMode) return panelW >= 320 ? "masked input" : "";
        if (panelW < 300) return "";
        const n = filteredEntries.length;
        if (mode === "drun") return n + (n === 1 ? " app" : " apps");
        if (mode === "run") return n + (n === 1 ? " command" : " commands");
        return n + (n === 1 ? " item" : " items");
    }

    readonly property string inputPlaceholder: {
        if (passwordMode) return "enter passphrase...";
        if (mode === "drun") return "search applications...";
        if (mode === "run") return "type command...";
        return "filter...";
    }

    readonly property string footerHint: {
        if (passwordMode) return "enter confirm  esc cancel";
        if (panelW < 300) return "enter pick  esc close";
        if (mode === "drun") return "type filter  down/up nav  enter launch  esc close";
        if (mode === "run") return "type command  down/up nav  enter run  esc close";
        return "type filter  down/up nav  enter select  esc close";
    }

    // Pre-populated items file (sync load so frame 0 renders with items already present).
    FileView {
        id: itemsFile
        path: shellRoot.itemsPath
        preload: shellRoot.itemsPath !== ""
        blockLoading: shellRoot.itemsPath !== ""
        onLoaded: shellRoot.parseItemsFile(text())
    }

    // Fallback drun scanner when invoked directly or with --live on an older wrapper
    // that does not pre-populate HYDRIX_QS_LAUNCHER_ITEMS for drun.
    Process {
        id: drunScanProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: shellRoot.parseDrunLines(text)
        }
    }

    function parseDrunLines(raw) {
        if (!raw) { allEntries = []; return; }
        const parts = raw.split(/\r?\n/);
        const out = [];
        for (let i = 0; i < parts.length; i++) {
            const line = parts[i];
            if (!line) continue;
            const t1 = line.indexOf("\t");
            const t2 = t1 >= 0 ? line.indexOf("\t", t1 + 1) : -1;
            if (t1 < 0 || t2 < 0) continue;
            const id = line.slice(0, t1);
            const label = line.slice(t1 + 1, t2).replace(/[\t\n]/g, " ");
            const value = line.slice(t2 + 1);
            if (!label || !value) continue;
            out.push({ id: id, label: label, labelLower: label.toLowerCase(), value: value, ord: out.length });
        }
        allEntries = out;
    }

    function parsePlainLines(raw) {
        if (!raw) { allEntries = []; return; }
        const parts = raw.split(/\r?\n/);
        const out = [];
        for (let i = 0; i < parts.length; i++) {
            const line = parts[i];
            if (line === "") continue;
            const label = line.replace(/[\t\n]/g, " ");
            out.push({ id: "", label: label, labelLower: label.toLowerCase(), value: line, ord: out.length });
        }
        allEntries = out;
    }

    function parseItemsFile(raw) {
        if (mode === "drun") parseDrunLines(raw);
        else parsePlainLines(raw);
    }

    function runFallbackDrunScan() {
        const script = [
            'terminal="$1"; show_term="$2"; excl="$3"',
            'counts_file="${XDG_CACHE_HOME:-$HOME/.cache}/hydrix-launcher/drun"',
            '{',
            '  d0="${XDG_DATA_HOME:-$HOME/.local/share}"',
            '  [ -d "$d0/applications" ] && find -L "$d0/applications" -maxdepth 3 -type f -name "*.desktop" -printf "%H\\t%P\\n" 2>/dev/null || true',
            '  OLDIFS="$IFS"; IFS=:',
            '  for d in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do',
            '    [ -n "$d" ] && [ -d "$d/applications" ] && find -L "$d/applications" -maxdepth 3 -type f -name "*.desktop" -printf "%H\\t%P\\n" 2>/dev/null || true',
            '  done',
            '  IFS="$OLDIFS"',
            '} | awk -F"\\t" -v term="$terminal" -v cf="$counts_file" -v show_term="$show_term" -v excl="$excl" \'',
            'BEGIN {',
            '  n_ex = split(excl, ex_arr, ":")',
            '  for (i = 1; i <= n_ex; i++) if (ex_arr[i] != "") excluded[ex_arr[i]] = 1',
            '  while ((getline l < cf) > 0) {',
            '    sub(/^[ \\t]+/, "", l); sub(/[ \\t\\r]+$/, "", l)',
            '    sp = index(l, " ")',
            '    if (sp > 0) counts[substr(l, sp + 1)] = substr(l, 1, sp - 1) + 0',
            '  }',
            '  close(cf)',
            '}',
            'function clean_exec(s,    out, i, n, ch, nx) {',
            '  out = ""; n = length(s)',
            '  for (i = 1; i <= n; i++) {',
            '    ch = substr(s, i, 1)',
            '    if (ch == "%" && i < n) {',
            '      nx = substr(s, i + 1, 1)',
            '      if (index("fFuUdDnNickvm", nx) > 0) { i++; continue }',
            '      if (nx == "%") { out = out "%"; i++; continue }',
            '      out = out "%" nx; i++; continue',
            '    }',
            '    out = out ch',
            '  }',
            '  sub(/^[ \\t]+/, "", out); sub(/[ \\t]+$/, "", out)',
            '  return out',
            '}',
            '{',
            '  base = $1; rel = $2',
            '  id = rel; gsub(/\\//, "-", id)',
            '  if (id in seen) next',
            '  seen[id] = 1',
            '  if (id in excluded) next',
            '  path = base "/" rel',
            '  in_e = 0; type = ""; nodisp = 0; hidden = 0; isterm = 0; name = ""; ex = ""',
            '  while ((getline l < path) > 0) {',
            '    sub(/\\r$/, "", l); sub(/^[ \\t]+/, "", l); sub(/[ \\t]+$/, "", l)',
            '    if (l == "" || substr(l, 1, 1) == "#") continue',
            '    if (substr(l, 1, 1) == "[") { in_e = (l == "[Desktop Entry]"); continue }',
            '    if (!in_e) continue',
            '    eq = index(l, "=")',
            '    if (eq <= 1) continue',
            '    k = substr(l, 1, eq - 1); v = substr(l, eq + 1)',
            '    sub(/[ \\t]+$/, "", k); sub(/^[ \\t]+/, "", v)',
            '    if (k == "Type") type = v',
            '    else if (k == "NoDisplay") nodisp = (v == "true")',
            '    else if (k == "Hidden") hidden = (v == "true")',
            '    else if (k == "Terminal") isterm = (v == "true")',
            '    else if (k == "Name") name = v',
            '    else if (k == "Exec") ex = v',
            '  }',
            '  close(path)',
            '  if (type != "Application" || nodisp || hidden || name == "" || ex == "") next',
            '  if (isterm && show_term != "1") next',
            '  ex = clean_exec(ex)',
            '  if (ex == "") next',
            '  if (isterm) ex = term " -e " ex',
            '  gsub(/[\\t\\r\\n]+/, " ", name)',
            '  c = (id in counts) ? counts[id] : 0',
            '  printf "%010d\\t%s\\t%s\\t%s\\t%s\\n", 9999999999 - c, tolower(name), id, name, ex',
            '}',
            '\' | LC_ALL=C sort | cut -f3-'
        ].join("\n");
        drunScanProc.command = ["sh", "-c", script, "--", themeObj.launcherTerminal, showTerminalApps ? "1" : "0", excludeIds];
        drunScanProc.running = true;
    }

    // Exact scorer from Hydrix hydrix-ui/launcher/src/menu.rs
    function isWordStart(s, idx) {
        if (idx <= 0) return true;
        const c = s.charCodeAt(idx - 1);
        const isAlnum = (c >= 48 && c <= 57) || (c >= 97 && c <= 122);
        return !isAlnum;
    }

    function scoreMatch(labelLower, qLower) {
        const pos = labelLower.indexOf(qLower);
        if (pos >= 0) {
            return 10000 - pos * 10 + (isWordStart(labelLower, pos) ? 1000 : 0) - labelLower.length;
        }
        let score = 0;
        let prev = -1;
        let from = 0;
        for (let qi = 0; qi < qLower.length; qi++) {
            const i = labelLower.indexOf(qLower.charAt(qi), from);
            if (i < 0) return null;
            score += 10;
            if (isWordStart(labelLower, i)) score += 20;
            if (prev >= 0) {
                if (i === prev + 1) score += 15;
                else score -= (i - prev - 1);
            }
            prev = i;
            from = i + 1;
        }
        return score - labelLower.length;
    }

    readonly property var filteredEntries: {
        if (passwordMode) return [];
        const q = query.trim().toLowerCase();
        if (q === "") return allEntries;
        const hits = [];
        for (let i = 0; i < allEntries.length; i++) {
            const e = allEntries[i];
            const s = scoreMatch(e.labelLower, q);
            if (s !== null) hits.push({ entry: e, score: s });
        }
        hits.sort((a, b) => (b.score !== a.score) ? (b.score - a.score) : (a.entry.ord - b.entry.ord));
        const out = [];
        for (let i = 0; i < hits.length; i++) out.push(hits[i].entry);
        return out;
    }

    onFilteredEntriesChanged: {
        currentIndex = 0;
        if (listView) listView.positionViewAtBeginning();
    }

    function moveSel(delta) {
        const len = filteredEntries.length;
        if (len === 0) return;
        const next = Math.max(0, Math.min(len - 1, currentIndex + delta));
        currentIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    function deleteWord() {
        const t = inputField.text.replace(/\s+$/, "");
        let lastWs = -1;
        for (let i = t.length - 1; i >= 0; i--) {
            if (/\s/.test(t.charAt(i))) { lastWs = i; break; }
        }
        inputField.text = lastWs >= 0 ? t.slice(0, lastWs + 1) : "";
    }

    Process {
        id: finishProc
        running: false
        onExited: Qt.quit()
    }

    function beginClose(val, itemId) {
        if (closing || popup.closing) return;
        closing = true;
        pendingOut = val;
        pendingId = itemId || "";
        popup.requestClose();
    }

    function finalizeClose() {
        const val = pendingOut;
        const id = pendingId;
        if (val === null || val === undefined) {
            Qt.quit();
            return;
        }
        const shouldCount = (mode === "drun" && id !== "" && !noCount);
        if (!outPath && !shouldCount) {
            console.log(val);
            Qt.quit();
            return;
        }
        if (finishProc.running) return;
        const script = [
            'val="$1"; out="$2"; id="$3"; do_count="$4"',
            'if [ -n "$out" ]; then printf "%s\\n" "$val" > "$out"; else printf "%s\\n" "$val"; fi',
            'if [ "$do_count" = "1" ] && [ -n "$id" ]; then',
            '  cache="${XDG_CACHE_HOME:-$HOME/.cache}/hydrix-launcher/drun"',
            '  mkdir -p "$(dirname "$cache")"',
            '  tmp=$(mktemp "$cache.XXXXXX")',
            '  if [ -f "$cache" ]; then',
            '    awk -v id="$id" \'',
            '      { sub(/^[ \\t]+/, ""); sp = index($0, " "); if (sp > 0) { c = substr($0, 1, sp - 1) + 0; k = substr($0, sp + 1); if (k == id) { c++; found = 1 } print c " " k } }',
            '      END { if (!found) print "1 " id }',
            '    \' "$cache" > "$tmp"',
            '  else',
            '    printf "1 %s\\n" "$id" > "$tmp"',
            '  fi',
            '  mv -f "$tmp" "$cache"',
            'fi'
        ].join("\n");
        finishProc.command = ["sh", "-c", script, "--", val, outPath, id, shouldCount ? "1" : "0"];
        finishProc.running = true;
    }

    function acceptCurrent() {
        if (passwordMode) {
            beginClose(query !== "" ? query : null, "");
            return;
        }
        if (filteredEntries.length > 0 && currentIndex >= 0 && currentIndex < filteredEntries.length) {
            const entry = filteredEntries[currentIndex];
            beginClose(entry.value, entry.id);
            return;
        }
        const typed = query.trim();
        if (mode !== "drun" && typed !== "") {
            beginClose(typed, "");
        } else {
            beginClose(null, "");
        }
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        themeObj.panelOpacity = themeObj.launcherOpacity;
        if (itemsPath !== "") {
            const t = itemsFile.text();
            if (t) parseItemsFile(t);
        } else if (mode === "drun") {
            runFallbackDrunScan();
        }
        Qt.callLater(() => inputField.forceActiveFocus());
    }

    PopupShell {
        id: popup
        theme: themeObj
        ipcTarget: "launcher"
        layerNamespace: "quickshell-launcher"
        title: shellRoot.headerTitle
        subtitle: shellRoot.headerSubtitle
        panelW: shellRoot.panelW
        panelH: shellRoot.panelH
        hintText: shellRoot.footerHint
        onReady: inputField.forceActiveFocus()
        onClosingStarted: shellRoot.closing = true
        onClosed: shellRoot.finalizeClose()

        bodyContent: ColumnLayout {
            anchors.fill: parent
            spacing: 8

            // Bordered tinted search / password bar matching vault, files, help & todo.
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: shellRoot.inputH
                radius: themeObj.panelRadius
                color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                border.width: 1
                border.color: themeObj.color4

                Item {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    height: shellRoot.lineH

                    Text {
                        visible: inputField.text === "" && shellRoot.inputPlaceholder !== ""
                        anchors.fill: parent
                        verticalAlignment: Text.AlignVCenter
                        text: shellRoot.inputPlaceholder
                        font.family: themeObj.fontFamily
                        font.pixelSize: themeObj.fontSizePx
                        color: themeObj.foreground
                        opacity: 0.45
                        elide: Text.ElideRight
                    }

                    TextInput {
                        id: inputField
                        anchors.fill: parent
                        verticalAlignment: TextInput.AlignVCenter
                        focus: true
                        readOnly: shellRoot.closing
                        font.family: themeObj.fontFamily
                        font.pixelSize: themeObj.fontSizePx
                        color: themeObj.foreground
                        selectionColor: themeObj.color4
                        selectedTextColor: themeObj.color0
                        echoMode: shellRoot.passwordMode ? TextInput.Password : TextInput.Normal
                        passwordCharacter: "*"
                        clip: true
                        onTextChanged: shellRoot.query = text

                        cursorDelegate: Rectangle {
                            width: 1
                            color: themeObj.foreground
                            visible: inputField.activeFocus && !shellRoot.closing
                        }

                        Component.onCompleted: forceActiveFocus()

                        Keys.onPressed: event => {
                            if (shellRoot.closing) {
                                event.accepted = true;
                                return;
                            }
                            const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                            if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_G || event.key === Qt.Key_BracketLeft))) {
                                shellRoot.beginClose(null, "");
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                shellRoot.acceptCurrent();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                shellRoot.moveSel(1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                shellRoot.moveSel(-1);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_PageDown) {
                                shellRoot.moveSel(Math.max(1, shellRoot.visibleRows));
                                event.accepted = true;
                            } else if (event.key === Qt.Key_PageUp) {
                                shellRoot.moveSel(-Math.max(1, shellRoot.visibleRows));
                                event.accepted = true;
                            } else if (ctrl && event.key === Qt.Key_Home) {
                                shellRoot.moveSel(-999999);
                                event.accepted = true;
                            } else if (ctrl && event.key === Qt.Key_End) {
                                shellRoot.moveSel(999999);
                                event.accepted = true;
                            } else if (ctrl && event.key === Qt.Key_U) {
                                inputField.text = "";
                                event.accepted = true;
                            } else if (ctrl && (event.key === Qt.Key_W || event.key === Qt.Key_Backspace)) {
                                shellRoot.deleteWord();
                                event.accepted = true;
                            }
                        }
                    }
                }
            }

            // Selectable entry list matching vault, todo, help, power & bluetooth.
            Item {
                visible: !shellRoot.passwordMode
                Layout.fillWidth: true
                Layout.fillHeight: true

                ListView {
                    id: listView
                    anchors.fill: parent
                    visible: shellRoot.filteredEntries.length > 0
                    clip: true
                    spacing: shellRoot.rowSpacing
                    model: shellRoot.filteredEntries
                    currentIndex: shellRoot.currentIndex
                    highlightMoveDuration: 0
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: rowRect
                        required property var modelData
                        required property int index

                        readonly property bool isSel: index === shellRoot.currentIndex
                        width: listView.width
                        height: shellRoot.rowH
                        radius: themeObj.panelRadius
                        color: isSel
                            ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.16)
                            : (rowMouse.containsMouse
                                ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1)
                                : "transparent")
                        border.width: isSel ? 1 : 0
                        border.color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.5)

                        Rectangle {
                            visible: rowRect.isSel
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: 3
                            radius: 1
                            color: themeObj.color4
                        }

                        Text {
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            text: rowRect.modelData.label
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            font.bold: rowRect.isSel
                            color: themeObj.foreground
                            elide: Text.ElideRight
                        }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: {
                                if (!shellRoot.closing) shellRoot.currentIndex = rowRect.index;
                            }
                            onClicked: {
                                if (!shellRoot.closing) shellRoot.beginClose(rowRect.modelData.value, rowRect.modelData.id);
                            }
                        }
                    }
                }

                Text {
                    visible: shellRoot.filteredEntries.length === 0
                    anchors.centerIn: parent
                    width: parent.width - 24
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: {
                        const typed = shellRoot.query.trim();
                        if (typed !== "") {
                            return shellRoot.mode !== "drun"
                                ? ("Press Enter to use \"" + typed + "\"")
                                : "No matching applications";
                        }
                        return "No items";
                    }
                    font.family: themeObj.fontFamily
                    font.pixelSize: themeObj.fontSizePx
                    color: themeObj.color8
                }
            }
        }
    }
}
