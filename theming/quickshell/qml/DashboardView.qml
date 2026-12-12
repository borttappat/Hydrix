import QtQuick
import QtQuick.Layouts
import QtQuick.Controls

// Two-column dashboard mirroring modules/eww.nix.
// Left:  VMS, EXIT NODES, NETWORK, TRAFFIC
// Right: GIT, TODO, PHONE, WEATHER, CPU
Item {
    id: root

    required property var theme
    required property var store

    // Max-min fair height allocation ("water-filling") for scrollable blocks.
    // Short blocks take only their natural content height and donate unused
    // space to fuller blocks; when multiple blocks are full they split the
    // remaining space equally and scroll cleanly. When everything fits, any
    // surplus goes to the fullest preferred block so fixed bottom graphs stay
    // flush with the bottom margin.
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
        for (let i = 0; i < n; i++) {
            if (!specs[i].visible) continue;
            const nat = Math.max(0, specs[i].natural);
            active.push({ i: i, nat: nat });
            totalNat += nat;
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

        let remaining = avail;
        let pool = active.slice();
        while (pool.length > 0) {
            const share = remaining / pool.length;
            let lockedAny = false;
            const nextPool = [];
            for (let k = 0; k < pool.length; k++) {
                if (pool[k].nat <= share) {
                    out[pool[k].i] = pool[k].nat;
                    remaining -= pool[k].nat;
                    lockedAny = true;
                } else {
                    nextPool.push(pool[k]);
                }
            }
            if (!lockedAny) {
                for (let k = 0; k < pool.length; k++) {
                    out[pool[k].i] = Math.max(0, share);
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
        + (netBlock.visible ? 1 : 0)
        + (trafficBlock.visible ? 1 : 0)
    readonly property real leftAvail: Math.max(0,
        colHeight
        - (trafficBlock.visible ? trafficBlock.implicitHeight : 0)
        - Math.max(0, leftVisCount - 1) * theme.gaps
    )
    readonly property var leftHeights: allocateHeights(
        [
            { visible: vmBlock.visible, natural: vmBlock.naturalHeight },
            { visible: exitBlock.visible, natural: exitBlock.naturalHeight },
            { visible: netBlock.visible, natural: netBlock.naturalHeight }
        ],
        leftAvail,
        [0, 1]
    )

    readonly property int rightVisCount: (gitBlock.visible ? 1 : 0)
        + (todoBlock.visible ? 1 : 0)
        + (phoneBlock.visible ? 1 : 0)
        + (weatherBlock.visible ? 1 : 0)
        + (cpuBlock.visible ? 1 : 0)
    readonly property real rightAvail: Math.max(0,
        colHeight
        - (cpuBlock.visible ? cpuBlock.implicitHeight : 0)
        - Math.max(0, rightVisCount - 1) * theme.gaps
    )
    readonly property var rightHeights: allocateHeights(
        [
            { visible: gitBlock.visible, natural: gitBlock.naturalHeight },
            { visible: todoBlock.visible, natural: todoBlock.naturalHeight },
            { visible: phoneBlock.visible, natural: phoneBlock.naturalHeight },
            { visible: weatherBlock.visible, natural: weatherBlock.naturalHeight }
        ],
        rightAvail,
        [1, 2]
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

            // VMS
            DashBlock {
                id: vmBlock
                theme: root.theme
                title: "VMS"
                width: leftCol.width
                height: root.leftHeights[0]
                visible: (store.vmStatus.running && store.vmStatus.running.length > 0) || (store.gcStatus.count > 0)

                // Fixed column widths so CPU, RAM and uptime line up across rows.
                TextMetrics { id: usageCpuWidth; font.family: theme.fontFamily; font.pointSize: theme.fontSize; text: "100%" }
                TextMetrics { id: usageMemWidth; font.family: theme.fontFamily; font.pointSize: theme.fontSize; text: "10.0G" }
                TextMetrics { id: usageUpWidth; font.family: theme.fontFamily; font.pointSize: theme.fontSize; text: "10h59m" }

                RowGlitch {
                    theme: root.theme
                    changeStamp: store.gcStamp
                    width: parent.width
                    visible: store.gcStatus.count > 0

                    Text {
                        width: parent.width
                        text: "+" + store.gcStatus.count + " orphaned (shard gc)"
                        font.family: theme.fontFamily
                        font.pointSize: theme.fontSize
                        color: theme.color1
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
                            width: parent.width
                            implicitHeight: vmRunRow.implicitHeight + 3

                            RowLayout {
                                id: vmRunRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 3
                                spacing: 6

                                Text {
                                    text: "●"
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.color2
                                    Layout.minimumWidth: 14
                                }
                                Text {
                                    text: modelData.name
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    font.bold: true
                                    color: theme.foreground
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                                Text {
                                    readonly property var use: store.vmUsage[modelData.name] || ({})
                                    text: use.cpu || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: use.hot ? theme.color1 : theme.color8
                                    horizontalAlignment: Text.AlignRight
                                    Layout.minimumWidth: usageCpuWidth.width
                                }
                                Text {
                                    text: (store.vmUsage[modelData.name] || {}).mem || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.color8
                                    horizontalAlignment: Text.AlignRight
                                    Layout.minimumWidth: usageMemWidth.width
                                }
                                Text {
                                    text: (store.vmUsage[modelData.name] || {}).up || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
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

                                Text {
                                    text: "○"
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.color8
                                    Layout.minimumWidth: 14
                                }
                                Text {
                                    text: modelData.name
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.color8
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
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
                    font.pointSize: theme.fontSize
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
                            text: (store.routerStats.corp && store.routerStats.corp.up) ? "●" : "○"
                            font.family: theme.fontFamily
                            font.pointSize: theme.fontSize
                            color: (store.routerStats.corp && store.routerStats.corp.up) ? theme.color2 : theme.color1
                            Layout.minimumWidth: 14
                        }
                        Text {
                            text: "corp"
                            font.family: theme.fontFamily
                            font.pointSize: theme.fontSize
                            font.bold: true
                            color: theme.foreground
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
                            font.pointSize: theme.fontSize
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
                            implicitHeight: nodeCol.implicitHeight + 4

                            readonly property string stateKey: modelData.vpn === "on" ? modelData.class : modelData.vpn
                            readonly property color stateCol: theme.nodeColor(stateKey)

                            MouseArea {
                                id: nodeMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: store.toggleVpn(modelData.vm, modelData.vpn)

                                ToolTip.visible: containsMouse
                                ToolTip.delay: 400
                                ToolTip.text: modelData.vpn === "on"
                                    ? ("click: route " + modelData.vm + " direct (VPN off)")
                                    : ("click: route " + modelData.vm + " through its exit node")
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
                                        text: (modelData.vpn === "on" && modelData.class === "active") ? "●" : "○"
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: nodeWrap.stateCol
                                        Layout.minimumWidth: 14
                                    }
                                    Text {
                                        text: modelData.vm
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        font.bold: true
                                        color: nodeMouse.containsMouse ? theme.color4 : (modelData.vpn === "off" ? theme.color8 : theme.foreground)
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: modelData.vpn === "on"
                                            ? modelData.location
                                            : (modelData.vpn === "blocked" ? "blocked" : "vpn off · direct")
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: nodeWrap.stateCol
                                    }
                                }

                                Text {
                                    width: parent.width
                                    text: (modelData.location === modelData.endpoint ? "" : (modelData.endpoint + "   "))
                                        + modelData.age + "   " + modelData.rx + "↓  " + modelData.tx + "↑  total"
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.color8
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }
            }

            // NETWORK (no glitch)
            DashBlock {
                id: netBlock
                theme: root.theme
                title: "NETWORK"
                aside: store.routerStats.current || ""
                width: leftCol.width
                height: root.leftHeights[2]
                visible: (store.routerStats.current || "") !== ""

                Text {
                    visible: (store.routerStats.pending || 0) > 0
                    text: "+" + store.routerStats.pending + " unsaved"
                    font.family: theme.fontFamily
                    font.pointSize: theme.fontSize
                    color: theme.color1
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

                        Text {
                            text: (store.netStats.wan && store.netStats.wan.iface) || ""
                            font.family: theme.fontFamily
                            font.pointSize: theme.fontSize
                            font.bold: true
                            color: theme.foreground
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                        Text {
                            text: ((store.netStats.wan && store.netStats.wan.down) || "") + "↓"
                            font.family: theme.fontFamily
                            font.pointSize: theme.fontSize
                            color: theme.color8
                            Layout.minimumWidth: 70
                            horizontalAlignment: Text.AlignRight
                        }
                        Text {
                            text: ((store.netStats.wan && store.netStats.wan.up) || "") + "↑"
                            font.family: theme.fontFamily
                            font.pointSize: theme.fontSize
                            color: theme.color8
                            Layout.minimumWidth: 70
                            horizontalAlignment: Text.AlignRight
                        }
                    }
                }

                Repeater {
                    model: (store.netStats && store.netStats.vms) || []

                    Item {
                        required property var modelData
                        width: parent.width
                        implicitHeight: netRow.implicitHeight + 3

                        RowLayout {
                            id: netRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.topMargin: 3
                            spacing: 6

                            Text {
                                text: modelData.vm
                                font.family: theme.fontFamily
                                font.pointSize: theme.fontSize
                                color: theme.foreground
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            Text {
                                text: modelData.down + "↓"
                                font.family: theme.fontFamily
                                font.pointSize: theme.fontSize
                                color: theme.color8
                                Layout.minimumWidth: 70
                                horizontalAlignment: Text.AlignRight
                            }
                            Text {
                                text: modelData.up + "↑"
                                font.family: theme.fontFamily
                                font.pointSize: theme.fontSize
                                color: theme.color8
                                Layout.minimumWidth: 70
                                horizontalAlignment: Text.AlignRight
                            }
                        }
                    }
                }
            }

            // TRAFFIC (no glitch)
            DashBlock {
                id: trafficBlock
                theme: root.theme
                title: "TRAFFIC"
                aside: "all " + ((store.netStats && store.netStats.vms) ? store.netStats.vms.length : 0)
                    + " bridges, down + up · " + ((store.netStats && store.netStats.total_fmt) || "0B/s")
                    + " · peak " + ((store.graphHist && store.graphHist.net_peak) || "0B/s")
                scrollable: false
                width: leftCol.width
                height: implicitHeight
                visible: Boolean(store.netStats && store.netStats.wan && store.netStats.wan.iface !== "")

                HistoryGraph {
                    theme: root.theme
                    width: parent.width
                    values: (store.graphHist && store.graphHist.net) || []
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
                                        text: modelData.state === "clean" ? "●" : (modelData.state === "missing" ? "○" : "◆")
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: theme.gitColor(modelData.state)
                                        Layout.minimumWidth: 14
                                    }
                                    Text {
                                        text: modelData.name
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        font.bold: modelData.state !== "missing"
                                        color: modelData.state === "missing" ? theme.color8 : theme.foreground
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: modelData.branch || ""
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: theme.color8
                                    }
                                }

                                Text {
                                    width: parent.width - 20
                                    x: 20
                                    text: modelData.summary || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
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
                    font.pointSize: theme.fontSize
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
                                    text: modelData.done ? "●" : "○"
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: modelData.done ? theme.color8 : theme.color4
                                    Layout.minimumWidth: 14
                                    Layout.alignment: Qt.AlignTop
                                }
                                Text {
                                    text: modelData.text || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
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

            // PHONE
            DashBlock {
                id: phoneBlock
                theme: root.theme
                title: "PHONE"
                aside: !store.phone.paired
                    ? "not paired"
                    : (!store.phone.connected
                        ? "offline"
                        : ((store.phone.total || 0) === 0 ? "" : (store.phone.total + " unread")))
                width: rightCol.width
                height: root.rightHeights[2]
                visible: Boolean(store.phone && store.phone.up)

                Text {
                    visible: Boolean(store.phone.connected && (store.phone.total || 0) === 0)
                    text: "no notifications"
                    font.family: theme.fontFamily
                    font.pointSize: theme.fontSize
                    color: theme.color8
                }

                Repeater {
                    model: (store.phone && store.phone.items) || []

                    RowGlitch {
                        required property var modelData
                        theme: root.theme
                        changeStamp: store.phoneStamps[store.phoneKey(modelData)] || 0
                        width: parent.width

                        Item {
                            width: parent.width
                            implicitHeight: phoneCol.implicitHeight + 6

                            Column {
                                id: phoneCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.topMargin: 6
                                spacing: 0

                                RowLayout {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        text: modelData.app || ""
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        font.bold: true
                                        color: theme.color4
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: modelData.when || ""
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: theme.color8
                                    }
                                }

                                Text {
                                    visible: (modelData.title || "") !== ""
                                    width: parent.width
                                    text: modelData.title || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.foreground
                                    wrapMode: Text.WordWrap
                                }

                                Text {
                                    visible: (modelData.text || "") !== ""
                                    width: parent.width
                                    text: modelData.text || ""
                                    font.family: theme.fontFamily
                                    font.pointSize: theme.fontSize
                                    color: theme.color8
                                    wrapMode: Text.WordWrap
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
                height: root.rightHeights[3]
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
                                        font.pointSize: theme.fontSize
                                        font.bold: true
                                        color: theme.foreground
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        text: modelData.desc || ""
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: theme.color8
                                    }
                                    Text {
                                        text: modelData.icon || ""
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
                                        color: theme.wxColor(modelData.class)
                                    }
                                    Text {
                                        text: modelData.temp || ""
                                        font.family: theme.fontFamily
                                        font.pointSize: theme.fontSize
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
                                                font.pointSize: theme.fontSize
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
                                                        text: dayCol.modelData.icon || ""
                                                        font.family: theme.fontFamily
                                                        font.pointSize: theme.fontSize
                                                        color: theme.wxColor(dayCol.modelData.class)
                                                    }
                                                    Text {
                                                        text: (dayCol.modelData.hi || "") + "/" + (dayCol.modelData.lo || "")
                                                        font.family: theme.fontFamily
                                                        font.pointSize: theme.fontSize
                                                        color: theme.color8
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

            // CPU (no glitch)
            DashBlock {
                id: cpuBlock
                theme: root.theme
                title: "CPU"
                aside: "load " + store.loadavg + " · " + store.cpuThreads + " threads · " + store.cpuAvg + "%"
                scrollable: false
                width: rightCol.width
                height: implicitHeight

                HistoryGraph {
                    theme: root.theme
                    width: parent.width
                    values: (store.graphHist && store.graphHist.cpu) || []
                }
            }
        }
    }
}
