import QtQuick
import Quickshell
import Quickshell.Io

// Consumes the dashboard JSON fetchers (hydrix-dash-*) and tracks per-row
// change timestamps for the glitchable blocks (VMS, EXIT NODES, GIT, TODO,
// config blocks, WEATHER). NETWORK, TRAFFIC, CPU and RAM intentionally do not glitch.
QtObject {
    id: store

    required property var theme

    // ── Live data models ────────────────────────────────────────────────────
    property var vmStatus: ({ running: [], stopped: [] })
    // Per running VM, host-side: { cpu: "12%" ("" until two samples), hot, mem: "1.4G", up: "3h12m" }
    property var vmUsage: ({})
    property var _usagePrev: null
    property var gcStatus: ({ count: 0, names: [] })
    property var routerStats: ({ current: "", connections: [], pending: 0 })
    property var wgNodes: []
    property string togglingVpnNet: ""
    property bool _wgRefreshPending: false
    property var netStats: ({ wan: { iface: "", down: "", up: "" }, vms: [], total: 0, total_fmt: "0B/s" })
    property var graphHist: ({
        cpu_avg: 0,
        host_cpu_fmt: "0%",
        cpu_peak_fmt: "20%",
        cpu_total: [],
        cpu_series: [],
        ram_used_fmt: "0M",
        ram_total_fmt: "0M",
        ram_pct: 0,
        ram_host_fmt: "0M",
        ram_peak_fmt: "2.0G",
        ram_total: [],
        ram_series: [],
        net_peak: "0B/s",
        net_series: []
    })
    property var activeCpuVms: ({})
    property var activeRamVms: ({})
    property var activeNetVms: ({})
    property var gitRepos: []
    property var todos: []
    // Config blocks (hydrix.quickshell.dashboard.blocks): name -> the JSON its command printed
    property var blocks: ({})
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
    property var blockStamps: ({})
    property var wxStamps: ({})

    // Previous serialized signatures & init flags so startup never glitches.
    property var _prev: ({
        vm: null,
        gc: null,
        wg: null,
        git: null,
        todo: null,
        wx: null
    })

    function diffSection(section, nextMap, oldStamps) {
        const prev = _prev[section];
        const stamps = Object.assign({}, oldStamps);
        if (prev === null || prev === undefined) {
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

    function blockKey(n) {
        return (n.label || "") + "|" + (n.title || "") + "|" + (n.text || "") + "|" + (n.when || "");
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
        const bs = Object.assign({}, blockStamps);
        Object.keys(blocks).forEach(name => {
            const items = blocks[name].items || [];
            if (items.length > 0) {
                bs[name] = Object.assign({}, bs[name] || {});
                bs[name][blockKey(items[0])] = now;
            }
        });
        blockStamps = bs;
        if (weather.locations && weather.locations.length > 0) {
            const s = Object.assign({}, wxStamps);
            s[weather.locations[0].name] = now;
            wxStamps = s;
        }
    }

    // ── Interactive actions ─────────────────────────────────────────────────
    function toggleVpn(net, currentVpn) {
        const action = currentVpn === "on" ? "off" : "on";
        if (_vpnToggleProc.running) return;
        togglingVpnNet = net;
        _vpnToggleProc.command = ["hydrix-dash-vpn-toggle", net, action];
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
                    // Refresh exit nodes and usage when running VMs change.
                    if (!store._wgProc.running) store._wgProc.running = true;
                    if (!store._usageProc.running) store._usageProc.running = true;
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

    property Process _focusProc: Process {
        command: ["hydrix-dash-focus-listen"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                const s = line.trim();
                if (s === "1" || s === "0") {
                    store.theme.focusOverride = (s === "1");
                }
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
                    if (data.cpu_avg !== undefined) {
                        store.cpuAvg = Number(data.cpu_avg) || 0;
                    }
                    const cSet = {};
                    const cs = data.cpu_series || [];
                    for (let i = 0; i < cs.length; i++) cSet[cs[i].id] = true;
                    store.activeCpuVms = cSet;

                    const rSet = {};
                    const rs = data.ram_series || [];
                    for (let i = 0; i < rs.length; i++) rSet[rs[i].id] = true;
                    store.activeRamVms = rSet;

                    const nSet = {};
                    const ns = data.net_series || [];
                    for (let i = 0; i < ns.length; i++) nSet[ns[i].id] = true;
                    store.activeNetVms = nSet;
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
            store.togglingVpnNet = "";
            // hydrix-dash-vpn-toggle refreshes the router cache before exiting.
            if (store._wgProc.running) {
                store._wgRefreshPending = true;
            } else {
                store._wgProc.running = true;
            }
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
        onExited: {
            if (store._wgRefreshPending) {
                store._wgRefreshPending = false;
                store._wgProc.running = true;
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

    function _fmtMem(b) {
        if (b === null || b === undefined) return "";
        const m = b / 1048576;
        return m >= 1024 ? (m / 1024).toFixed(1) + "G" : Math.round(m) + "M";
    }

    function _fmtUp(s) {
        if (s === null || s === undefined || s < 0) return "";
        const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
        if (d > 0) return d + "d" + h + "h";
        if (h > 0) return h + "h" + m + "m";
        return m + "m";
    }

    // CPU is a share of one host core (100% = one core busy), from the cgroup's CPU
    // time between two samples.
    property Process _usageProc: Process {
        command: ["hydrix-dash-vm-usage"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const prev = store._usagePrev;
                    const next = {};
                    for (const key in data.vms) {
                        const v = data.vms[key];
                        const p = prev && prev.vms[key];
                        const dt = prev ? (data.nowUs - prev.nowUs) * 1000 : 0;
                        let cpu = "", hot = false;
                        if (p && dt > 0 && v.cpuNs !== null && p.cpuNs !== null && v.since === p.since) {
                            const pct = Math.max(0, (v.cpuNs - p.cpuNs) / dt * 100);
                            cpu = Math.round(pct) + "%";
                            hot = pct >= 80;
                        }
                        next[key] = {
                            cpu: cpu,
                            hot: hot,
                            mem: store._fmtMem(v.memB),
                            up: v.since === null ? "" : store._fmtUp(Math.floor(data.nowUs / 1000000) - v.since)
                        };
                    }
                    store._usagePrev = data;
                    store.vmUsage = next;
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

    property Process _blocksProc: Process {
        command: ["hydrix-dash-blocks"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(text.trim());
                    const stamps = {};
                    Object.keys(data).forEach(name => {
                        const nextMap = {};
                        const items = data[name].items || [];
                        for (let i = 0; i < items.length; i++) {
                            nextMap[store.blockKey(items[i])] = "1";
                        }
                        stamps[name] = store.diffSection("block:" + name, nextMap, store.blockStamps[name] || {});
                    });
                    store.blockStamps = stamps;
                    store.blocks = data;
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
        onTriggered: {
            store._loadavgFile.reload();
            if (!store._usageProc.running) store._usageProc.running = true;
        }
    }

    property Timer _t10s: Timer {
        interval: 10000
        running: true
        repeat: true
        onTriggered: {
            if (!store._routerProc.running) store._routerProc.running = true;
            if (!store._gcProc.running) store._gcProc.running = true;
            if (!store._blocksProc.running) store._blocksProc.running = true;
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
