import QtQuick
import Quickshell
import Quickshell.Io

// Consumes the dashboard JSON fetchers (hydrix-dash-*) and tracks per-row
// change timestamps for the glitchable blocks (VMS, EXIT NODES, GIT, TODO,
// PHONE, WEATHER). NETWORK, TRAFFIC and CPU intentionally do not glitch.
QtObject {
    id: store

    required property var theme

    // ── Live data models ────────────────────────────────────────────────────
    property var vmStatus: ({ running: [], stopped: [] })
    property var gcStatus: ({ count: 0, names: [] })
    property var routerStats: ({ current: "", connections: [], pending: 0 })
    property var wgNodes: []
    property var netStats: ({ wan: { iface: "", down: "", up: "" }, vms: [], total: 0, total_fmt: "0B/s" })
    property var graphHist: ({ cpu: [], net: [], net_peak: "0B/s" })
    property var gitRepos: []
    property var todos: []
    property var phone: ({ up: false, connected: false, paired: false, total: 0, items: [] })
    property var weather: ({ stale: false, locations: [] })
    property string loadavg: "0.00 0.00 0.00"
    property int cpuThreads: 1
    property int cpuAvg: 0

    // ── Per-row change timestamps (ms since epoch; 0 = unchanged) ──────────
    property var vmStamps: ({})
    property real gcStamp: 0
    property var wgStamps: ({})
    property var gitStamps: ({})
    property var todoStamps: ({})
    property var phoneStamps: ({})
    property var wxStamps: ({})

    // Previous serialized signatures & init flags so startup never glitches.
    property var _prev: ({
        vm: null,
        gc: null,
        wg: null,
        git: null,
        todo: null,
        phone: null,
        wx: null
    })

    function diffSection(section, nextMap, oldStamps) {
        const prev = _prev[section];
        const stamps = Object.assign({}, oldStamps);
        if (prev === null) {
            _prev[section] = nextMap;
            return stamps;
        }
        const now = Date.now();
        let changed = false;
        const keys = Object.keys(nextMap);
        for (let i = 0; i < keys.length; i++) {
            const k = keys[i];
            if (prev[k] !== nextMap[k]) {
                stamps[k] = now;
                changed = true;
            }
        }
        _prev[section] = nextMap;
        return changed ? stamps : oldStamps;
    }

    function phoneKey(n) {
        return (n.app || "") + "|" + (n.title || "") + "|" + (n.text || "") + "|" + (n.when || "");
    }

    // Preview helper: glitches the first visible row of each glitchable block.
    function triggerDemoGlitch() {
        const now = Date.now();
        if (vmStatus.running && vmStatus.running.length > 0) {
            const s = Object.assign({}, vmStamps);
            s[vmStatus.running[0].name] = now;
            vmStamps = s;
        } else if (vmStatus.stopped && vmStatus.stopped.length > 0) {
            const s = Object.assign({}, vmStamps);
            s[vmStatus.stopped[0].name] = now;
            vmStamps = s;
        }
        if (wgNodes.length > 0) {
            const s = Object.assign({}, wgStamps);
            s[wgNodes[0].vm] = now;
            wgStamps = s;
        }
        if (gitRepos.length > 0) {
            const s = Object.assign({}, gitStamps);
            s[gitRepos[0].name] = now;
            gitStamps = s;
        }
        if (todos.length > 0) {
            const s = Object.assign({}, todoStamps);
            s[String(todos[0].i)] = now;
            todoStamps = s;
        }
        if (phone.items && phone.items.length > 0) {
            const s = Object.assign({}, phoneStamps);
            s[phoneKey(phone.items[0])] = now;
            phoneStamps = s;
        }
        if (weather.locations && weather.locations.length > 0) {
            const s = Object.assign({}, wxStamps);
            s[weather.locations[0].name] = now;
            wxStamps = s;
        }
    }

    // ── Interactive actions ─────────────────────────────────────────────────
    function toggleVpn(vm, currentVpn) {
        const action = currentVpn === "on" ? "off" : "on";
        if (_vpnToggleProc.running) return;
        _vpnToggleProc.command = ["hydrix-dash-vpn-toggle", vm, action];
        _vpnToggleProc.running = true;
    }

    function toggleTodo(itemIndex) {
        Quickshell.execDetached(["todo", "toggle", String(itemIndex)]);
    }

    function refreshRouterDependents() {
        if (!_wgProc.running) _wgProc.running = true;
        if (!_netProc.running) _netProc.running = true;
    }

    // ── Streaming listeners (inotify / 2s history) ──────────────────────────
    property Process _vmProc: Process {
        command: ["hydrix-dash-mvm-status", "--watch"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return;
                try {
                    const data = JSON.parse(line);
                    const nextMap = {};
                    const run = data.running || [];
                    const stop = data.stopped || [];
                    for (let i = 0; i < run.length; i++) nextMap[run[i].name] = "run|" + (run[i].ip || "");
                    for (let i = 0; i < stop.length; i++) nextMap[stop[i].name] = "stop";
                    store.vmStamps = store.diffSection("vm", nextMap, store.vmStamps);
                    store.vmStatus = data;
                    // Refresh exit nodes when running VMs change.
                    if (!store._wgProc.running) store._wgProc.running = true;
                } catch (e) {}
            }
        }
    }

    property Process _todoProc: Process {
        command: ["hydrix-dash-todo-listen"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return;
                try {
                    const data = JSON.parse(line);
                    const nextMap = {};
                    for (let i = 0; i < data.length; i++) {
                        nextMap[String(data[i].i)] = (data[i].done ? "1" : "0") + "|" + (data[i].text || "");
                    }
                    store.todoStamps = store.diffSection("todo", nextMap, store.todoStamps);
                    store.todos = data;
                } catch (e) {}
            }
        }
    }

    property Process _graphProc: Process {
        command: ["hydrix-dash-graph-history"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return;
                try {
                    const data = JSON.parse(line);
                    store.graphHist = data;
                    if (data.cpu && data.cpu.length > 0 && store.theme.graphHeight > 0) {
                        const last = Number(data.cpu[data.cpu.length - 1]) || 0;
                        store.cpuAvg = Math.round(last * 100 / store.theme.graphHeight);
                    }
                } catch (e) {}
            }
        }
    }

    // ── Polled fetchers ─────────────────────────────────────────────────────
    property Process _nprocProc: Process {
        command: ["nproc"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                const n = parseInt(text.trim(), 10);
                if (n > 0) store.cpuThreads = n;
            }
        }
    }

    property Process _vpnToggleProc: Process {
        running: false
        onExited: {
            if (!store._routerProc.running) store._routerProc.running = true;
        }
    }

    property Process _routerProc: Process {
        command: ["hydrix-dash-router-stats"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    store.routerStats = data;
                } catch (e) {}
                store.refreshRouterDependents();
            }
        }
    }

    property Process _wgProc: Process {
        command: ["hydrix-dash-wg-status"]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    // Ignore ticking age/rx/tx counters; glitch only on tunnel/VPN/endpoint changes.
                    const nextMap = {};
                    for (let i = 0; i < data.length; i++) {
                        const n = data[i];
                        nextMap[n.vm] = (n.vpn || "") + "|" + (n.class || "") + "|" + (n.location || "") + "|" + (n.endpoint || "");
                    }
                    store.wgStamps = store.diffSection("wg", nextMap, store.wgStamps);
                    store.wgNodes = data;
                } catch (e) {}
            }
        }
    }

    property Process _netProc: Process {
        command: ["hydrix-dash-net-stats"]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    store.netStats = JSON.parse(text.trim());
                } catch (e) {}
            }
        }
    }

    property Process _gcProc: Process {
        command: ["hydrix-dash-gc-status"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const count = data.count || 0;
                    if (store._prev.gc !== null && store._prev.gc !== count && count > 0) {
                        store.gcStamp = Date.now();
                    }
                    store._prev.gc = count;
                    store.gcStatus = data;
                } catch (e) {}
            }
        }
    }

    property Process _gitProc: Process {
        command: ["hydrix-dash-git-status"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const nextMap = {};
                    for (let i = 0; i < data.length; i++) {
                        const r = data[i];
                        nextMap[r.name] = (r.state || "") + "|" + (r.branch || "") + "|" + (r.summary || "");
                    }
                    store.gitStamps = store.diffSection("git", nextMap, store.gitStamps);
                    store.gitRepos = data;
                } catch (e) {}
            }
        }
    }

    property Process _phoneProc: Process {
        command: ["hydrix-dash-phone"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const nextMap = {};
                    const items = data.items || [];
                    for (let i = 0; i < items.length; i++) {
                        const k = store.phoneKey(items[i]);
                        nextMap[k] = "1";
                    }
                    store.phoneStamps = store.diffSection("phone", nextMap, store.phoneStamps);
                    store.phone = data;
                } catch (e) {}
            }
        }
    }

    property Process _weatherProc: Process {
        command: ["hydrix-dash-weather"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const nextMap = {};
                    const locs = data.locations || [];
                    for (let i = 0; i < locs.length; i++) {
                        const l = locs[i];
                        nextMap[l.name] = (l.temp || "") + "|" + (l.desc || "") + "|" + (l.icon || "") + "|" + JSON.stringify(l.days || []);
                    }
                    store.wxStamps = store.diffSection("wx", nextMap, store.wxStamps);
                    store.weather = data;
                } catch (e) {}
            }
        }
    }

    property FileView _loadavgFile: FileView {
        path: "/proc/loadavg"
        preload: true
        onLoaded: {
            const parts = text().trim().split(/\s+/);
            if (parts.length >= 3) {
                store.loadavg = parts[0] + " " + parts[1] + " " + parts[2];
            }
        }
    }

    // ── Poll timers (matching modules/eww.nix intervals) ───────────────────
    property Timer _t5s: Timer {
        interval: 5000
        running: true
        repeat: true
        onTriggered: store._loadavgFile.reload()
    }

    property Timer _t10s: Timer {
        interval: 10000
        running: true
        repeat: true
        onTriggered: {
            if (!store._routerProc.running) store._routerProc.running = true;
            if (!store._gcProc.running) store._gcProc.running = true;
            if (!store._phoneProc.running) store._phoneProc.running = true;
        }
    }

    property Timer _t30s: Timer {
        interval: 30000
        running: true
        repeat: true
        onTriggered: {
            if (!store._gitProc.running) store._gitProc.running = true;
        }
    }

    property Timer _t60s: Timer {
        interval: 60000
        running: true
        repeat: true
        onTriggered: {
            if (!store._weatherProc.running) store._weatherProc.running = true;
        }
    }
}
