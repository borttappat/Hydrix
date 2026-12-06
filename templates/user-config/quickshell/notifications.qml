import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import Quickshell.Services.Notifications
import qs.notifications

// Entry point for QuickShell notifications.
// HYDRIX_QS_NOTIFY_MODE:
//   "history" (default for Mod+Shift+N) -> floating keyboard-driven notification
//             center backed by hydrix-glitch's $XDG_RUNTIME_DIR/hydrix-notify/
//             (history.jsonl + muted), so hydrix-glitch keeps rendering all live
//             background notifications in its signature glitch-title style.
//   "daemon"  -> standalone org.freedesktop.Notifications server + popups + panel
//   "preview" -> floating sandbox with sample host/VM notifications
ShellRoot {
    id: shellRoot

    readonly property string mode: Quickshell.env("HYDRIX_QS_NOTIFY_MODE") || "history"
    readonly property bool isHistory: mode === "history"
    readonly property bool isDaemon: mode === "daemon"
    readonly property bool isPreview: mode === "preview"
    readonly property bool forcePopups: (Quickshell.env("HYDRIX_QS_NOTIFY_POPUPS") || "") === "1"

    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/run/user/1000"
    readonly property string notifyDir: runtimeDir + "/hydrix-notify"
    readonly property string historyPath: notifyDir + "/history.jsonl"
    readonly property string mutedPath: notifyDir + "/muted"

    property bool dnd: false
    property bool panelOpen: false
    property int nextId: 1
    property var items: []
    property int sampleCursor: 0
    property bool historyInitialLoaded: false

    readonly property bool popupsEnabled: forcePopups || themeObj.notifyPopups

    readonly property var activePopups: {
        if (!isDaemon || dnd || !popupsEnabled || panelOpen) return [];
        const out = [];
        for (let i = 0; i < items.length; i++) {
            if (items[i].popup) out.push(items[i]);
        }
        return out;
    }

    Theme {
        id: themeObj
    }

    function urgencyStr(u) {
        if (u === NotificationUrgency.Critical || u === 2) return "critical";
        if (u === NotificationUrgency.Low || u === 0) return "low";
        return "normal";
    }

    function timeoutSecFor(urg) {
        if (urg === "critical") return themeObj.notifyTimeoutCritical;
        if (urg === "low") return themeObj.notifyTimeoutLow;
        return themeObj.notifyTimeoutNormal;
    }

    function parseHistoryJsonl(raw) {
        if (!raw || !raw.trim()) {
            items = [];
            historyInitialLoaded = true;
            return;
        }
        const lines = raw.split(/\r?\n/);
        const parsed = [];
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i].trim();
            if (!line) continue;
            try {
                const o = JSON.parse(line);
                parsed.push({
                    id: (i + 1) * 100000 + (o.id || 0),
                    lineNum: i + 1,
                    appName: o.app || "",
                    summary: o.summary || "",
                    body: o.body || "",
                    urgency: urgencyStr(o.urgency),
                    category: o.category || "",
                    timestamp: (o.time || 0) * 1000,
                    stamp: (o.time || 0) * 1000,
                    popup: false,
                    expireAt: 0,
                    actions: [],
                    raw: null
                });
            } catch (e) {}
        }
        parsed.reverse();
        items = parsed;
        historyInitialLoaded = true;
    }

    // History file watcher (active in "history" mode).
    FileView {
        id: historyFile
        path: shellRoot.isHistory ? shellRoot.historyPath : ""
        preload: shellRoot.isHistory
        blockLoading: shellRoot.isHistory
        watchChanges: shellRoot.isHistory
        onLoaded: shellRoot.parseHistoryJsonl(text())
        onFileChanged: reload()
        onLoadFailed: {
            shellRoot.items = [];
            shellRoot.historyInitialLoaded = true;
        }
    }

    // Check muted flag on open in "history" mode.
    Process {
        id: mutedCheckProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                shellRoot.dnd = text.trim() === "1";
            }
        }
    }

    Process {
        id: historyMutProc
        running: false
        onExited: {
            if (shellRoot.isHistory) historyFile.reload();
        }
    }

    function runHistoryCmd(script, arg) {
        if (historyMutProc.running) return;
        historyMutProc.command = ["sh", "-c", script, "--", shellRoot.notifyDir, shellRoot.historyPath, shellRoot.mutedPath, String(arg || "")];
        historyMutProc.running = true;
    }

    function toggleDnd() {
        const next = !dnd;
        dnd = next;
        if (isHistory) {
            if (next) {
                runHistoryCmd('mkdir -p "$1" && : > "$3"', "");
            } else {
                runHistoryCmd('rm -f "$3"', "");
            }
        }
    }

    function addEntry(entry) {
        const list = items.slice();
        list.unshift(entry);
        if (list.length > 60) list.length = 60;
        items = list;
    }

    function dismissItem(id) {
        let targetLine = 0;
        const out = [];
        for (let i = 0; i < items.length; i++) {
            if (items[i].id === id) {
                targetLine = items[i].lineNum || 0;
                if (items[i].raw) {
                    try { items[i].raw.dismiss(); } catch (e) {}
                }
            } else {
                out.push(items[i]);
            }
        }
        items = out;
        if (isHistory && targetLine > 0) {
            runHistoryCmd(
                'if [ -f "$2" ]; then tmp=$(mktemp "$2.XXXXXX"); awk -v n="$4" "NR != n" "$2" > "$tmp" && mv -f "$tmp" "$2"; fi',
                targetLine
            );
        }
    }

    function expirePopups() {
        const now = Date.now();
        let changed = false;
        const out = items.map(it => {
            if (it.popup && it.expireAt > 0 && now >= it.expireAt) {
                changed = true;
                return Object.assign({}, it, { popup: false });
            }
            return it;
        });
        if (changed) items = out;
    }

    function clearAll() {
        for (let i = 0; i < items.length; i++) {
            if (items[i].raw) {
                try { items[i].raw.dismiss(); } catch (e) {}
            }
        }
        items = [];
        if (isHistory) {
            runHistoryCmd('rm -f "$2"', "");
        }
    }

    function invokeAction(itemId, actionObj) {
        if (actionObj && typeof actionObj.invoke === "function") {
            try { actionObj.invoke(); } catch (e) {}
        }
        dismissItem(itemId);
        if (isDaemon) panelOpen = false;
    }

    function spawnSample() {
        const samples = [
            { app: "shard", summary: "Host build finished", body: "Lockdown generation switched cleanly.", urg: "normal", cat: "" },
            { app: "waypipe", summary: "[pentest] Burp Suite ready", body: "Proxy listening on 127.0.0.1:8080.", urg: "normal", cat: "hydrix-vm-pentest" },
            { app: "vpn", summary: "VPN alert: browsing", body: "Handshake stale (>180s) on wg-browsing.", urg: "critical", cat: "hydrix-vm-browsing" },
            { app: "usb", summary: "USB storage plugged in", body: "Blocked on host. Run: usb attach 3-1 usb-sandbox", urg: "low", cat: "" }
        ];
        const s = samples[sampleCursor % samples.length];
        sampleCursor = sampleCursor + 1;
        const now = Date.now();
        const t = timeoutSecFor(s.urg);
        addEntry({
            id: nextId++,
            lineNum: 0,
            appName: s.app,
            summary: s.summary,
            body: s.body,
            urgency: s.urg,
            category: s.cat,
            timestamp: now,
            stamp: now,
            popup: !dnd,
            expireAt: t > 0 ? (now + t * 1000) : 0,
            actions: [{ identifier: "ok", text: "Acknowledge" }],
            raw: null
        });
    }

    Component.onCompleted: {
        if (isHistory) {
            const raw = historyFile.text();
            if (raw) parseHistoryJsonl(raw);
            mutedCheckProc.command = ["sh", "-c", '[ -e "$1" ] && echo 1 || echo 0', "--", mutedPath];
            mutedCheckProc.running = true;
        }
    }

    // Expire daemon popup cards every second.
    Timer {
        interval: 1000
        running: shellRoot.isDaemon
        repeat: true
        onTriggered: shellRoot.expirePopups()
    }

    // ── Floating history-backed Notification Center (hydrix-glitch backend) ─
    Variants {
        model: shellRoot.isHistory ? [true] : []

        PanelWindow {
            id: historyWin
            property var modelData
            property bool closingHistory: false
            visible: true

            readonly property int panelW: themeObj.notifyWidth + 140
            readonly property int panelH: 560
            readonly property int padX: Math.max(44, Math.round(panelW * (0.08 + 0.025)) + 6)
            readonly property int padY: 18

            implicitWidth: panelW + 2 * padX
            implicitHeight: panelH + 2 * padY
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "quickshell-notifications"
            WlrLayershell.keyboardFocus: historyWin.closingHistory ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
            color: "transparent"

            function requestClose() {
                if (closingHistory) return;
                closingHistory = true;
                historyGlitch.playClose();
            }

            IpcHandler {
                target: "notify"

                function togglePanel(): void {
                    historyWin.requestClose();
                }
                function closePanel(): void {
                    historyWin.requestClose();
                }
                function clearAll(): void {
                    shellRoot.clearAll();
                }
                function toggleDnd(): void {
                    shellRoot.toggleDnd();
                }
            }

            PanelGlitch {
                id: historyGlitch
                anchors.fill: parent
                anchors.leftMargin: historyWin.padX
                anchors.rightMargin: historyWin.padX
                anchors.topMargin: historyWin.padY
                anchors.bottomMargin: historyWin.padY
                theme: themeObj
                openFrames: themeObj.glitchFrames
                closeFrames: 5
                strength: Math.min(1.0, themeObj.glitchStrength * 0.6)
                unit: 44
                tear: 0.08
                autoOpen: true
                openDelayMs: 20
                onClosed: Qt.quit()

                NotifyPanel {
                    id: historyNotifyPanel
                    anchors.fill: parent
                    theme: themeObj
                    items: shellRoot.items
                    dnd: shellRoot.dnd
                    Component.onCompleted: {
                        // Mark already-loaded history entries as seen so only newly arriving
                        // notifications glitch individually while the panel is open.
                        for (let i = 0; i < shellRoot.items.length; i++) {
                            seenCardIds[shellRoot.items[i].id] = true;
                        }
                        focusPanel();
                    }
                    onClearAll: shellRoot.clearAll()
                    onToggleDnd: shellRoot.toggleDnd()
                    onDismissItem: id => shellRoot.dismissItem(id)
                    onInvokeAction: (id, act) => shellRoot.invokeAction(id, act)
                    onCloseRequested: historyWin.requestClose()
                }
            }
        }
    }

    // ── Standalone D-Bus NotificationServer (ONLY when mode === "daemon") ───
    Variants {
        model: shellRoot.isDaemon ? [true] : []

        Scope {
            property var modelData
            NotificationServer {
                actionsSupported: true
                bodySupported: true
                bodyMarkupSupported: false
                persistenceSupported: true

                onNotification: n => {
                    n.tracked = true;
                    const now = Date.now();
                    const urg = shellRoot.urgencyStr(n.urgency);
                    const t = n.expireTimeout > 0 ? Math.ceil(n.expireTimeout / 1000) : shellRoot.timeoutSecFor(urg);
                    const cat = (n.hints && n.hints.category) ? String(n.hints.category) : "";
                    shellRoot.addEntry({
                        id: shellRoot.nextId++,
                        lineNum: 0,
                        appName: n.appName || "",
                        summary: n.summary || "",
                        body: n.body || "",
                        urgency: urg,
                        category: cat,
                        timestamp: now,
                        stamp: now,
                        popup: !shellRoot.dnd && shellRoot.popupsEnabled,
                        expireAt: t > 0 ? (now + t * 1000) : 0,
                        actions: n.actions || [],
                        raw: n
                    });
                }
            }

            IpcHandler {
                target: "notify"

                function togglePanel(): void {
                    shellRoot.panelOpen = !shellRoot.panelOpen;
                }
                function clearAll(): void {
                    shellRoot.clearAll();
                }
                function toggleDnd(): void {
                    shellRoot.toggleDnd();
                }
                function setDnd(state: bool): void {
                    shellRoot.dnd = state;
                }
            }
        }
    }

    // ── Live layer-shell popup stack (daemon mode only) ─────────────────────
    Variants {
        model: shellRoot.isDaemon ? Quickshell.screens : []

        PanelWindow {
            required property ShellScreen modelData
            screen: modelData
            visible: shellRoot.activePopups.length > 0

            anchors {
                top: true
                right: true
            }
            margins {
                top: themeObj.notifyOffsetY
                right: themeObj.notifyOffsetX
            }

            implicitWidth: themeObj.notifyWidth + 48
            implicitHeight: Math.min(modelData.height - 80, popupCol.implicitHeight + 24)
            exclusionMode: ExclusionMode.Normal
            exclusiveZone: 0
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "quickshell-notifications"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            color: "transparent"

            Column {
                id: popupCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.leftMargin: 24
                anchors.rightMargin: 24
                anchors.topMargin: 12
                anchors.bottomMargin: 12
                spacing: themeObj.notifyOffsetY * 2

                Repeater {
                    model: shellRoot.activePopups

                    NotifyCard {
                        required property var modelData
                        width: popupCol.width
                        theme: themeObj
                        itemData: modelData
                        onDismissed: shellRoot.dismissItem(modelData.id)
                        onActionTriggered: act => shellRoot.invokeAction(modelData.id, act)
                    }
                }
            }
        }
    }

    // ── Live floating layer-shell control center panel (daemon mode only) ───
    Variants {
        model: shellRoot.isDaemon ? [true] : []

        PanelWindow {
            id: daemonPanelWin
            property var modelData
            visible: false

            readonly property int panelW: themeObj.notifyWidth + 140
            readonly property int panelH: 560
            readonly property int padX: Math.max(44, Math.round(panelW * (0.08 + 0.025)) + 6)
            readonly property int padY: 18

            implicitWidth: panelW + 2 * padX
            implicitHeight: panelH + 2 * padY
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "quickshell-notifications"
            WlrLayershell.keyboardFocus: shellRoot.panelOpen ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            color: "transparent"

            Connections {
                target: shellRoot
                function onPanelOpenChanged() {
                    if (shellRoot.panelOpen) {
                        daemonPanelWin.visible = true;
                        daemonNotifyPanel.selectedIndex = 0;
                        daemonNotifyPanel.focusPanel();
                        daemonPanelGlitch.playOpen();
                    } else if (daemonPanelWin.visible) {
                        daemonPanelGlitch.playClose();
                    }
                }
            }

            PanelGlitch {
                id: daemonPanelGlitch
                anchors.fill: parent
                anchors.leftMargin: daemonPanelWin.padX
                anchors.rightMargin: daemonPanelWin.padX
                anchors.topMargin: daemonPanelWin.padY
                anchors.bottomMargin: daemonPanelWin.padY
                theme: themeObj
                openFrames: themeObj.glitchFrames
                closeFrames: 5
                strength: Math.min(1.0, themeObj.glitchStrength * 0.6)
                unit: 44
                tear: 0.08
                autoOpen: false
                onClosed: {
                    if (!shellRoot.panelOpen) daemonPanelWin.visible = false;
                }

                NotifyPanel {
                    id: daemonNotifyPanel
                    anchors.fill: parent
                    theme: themeObj
                    items: shellRoot.items
                    dnd: shellRoot.dnd
                    onClearAll: shellRoot.clearAll()
                    onToggleDnd: shellRoot.toggleDnd()
                    onDismissItem: id => shellRoot.dismissItem(id)
                    onInvokeAction: (id, act) => shellRoot.invokeAction(id, act)
                    onCloseRequested: shellRoot.panelOpen = false
                }
            }
        }
    }

    // ── Safe sandbox floating overlay preview (no D-Bus claim, zero interference) ─
    Variants {
        model: shellRoot.isPreview ? [true] : []

        PanelWindow {
            id: previewWin
            property var modelData
            property bool closingPreview: false
            property int initialSamplesLeft: 2
            visible: true

            readonly property int panelW: themeObj.notifyWidth + 140
            readonly property int panelH: 560
            readonly property int padX: Math.max(44, Math.round(panelW * (0.08 + 0.025)) + 6)
            readonly property int padY: 18

            implicitWidth: panelW + 2 * padX
            implicitHeight: panelH + 2 * padY
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: 0
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "quickshell-notifications"
            WlrLayershell.keyboardFocus: previewWin.closingPreview ? WlrKeyboardFocus.None : WlrKeyboardFocus.Exclusive
            color: "transparent"

            Timer {
                id: initialSampleTimer
                interval: 220
                running: true
                repeat: true
                onTriggered: {
                    shellRoot.spawnSample();
                    previewWin.initialSamplesLeft = previewWin.initialSamplesLeft - 1;
                    if (previewWin.initialSamplesLeft <= 0) stop();
                }
            }

            PanelGlitch {
                id: previewGlitch
                anchors.fill: parent
                anchors.leftMargin: previewWin.padX
                anchors.rightMargin: previewWin.padX
                anchors.topMargin: previewWin.padY
                anchors.bottomMargin: previewWin.padY
                theme: themeObj
                openFrames: themeObj.glitchFrames
                closeFrames: 5
                strength: Math.min(1.0, themeObj.glitchStrength * 0.6)
                unit: 44
                tear: 0.08
                autoOpen: true
                openDelayMs: 25
                onClosed: Qt.quit()

                NotifyPanel {
                    id: previewNotifyPanel
                    anchors.fill: parent
                    theme: themeObj
                    items: shellRoot.items
                    dnd: shellRoot.dnd
                    previewControls: true
                    Component.onCompleted: focusPanel()
                    onClearAll: shellRoot.clearAll()
                    onToggleDnd: shellRoot.toggleDnd()
                    onDismissItem: id => shellRoot.dismissItem(id)
                    onInvokeAction: (id, act) => shellRoot.invokeAction(id, act)
                    onSpawnSample: shellRoot.spawnSample()
                    onCloseRequested: {
                        if (!previewWin.closingPreview) {
                            previewWin.closingPreview = true;
                            previewGlitch.playClose();
                        }
                    }
                }
            }
        }
    }
}
