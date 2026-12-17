import QtQuick
import QtQuick.Effects

// Mirrors the glitching hyprlock lockscreen: clock and date stacked above the
// password field, all three bursting in turn (Glitch.qml). The field follows
// hyprlock 0.9's: outline drawn outside the box, dots sized and spaced like its
// defaults, its default animations (800 ms on the hyprutils "default" bezier,
// field colors 800 ms linear). hyprlock font sizes are points (pango at 96
// dpi), hence pt(). Session and power options sit under the field, hidden
// until Tab.
Rectangle {
    id: root
    width: 1280
    height: 800
    color: "black"

    // ── config helpers (SDDM config values arrive as strings) ─────────
    function cfgS(k, d) { var v = config[k]; return (v === undefined || v === null || v === "") ? d : String(v) }
    function cfgN(k, d) { var v = parseFloat(cfgS(k, "")); return isNaN(v) ? d : v }
    function cfgB(k, d) { var v = cfgS(k, ""); return v === "" ? d : (v === "true" || v === "1") }

    // scale is in physical pixels; dividing by the window's pixel ratio keeps
    // sizes identical whether Qt runs unscaled (Weston) or scaled (preview
    // window under Hyprland)
    readonly property real s: cfgN("scale", 1.0) / Screen.devicePixelRatio
    function pt(p) { return p * 4 / 3 * s }

    readonly property bool preview: cfgB("preview", false)
    readonly property color cBg: cfgS("bg", "#000000")
    readonly property color cFg: cfgS("fg", "#dfdfdf")
    readonly property color cAccent: cfgS("accent", "#5EA4B8")
    readonly property color cWrong: cfgS("wrong", "#cc241d")
    readonly property string fontName: cfgS("font", "monospace")
    readonly property real fieldW: cfgN("fieldWidth", 300) * s
    readonly property real fieldH: cfgN("fieldHeight", 55) * s
    readonly property real outline: cfgN("border", 2) * s
    readonly property real rounding: cfgN("rounding", 2) * s

    // glitch look shared with the lockscreen (hydrix.sddm.glitch): text color,
    // ghosts, blocks; text heights in physical px like the hyprlock images
    readonly property color gText: cfgS("glitchText", cAccent)
    readonly property color gSplit: cfgS("glitchSplit", cAccent)
    readonly property color gSplit2: cfgS("glitchSplit2", cWrong)
    readonly property color gBlock: cfgS("glitchBlock", cAccent)
    readonly property color gBlock2: cfgS("glitchBlock2", cAccent)
    readonly property string gFont: cfgS("glitchFont", fontName)
    readonly property real gKerning: cfgN("glitchKerningEm", 0)
    readonly property int gFrames: cfgN("glitchFrames", 0)
    readonly property int gFrameMs: cfgN("glitchFrameMs", 40)
    readonly property int lockEvery: cfgN("lockIntervalMs", 3000)
    readonly property int lockJitter: cfgN("lockJitterMs", 1000)

    readonly property var easeDefault: [0.0, 0.75, 0.15, 1.0, 1.0, 1.0]
    readonly property int animMs: 800

    readonly property bool capsLock: typeof keyboard !== "undefined" && keyboard !== null && keyboard.capsLock

    // idle | verify | fail. fail clears after 2 s or on the next key, like
    // hyprlock's general:fail_timeout.
    property string state_: "idle"

    // ── users / sessions ─────────────────────────────────────────────
    property int userIdx: Math.max(0, userModel.lastIndex)
    // the last session when the menu offers it, else the first it offers
    property int sessionIdx: content.pickSession(sessionModel.lastIndex)
    Repeater { id: users; model: userModel; delegate: Item { required property string name } }
    function userAt(i) { return users.count > 0 && users.itemAt(i) ? users.itemAt(i).name : "" }

    // hyprlock has no user field: it only appears when no user is known, or
    // on Up/Shift+Tab from the password field.
    property bool askUser: false

    function doLogin() {
        if (state_ === "verify") return
        if (userField.input.text === "") { askUser = true; userField.input.forceActiveFocus(); return }
        state_ = "verify"
        failTimer.stop()
        if (preview) previewTimer.start()
        else sddm.login(userField.input.text, pwField.input.text, sessionIdx)
    }
    function fail() {
        state_ = "fail"
        pwField.input.text = ""
        pwField.input.forceActiveFocus()
        pwGlitch.burst()
        failTimer.restart()
    }
    property bool optionsOpen: false
    function toggleOptions() {
        optionsOpen = !optionsOpen
        if (optionsOpen) {
            hint.hide(); options.show()
            content.optIdx = Math.max(0, content.offered.indexOf(sessionIdx))
            optKeys.forceActiveFocus()
        } else {
            options.hide(); hint.show()
            pwField.input.forceActiveFocus()
        }
    }
    function clearFail() { if (state_ === "fail") { state_ = "idle"; failTimer.stop() } }

    Timer { id: previewTimer; interval: 900; onTriggered: root.fail() }
    Timer { id: failTimer; interval: 2000; onTriggered: root.clearFail() }
    Connections {
        target: sddm
        function onLoginFailed() { root.fail() }
        function onLoginSucceeded() { fadeOut.start() }
    }

    // hidden like hyprlock's hide_cursor until the mouse moves, so the
    // options stay clickable
    property bool cursorShown: false
    MouseArea {
        anchors.fill: parent
        z: 10
        enabled: !root.cursorShown
        acceptedButtons: Qt.NoButton
        hoverEnabled: true
        cursorShape: Qt.BlankCursor
        onPositionChanged: root.cursorShown = true
    }

    Item {
        id: content
        anchors.fill: parent

        NumberAnimation on opacity {
            from: 0; to: 1; duration: root.animMs
            easing.type: Easing.Bezier; easing.bezierCurve: root.easeDefault
        }
        NumberAnimation {
            id: fadeOut
            target: content; property: "opacity"; to: 0; duration: root.animMs
            easing.type: Easing.Bezier; easing.bezierCurve: root.easeDefault
        }

        // ── background: wallpaper, blurred + dimmed (hyprlock background{}) ──
        // layer caches the composite so key presses and the clock tick only
        // repaint the widgets above, not the blur.
        Item {
            anchors.fill: parent
            layer.enabled: true

            Rectangle { anchors.fill: parent; color: root.cBg }
            Image {
                id: wall
                anchors.fill: parent
                source: root.cfgS("background", "") === "" ? "" : "file://" + root.cfgS("background", "")
                fillMode: Image.PreserveAspectCrop
                visible: false
            }
            MultiEffect {
                anchors.fill: parent
                source: wall
                visible: wall.status === Image.Ready
                blurEnabled: root.cfgB("blur", true)
                blur: 0.6
                blurMax: 48
                saturation: root.cfgN("vibrancy", 0.2)
            }
            Rectangle {
                anchors.fill: parent
                color: "black"
                opacity: 1.0 - root.cfgN("dim", 0.5)
                visible: wall.status === Image.Ready
            }
        }

        // ── clock + date (hyprlock label{} x2, y is up-positive there) ────
        property date now: new Date()
        Timer { interval: 1000; running: true; repeat: true; onTriggered: content.now = new Date() }

        // Glitch text: the frames generator's look (font height = ascent +
        // descent, kerning in em), so it matches the lockscreen's images.
        component GlitchText: Glitch {
            id: gt
            property alias text: t.text
            property real textHeight: 100
            width: Math.max(1, t.implicitWidth - t.font.letterSpacing)
            height: textHeight
            frames: root.gFrames
            frameMs: root.gFrameMs
            pixelScale: root.s
            split: root.gSplit; split2: root.gSplit2; block: root.gBlock; block2: root.gBlock2
            scanColor: root.cBg
            FontMetrics { id: fm; font.family: root.gFont; font.weight: Font.Bold; font.pixelSize: 100 }
            readonly property real pixelSize: (fm.ascent + fm.descent) > 0 ? textHeight * 100 / (fm.ascent + fm.descent) : textHeight
            Text {
                id: t
                y: 0
                color: root.gText
                font.family: root.gFont
                font.weight: Font.Bold
                font.pixelSize: Math.max(1, Math.round(gt.pixelSize))
                font.letterSpacing: root.gKerning * gt.pixelSize
                // the glyph box starts at the ascent line, like render_text
                topPadding: 0
                lineHeightMode: Text.FixedHeight
                lineHeight: gt.textHeight
            }
        }

        // hyprlock's glitch stack (theming/wm/hyprland/lockscreen.nix): field at
        // 60 below centre, date and clock above it at equal gaps (y up in
        // hyprlock). Computed in physical px with integer halves to match
        // lockscreen.nix to the pixel, then scaled uniformly by root.s.
        readonly property real fieldYRaw: -60
        readonly property real stackGapRaw: 40
        readonly property real fieldBoxHRaw: root.cfgN("fieldHeight", 55) + 2 * root.cfgN("border", 2)
        readonly property real clockHRaw: root.cfgN("clockHeight", 172)
        readonly property real dateHRaw: root.cfgN("dateHeight", 57)
        readonly property real dateYRaw: fieldYRaw + Math.floor(fieldBoxHRaw / 2) + stackGapRaw + Math.floor(dateHRaw / 2)
        readonly property real clockYRaw: dateYRaw + Math.floor(dateHRaw / 2) + stackGapRaw + Math.floor(clockHRaw / 2)

        readonly property real fieldY: fieldYRaw * root.s
        readonly property real stackGap: stackGapRaw * root.s
        readonly property real fieldBoxH: root.fieldH + 2 * root.outline
        readonly property real clockH: clockHRaw * root.s
        readonly property real dateH: dateHRaw * root.s
        readonly property real dateY: dateYRaw * root.s
        readonly property real clockY: clockYRaw * root.s

        GlitchText {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -content.clockY
            textHeight: content.clockH
            text: Qt.formatTime(content.now, "HH:mm")
            every: root.lockEvery; jitter: root.lockJitter; phase: root.lockEvery / 4
        }
        GlitchText {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -content.dateY
            textHeight: content.dateH
            text: Qt.formatDate(content.now, "dddd dd MMMM yyyy").toUpperCase()
            every: root.lockEvery; jitter: root.lockJitter; phase: root.lockEvery / 4
        }

        // ── input field (hyprlock input-field{}) ─────────────────────────
        // The item is the outline box; the field box sits `outline` inside it.
        component Field: Item {
            id: f
            property alias input: ti
            property bool secret: false
            property string placeholder: ""
            property bool failed: false
            property bool checking: false
            property real dots: 0
            signal submit()
            signal next()
            signal prev()

            readonly property color outerColor: root.capsLock && !checking && !(failed && ti.text.length === 0) ? root.cWrong
                                              : checking ? root.cAccent
                                              : failed && ti.text.length === 0 ? root.cWrong
                                              : root.cAccent
            readonly property color fontColor: failed ? root.cWrong : root.cFg

            // grows to fit a long placeholder, like hyprlock's inputFieldWidth
            readonly property real boxW: Math.max(root.fieldW,
                ti.text.length === 0 && ph.visible ? ph.implicitWidth + root.fieldH : 0)
            width: box.width + 2 * root.outline
            height: root.fieldH + 2 * root.outline
            readonly property real outerRadius: root.rounding > 0 ? Math.min(root.rounding + root.outline, height / 2) : 0
            anchors.horizontalCenter: parent.horizontalCenter

            Rectangle {
                anchors.fill: parent
                color: "transparent"
                radius: f.outerRadius
                border.width: root.outline
                border.color: f.outerColor
                Behavior on border.color { ColorAnimation { duration: root.animMs } }
            }

            Rectangle {
                id: box
                anchors.centerIn: parent
                width: f.boxW
                height: root.fieldH
                radius: Math.min(root.rounding, height / 2)
                color: root.cBg
                clip: true
                Behavior on width {
                    NumberAnimation { duration: root.animMs; easing.type: Easing.Bezier; easing.bezierCurve: root.easeDefault }
                }

                TextInput {
                    id: ti
                    anchors.fill: parent
                    anchors.leftMargin: root.fieldH / 2
                    anchors.rightMargin: root.fieldH / 2
                    horizontalAlignment: TextInput.AlignHCenter
                    verticalAlignment: TextInput.AlignVCenter
                    clip: true
                    color: f.fontColor
                    selectionColor: root.cAccent
                    renderType: Text.NativeRendering
                    font.family: root.fontName
                    // hyprlock: placeholder font_size = field height / 4
                    font.pixelSize: root.pt(Math.floor(root.fieldH / root.s / 4))
                    // secret fields draw their own dots below, like hyprlock
                    opacity: f.secret ? 0 : 1
                    cursorVisible: !f.secret && activeFocus
                    readOnly: root.state_ === "verify"
                    Keys.onReturnPressed: f.submit()
                    Keys.onEnterPressed: f.submit()
                    Keys.onTabPressed: f.next()
                    Keys.onDownPressed: f.next()
                    Keys.onBacktabPressed: f.prev()
                    Keys.onUpPressed: f.prev()
                    Keys.onEscapePressed: root.preview ? Qt.quit() : (text = "")
                    Keys.onPressed: root.clearFail()
                    onTextChanged: {
                        if (!f.secret) return
                        if (text.length === 0) { dotAnim.stop(); f.dots = 0 }
                        else { dotAnim.to = text.length; dotAnim.restart() }
                    }
                }

                NumberAnimation {
                    id: dotAnim
                    target: f; property: "dots"; duration: root.animMs
                    easing.type: Easing.Bezier; easing.bezierCurve: root.easeDefault
                }

                Text {
                    id: ph
                    anchors.centerIn: parent
                    visible: ti.text.length === 0 && root.state_ !== "verify"
                    text: f.placeholder
                    color: f.fontColor
                    renderType: Text.NativeRendering
                    font: ti.font
                }

                // hyprlock dots: size 0.25 of the field height (rounded to an
                // even pixel count), spacing 0.15 of a dot, centered; the newest
                // dot fades in while the row slides to stay centered.
                Item {
                    id: dotRow
                    anchors.fill: parent
                    visible: f.secret
                    readonly property real d: Math.round(root.fieldH / root.s * 0.25 * 0.5) * 2 * root.s
                    readonly property real sp: Math.floor(d / root.s * 0.15) * root.s
                    readonly property real pad: (box.height - d) / 2
                    readonly property real areaW: box.width - 2 * pad
                    readonly property int maxDots: Math.round(areaW / (d + sp))
                    readonly property int whole: Math.floor(f.dots)
                    readonly property real curW: (d + sp) * f.dots - sp
                    readonly property real xstart: f.dots > maxDots
                        ? (box.width + maxDots * (d + sp) - sp - 2 * curW) / 2
                        : (areaW - curW) / 2 + pad

                    Repeater {
                        model: f.secret ? Math.ceil(f.dots) : 0
                        Rectangle {
                            required property int index
                            visible: index >= dotRow.whole - dotRow.maxDots
                            x: dotRow.xstart + index * (dotRow.d + dotRow.sp)
                            y: dotRow.pad
                            width: dotRow.d; height: dotRow.d; radius: width / 2
                            color: f.fontColor
                            opacity: f.dots === dotRow.whole ? 1
                                   : index === dotRow.whole ? f.dots - dotRow.whole
                                   : index === dotRow.whole - dotRow.maxDots ? 1 - f.dots + dotRow.whole
                                   : 1
                        }
                    }
                }
            }
        }

        // hyprlock's password-field glitch (hyprlock-glitch-frames.patch,
        // PasswordInputField.cpp): whole-box sideways jitter, two solid
        // rounded-rect ghosts under the outer box, 0..3 accent blocks and
        // black scanlines clipped to the outer box. Also fires on failed login.
        component FieldGlitch: Item {
            id: fg
            default property alias content: slot.data
            property int frames: root.gFrames
            property int frameMs: root.gFrameMs
            property int every: root.lockEvery
            property int jitter: root.lockJitter
            property int phase: root.lockEvery / 2
            property color ghost1: root.cAccent
            property color ghost2: root.cWrong
            property color blockColor: root.cAccent
            property real boxRadius: 0

            readonly property var curve: [1.0, 0.45, 0.85, 0.3, 0.12]
            property int step: -1
            property real k: 0
            property real shiftX: 0
            property real ghostShift: 0
            property var blocks: []

            function strengthAt(i) {
                var n = Math.max(frames, 2) - 1
                return curve[Math.round(i * (curve.length - 1) / n)]
            }
            function draw(i) {
                k = strengthAt(i)
                var w = width, h = height
                var innerW = Math.max(1, w - 2 * root.outline)
                shiftX = Math.round((Math.random() * 2 - 1) * innerW * 0.04 * k)
                ghostShift = Math.max(root.s, Math.round(innerW * 0.025 * k))
                var bl = [], n = Math.round(Math.random() * 3 * k)
                for (var j = 0; j < n; j++) {
                    var bw = w * (0.1 + Math.random() * 0.3)
                    var bh = Math.max(2 * root.s, Math.round(h * (0.08 + Math.random() * 0.12)))
                    bl.push({ x: Math.random() * Math.max(0, w - bw), y: Math.random() * Math.max(0, h - bh), w: bw, h: bh })
                }
                blocks = bl
                step = i
            }
            function burst() {
                if (frames < 1) return
                gapTimer.stop()
                frameTimer.stop()
                draw(0)
                frameTimer.restart()
            }
            function nextGap() { return Math.max(frameMs * frames, every - jitter + Math.random() * 2 * jitter) }

            Timer {
                id: frameTimer
                interval: fg.frameMs
                repeat: true
                onTriggered: {
                    if (fg.step + 1 < fg.frames) { fg.draw(fg.step + 1); return }
                    stop()
                    fg.step = -1
                    fg.shiftX = 0
                    fg.blocks = []
                    if (fg.every > 0 && fg.frames > 0 && fg.visible) {
                        gapTimer.interval = fg.nextGap()
                        gapTimer.restart()
                    }
                }
            }
            Timer {
                id: gapTimer
                running: fg.every > 0 && fg.frames > 0 && fg.visible
                interval: fg.phase > 0 ? fg.phase : fg.nextGap()
                onTriggered: fg.burst()
            }

            Repeater {
                model: fg.step >= 0 ? [ { c: fg.ghost1, d: -1 }, { c: fg.ghost2, d: 1 } ] : []
                Rectangle {
                    required property var modelData
                    x: fg.shiftX + modelData.d * fg.ghostShift
                    y: 0
                    width: fg.width
                    height: fg.height
                    radius: fg.boxRadius
                    color: modelData.c
                    opacity: 0.8
                }
            }

            Item {
                id: slot
                x: fg.shiftX
                width: fg.width
                height: fg.height
            }

            Item {
                visible: fg.step >= 0
                x: fg.shiftX
                width: fg.width
                height: fg.height
                clip: true

                Repeater {
                    model: fg.blocks
                    Rectangle {
                        required property var modelData
                        x: modelData.x
                        y: modelData.y
                        width: modelData.w
                        height: modelData.h
                        color: fg.blockColor
                    }
                }

                Repeater {
                    model: fg.step >= 0 && root.s > 0 ? Math.ceil(fg.height / (4 * root.s)) : 0
                    Rectangle {
                        required property int index
                        y: index * 4 * root.s
                        width: fg.width
                        height: Math.min(2 * root.s, fg.height - y)
                        color: "black"
                        opacity: 0.45 * fg.k
                    }
                }
            }
        }

        // password at the stack's field position, user above it
        Field {
            id: userField
            visible: root.askUser
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -content.fieldY - height - 12 * root.s
            placeholder: "user"
            onSubmit: pwField.input.forceActiveFocus()
            onNext: pwField.input.forceActiveFocus()
        }
        FieldGlitch {
            id: pwGlitch
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: -content.fieldY
            width: pwField.width
            height: pwField.height
            boxRadius: pwField.outerRadius
            frames: root.gFrames
            frameMs: root.gFrameMs
            every: root.lockEvery; jitter: root.lockJitter; phase: root.lockEvery / 2
            ghost1: root.cAccent; ghost2: root.cWrong; blockColor: root.cAccent
        Field {
            id: pwField
            secret: true
            failed: root.state_ === "fail"
            checking: root.state_ === "verify"
            placeholder: root.state_ === "fail" ? root.cfgS("wrongText", "Wrong password") : root.cfgS("text", "Locked")
            onSubmit: root.doLogin()
            onNext: root.toggleOptions()
            onPrev: { root.askUser = true; userField.input.forceActiveFocus() }
        }
        }

        // ── options: session and power, under the field, hidden until Tab.
        // Tab opens and closes them; while open, the arrows select and Enter
        // picks (a session goes back to the password with it chosen).
        readonly property real optFont: root.pt(Math.floor(root.fieldH / root.s / 4))
        readonly property real optH: root.fieldH * 0.8
        readonly property real optY: -fieldY + fieldBoxH / 2 + stackGap
        readonly property color optBg: Qt.rgba(root.cBg.r, root.cBg.g, root.cBg.b, root.cfgN("optionsOpacity", 0.8))

        // Sessions whose file is in `sessions` (all when empty), in model order.
        Repeater {
            id: sessionNames
            model: sessionModel
            delegate: Item { required property string name; required property string file }
        }
        readonly property var offered: {
            var want = root.cfgS("sessions", "").split(",").map(function(f) { return f.trim() }).filter(function(f) { return f !== "" })
            var a = []
            for (var i = 0; i < sessionNames.count; i++) {
                var it = sessionNames.itemAt(i)
                if (!it) continue
                var base = it.file.split("/").pop()
                if (want.length === 0 || want.indexOf(base) >= 0) a.push(i)
            }
            return a
        }
        function pickSession(i) { return offered.indexOf(i) >= 0 ? i : offered.length > 0 ? offered[0] : Math.max(0, i) }
        readonly property var optItems: {
            var a = []
            for (var j = 0; j < offered.length; j++)
                a.push({ session: offered[j], label: sessionNames.itemAt(offered[j]).name.toUpperCase() })
            if (sddm.canReboot) a.push({ session: -1, label: "REBOOT", act: "reboot" })
            if (sddm.canPowerOff) a.push({ session: -1, label: "POWER OFF", act: "poweroff" })
            return a
        }
        property int optIdx: 0
        function optMove(d) { optIdx = (optIdx + d + optItems.length) % optItems.length }
        function optPick(i) {
            var it = optItems[i]
            if (!it) return
            if (it.session >= 0) { root.sessionIdx = it.session; root.toggleOptions(); return }
            if (root.preview) { console.log("options:", it.act); return }
            if (it.act === "reboot") sddm.reboot()
            else sddm.powerOff()
        }

        Glitch {
            id: options
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.verticalCenter
            anchors.topMargin: content.optY
            width: optCol.width
            height: optCol.height
            shown: false
            frames: root.gFrames
            frameMs: root.gFrameMs
            pixelScale: root.s
            split: root.gSplit; split2: root.gSplit2; block: root.gBlock; block2: root.gBlock2
            scanColor: root.cBg

            Column {
                id: optCol
                spacing: 10 * root.s
                Row {
                    id: optRow
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 8 * root.s
                    Repeater {
                        model: content.optItems
                        Rectangle {
                            id: opt
                            required property var modelData
                            required property int index
                            readonly property bool sel: content.optIdx === index
                            readonly property bool current: modelData.session === root.sessionIdx
                            width: optLabel.implicitWidth + content.optH
                            height: content.optH
                            radius: Math.min(root.rounding, height / 2)
                            color: sel ? root.cFg : content.optBg
                            border.width: root.outline
                            border.color: current ? root.cAccent : sel ? root.cFg : Qt.rgba(root.cFg.r, root.cFg.g, root.cFg.b, 0.25)
                            Text {
                                id: optLabel
                                anchors.centerIn: parent
                                text: opt.modelData.label
                                color: opt.sel ? root.cBg : opt.current ? root.cAccent : root.cFg
                                renderType: Text.NativeRendering
                                font.family: root.fontName
                                font.pixelSize: content.optFont
                            }
                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onEntered: content.optIdx = opt.index
                                onClicked: content.optPick(opt.index)
                            }
                        }
                    }
                }
            }
        }

        Item {
            id: optKeys
            Keys.onPressed: (e) => {
                if (e.key === Qt.Key_Left || e.key === Qt.Key_Up || e.key === Qt.Key_Backtab) content.optMove(-1)
                else if (e.key === Qt.Key_Right || e.key === Qt.Key_Down) content.optMove(1)
                else if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter || e.key === Qt.Key_Space) content.optPick(content.optIdx)
                else if (e.key === Qt.Key_Tab || e.key === Qt.Key_Escape) root.toggleOptions()
                else return
                e.accepted = true
            }
        }

        Glitch {
            id: hint
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.verticalCenter
            anchors.topMargin: content.optY + (content.optH - height) / 2
            width: hintText.implicitWidth
            height: hintText.implicitHeight
            frames: root.gFrames
            frameMs: root.gFrameMs
            pixelScale: root.s
            every: root.lockEvery; jitter: root.lockJitter; phase: root.lockEvery * 3 / 4
            split: root.gSplit; split2: root.gSplit2; block: root.gBlock; block2: root.gBlock2
            scanColor: root.cBg
            Text {
                id: hintText
                text: root.cfgS("optionsHint", "PRESS TAB FOR OPTIONS")
                color: root.cFg
                opacity: 0.8
                renderType: Text.NativeRendering
                font.family: root.fontName
                font.pixelSize: content.optFont
            }
        }

        // ── title, bottom right like the Plymouth splash's (hydrix.sddm.title):
        // its glitch frames, the image padded both sides, play centered on it.
        Item {
            id: title
            anchors.fill: parent
            visible: src !== ""
            readonly property string src: root.cfgS("titleImage", "")
            readonly property string stem: src.replace(/\.png$/, "")
            readonly property int frames: root.cfgN("titleFrames", 0)
            readonly property real h: root.height * root.cfgN("titleHeight", 0.1)
            property int step: -1 // -1: the clean title

            function gap() {
                var lo = root.cfgN("titleGapMin", 500), hi = Math.max(lo, root.cfgN("titleGapMax", 2000))
                return lo + Math.random() * (hi - lo)
            }

            Image {
                id: titleClean
                source: title.src === "" ? "" : "file://" + title.src
                height: title.h
                width: sourceSize.height > 0 ? sourceSize.width * height / sourceSize.height : 0
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: root.height * root.cfgN("titleRight", 0.03)
                anchors.bottomMargin: root.height * root.cfgN("titleBottom", 0.03)
                smooth: true
                mipmap: true
                visible: title.step < 0
            }
            Repeater {
                model: title.src === "" ? 0 : title.frames
                Image {
                    required property int index
                    source: "file://" + title.stem + "-glitch-" + (index + 1) + ".png"
                    height: title.h
                    width: sourceSize.height > 0 ? sourceSize.width * height / sourceSize.height : 0
                    x: titleClean.x - (width - titleClean.width) / 2
                    y: titleClean.y
                    smooth: true
                    mipmap: true
                    visible: title.step === index
                }
            }
            Timer {
                id: titleGap
                running: title.visible && title.frames > 0
                interval: title.gap()
                onTriggered: { title.step = 0; titleFrame.start() }
            }
            Timer {
                id: titleFrame
                interval: root.cfgN("titleFrameMs", 40)
                repeat: true
                onTriggered: {
                    if (++title.step >= title.frames) {
                        title.step = -1
                        stop()
                        titleGap.interval = title.gap()
                        titleGap.restart()
                    }
                }
            }
        }
    }

    Component.onCompleted: {
        userField.input.text = userModel.lastUser !== "" ? userModel.lastUser : userAt(userIdx)
        if (userField.input.text !== "") pwField.input.forceActiveFocus()
        else { askUser = true; userField.input.forceActiveFocus() }
    }
}
