import QtQuick
import Quickshell
import Quickshell.Io

// Data backend for the QuickShell bar, without
// spawning per-module shell forks for every metric.
QtObject {
    id: data

    required property var theme
    property bool dualbar: theme.barType === "dualbar"

    // Streaming event pills
    property string wsDesc: ""
    property string focusText: ""
    property string pomoText: ""
    property string shardsText: ""
    property string vmsText: ""
    // Host network gate: "online", "offline", or "" (pill off).
    property string hostNet: ""
    property string volumeText: ""
    property string audioText: ""

    // VM metrics (single inotify reader on /tmp/hydrix-metrics-current)
    property var vm: ({
        online: false,
        cpu: "", cpuHigh: false,
        ram: "", ramHigh: false,
        fs: "", fsHigh: "",
        syncdev: "", syncstg: "",
        tun: "", up: "",
        cproc: "", rproc: ""
    })

    // Host system metrics (5s combined poll)
    property var sys: ({
        cpu: "", cpuHigh: false,
        mem: "", memHigh: false,
        temp: "", tempMono: "",
        disk: "",
        uptime: "", uptimeMono: "",
        power: "",
        battery: "", batteryClass: "",
        batteryMono: "", batteryMonoClass: "",
        bt: ""
    })

    // Slow host metrics (30s combined poll: git, sync, gc)
    property var slow: ({
        git: "", gitActive: false, gitMono: "",
        sync: "",
        gc: "", gcTooltip: ""
    })

    // WiFi sync (10s, reuses router cache)
    property var wifi: ({ text: "", tooltip: "", unsaved: false })

    // Retired dualbar host process pills; kept empty for forks that still read it.
    property var procs: ({ cproc: "", rproc: "" })

    // Live clock ("ZEIT HH:MM:SS dd/MM")
    property string clockText: ""

    // Demo glitch trigger timestamp for preview mode
    property real demoStamp: 0

    function triggerDemoGlitch() {
        demoStamp = Date.now();
    }

    function updateClock() {
        const d = new Date();
        const pad = n => n < 10 ? "0" + n : String(n);
        clockText = "ZEIT " + pad(d.getHours()) + ":" + pad(d.getMinutes()) + ":" + pad(d.getSeconds())
            + " " + pad(d.getDate()) + "/" + pad(d.getMonth() + 1);
    }

    Component.onCompleted: updateClock()

    // Click actions
    function runCmd(args) {
        Quickshell.execDetached(args);
    }

    function audio(args) {
        runCmd((theme.barAudioCmd !== "" ? [theme.barAudioCmd] : ["hydrix", "audio"]).concat(args));
    }

    // Merged pills: "VOL 30% HP" from "VOL 30%" and "AUD HP"; "PWR BAL 54%" from
    // the power profile and the battery's capacity.
    readonly property string volPill: volumeText === "" ? ""
        : volumeText + (audioText !== "" ? " " + audioText.replace(/^AUD /, "") : "")
    readonly property string batteryPct: {
        const m = /(\d+)/.exec(sys.battery || "");
        return m ? m[1] + "%" : "";
    }
    readonly property bool charging: /^CHR/.test(sys.battery || "")
    readonly property string pwrPill: [sys.power || "", batteryPct + (charging ? "+" : "")]
        .filter(x => x !== "").join(" ")

    // ── Event-driven streaming processes ────────────────────────────────────
    property Process _wsDescProc: Process {
        command: ["hydrix-bar-ws-desc"]
        running: true
        stdout: SplitParser { onRead: line => data.wsDesc = line.trim() }
    }

    property Process _focusProc: Process {
        command: ["hydrix-bar-focus"]
        running: true
        stdout: SplitParser { onRead: line => data.focusText = line.trim() }
    }

    property Process _pomoProc: Process {
        command: ["hydrix-bar-pomo"]
        running: true
        stdout: SplitParser { onRead: line => data.pomoText = line.trim() }
    }

    property Process _shardsProc: Process {
        command: ["hydrix-bar-shards"]
        running: true
        stdout: SplitParser { onRead: line => data.shardsText = line.trim() }
    }

    property Process _vmsProc: Process {
        command: ["hydrix-bar-vms"]
        running: true
        stdout: SplitParser { onRead: line => data.vmsText = line.trim() }
    }

    property Process _hostNetProc: Process {
        command: ["hydrix-bar-hostnet"]
        running: true
        stdout: SplitParser { onRead: line => data.hostNet = line.trim() }
    }

    property Process _volProc: Process {
        command: ["hydrix-bar-audio", "level"]
        running: true
        stdout: SplitParser { onRead: line => data.volumeText = line.trim() }
    }

    property Process _audioProc: Process {
        command: ["hydrix-bar-audio", "output"]
        running: true
        stdout: SplitParser { onRead: line => data.audioText = line.trim() }
    }

    property Process _vmMetricsProc: Process {
        command: ["hydrix-bar-vm-metrics"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return;
                try { data.vm = JSON.parse(line); } catch (e) {}
            }
        }
    }

    // ── Polled combined fetchers ────────────────────────────────────────────
    property Process _sysProc: Process {
        command: ["hydrix-bar-sys"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try { data.sys = JSON.parse(text.trim()); } catch (e) {}
            }
        }
    }

    property Process _wifiProc: Process {
        command: ["hydrix-bar-wifi"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try { data.wifi = JSON.parse(text.trim()); } catch (e) {}
            }
        }
    }

    property Process _slowProc: Process {
        command: ["hydrix-bar-slow"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try { data.slow = JSON.parse(text.trim()); } catch (e) {}
            }
        }
    }

    // ── Timers ──────────────────────────────────────────────────────────────
    property Timer _clockTimer: Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: data.updateClock()
    }

    property Timer _sysTimer: Timer {
        interval: 5000
        running: true
        repeat: true
        onTriggered: if (!data._sysProc.running) data._sysProc.running = true
    }

    property Timer _wifiTimer: Timer {
        interval: 10000
        running: true
        repeat: true
        onTriggered: if (!data._wifiProc.running) data._wifiProc.running = true
    }

    property Timer _slowTimer: Timer {
        interval: 30000
        running: true
        repeat: true
        onTriggered: if (!data._slowProc.running) data._slowProc.running = true
    }
}
