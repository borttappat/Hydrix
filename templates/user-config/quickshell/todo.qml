import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

// Floating keyboard-driven QuickShell todo popup.
// Shares Theme.qml, PanelGlitch.qml (launcher open/close animations), and the
// floating card/panel aesthetic of NotifyPanel.
//
// Env vars (optional, set by hydrix-qs-todo):
//   HYDRIX_QS_TODO_FILE  path to todo.txt (default ~/hydrix-config/todo.txt)
//   HYDRIX_QS_TODO_CMD   path to todo CLI (default "todo")
ShellRoot {
    id: shellRoot

    Theme {
        id: themeObj
    }

    readonly property string todoPath: Quickshell.env("HYDRIX_QS_TODO_FILE") || (themeObj.homeDir + "/hydrix-config/todo.txt")
    readonly property string todoCmd: Quickshell.env("HYDRIX_QS_TODO_CMD") || "todo"

    property var items: []
    property int selectedIndex: 0
    // "" | "add" | "edit"
    property string inputMode: ""
    property int editItemId: 0
    property bool closing: false
    property var pendingAction: null

    readonly property int openCount: {
        let n = 0;
        for (let i = 0; i < items.length; i++) {
            if (!items[i].done) n++;
        }
        return n;
    }

    readonly property int doneCount: items.length - openCount

    readonly property var selectedItem: {
        if (items.length === 0 || selectedIndex < 0 || selectedIndex >= items.length) return null;
        return items[selectedIndex];
    }

    readonly property int panelW: 680
    readonly property int panelH: 580
    readonly property int padX: Math.max(48, Math.round(panelW * (0.12 + 0.025)) + 6)
    readonly property int padY: 24

    function parseTodoText(raw) {
        if (!raw) {
            items = [];
            selectedIndex = 0;
            return;
        }
        const lines = raw.split(/\r?\n/);
        const out = [];
        let cur = null;
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i];
            const m = /^\[([ x])\] (.*)$/.exec(line);
            if (m) {
                cur = {
                    i: out.length + 1,
                    done: m[1] === "x",
                    text: m[2],
                    noteLines: []
                };
                out.push(cur);
            } else if (cur !== null) {
                cur.noteLines.push(line);
            }
        }
        for (let j = 0; j < out.length; j++) {
            const nl = out[j].noteLines;
            while (nl.length > 0 && nl[nl.length - 1].trim() === "") nl.pop();
            while (nl.length > 0 && nl[0].trim() === "") nl.shift();
            // Strip common 4-space indent used in todo.txt so notes wrap cleanly.
            let minIndent = 999;
            for (let k = 0; k < nl.length; k++) {
                if (nl[k].trim() === "") continue;
                const sp = nl[k].match(/^ */)[0].length;
                if (sp < minIndent) minIndent = sp;
            }
            if (minIndent > 0 && minIndent < 999) {
                for (let k = 0; k < nl.length; k++) {
                    nl[k] = nl[k].length >= minIndent ? nl[k].slice(minIndent) : nl[k].trimStart();
                }
            }
            out[j].notes = nl.join("\n");
            delete out[j].noteLines;
        }
        items = out;
        if (out.length === 0) {
            selectedIndex = 0;
        } else if (selectedIndex >= out.length) {
            selectedIndex = out.length - 1;
        }
    }

    FileView {
        id: todoFileView
        path: shellRoot.todoPath
        preload: true
        blockLoading: true
        watchChanges: true
        onLoaded: shellRoot.parseTodoText(text())
        onFileChanged: reload()
    }

    Process {
        id: todoProc
        running: false
        onExited: {
            todoFileView.reload();
        }
    }

    function runTodo(args) {
        if (todoProc.running) return;
        todoProc.command = [todoCmd].concat(args);
        todoProc.running = true;
    }

    function moveSel(delta) {
        const len = items.length;
        if (len === 0) {
            selectedIndex = 0;
            return;
        }
        const next = Math.max(0, Math.min(len - 1, selectedIndex + delta));
        selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
        notesFlick.contentY = 0;
    }

    function toggleSelected() {
        const it = selectedItem;
        if (!it) return;
        runTodo(["toggle", String(it.i)]);
    }

    function deleteSelected() {
        const it = selectedItem;
        if (!it) return;
        runTodo(["rm", String(it.i)]);
    }

    function moveItem(delta) {
        const it = selectedItem;
        if (!it) return;
        const target = Math.max(1, Math.min(items.length, it.i + delta));
        if (target === it.i) return;
        selectedIndex = target - 1;
        runTodo(["mv", String(it.i), String(target)]);
        listView.positionViewAtIndex(selectedIndex, ListView.Contain);
    }

    function clearDone() {
        if (doneCount === 0) return;
        runTodo(["clear"]);
    }

    function startAdd() {
        inputMode = "add";
        editItemId = 0;
        inputField.text = "";
        inputField.forceActiveFocus();
    }

    function startEdit() {
        const it = selectedItem;
        if (!it) return;
        inputMode = "edit";
        editItemId = it.i;
        inputField.text = it.text;
        inputField.cursorPosition = inputField.text.length;
        inputField.forceActiveFocus();
    }

    function cancelInput() {
        inputMode = "";
        editItemId = 0;
        inputField.text = "";
        keyScope.forceActiveFocus();
    }

    function submitInput() {
        const txt = inputField.text.trim();
        if (txt === "") {
            cancelInput();
            return;
        }
        if (inputMode === "add") {
            runTodo(["add", txt]);
            selectedIndex = items.length;
        } else if (inputMode === "edit" && editItemId > 0) {
            runTodo(["edit", String(editItemId), txt]);
        }
        cancelInput();
    }

    function openInEditor() {
        if (closing) return;
        pendingAction = function() {
            Quickshell.execDetached([
                themeObj.launcherTerminal,
                "--class", "hypr-float",
                "--title", "todo",
                "-e", "sh", "-c", "exec \"${EDITOR:-vi}\" \"$1\"", "--", shellRoot.todoPath
            ]);
        };
        beginClose();
    }

    function beginClose() {
        if (closing) return;
        closing = true;
        win.WlrLayershell.keyboardFocus = WlrKeyboardFocus.None;
        panelGlitch.playClose();
    }

    function finishClose() {
        if (pendingAction) {
            try { pendingAction(); } catch (e) {}
        }
        Qt.quit();
    }

    Component.onCompleted: {
        // When launched directly via `quickshell -p .../todo.qml` without HYDRIX_QS_CONFIG,
        // enable glitch bursts according to ~/.config/hydrix/glitch.conf so live tests animate.
        if (!themeObj.configLoaded) {
            themeObj.glitchDeclaredEnable = true;
        }
        const raw = todoFileView.text();
        if (raw) parseTodoText(raw);
    }

    PanelWindow {
        id: win
        visible: true

        implicitWidth: shellRoot.panelW + 2 * shellRoot.padX
        implicitHeight: shellRoot.panelH + 2 * shellRoot.padY
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell-todo"
        WlrLayershell.keyboardFocus: shellRoot.closing ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
        color: "transparent"

        PanelGlitch {
            id: panelGlitch
            x: shellRoot.padX
            y: shellRoot.padY
            width: shellRoot.panelW
            height: shellRoot.panelH
            theme: themeObj
            unit: 52
            openFrames: themeObj.launcherOpenFrames
            closeFrames: themeObj.launcherCloseFrames
            strength: themeObj.launcherStrength
            autoOpen: true
            openDelayMs: 20
            onClosed: shellRoot.finishClose()

            Item {
                id: keyScope
                anchors.fill: parent
                focus: true

                Component.onCompleted: forceActiveFocus()

                readonly property color fillBg: Qt.rgba(themeObj.color0.r, themeObj.color0.g, themeObj.color0.b, themeObj.panelOpacity)

                Keys.onPressed: event => {
                    if (shellRoot.closing || shellRoot.inputMode !== "") return;
                    const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                    const shift = Boolean(event.modifiers & Qt.ShiftModifier);

                    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Q
                            || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                        shellRoot.beginClose();
                        event.accepted = true;
                    } else if ((event.key === Qt.Key_J && shift) || (event.key === Qt.Key_Down && shift)) {
                        shellRoot.moveItem(1);
                        event.accepted = true;
                    } else if ((event.key === Qt.Key_K && shift) || (event.key === Qt.Key_Up && shift)) {
                        shellRoot.moveItem(-1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down || event.key === Qt.Key_Tab
                            || (ctrl && event.key === Qt.Key_N)) {
                        shellRoot.moveSel(1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up || event.key === Qt.Key_Backtab
                            || (ctrl && event.key === Qt.Key_P)) {
                        shellRoot.moveSel(-1);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_PageDown) {
                        shellRoot.moveSel(6);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_PageUp) {
                        shellRoot.moveSel(-6);
                        event.accepted = true;
                    } else if ((event.key === Qt.Key_G && !shift) || event.key === Qt.Key_Home) {
                        shellRoot.moveSel(-999999);
                        event.accepted = true;
                    } else if ((event.key === Qt.Key_G && shift) || event.key === Qt.Key_End) {
                        shellRoot.moveSel(999999);
                        event.accepted = true;
                    } else if (ctrl && event.key === Qt.Key_D) {
                        notesFlick.contentY = Math.min(Math.max(0, notesFlick.contentHeight - notesFlick.height), notesFlick.contentY + 80);
                        event.accepted = true;
                    } else if (ctrl && event.key === Qt.Key_U) {
                        notesFlick.contentY = Math.max(0, notesFlick.contentY - 80);
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                        shellRoot.toggleSelected();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_A || event.key === Qt.Key_I || event.key === Qt.Key_Slash) {
                        shellRoot.startAdd();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_R) {
                        shellRoot.startEdit();
                        event.accepted = true;
                    } else if ((event.key === Qt.Key_X && shift) || (event.key === Qt.Key_C && shift)) {
                        shellRoot.clearDone();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_X || event.key === Qt.Key_D
                            || event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
                        shellRoot.deleteSelected();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_E) {
                        shellRoot.openInEditor();
                        event.accepted = true;
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: themeObj.panelRadius
                    color: keyScope.fillBg
                    border.width: themeObj.borderWidth
                    border.color: themeObj.color4
                    visible: !themeObj.shadowEnabled
                }

                Loader {
                    active: themeObj.shadowEnabled
                    anchors.fill: parent
                    sourceComponent: Item {
                        anchors.fill: parent
                        Rectangle {
                            id: tSrc
                            anchors.fill: parent
                            radius: themeObj.panelRadius
                            color: keyScope.fillBg
                            border.width: themeObj.borderWidth
                            border.color: themeObj.color4
                            layer.enabled: true
                            visible: false
                        }
                        MultiEffect {
                            anchors.fill: tSrc
                            source: tSrc
                            shadowEnabled: true
                            shadowColor: Qt.rgba(0, 0, 0, 0.85)
                            shadowBlur: 0.35
                            shadowHorizontalOffset: 0
                            shadowVerticalOffset: 1
                        }
                    }
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 14
                    spacing: 10

                    // Header: TODO + counts + Add / Clear / Editor buttons
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Text {
                            text: "TODO"
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            font.bold: true
                            font.letterSpacing: 0.8
                            color: themeObj.color4
                        }

                        Text {
                            text: shellRoot.openCount + " open" + (shellRoot.doneCount > 0 ? (" · " + shellRoot.doneCount + " done") : "")
                            font.family: themeObj.fontFamily
                            font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                            color: themeObj.color8
                            Layout.fillWidth: true
                        }

                        Rectangle {
                            radius: themeObj.panelRadius
                            color: addMouse.containsMouse
                                ? themeObj.color4
                                : Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.18)
                            implicitWidth: addLbl.implicitWidth + 12
                            implicitHeight: addLbl.implicitHeight + 6

                            Text {
                                id: addLbl
                                anchors.centerIn: parent
                                text: "+ Add (a)"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                color: addMouse.containsMouse ? themeObj.color0 : themeObj.color4
                            }

                            MouseArea {
                                id: addMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: shellRoot.startAdd()
                            }
                        }

                        Rectangle {
                            visible: shellRoot.doneCount > 0
                            radius: themeObj.panelRadius
                            color: clearMouse.containsMouse
                                ? themeObj.color4
                                : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                            implicitWidth: clearLbl.implicitWidth + 12
                            implicitHeight: clearLbl.implicitHeight + 6

                            Text {
                                id: clearLbl
                                anchors.centerIn: parent
                                text: "Clear done (X)"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                color: clearMouse.containsMouse ? themeObj.color0 : themeObj.foreground
                            }

                            MouseArea {
                                id: clearMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: shellRoot.clearDone()
                            }
                        }

                        Rectangle {
                            radius: themeObj.panelRadius
                            color: edMouse.containsMouse
                                ? themeObj.color4
                                : Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                            implicitWidth: edLbl.implicitWidth + 12
                            implicitHeight: edLbl.implicitHeight + 6

                            Text {
                                id: edLbl
                                anchors.centerIn: parent
                                text: "Editor (e)"
                                font.family: themeObj.fontFamily
                                font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                color: edMouse.containsMouse ? themeObj.color0 : themeObj.foreground
                            }

                            MouseArea {
                                id: edMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: shellRoot.openInEditor()
                            }
                        }
                    }

                    // Inline add / rename input bar
                    Rectangle {
                        visible: shellRoot.inputMode !== ""
                        Layout.fillWidth: true
                        implicitHeight: inputField.implicitHeight + 14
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
                                text: shellRoot.inputMode === "edit" ? ("rename #" + shellRoot.editItemId + ">") : "new>"
                                font.family: themeObj.fontFamily
                                font.pixelSize: themeObj.fontSizePx
                                font.bold: true
                                color: themeObj.color4
                            }

                            Item {
                                Layout.fillWidth: true
                                implicitHeight: inputField.implicitHeight

                                Text {
                                    visible: inputField.text === ""
                                    anchors.fill: parent
                                    verticalAlignment: Text.AlignVCenter
                                    text: shellRoot.inputMode === "edit" ? "enter updated title..." : "type new todo..."
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx
                                    color: themeObj.foreground
                                    opacity: 0.45
                                }

                                TextInput {
                                    id: inputField
                                    anchors.fill: parent
                                    verticalAlignment: TextInput.AlignVCenter
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: themeObj.fontSizePx
                                    color: themeObj.foreground
                                    selectionColor: themeObj.color4
                                    selectedTextColor: themeObj.color0
                                    clip: true

                                    cursorDelegate: Rectangle {
                                        width: 1
                                        color: themeObj.foreground
                                        visible: inputField.activeFocus
                                    }

                                    Keys.onPressed: event => {
                                        const ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                                        if (event.key === Qt.Key_Escape || (ctrl && (event.key === Qt.Key_C || event.key === Qt.Key_BracketLeft))) {
                                            shellRoot.cancelInput();
                                            event.accepted = true;
                                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                            shellRoot.submitInput();
                                            event.accepted = true;
                                        } else if (ctrl && event.key === Qt.Key_U) {
                                            inputField.text = "";
                                            event.accepted = true;
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 1
                        color: Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.25)
                    }

                    // Selectable todo list
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        Text {
                            visible: shellRoot.items.length === 0
                            anchors.centerIn: parent
                            text: "No items (press a to add)"
                            font.family: themeObj.fontFamily
                            font.pixelSize: themeObj.fontSizePx
                            color: themeObj.color8
                        }

                        ListView {
                            id: listView
                            anchors.fill: parent
                            visible: shellRoot.items.length > 0
                            model: shellRoot.items
                            currentIndex: shellRoot.selectedIndex
                            spacing: 4
                            clip: true
                            highlightMoveDuration: 0
                            boundsBehavior: Flickable.StopAtBounds

                            delegate: Rectangle {
                                id: todoCard
                                required property var modelData
                                required property int index

                                readonly property bool isSel: index === shellRoot.selectedIndex
                                readonly property color accentCol: modelData.done ? themeObj.color2 : themeObj.color4

                                width: listView.width
                                height: rowLayout.implicitHeight + 12
                                radius: themeObj.panelRadius
                                color: isSel
                                    ? Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.14)
                                    : (cardMouse.containsMouse
                                        ? Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.1)
                                        : "transparent")
                                border.width: isSel ? 1 : 0
                                border.color: Qt.rgba(accentCol.r, accentCol.g, accentCol.b, 0.45)

                                Rectangle {
                                    visible: todoCard.isSel
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    width: 3
                                    radius: 1
                                    color: todoCard.accentCol
                                }

                                MouseArea {
                                    id: cardMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: {
                                        if (shellRoot.inputMode === "") shellRoot.selectedIndex = todoCard.index;
                                    }
                                    onClicked: {
                                        shellRoot.selectedIndex = todoCard.index;
                                        shellRoot.toggleSelected();
                                    }
                                }

                                RowLayout {
                                    id: rowLayout
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    Text {
                                        text: String(todoCard.modelData.i)
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: Math.max(10, themeObj.fontSizePx - 2)
                                        color: themeObj.color8
                                        Layout.preferredWidth: 20
                                        horizontalAlignment: Text.AlignRight
                                    }

                                    Text {
                                        text: todoCard.modelData.done ? "[x]" : "[ ]"
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: themeObj.fontSizePx
                                        font.bold: !todoCard.modelData.done
                                        color: todoCard.modelData.done ? themeObj.color2 : themeObj.color4
                                    }

                                    Text {
                                        text: todoCard.modelData.text
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: themeObj.fontSizePx
                                        font.strikeout: todoCard.modelData.done
                                        color: todoCard.modelData.done ? themeObj.color8 : themeObj.foreground
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        visible: Boolean(todoCard.modelData.notes && todoCard.modelData.notes !== "")
                                        radius: themeObj.panelRadius
                                        color: Qt.rgba(themeObj.color3.r, themeObj.color3.g, themeObj.color3.b, 0.16)
                                        implicitWidth: noteTag.implicitWidth + 8
                                        implicitHeight: noteTag.implicitHeight + 2

                                        Text {
                                            id: noteTag
                                            anchors.centerIn: parent
                                            text: "notes"
                                            font.family: themeObj.fontFamily
                                            font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                            color: themeObj.color3
                                        }
                                    }

                                    Text {
                                        text: "×"
                                        font.family: themeObj.fontFamily
                                        font.pixelSize: themeObj.fontSizePx + 1
                                        font.bold: true
                                        color: delMouse.containsMouse ? themeObj.color1 : themeObj.color8
                                        opacity: (todoCard.isSel || cardMouse.containsMouse) ? 1.0 : 0.35

                                        MouseArea {
                                            id: delMouse
                                            anchors.fill: parent
                                            anchors.margins: -4
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                shellRoot.selectedIndex = todoCard.index;
                                                shellRoot.deleteSelected();
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Notes preview pane for the selected item
                    Rectangle {
                        visible: Boolean(shellRoot.selectedItem && shellRoot.selectedItem.notes !== "")
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.min(185, Math.max(76, notesText.implicitHeight + 38))
                        radius: themeObj.panelRadius
                        color: Qt.rgba(themeObj.color0.r, themeObj.color0.g, themeObj.color0.b, 0.65)
                        border.width: 1
                        border.color: Qt.rgba(themeObj.color4.r, themeObj.color4.g, themeObj.color4.b, 0.35)

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 10
                            spacing: 4

                            RowLayout {
                                Layout.fillWidth: true

                                Text {
                                    text: "NOTES"
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                    font.bold: true
                                    font.letterSpacing: 0.8
                                    color: themeObj.color3
                                    Layout.fillWidth: true
                                }

                                Text {
                                    visible: notesFlick.contentHeight > notesFlick.height + 2
                                    text: "ctrl-u/d scroll"
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                                    color: themeObj.color8
                                }
                            }

                            Flickable {
                                id: notesFlick
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                contentWidth: width
                                contentHeight: notesText.implicitHeight
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds

                                Text {
                                    id: notesText
                                    width: notesFlick.width
                                    text: shellRoot.selectedItem ? (shellRoot.selectedItem.notes || "") : ""
                                    font.family: themeObj.fontFamily
                                    font.pixelSize: Math.max(10, themeObj.fontSizePx - 1)
                                    color: themeObj.foreground
                                    opacity: 0.9
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 1
                        color: Qt.rgba(themeObj.color8.r, themeObj.color8.g, themeObj.color8.b, 0.2)
                    }

                    Text {
                        Layout.fillWidth: true
                        text: shellRoot.inputMode !== ""
                            ? "enter save  ctrl-u clear  esc cancel"
                            : "j/k nav  enter tick  a add  r rename  x del  J/K move  X clear  e editor  esc close"
                        font.family: themeObj.fontFamily
                        font.pixelSize: Math.max(9, themeObj.fontSizePx - 3)
                        color: themeObj.color8
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }
}
