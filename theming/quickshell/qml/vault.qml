import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

// Floating keyboard-driven Vault Credential Picker (replaces vault-pick on Mod+P).
// Writes ONLY <path>\n<field>\n to HYDRIX_QS_VAULT_OUT (never secrets), so the
// wrapper can refocus the prior window before calling `vault copy` (preserving
// hypr-clip-guard's VM clipboard group isolation).
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property string outPath: Quickshell.env("HYDRIX_QS_VAULT_OUT") || ""
    readonly property string vaultCmd: Quickshell.env("HYDRIX_QS_VAULT_CMD") || "vault"

    // "loading" | "locked" | "unlocked" | "error"
    property string state: "loading"
    property string statusMsg: "checking vault..."
    property var allRows: []
    property string query: ""
    property int selectedIndex: 0
    property bool busy: false
    property var pendingPick: null

    readonly property var filteredRows: {
        const q = query.trim().toLowerCase();
        if (q === "") return allRows;
        const terms = q.split(/\s+/);
        const out = [];
        for (let i = 0; i < allRows.length; i++) {
            const r = allRows[i];
            const hay = (r.path + " " + r.user + " " + r.url).toLowerCase();
            let ok = true;
            for (let t = 0; t < terms.length; t++) {
                if (hay.indexOf(terms[t]) < 0) { ok = false; break; }
            }
            if (ok) out.push(r);
        }
        return out;
    }

    onFilteredRowsChanged: {
        selectedIndex = 0;
        if (listView) listView.positionViewAtBeginning();
    }

    Process {
        id: statusProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const t = text.trim();
                if (t.indexOf("UNLOCKED") >= 0) {
                    shellRoot.loadRows();
                } else if (t.indexOf("LOCKED") >= 0 || t.indexOf("UNINITIALIZED") >= 0) {
                    shellRoot.state = "locked";
                    shellRoot.statusMsg = "locked";
                    Qt.callLater(() => pwInput.forceActiveFocus());
                } else {
                    shellRoot.state = "error";
                    shellRoot.statusMsg = t || "vault unreachable (press s to start vault VM)";
                }
            }
        }
        stderr: StdioCollector {
            onStreamFinished: {
                const e = text.trim();
                if (e && shellRoot.state === "loading") {
                    shellRoot.state = "error";
                    shellRoot.statusMsg = e;
                }
            }
        }
    }

    Process {
        id: rowsProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split(/\r?\n/);
                const out = [];
                for (let i = 0; i < lines.length; i++) {
                    if (!lines[i]) continue;
                    const parts = lines[i].split("\t");
                    const p = parts[0] || "";
                    if (!p) continue;
                    out.push({ path: p, user: parts[1] || "", url: parts[2] || "" });
                }
                shellRoot.allRows = out;
                shellRoot.state = "unlocked";
                shellRoot.statusMsg = out.length + " entries";
                Qt.callLater(() => searchInput.forceActiveFocus());
            }
        }
    }

    Process {
        id: unlockProc
        running: false
        onExited: stdinEnabled = false
        stdout: StdioCollector {
            onStreamFinished: {
                shellRoot.busy = false;
                if (text.indexOf("OK") >= 0) {
                    pwInput.text = "";
                    shellRoot.loadRows();
                } else {
                    pwInput.text = "";
                    shellRoot.statusMsg = text.trim() || "unlock failed";
                    Qt.callLater(() => pwInput.forceActiveFocus());
                }
            }
        }
    }

    Process {
        id: writeProc
        running: false
        onExited: Qt.quit()
    }

    function checkStatus() {
        state = "loading";
        statusMsg = "checking vault...";
        statusProc.command = [vaultCmd, "status"];
        statusProc.running = true;
    }

    function loadRows() {
        rowsProc.command = [vaultCmd, "_rows"];
        rowsProc.running = true;
    }

    function submitUnlock() {
        const pw = pwInput.text;
        if (!pw || busy) return;
        busy = true;
        statusMsg = "unlocking...";
        // Pass password over stdin (via temp pipe in python/printf? Wait: use stdinEnabled on Process).
        unlockProc.command = ["sh", "-c", 'if "$1" unlock >/dev/null 2>&1; then echo OK; else echo "wrong password"; fi', "--", vaultCmd];
        unlockProc.stdinEnabled = true;
        unlockProc.running = true;
        unlockProc.write(pw + "\n");
        pwInput.text = "";
    }

    function pickCurrent(field) {
        if (filteredRows.length === 0 || selectedIndex < 0 || selectedIndex >= filteredRows.length) return;
        pendingPick = { path: filteredRows[selectedIndex].path, field: field };
        popup.requestClose();
    }

    function moveSel(delta) {
        if (filteredRows.length === 0) return;
        const next = Math.max(0, Math.min(filteredRows.length - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    function finalizeClose() {
        if (!pendingPick) {
            Qt.quit();
            return;
        }
        if (outPath !== "") {
            writeProc.command = ["sh", "-c", 'printf "%s\\n%s\\n" "$1" "$2" > "$3"', "--", pendingPick.path, pendingPick.field, outPath];
            writeProc.running = true;
        } else {
            Quickshell.execDetached([vaultCmd, "copy", pendingPick.path, pendingPick.field]);
            Qt.quit();
        }
    }

    Component.onCompleted: {
        if (!themeObj.configLoaded) themeObj.glitchDeclaredEnable = true;
        checkStatus();
    }

    PopupShell {
        id: popup
        theme: themeObj
        title: "VAULT"
        subtitle: shellRoot.statusMsg
        ipcTarget: "vault"
        panelW: 660
        panelH: 480
        hintText: shellRoot.state === "locked"
            ? "enter unlock  esc close"
            : (shellRoot.state === "unlocked"
                ? "type filter  down/up nav  enter password  ctrl-u user  ctrl-o url  ctrl-g gen  ctrl-l lock  esc close"
                : "s start vault vm  r retry  esc close")
        onClosed: shellRoot.finalizeClose()

        bodyContent: Item {
            anchors.fill: parent

            // ── Locked state: masked master password prompt ─────────────────
            ColumnLayout {
                visible: shellRoot.state === "locked"
                anchors.centerIn: parent
                width: Math.min(parent.width - 40, 420)
                spacing: 10

                Text {
                    text: "MASTER PASSWORD"
                    font.family: themeObj.fontFamily
                    font.pixelSize: themeObj.fontSizePx
                    font.bold: true
                    color: themeObj.color4
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: pwInput.implicitHeight + 16
                    radius: themeObj.panelRadius
                    color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.1)
                    border.width: 1
                    border.color: themeObj.color4

                    TextInput {
                        id: pwInput
                        anchors.fill: parent
                        anchors.margins: 8
                        verticalAlignment: TextInput.AlignVCenter
                        font.family: themeObj.fontFamily
                        font.pixelSize: themeObj.fontSizePx
                        color: themeObj.foreground
                        echoMode: TextInput.Password
                        passwordCharacter: "•"
                        readOnly: shellRoot.busy

                        cursorDelegate: Rectangle {
                            width: 1
                            color: themeObj.foreground
                            visible: pwInput.activeFocus
                        }

                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                popup.requestClose(); event.accepted = true;
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                shellRoot.submitUnlock(); event.accepted = true;
                            }
                        }
                    }
                }
            }

            // ── Error / Loading state ───────────────────────────────────────
            Item {
                visible: shellRoot.state === "loading" || shellRoot.state === "error"
                anchors.fill: parent
                focus: visible

                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q) {
                        popup.requestClose(); event.accepted = true;
                    } else if (event.key === Qt.Key_R) {
                        shellRoot.checkStatus(); event.accepted = true;
                    } else if (event.key === Qt.Key_S && shellRoot.state === "error") {
                        shellRoot.statusMsg = "starting vault VM...";
                        Quickshell.execDetached(["shard", "-s", "vault"]);
                        event.accepted = true;
                    }
                }

                Text {
                    anchors.centerIn: parent
                    width: parent.width - 40
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: shellRoot.statusMsg
                    font.family: themeObj.fontFamily
                    font.pixelSize: themeObj.fontSizePx
                    color: shellRoot.state === "error" ? themeObj.color1 : themeObj.color8
                }
            }

            // ── Unlocked state: search + credential list ────────────────────
            ColumnLayout {
                visible: shellRoot.state === "unlocked"
                anchors.fill: parent
                spacing: 8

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

                        Text {
                            text: ">"
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            font.bold: true
                            color: themeObj.color4
                        }

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: searchInput.implicitHeight

                            Text {
                                visible: searchInput.text === ""
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: "search vault entries..."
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
                                    if (popup.closing) return;
                                    const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                    if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                                        popup.requestClose(); event.accepted = true;
                                    } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab || (ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_N))) {
                                        shellRoot.moveSel(1); event.accepted = true;
                                    } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab || (ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_P))) {
                                        shellRoot.moveSel(-1); event.accepted = true;
                                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                        shellRoot.pickCurrent("password"); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_U) {
                                        shellRoot.pickCurrent("username"); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_O) {
                                        shellRoot.pickCurrent("url"); event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_G) {
                                        Quickshell.execDetached(["sh", "-c", '"$1" gen | wl-copy --sensitive && notify-send -a vault -t 2000 "Generated password copied"', "--", shellRoot.vaultCmd]);
                                        popup.requestClose();
                                        event.accepted = true;
                                    } else if (ctrl && event.key === Qt.Key_L) {
                                        Quickshell.execDetached([shellRoot.vaultCmd, "lock"]);
                                        popup.requestClose();
                                        event.accepted = true;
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
                    model: shellRoot.filteredRows
                    currentIndex: shellRoot.selectedIndex
                    spacing: 4
                    clip: true
                    highlightMoveDuration: 0
                    boundsBehavior: Flickable.StopAtBounds

                    delegate: Rectangle {
                        id: vRow
                        required property var modelData
                        required property int index
                        readonly property bool isSel: index === shellRoot.selectedIndex

                        width: listView.width
                        height: vLay.implicitHeight + 12
                        radius: themeObj.panelRadius
                        color: isSel
                            ? Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.16)
                            : (vMouse.containsMouse ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1) : "transparent")
                        border.width: isSel ? 1 : 0
                        border.color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.5)

                        Rectangle {
                            visible: vRow.isSel
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: 3
                            radius: 1
                            color: themeObj.color4
                        }

                        MouseArea {
                            id: vMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onEntered: shellRoot.selectedIndex = vRow.index
                            onClicked: {
                                shellRoot.selectedIndex = vRow.index;
                                shellRoot.pickCurrent("password");
                            }
                        }

                        RowLayout {
                            id: vLay
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 10

                            Text {
                                text: vRow.modelData.path
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                font.bold: vRow.isSel
                                color: themeObj.foreground
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }

                            Text {
                                visible: vRow.modelData.user !== ""
                                text: vRow.modelData.user
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                color: themeObj.color3
                                elide: Text.ElideRight
                                Layout.maximumWidth: 180
                            }

                            Text {
                                visible: vRow.modelData.url !== ""
                                text: vRow.modelData.url
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                color: themeObj.color8
                                elide: Text.ElideRight
                                Layout.maximumWidth: 180
                            }
                        }
                    }
                }
            }
        }
    }
}
