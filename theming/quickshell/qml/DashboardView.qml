import QtQuick
import QtQuick.Layouts
import QtQuick.Controls

// Two-column dashboard:
// Left:  VMS (host + VMs + pinned CPU & RAM graphs), EXIT NODES
// Right: GIT, TODO, config blocks (hydrix.quickshell.dashboard.blocks), WEATHER, NETWORK (WAN + VMs + pinned TRAFFIC graph)
Item {
    id: root

    required property var theme
    required property var store

    // Resolves per-series colors reactively on walrgb and hydrix-focus updates.
    function coloredSeries(rawList, _walRev, _focusOv) {
        const list = rawList || [];
        const out = [];
        for (let i = 0; i < list.length; i++) {
            const s = list[i];
            out.push({
                id: s.id,
                color: theme.vmColor(s.id),
                values: s.values || []
            });
        }
        return out;
    }

    // Max-min fair height allocation ("water-filling") with per-block minimum floors
    // (so blocks with pinned graph footers never crush their graphs). Short blocks
    // take only their natural height and donate unused space to fuller blocks; when
    // everything fits, any surplus goes to the fullest preferred block so bottom
    // cards sit flush with the bottom margin.
    function allocateHeights(specs, avail, preferIdx) {
        const n = specs.length;
        const out = new Array(n).fill(0);
        if (avail <= 0) {
            for (let i = 0; i < n; i++) {
                out[i] = specs[i].visible ? Math.max(0, specs[i].natural) : 0;
            }
            return out;
        }

        const active = [];
        let totalNat = 0;
        let totalMin = 0;
        for (let i = 0; i < n; i++) {
            if (!specs[i].visible) continue;
            const nat = Math.max(0, specs[i].natural);
            const floor = Math.min(nat, Math.max(0, specs[i].min || 0));
            active.push({ i: i, nat: nat, floor: floor });
            totalNat += nat;
            totalMin += floor;
        }
        if (active.length === 0) return out;

        if (totalNat <= avail) {
            for (let k = 0; k < active.length; k++) {
                out[active[k].i] = active[k].nat;
            }
            const surplus = avail - totalNat;
            if (surplus > 0) {
                let target = -1;
                let bestNat = -1;
                if (preferIdx && preferIdx.length > 0) {
                    for (let p = 0; p < preferIdx.length; p++) {
                        const idx = preferIdx[p];
                        if (specs[idx] && specs[idx].visible) {
                            const nat = Math.max(0, specs[idx].natural);
                            if (nat > bestNat) {
                                bestNat = nat;
                                target = idx;
                            }
                        }
                    }
                }
                if (target < 0) {
                    for (let k = 0; k < active.length; k++) {
                        if (active[k].nat > bestNat) {
                            bestNat = active[k].nat;
                            target = active[k].i;
                        }
                    }
                }
                if (target >= 0) out[target] += surplus;
            }
            return out;
        }

        if (totalMin >= avail && totalMin > 0) {
            for (let k = 0; k < active.length; k++) {
                out[active[k].i] = Math.max(0, avail * active[k].floor / totalMin);
            }
            return out;
        }

        for (let k = 0; k < active.length; k++) {
            out[active[k].i] = active[k].floor;
        }
        let remaining = avail - totalMin;
        let pool = [];
        for (let k = 0; k < active.length; k++) {
            const need = active[k].nat - active[k].floor;
            if (need > 0) pool.push({ i: active[k].i, need: need });
        }

        while (pool.length > 0 && remaining > 0) {
            const share = remaining / pool.length;
            let lockedAny = false;
            const nextPool = [];
            for (let k = 0; k < pool.length; k++) {
                if (pool[k].need <= share) {
                    out[pool[k].i] += pool[k].need;
                    remaining -= pool[k].need;
                    lockedAny = true;
                } else {
                    nextPool.push(pool[k]);
                }
            }
            if (!lockedAny) {
                for (let k = 0; k < pool.length; k++) {
                    out[pool[k].i] += Math.max(0, share);
                }
                break;
            }
            pool = nextPool;
        }
        return out;
    }

    readonly property real colHeight: Math.max(0, root.height - theme.shadowRoom - theme.shadowRoomBottom)
    readonly property real colWidth: Math.max(0, (root.width - theme.shadowRoom * 2 - theme.gaps) / 2)

    readonly property int leftVisCount: (vmBlock.visible ? 1 : 0)
        + (exitBlock.visible ? 1 : 0)
    readonly property real leftAvail: Math.max(0,
        colHeight - Math.max(0, leftVisCount - 1) * theme.gaps
    )
    readonly property var leftHeights: allocateHeights(
        [
            { visible: vmBlock.visible, natural: vmBlock.naturalHeight, min: vmBlock.minHeight },
            { visible: exitBlock.visible, natural: exitBlock.naturalHeight, min: 0 }
        ],
        leftAvail,
        [0, 1]
    )

    // Config blocks sit at indices 2 .. 1 + nBlocks of the right column's height list.
    readonly property int nBlocks: configBlocks.count
    readonly property var configBlockSpecs: {
        const out = [];
        for (let i = 0; i < nBlocks; i++) {
            const b = configBlocks.itemAt(i);
            out.push({ visible: Boolean(b && b.visible), natural: b ? b.naturalHeight : 0, min: 0 });
        }
        return out;
    }
    readonly property int rightVisCount: (gitBlock.visible ? 1 : 0)
        + (todoBlock.visible ? 1 : 0)
        + configBlockSpecs.filter(b => b.visible).length
        + (weatherBlock.visible ? 1 : 0)
        + (netBlock.visible ? 1 : 0)
    readonly property real rightAvail: Math.max(0,
        colHeight - Math.max(0, rightVisCount - 1) * theme.gaps
    )
    readonly property var rightHeights: allocateHeights(
        [
            { visible: gitBlock.visible, natural: gitBlock.naturalHeight, min: 0 },
            { visible: todoBlock.visible, natural: todoBlock.naturalHeight, min: 0 }
        ].concat(configBlockSpecs, [
            { visible: weatherBlock.visible, natural: weatherBlock.naturalHeight, min: 0 },
            { visible: netBlock.visible, natural: netBlock.naturalHeight, min: netBlock.minHeight }
        ]),
        rightAvail,
        [1].concat(configBlockSpecs.map((_, i) => 2 + i), [3 + nBlocks])
    )

    Row {
        anchors.fill: parent
        anchors.topMargin: theme.shadowRoom
        anchors.rightMargin: theme.shadowRoom
        anchors.bottomMargin: theme.shadowRoomBottom
        anchors.leftMargin: theme.shadowRoom
        spacing: theme.gaps

        // ── Left column ─────────────────────────────────────────────────────
        Column {
            id: leftCol
            width: root.colWidth
            height: root.colHeight
            spacing: theme.gaps

            // VMS (host + running/stopped VMs + pinned CPU & RAM graphs)
            DashBlock {
                id: vmBlock
                theme: root.theme
                title: "VMS"
                expandFooter: true
                aside: {
                    const n = (store.vmStatus.running && store.vmStatus.running.length) || 0;
                    return n > 0 ? (n + " active") : "host only";
                }
                width: leftCol.width
                height: root.leftHeights[0]
                visible: true

                // Fixed column widths so CPU, RAM and uptime line up across rows.
                TextMetrics { id: usageCpuWidth; font.family: theme.fontFamily; font.pixelSize: theme.fontSizePx; text: "100%" }
                TextMetrics { id: usageMemWidth; font.family: theme.fontFamily; font.pixelSize: theme.fontSizePx; text: "10.0G" }
                TextMetrics { id: usageUpWidth; font.family: theme.fontFamily; font.pixelSize: theme.fontSizePx; text: "10h59m" }

                RowGlitch {
                    theme: root.theme
                    changeStamp: store.gcStamp
                    width: parent.width
                    visible: store.gcStatus.count > 0

                    Text {
                        width: parent.width
                        text: "+" + store.gcStatus.count + " orphaned (shard gc)"
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fontSizePx
                        color: theme.color1
                    }
                }

                // Host row (non-VM CPU & RAM; doubles as legend swatch for host lines)
                Item {
                    width: parent.width
                    implicitHeight: hostRunRow.implicitHeight + 3

                    RowLayout {
                        id: hostRunRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 3
                        spacing: 6

                        Rectangle {
                            width: 3
                            height: Math.max(10, theme.fontSizePx)
                            radius: 1
                            color: theme.vmColor("host")
                            Layout.alignment: Qt.AlignVCenter
                        }
                        Text {
                            text: "host"
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            font.bold: true
                            color: theme.foreground
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                        Text {
                            text: (store.graphHist && store.graphHist.host_cpu_fmt) || ""
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: theme.color8
                            horizontalAlignment: Text.AlignRight
                            Layout.minimumWidth: usageCpuWidth.width
                        }
                        Text {
                            text: (store.graphHist && store.graphHist.ram_host_fmt) || ""
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: theme.color8
                            horizontalAlignment: Text.AlignRight
                            Layout.minimumWidth: usageMemWidth.width
                        }
                        Text {
                            text: ""
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            Layout.minimumWidth: usageUpWidth.width
                        }
                    }
                }

                Repeater {
                    model: store.vmStatus.running || []

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.vmStamps[modelData.name] || 0
                        width: parent.width

                        Item {
                            id: vmRunItem
                            width: parent.width
                            implicitHeight: vmRunRow.implicitHeight + 3

                            readonly property bool graphed: Boolean(
                                (store.activeCpuVms && store.activeCpuVms[modelData.name])
                                || (store.activeRamVms && store.activeRamVms[modelData.name])
                            )

                            RowLayout {
                                id: vmRunRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 3
                                spacing: 6

                                Rectangle {
                                    width: 3
                                    height: Math.max(10, theme.fontSizePx)
                                    radius: 1
                                    color: theme.vmColor(modelData.name)
                                    opacity: vmRunItem.graphed ? 1.0 : 0.4
                                    Layout.alignment: Qt.AlignVCenter
                                }
                                Text {
                                    text: modelData.name
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    font.bold: true
                                    color: theme.foreground
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                                Text {
                                    readonly property var use: store.vmUsage[modelData.name] || ({})
                                    text: use.cpu || ""
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: use.hot ? theme.color1 : theme.color8
                                    horizontalAlignment: Text.AlignRight
                                    Layout.minimumWidth: usageCpuWidth.width
                                }
                                Text {
                                    text: (store.vmUsage[modelData.name] || {}).mem || ""
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: theme.color8
                                    horizontalAlignment: Text.AlignRight
                                    Layout.minimumWidth: usageMemWidth.width
                                }
                                Text {
                                    text: (store.vmUsage[modelData.name] || {}).up || ""
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: theme.color8
                                    horizontalAlignment: Text.AlignRight
                                    Layout.minimumWidth: usageUpWidth.width
                                }
                            }
                        }
                    }
                }

                Repeater {
                    model: store.vmStatus.stopped || []

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.vmStamps[modelData.name] || 0
                        width: parent.width

                        Item {
                            width: parent.width
                            implicitHeight: vmStopRow.implicitHeight + 3

                            RowLayout {
                                id: vmStopRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 3
                                spacing: 6

                                Item { width: 3; height: 1 }
                                Text {
                                    text: modelData.name
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: theme.color8
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }

                // Pinned CPU & RAM multi-VM graphs (non-scrolling; expand into surplus height)
                footer: [
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        Layout.maximumHeight: 1
                        color: Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.22)
                    },
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Text {
                                text: "CPU"
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: true
                                font.letterSpacing: theme.fontSizePx * 0.06
                                color: theme.color4
                            }
                            Text {
                                text: "load " + store.loadavg + "  " + store.cpuThreads + "t  "
                                    + store.cpuAvg + "%  pk " + ((store.graphHist && store.graphHist.cpu_peak_fmt) || "20%")
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: true
                                color: theme.foreground
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignRight
                                elide: Text.ElideRight
                            }
                        }

                        HistoryGraph {
                            theme: root.theme
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.minimumHeight: theme.graphHeight + 4
                            series: root.coloredSeries(store.graphHist && store.graphHist.cpu_series, theme.walRevision, theme.focusOverride)
                        }
                    },
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Text {
                                text: "RAM"
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: true
                                font.letterSpacing: theme.fontSizePx * 0.06
                                color: theme.color4
                            }
                            Text {
                                text: ((store.graphHist && store.graphHist.ram_used_fmt) || "0M")
                                    + "/" + ((store.graphHist && store.graphHist.ram_total_fmt) || "0M")
                                    + " (" + ((store.graphHist && store.graphHist.ram_pct) || 0) + "%)  pk "
                                    + ((store.graphHist && store.graphHist.ram_peak_fmt) || "2.0G")
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: true
                                color: theme.foreground
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignRight
                                elide: Text.ElideRight
                            }
                        }

                        HistoryGraph {
                            theme: root.theme
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.minimumHeight: theme.graphHeight + 4
                            series: root.coloredSeries(store.graphHist && store.graphHist.ram_series, theme.walRevision, theme.focusOverride)
                        }
                    }
                ]
            }

            // EXIT NODES
            DashBlock {
                id: exitBlock
                theme: root.theme
                title: "EXIT NODES"
                width: leftCol.width
                height: root.leftHeights[1]
                visible: (store.routerStats.current !== "") || (store.vmStatus.running && store.vmStatus.running.length > 0) || (store.gcStatus.count > 0)

                Text {
                    visible: store.wgNodes.length === 0 && !store.routerStats.corp
                    text: "none active"
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fontSizePx
                    color: theme.color8
                }

                Item {
                    visible: !!store.routerStats.corp
                    width: parent.width
                    implicitHeight: visible ? (corpRow.implicitHeight + 4) : 0

                    RowLayout {
                        id: corpRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 4
                        spacing: 6

                        Text {
                            text: "corp"
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            font.bold: true
                            color: (store.routerStats.corp && store.routerStats.corp.up) ? theme.foreground : theme.color1
                        }
                        Text {
                            text: {
                                const c = store.routerStats.corp;
                                if (!c) return "";
                                if (!c.up) return (c.iface || "tailscale0") + " down";
                                if (c.mode === "exit-node") return "exit node";
                                return (c.networks && c.networks.length > 0) ? c.networks.join(", ") : "no nets";
                            }
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: (store.routerStats.corp && store.routerStats.corp.up) ? theme.color6 : theme.color1
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignRight
                            elide: Text.ElideRight
                        }
                    }
                }

                Repeater {
                    model: store.wgNodes

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.wgStamps[modelData.vm] || 0
                        width: parent.width

                        Item {
                            id: nodeWrap
                            width: parent.width
                            implicitHeight: nodeCol.implicitHeight + 6
                            height: implicitHeight

                            readonly property string netKey: modelData.net || modelData.vm
                            readonly property bool toggling: store.togglingVpnNet === netKey
                            readonly property string stateKey: modelData.vpn === "on" ? modelData.class : modelData.vpn
                            readonly property color stateCol: toggling ? theme.color4 : theme.nodeColor(stateKey)

                            Rectangle {
                                anchors.fill: parent
                                anchors.topMargin: 2
                                radius: theme.panelRadius
                                color: (nodeMouse.containsMouse || nodeWrap.toggling)
                                    ? Qt.rgba(theme.color4.r, theme.color4.g, theme.color4.b, nodeMouse.pressed ? 0.18 : 0.08)
                                    : "transparent"
                            }

                            Column {
                                id: nodeCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 4
                                spacing: 1

                                RowLayout {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        text: modelData.vm
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        font.bold: true
                                        color: (nodeMouse.containsMouse || nodeWrap.toggling)
                                            ? theme.color4
                                            : (modelData.vpn === "off" ? theme.color8 : theme.foreground)
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: nodeWrap.toggling
                                            ? (modelData.vpn === "on" ? "turning off..." : "turning on...")
                                            : (modelData.vpn === "on"
                                                ? (modelData.location || modelData.endpoint || "vpn on")
                                                : (modelData.vpn === "blocked" ? "blocked" : "vpn off, direct"))
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        color: nodeWrap.stateCol
                                    }
                                }

                                Text {
                                    width: parent.width
                                    text: (modelData.location === modelData.endpoint || !modelData.endpoint ? "" : (modelData.endpoint + "   "))
                                        + modelData.age + "   rx " + modelData.rx + "  tx " + modelData.tx
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: theme.color8
                                    elide: Text.ElideRight
                                }
                            }

                            MouseArea {
                                id: nodeMouse
                                anchors.fill: parent
                                z: 1
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: store.toggleVpn(nodeWrap.netKey, modelData.vpn)

                                ToolTip.visible: containsMouse
                                ToolTip.delay: 400
                                ToolTip.text: modelData.vpn === "on"
                                    ? ("click: route " + modelData.vm + " direct (VPN off)")
                                    : ("click: route " + modelData.vm + " through its exit node")
                            }
                        }
                    }
                }
            }
        }

        // ── Right column ────────────────────────────────────────────────────
        Column {
            id: rightCol
            width: root.colWidth
            height: root.colHeight
            spacing: theme.gaps

            // GIT
            DashBlock {
                id: gitBlock
                theme: root.theme
                title: "GIT"
                aside: {
                    let n = 0;
                    for (let i = 0; i < store.gitRepos.length; i++) {
                        if (store.gitRepos[i].state !== "clean") n++;
                    }
                    return n + " need attention";
                }
                width: rightCol.width
                height: root.rightHeights[0]
                visible: store.gitRepos.length > 0

                Repeater {
                    model: store.gitRepos

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.gitStamps[modelData.name] || 0
                        width: parent.width

                        Item {
                            width: parent.width
                            implicitHeight: gitCol.implicitHeight + 4

                            Column {
                                id: gitCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 4
                                spacing: 0

                                RowLayout {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        text: modelData.name
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        font.bold: modelData.state !== "missing"
                                        color: modelData.state === "clean" ? theme.foreground : theme.gitColor(modelData.state)
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: modelData.branch || ""
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        color: theme.color8
                                    }
                                }

                                Text {
                                    width: parent.width
                                    text: modelData.summary || ""
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: modelData.state === "conflict" ? theme.color1 : theme.color8
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }
            }

            // TODO
            DashBlock {
                id: todoBlock
                theme: root.theme
                title: "TODO"
                aside: {
                    if (store.todos.length === 0) return "";
                    let open = 0;
                    for (let i = 0; i < store.todos.length; i++) {
                        if (!store.todos[i].done) open++;
                    }
                    return open + " open";
                }
                width: rightCol.width
                height: root.rightHeights[1]

                Text {
                    visible: store.todos.length === 0
                    text: "nothing to do"
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fontSizePx
                    color: theme.color8
                }

                Repeater {
                    model: store.todos

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.todoStamps[String(modelData.i)] || 0
                        width: parent.width

                        Item {
                            width: parent.width
                            implicitHeight: todoRow.implicitHeight + 3

                            MouseArea {
                                id: todoMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: store.toggleTodo(modelData.i)
                            }

                            RowLayout {
                                id: todoRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 3
                                spacing: 6

                                Text {
                                    text: modelData.done ? "[x]" : "[ ]"
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    color: modelData.done ? theme.color8 : theme.color4
                                    Layout.alignment: Qt.AlignTop
                                }
                                Text {
                                    text: modelData.text || ""
                                    font.family: theme.fontFamily
                                    font.pixelSize: theme.fontSizePx
                                    font.strikeout: Boolean(modelData.done)
                                    color: todoMouse.containsMouse
                                        ? theme.color4
                                        : (modelData.done ? theme.color8 : theme.foreground)
                                    wrapMode: Text.WordWrap
                                    Layout.fillWidth: true
                                }
                            }
                        }
                    }
                }
            }

            // Config blocks (hydrix.quickshell.dashboard.blocks)
            Repeater {
                id: configBlocks
                model: theme.blocks

                DashBlock {
                    id: configBlock
                    required property var modelData
                    required property int index
                    readonly property var blockData: store.blocks[modelData.name] || null
                    readonly property var items: (blockData && blockData.items) || []
                    theme: root.theme
                    title: modelData.title || ""
                    aside: (blockData && blockData.aside) || ""
                    width: rightCol.width
                    height: root.rightHeights[2 + index] || 0
                    visible: Boolean(blockData) && blockData.visible !== false

                    Text {
                        visible: configBlock.items.length === 0 && Boolean(configBlock.blockData && configBlock.blockData.empty)
                        text: (configBlock.blockData && configBlock.blockData.empty) || ""
                        font.family: theme.fontFamily
                        font.pixelSize: theme.fontSizePx
                        color: theme.color8
                    }

                    Repeater {
                        model: configBlock.items

                        RowGlitch {
                            id: blockRow
                            required property var modelData
                            theme: root.theme
                            changeStamp: (store.blockStamps[configBlock.modelData.name] || {})[store.blockKey(blockRow.modelData)] || 0
                            width: parent.width

                            Item {
                                width: parent.width
                                implicitHeight: rowCol.implicitHeight + 6

                                Column {
                                    id: rowCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 6
                                    spacing: 0

                                    RowLayout {
                                        width: parent.width
                                        spacing: 6

                                        Text {
                                            text: blockRow.modelData.label || ""
                                            font.family: theme.fontFamily
                                            font.pixelSize: theme.fontSizePx
                                            font.bold: true
                                            color: theme.color4
                                            Layout.fillWidth: true
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            text: blockRow.modelData.when || ""
                                            font.family: theme.fontFamily
                                            font.pixelSize: theme.fontSizePx
                                            color: theme.color8
                                        }
                                    }

                                    Text {
                                        visible: (blockRow.modelData.title || "") !== ""
                                        width: parent.width
                                        text: blockRow.modelData.title || ""
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        color: theme.foreground
                                        wrapMode: Text.WordWrap
                                    }

                                    Text {
                                        visible: (blockRow.modelData.text || "") !== ""
                                        width: parent.width
                                        text: blockRow.modelData.text || ""
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        color: theme.color8
                                        wrapMode: Text.WordWrap
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // WEATHER
            DashBlock {
                id: weatherBlock
                theme: root.theme
                title: "WEATHER"
                aside: (store.weather && store.weather.stale) ? "offline" : ""
                width: rightCol.width
                height: root.rightHeights[2 + root.nBlocks]
                visible: Boolean(store.weather && store.weather.locations && store.weather.locations.length > 0)

                Repeater {
                    model: (store.weather && store.weather.locations) || []

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.wxStamps[modelData.name] || 0
                        width: parent.width

                        Item {
                            width: parent.width
                            implicitHeight: wxCol.implicitHeight + 6

                            Column {
                                id: wxCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 6
                                spacing: 2

                                RowLayout {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        text: modelData.name || ""
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        font.bold: true
                                        color: theme.foreground
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: modelData.desc || ""
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        color: theme.wxColor(modelData.class)
                                    }
                                    Text {
                                        text: modelData.temp || ""
                                        font.family: theme.fontFamily
                                        font.pixelSize: theme.fontSizePx
                                        font.bold: true
                                        color: theme.foreground
                                    }
                                }

                                RowLayout {
                                    width: parent.width
                                    spacing: 0

                                    Repeater {
                                        model: modelData.days || []

                                        Column {
                                            id: dayCol
                                            required property var modelData
                                            Layout.fillWidth: true
                                            Layout.preferredWidth: 1
                                            spacing: 0

                                            readonly property int hAlign: dayCol.modelData.align === "start"
                                                ? Qt.AlignLeft
                                                : (dayCol.modelData.align === "end" ? Qt.AlignRight : Qt.AlignHCenter)

                                            Text {
                                                width: parent.width
                                                text: dayCol.modelData.day || ""
                                                font.family: theme.fontFamily
                                                font.pixelSize: theme.fontSizePx
                                                color: theme.color8
                                                horizontalAlignment: dayCol.hAlign
                                            }

                                            Item {
                                                width: parent.width
                                                implicitHeight: dayRow.implicitHeight

                                                Row {
                                                    id: dayRow
                                                    spacing: 4
                                                    anchors.left: dayCol.hAlign === Qt.AlignLeft ? parent.left : undefined
                                                    anchors.right: dayCol.hAlign === Qt.AlignRight ? parent.right : undefined
                                                    anchors.horizontalCenter: dayCol.hAlign === Qt.AlignHCenter ? parent.horizontalCenter : undefined

                                                    Text {
                                                        text: (dayCol.modelData.hi || "") + "/" + (dayCol.modelData.lo || "")
                                                        font.family: theme.fontFamily
                                                        font.pixelSize: theme.fontSizePx
                                                        color: theme.wxColor(dayCol.modelData.class)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // NETWORK (WAN + active VM bridges sorted alphabetically + pinned TRAFFIC graph; no glitch)
            DashBlock {
                id: netBlock
                theme: root.theme
                title: "NETWORK"
                expandFooter: true
                aside: store.routerStats.current || ""
                width: rightCol.width
                height: root.rightHeights[3 + root.nBlocks]
                visible: ((store.routerStats.current || "") !== "")
                    || Boolean(store.netStats && store.netStats.wan && store.netStats.wan.iface !== "")

                // Show active bridges (running VMs + any bridge with live or 2-minute window traffic),
                // sorted alphabetically.
                readonly property var activeBridges: {
                    const raw = (store.netStats && store.netStats.vms) || [];
                    const runList = (store.vmStatus && store.vmStatus.running) || [];
                    const runningSet = {};
                    for (let i = 0; i < runList.length; i++) {
                        runningSet[runList[i].name] = true;
                    }
                    const out = [];
                    for (let i = 0; i < raw.length; i++) {
                        const item = raw[i];
                        const key = item.key || item.vm || "";
                        const isGraphed = Boolean(store.activeNetVms && store.activeNetVms[key]);
                        const hasRate = (Number(item.rate) || 0) > 0;
                        const isRunning = Boolean(runningSet[key]);
                        if (isRunning || isGraphed || hasRate) {
                            out.push(item);
                        }
                    }
                    out.sort(function(a, b) {
                        return String(a.vm || "").localeCompare(String(b.vm || ""));
                    });
                    return out;
                }

                Text {
                    visible: (store.routerStats.pending || 0) > 0
                    text: "+" + store.routerStats.pending + " unsaved"
                    font.family: theme.fontFamily
                    font.pixelSize: theme.fontSizePx
                    color: theme.color1
                }

                Item {
                    width: parent.width
                    implicitHeight: netHdrRow.implicitHeight + 2

                    RowLayout {
                        id: netHdrRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 2
                        spacing: 6

                        Item { Layout.fillWidth: true }
                        Text {
                            text: "down"
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: theme.color8
                            Layout.minimumWidth: 70
                            horizontalAlignment: Text.AlignRight
                        }
                        Text {
                            text: "up"
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: theme.color8
                            Layout.minimumWidth: 70
                            horizontalAlignment: Text.AlignRight
                        }
                    }
                }

                Item {
                    width: parent.width
                    implicitHeight: wanRow.implicitHeight + 4

                    RowLayout {
                        id: wanRow
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.topMargin: 4
                        spacing: 6

                        Item { width: 3; height: 1 }
                        Text {
                            text: (store.netStats.wan && store.netStats.wan.iface) || ""
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            font.bold: true
                            color: theme.foreground
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                        Text {
                            text: (store.netStats.wan && store.netStats.wan.down) || ""
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: theme.color8
                            Layout.minimumWidth: 70
                            horizontalAlignment: Text.AlignRight
                        }
                        Text {
                            text: (store.netStats.wan && store.netStats.wan.up) || ""
                            font.family: theme.fontFamily
                            font.pixelSize: theme.fontSizePx
                            color: theme.color8
                            Layout.minimumWidth: 70
                            horizontalAlignment: Text.AlignRight
                        }
                    }
                }

                Repeater {
                    model: netBlock.activeBridges

                    Item {
                        id: netRowItem
                        required property var modelData
                        width: parent.width
                        implicitHeight: netRow.implicitHeight + 3

                        readonly property string vmKey: modelData.key || modelData.vm || ""
                        readonly property bool graphed: Boolean(store.activeNetVms && store.activeNetVms[vmKey])

                        RowLayout {
                            id: netRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.topMargin: 3
                            spacing: 6

                            Rectangle {
                                width: 3
                                height: Math.max(10, theme.fontSizePx)
                                radius: 1
                                color: theme.vmColor(netRowItem.vmKey)
                                opacity: netRowItem.graphed ? 1.0 : 0.3
                                Layout.alignment: Qt.AlignVCenter
                            }
                            Text {
                                text: modelData.vm
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: netRowItem.graphed
                                color: theme.foreground
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            Text {
                                text: modelData.down
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                color: theme.color8
                                Layout.minimumWidth: 70
                                horizontalAlignment: Text.AlignRight
                            }
                            Text {
                                text: modelData.up
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                color: theme.color8
                                Layout.minimumWidth: 70
                                horizontalAlignment: Text.AlignRight
                            }
                        }
                    }
                }

                // Pinned TRAFFIC multi-VM graph (non-scrolling; expands into surplus height)
                footer: [
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 1
                        Layout.maximumHeight: 1
                        color: Qt.rgba(theme.color8.r, theme.color8.g, theme.color8.b, 0.22)
                    },
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        spacing: 3

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Text {
                                text: "TRAFFIC"
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: true
                                font.letterSpacing: theme.fontSizePx * 0.06
                                color: theme.color4
                            }
                            Text {
                                text: ((store.netStats && store.netStats.total_fmt) || "0B/s")
                                    + "  pk " + ((store.graphHist && store.graphHist.net_peak) || "0B/s")
                                font.family: theme.fontFamily
                                font.pixelSize: theme.fontSizePx
                                font.bold: true
                                color: theme.foreground
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignRight
                                elide: Text.ElideRight
                            }
                        }

                        HistoryGraph {
                            theme: root.theme
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            Layout.minimumHeight: theme.graphHeight + 4
                            series: root.coloredSeries(store.graphHist && store.graphHist.net_series, theme.walRevision, theme.focusOverride)
                        }
                    }
                ]
            }
        }
    }
}
