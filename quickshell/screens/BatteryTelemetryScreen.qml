import QtQuick
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    property var telemetryData: null
    property var samples: []
    property var eventList: []
    property string chartMode: "voltage" // "voltage" | "charge"
    property bool isPaused: false
    property string prevAcState: ""
    property var prevCellStates: ({})
    property var prevLowVoltStates: ({})

    readonly property int maxSamples: 120
    readonly property var cellList: (telemetryData && Array.isArray(telemetryData.cells)) ? telemetryData.cells : []
    readonly property bool hasTelemetry: telemetryData !== null
    readonly property bool acOnline: Boolean(telemetryData && telemetryData.ac_online)
    readonly property int combinedPct: telemetryData ? (parseInt(telemetryData.combined_percent, 10) || 0) : 0
    readonly property real combinedHealthPct: telemetryData ? (Number(telemetryData.combined_health_pct) || 0) : 0
    readonly property real totalNowWh: telemetryData ? ((Number(telemetryData.total_now_uwh) || 0) / 1000000.0) : 0
    readonly property real totalFullWh: telemetryData ? ((Number(telemetryData.total_full_uwh) || 0) / 1000000.0) : 0
    readonly property real totalDesignWh: telemetryData ? ((Number(telemetryData.total_design_uwh) || 0) / 1000000.0) : 0
    readonly property real totalPowerW: telemetryData ? ((Number(telemetryData.total_power_uw) || 0) / 1000000.0) : 0
    readonly property color bat0Color: Theme.accent
    readonly property color bat1Color: Theme.lock

    signal backRequested()
    signal closeRequested()

    implicitWidth: 360
    implicitHeight: Math.min(560, Math.max(300, mainCol.implicitHeight + 24))

    focus: true

    function refreshNow(): void {
        if (!telemetryProc.running) {
            telemetryProc.running = true;
        }
    }

    function formatClockNow(): string {
        let d = new Date();
        let hh = String(d.getHours()).padStart(2, "0");
        let mm = String(d.getMinutes()).padStart(2, "0");
        let ss = String(d.getSeconds()).padStart(2, "0");
        return hh + ":" + mm + ":" + ss;
    }

    function pushEvent(message: string, severity: string): void {
        let next = [{ ts: root.formatClockNow(), msg: message, sev: severity }].concat(root.eventList || []);
        if (next.length > 20) {
            next = next.slice(0, 20);
        }
        root.eventList = next;
    }

    function processTelemetryPayload(parsed): void {
        if (!parsed) return;
        root.telemetryData = parsed;

        let cells = Array.isArray(parsed.cells) ? parsed.cells : [];
        let acStr = parsed.ac_online ? "1" : "0";
        if (root.prevAcState.length > 0 && root.prevAcState !== acStr) {
            root.pushEvent(
                parsed.ac_online ? I18n.t("batAcConnectedEvt") : I18n.t("batAcDisconnectedEvt"),
                parsed.ac_online ? "ok" : "warn"
            );
        }
        root.prevAcState = acStr;

        let nextStatuses = Object.assign({}, root.prevCellStates || {});
        let nextLowVolts = Object.assign({}, root.prevLowVoltStates || {});

        for (let i = 0; i < cells.length; i++) {
            let c = cells[i];
            if (!c || !c.id) continue;
            let st = String(c.status || "");
            let vNow = (Number(c.voltage_now_uv) || 0) / 1000000.0;
            let vMin = (Number(c.voltage_min_design_uv) || 0) / 1000000.0;

            if (nextStatuses[c.id] !== undefined && nextStatuses[c.id] !== st) {
                let evtTxt = I18n.t("batCellChangedEvt")
                    .replace("%1", c.id)
                    .replace("%2", nextStatuses[c.id])
                    .replace("%3", st)
                    .replace("%4", String(c.percent || 0));
                root.pushEvent(evtTxt, st === "Charging" ? "ok" : "neutral");
            }
            nextStatuses[c.id] = st;

            let isLowV = (vNow > 0 && vMin > 0 && vNow < vMin);
            if (isLowV && !nextLowVolts[c.id]) {
                let lowTxt = I18n.t("batLowVoltEvt")
                    .replace("%1", c.id)
                    .replace("%2", vNow.toFixed(2))
                    .replace("%3", vMin.toFixed(2));
                root.pushEvent(lowTxt, "danger");
            }
            nextLowVolts[c.id] = isLowV;
        }
        root.prevCellStates = nextStatuses;
        root.prevLowVoltStates = nextLowVolts;

        let c0 = cells.length > 0 ? cells[0] : {};
        let c1 = cells.length > 1 ? cells[1] : {};
        let sample = {
            pc: parseInt(parsed.combined_percent, 10) || 0,
            p0: parseInt(c0.percent, 10) || 0,
            p1: parseInt(c1.percent, 10) || 0,
            v0: c0.voltage_now_uv ? (Number(c0.voltage_now_uv) / 1000000.0) : 0,
            v1: c1.voltage_now_uv ? (Number(c1.voltage_now_uv) / 1000000.0) : 0,
            vmin0: c0.voltage_min_design_uv ? (Number(c0.voltage_min_design_uv) / 1000000.0) : 0,
            vmin1: c1.voltage_min_design_uv ? (Number(c1.voltage_min_design_uv) / 1000000.0) : 0
        };

        let nextSamples = (root.samples || []).slice();
        nextSamples.push(sample);
        if (nextSamples.length > root.maxSamples) {
            nextSamples.shift();
        }
        root.samples = nextSamples;
        chartCanvas.requestPaint();
    }

    function statusColor(status: string): color {
        if (status === "Charging" || status === "Full") return Theme.reboot;
        if (status === "Discharging") return Theme.lock;
        return Theme.muted;
    }

    function barColorFor(pct: int, isCharging: bool, isFull: bool): color {
        if (isCharging || isFull) return Theme.reboot;
        if (pct < 20) return Theme.powerOff;
        if (pct <= 30) return Theme.lock;
        return Theme.reboot;
    }

    function localizedStatus(status: string): string {
        if (status === "Charging") return I18n.t("charging");
        if (status === "Full") return I18n.t("fullyCharged");
        if (status === "Discharging") return I18n.t("discharging");
        return status.length > 0 ? status : I18n.t("batIdle");
    }

    function activeCellSummary(): string {
        let active = [];
        for (let i = 0; i < root.cellList.length; i++) {
            let c = root.cellList[i];
            if (!c) continue;
            if (c.status === "Charging" || c.status === "Discharging") {
                active.push(c.id + " (" + root.localizedStatus(c.status) + ")");
            }
        }
        return active.length > 0 ? active.join(" · ") : I18n.t("batIdle");
    }

    onChartModeChanged: chartCanvas.requestPaint()

    Keys.onEscapePressed: {
        root.backRequested();
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        root.refreshNow();
    }

    Process {
        id: telemetryProc
        command: [Theme.binDir + "/qs-battery", "telemetry"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = (data || "").trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.processTelemetryPayload(parsed);
                } catch (e) {
                    console.warn("[BatteryTelemetryScreen] JSON parse error:", e);
                }
            }
        }
    }

    Timer {
        id: pollTimer
        interval: 1000
        repeat: true
        running: root.visible && !root.isPaused
        onTriggered: root.refreshNow()
    }

    Column {
        id: mainCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 336
        spacing: 9

        // 1. Cabeçalho com seta voltar (Regra 8), título, pill Ao Vivo/Pausado e botão atualizar
        Row {
            width: parent.width
            height: 30
            spacing: 6

            Item {
                id: backBtn
                width: 24
                height: 30
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: "\uf0d9"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    color: backMouse.containsMouse ? Theme.accent : Theme.muted
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: backMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.backRequested()
                }
            }

            Text {
                id: titleTxt
                text: I18n.t("batTelemetryTitle")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 13
                color: Theme.fg
                elide: Text.ElideRight
                width: Math.max(90, parent.width - backBtn.width - livePill.width - refreshBtn.width - 18)
                anchors.verticalCenter: parent.verticalCenter
            }

            Item {
                id: livePill
                width: liveRow.implicitWidth + 14
                height: 22
                anchors.verticalCenter: parent.verticalCenter

                SmoothRect {
                    anchors.fill: parent
                    radius: 11
                    color: root.isPaused
                        ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.16)
                        : Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.18)
                    borderWidth: 1
                    borderColor: root.isPaused
                        ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.35)
                        : Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.35)
                }

                Row {
                    id: liveRow
                    anchors.centerIn: parent
                    spacing: 4

                    Rectangle {
                        width: 6
                        height: 6
                        radius: 3
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.isPaused ? Theme.lock : Theme.reboot
                    }

                    Text {
                        text: root.isPaused ? I18n.t("batPaused") : I18n.t("batLive")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 9
                        color: root.isPaused ? Theme.lock : Theme.reboot
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.isPaused = !root.isPaused;
                        if (!root.isPaused) root.refreshNow();
                    }
                }
            }

            Item {
                id: refreshBtn
                width: 28
                height: 28
                anchors.verticalCenter: parent.verticalCenter

                SmoothRect {
                    anchors.fill: parent
                    radius: 9
                    color: refreshMouse.containsMouse ? Theme.surfaceHover : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: "\udb81\udc50"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: refreshMouse.containsMouse ? Theme.accent : Theme.muted
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: refreshMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.refreshNow()
                }
            }
        }

        // 2. Área rolável com resumo, gráfico ao vivo, células e log
        Flickable {
            id: bodyFlick
            width: parent.width
            height: Math.min(488, bodyCol.implicitHeight)
            contentWidth: width
            contentHeight: bodyCol.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: bodyCol
                width: bodyFlick.width
                spacing: 8

                // 2.1 Card de Resumo (Carga Combinada, Potência, Saúde)
                Item {
                    width: parent.width
                    height: summaryCol.implicitHeight + 18

                    SmoothRect {
                        anchors.fill: parent
                        radius: 13
                        color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                        borderWidth: Theme.isBarTranslucent ? 1 : 0
                        borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"
                    }

                    Column {
                        id: summaryCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 9
                        spacing: 6

                        Row {
                            width: parent.width
                            spacing: 6

                            Column {
                                width: Math.floor((parent.width - 12) / 3)
                                spacing: 1

                                Text {
                                    text: I18n.t("battery")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                }
                                Text {
                                    text: root.combinedPct + "%"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 15
                                    color: root.acOnline ? Theme.reboot : Theme.fg
                                }
                                Text {
                                    text: root.totalNowWh.toFixed(2) + "/" + root.totalFullWh.toFixed(2) + "Wh"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 8
                                    color: Theme.muted
                                }
                            }

                            Column {
                                width: Math.floor((parent.width - 12) / 3)
                                spacing: 1

                                Text {
                                    text: I18n.t("batPower")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                }
                                Text {
                                    text: root.totalPowerW.toFixed(2) + " W"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 15
                                    color: Theme.accent
                                }
                                Text {
                                    text: root.acOnline ? I18n.t("acConnected") : I18n.t("discharging")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 8
                                    color: root.acOnline ? Theme.reboot : Theme.lock
                                    elide: Text.ElideRight
                                    width: parent.width
                                }
                            }

                            Column {
                                width: Math.floor((parent.width - 12) / 3)
                                spacing: 1

                                Text {
                                    text: I18n.t("batHealth")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                }
                                Text {
                                    text: root.combinedHealthPct.toFixed(1) + "%"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 15
                                    color: root.combinedHealthPct < 55 ? Theme.lock : Theme.fg
                                }
                                Text {
                                    text: root.totalDesignWh.toFixed(1) + "Wh orig."
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 8
                                    color: Theme.muted
                                }
                            }
                        }

                        Text {
                            width: parent.width
                            text: I18n.t("batActiveCell") + ": " + root.activeCellSummary()
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            color: Theme.muted
                            elide: Text.ElideRight
                        }

                        Item {
                            width: parent.width
                            height: 5

                            SmoothRect {
                                anchors.fill: parent
                                radius: 2.5
                                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                            }

                            SmoothRect {
                                width: Math.max(5, Math.round(parent.width * (Math.max(0, Math.min(100, root.combinedPct)) / 100.0)))
                                height: parent.height
                                radius: 2.5
                                color: root.barColorFor(root.combinedPct, root.telemetryData ? Boolean(root.telemetryData.charging) : false, root.combinedPct >= 100)
                                Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                        }
                    }
                }

                // 2.2 Card do Gráfico em Tempo Real (Tensão V / Carga %)
                Item {
                    width: parent.width
                    height: chartCol.implicitHeight + 18

                    SmoothRect {
                        anchors.fill: parent
                        radius: 13
                        color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                        borderWidth: Theme.isBarTranslucent ? 1 : 0
                        borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"
                    }

                    Column {
                        id: chartCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 9
                        spacing: 6

                        Row {
                            width: parent.width
                            spacing: 6

                            Repeater {
                                model: [
                                    { id: "voltage", label: I18n.t("batChartVoltage") },
                                    { id: "charge", label: I18n.t("batChartCharge") }
                                ]

                                delegate: Item {
                                    id: tabBtn
                                    required property var modelData
                                    readonly property bool active: root.chartMode === modelData.id
                                    width: Math.floor((chartCol.width - 6) / 2)
                                    height: 24

                                    SmoothRect {
                                        anchors.fill: parent
                                        radius: 8
                                        color: tabBtn.active
                                            ? Theme.accent
                                            : (tabMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06))
                                        Behavior on color { ColorAnimation { duration: 130 } }
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        text: tabBtn.modelData.label
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 9
                                        color: tabBtn.active ? Theme.bg : Theme.fg
                                    }

                                    MouseArea {
                                        id: tabMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.chartMode = tabBtn.modelData.id
                                    }
                                }
                            }
                        }

                        Canvas {
                            id: chartCanvas
                            width: parent.width
                            height: 112
                            renderTarget: Canvas.Image
                            antialiasing: true

                            function drawSeries(ctx, vals, colorStr, yMin, yMax, w, h, padL, padT, padR, padB) {
                                if (!vals || vals.length === 0) return;
                                let plotW = w - padL - padR;
                                let plotH = h - padT - padB;
                                let count = Math.max(1, vals.length - 1);
                                ctx.strokeStyle = colorStr;
                                ctx.lineWidth = 2.0;
                                ctx.lineJoin = "round";
                                ctx.beginPath();
                                for (let i = 0; i < vals.length; i++) {
                                    let x = padL + (vals.length === 1 ? plotW : (i / count) * plotW);
                                    let clamped = Math.max(yMin, Math.min(yMax, vals[i]));
                                    let y = padT + plotH - ((clamped - yMin) / Math.max(0.001, yMax - yMin)) * plotH;
                                    if (i === 0) ctx.moveTo(x, y);
                                    else ctx.lineTo(x, y);
                                }
                                ctx.stroke();
                            }

                            onPaint: {
                                let ctx = getContext("2d");
                                if (!ctx) return;
                                let w = width;
                                let h = height;
                                ctx.clearRect(0, 0, w, h);

                                let padL = 36;
                                let padR = 6;
                                let padT = 8;
                                let padB = 10;
                                let plotW = w - padL - padR;
                                let plotH = h - padT - padB;
                                if (plotW <= 10 || plotH <= 10) return;

                                let list = root.samples || [];
                                let yMin = 0;
                                let yMax = 100;

                                if (root.chartMode === "voltage") {
                                    let vs = [];
                                    for (let i = 0; i < list.length; i++) {
                                        if (list[i].v0 > 0) vs.push(list[i].v0);
                                        if (list[i].v1 > 0) vs.push(list[i].v1);
                                        if (list[i].vmin0 > 0) vs.push(list[i].vmin0);
                                        if (list[i].vmin1 > 0) vs.push(list[i].vmin1);
                                    }
                                    if (vs.length > 0) {
                                        yMin = Math.floor((Math.min.apply(null, vs) - 0.25) * 10) / 10;
                                        yMax = Math.ceil((Math.max.apply(null, vs) + 0.25) * 10) / 10;
                                    } else {
                                        yMin = 10.8;
                                        yMax = 13.2;
                                    }
                                }

                                ctx.font = "9px 'JetBrainsMono Nerd Font'";
                                ctx.textBaseline = "middle";
                                let gridColor = Theme.isDark ? "rgba(255,255,255,0.09)" : "rgba(0,0,0,0.09)";
                                let labelColor = Theme.isDark ? "rgba(255,255,255,0.55)" : "rgba(0,0,0,0.55)";

                                for (let g = 0; g <= 3; g++) {
                                    let frac = g / 3.0;
                                    let gy = padT + frac * plotH;
                                    let val = yMax - frac * (yMax - yMin);
                                    ctx.strokeStyle = gridColor;
                                    ctx.lineWidth = 1;
                                    ctx.beginPath();
                                    ctx.moveTo(padL, gy);
                                    ctx.lineTo(w - padR, gy);
                                    ctx.stroke();

                                    ctx.fillStyle = labelColor;
                                    ctx.fillText(root.chartMode === "voltage" ? (val.toFixed(1) + "V") : (Math.round(val) + "%"), 2, gy);
                                }

                                if (list.length === 0) return;

                                // Linha de referência tracejada (tensão mínima ou 50%)
                                let refVal = (root.chartMode === "voltage")
                                    ? (list[list.length - 1].vmin0 || list[list.length - 1].vmin1 || 0)
                                    : 50;
                                if (refVal > yMin && refVal < yMax) {
                                    let ry = padT + plotH - ((refVal - yMin) / (yMax - yMin)) * plotH;
                                    ctx.save();
                                    ctx.setLineDash([4, 4]);
                                    ctx.strokeStyle = root.chartMode === "voltage" ? Theme.dangerRed.toString() : Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.55).toString();
                                    ctx.lineWidth = 1.2;
                                    ctx.beginPath();
                                    ctx.moveTo(padL, ry);
                                    ctx.lineTo(w - padR, ry);
                                    ctx.stroke();
                                    ctx.restore();
                                }

                                if (root.chartMode === "voltage") {
                                    let a0 = [];
                                    let a1 = [];
                                    for (let j = 0; j < list.length; j++) {
                                        if (list[j].v0 > 0) a0.push(list[j].v0);
                                        if (list[j].v1 > 0) a1.push(list[j].v1);
                                    }
                                    drawSeries(ctx, a0, root.bat0Color.toString(), yMin, yMax, w, h, padL, padT, padR, padB);
                                    drawSeries(ctx, a1, root.bat1Color.toString(), yMin, yMax, w, h, padL, padT, padR, padB);
                                } else {
                                    let p0 = [];
                                    let p1 = [];
                                    let pc = [];
                                    for (let k = 0; k < list.length; k++) {
                                        p0.push(list[k].p0);
                                        if (root.cellList.length > 1) p1.push(list[k].p1);
                                        pc.push(list[k].pc);
                                    }
                                    drawSeries(ctx, p0, root.bat0Color.toString(), yMin, yMax, w, h, padL, padT, padR, padB);
                                    if (p1.length > 0) drawSeries(ctx, p1, root.bat1Color.toString(), yMin, yMax, w, h, padL, padT, padR, padB);
                                    drawSeries(ctx, pc, Theme.reboot.toString(), yMin, yMax, w, h, padL, padT, padR, padB);
                                }
                            }
                        }

                        Row {
                            width: parent.width
                            spacing: 12

                            Row {
                                spacing: 4
                                Rectangle { width: 8; height: 3; radius: 1.5; color: root.bat0Color; anchors.verticalCenter: parent.verticalCenter }
                                Text { text: "BAT0"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 9; color: Theme.muted }
                            }

                            Row {
                                visible: root.cellList.length > 1
                                spacing: 4
                                Rectangle { width: 8; height: 3; radius: 1.5; color: root.bat1Color; anchors.verticalCenter: parent.verticalCenter }
                                Text { text: "BAT1"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 9; color: Theme.muted }
                            }

                            Row {
                                visible: root.chartMode === "charge"
                                spacing: 4
                                Rectangle { width: 8; height: 3; radius: 1.5; color: Theme.reboot; anchors.verticalCenter: parent.verticalCenter }
                                Text { text: "Total"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 9; color: Theme.muted }
                            }
                        }
                    }
                }

                // 2.3 Cartões individuais de telemetria por bateria (BAT0, BAT1...)
                Repeater {
                    model: root.cellList

                    delegate: Item {
                        id: cellCard
                        required property var modelData
                        required property int index
                        width: bodyCol.width
                        height: cellCol.implicitHeight + 18

                        readonly property real vNow: (Number(modelData.voltage_now_uv) || 0) / 1000000.0
                        readonly property real vMin: (Number(modelData.voltage_min_design_uv) || 0) / 1000000.0
                        readonly property real pW: (Number(modelData.power_now_uw) || 0) / 1000000.0
                        readonly property real eNow: (Number(modelData.energy_now_uwh) || 0) / 1000000.0
                        readonly property real eFull: (Number(modelData.energy_full_uwh) || 0) / 1000000.0
                        readonly property real eDes: (Number(modelData.energy_design_uwh) || 0) / 1000000.0
                        readonly property real health: Number(modelData.health_pct) || 0
                        readonly property int pct: parseInt(modelData.percent, 10) || 0
                        readonly property bool isLowVoltage: vNow > 0 && vMin > 0 && vNow < vMin

                        SmoothRect {
                            anchors.fill: parent
                            radius: 13
                            color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                            borderWidth: 1
                            borderColor: cellCard.isLowVoltage
                                ? Theme.dangerRed
                                : (Theme.isBarTranslucent ? Theme.barGlassRim : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08))
                        }

                        Column {
                            id: cellCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 9
                            spacing: 6

                            Row {
                                width: parent.width
                                spacing: 6

                                Rectangle {
                                    width: 7
                                    height: 7
                                    radius: 3.5
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: (cellCard.index === 0) ? root.bat0Color : root.bat1Color
                                }

                                Text {
                                    text: cellCard.modelData.id + " · " + (cellCard.modelData.manufacturer || "") + " " + (cellCard.modelData.model || "")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: Theme.fg
                                    elide: Text.ElideRight
                                    width: parent.width - 14 - cellPctTxt.implicitWidth - 10
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    id: cellPctTxt
                                    text: cellCard.pct + "% · " + root.localizedStatus(cellCard.modelData.status || "")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: root.statusColor(cellCard.modelData.status || "")
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            Grid {
                                width: parent.width
                                columns: 2
                                columnSpacing: 8
                                rowSpacing: 3

                                Text {
                                    width: Math.floor((parent.width - 8) / 2)
                                    text: I18n.t("batVoltage") + ": " + cellCard.vNow.toFixed(3) + "V"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: cellCard.isLowVoltage
                                    color: cellCard.isLowVoltage ? Theme.dangerRed : Theme.fg
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: Math.floor((parent.width - 8) / 2)
                                    text: I18n.t("batVoltageMin") + ": " + cellCard.vMin.toFixed(3) + "V"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: Math.floor((parent.width - 8) / 2)
                                    text: I18n.t("batPower") + ": " + cellCard.pW.toFixed(2) + "W"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: cellCard.pW > 0 ? Theme.accent : Theme.muted
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: Math.floor((parent.width - 8) / 2)
                                    text: I18n.t("batCycles") + ": " + (cellCard.modelData.cycle_count >= 0 ? cellCard.modelData.cycle_count : "-")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: Math.floor((parent.width - 8) / 2)
                                    text: I18n.t("batEnergy") + ": " + cellCard.eNow.toFixed(2) + "/" + cellCard.eFull.toFixed(2) + "Wh"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.fg
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: Math.floor((parent.width - 8) / 2)
                                    text: I18n.t("batHealth") + ": " + cellCard.health.toFixed(1) + "% (" + cellCard.eDes.toFixed(1) + "Wh)"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: cellCard.health < 55 ? Theme.lock : Theme.muted
                                    elide: Text.ElideRight
                                }
                            }

                            Item {
                                width: parent.width
                                height: 4

                                SmoothRect {
                                    anchors.fill: parent
                                    radius: 2
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                                }

                                SmoothRect {
                                    width: Math.max(4, Math.round(parent.width * (Math.max(0, Math.min(100, cellCard.pct)) / 100.0)))
                                    height: parent.height
                                    radius: 2
                                    color: root.barColorFor(cellCard.pct, cellCard.modelData.status === "Charging", cellCard.modelData.status === "Full")
                                    Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }
                        }
                    }
                }

                // 2.4 Registro de Eventos e Transições
                Item {
                    width: parent.width
                    height: logCol.implicitHeight + 16

                    SmoothRect {
                        anchors.fill: parent
                        radius: 13
                        color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                        borderWidth: Theme.isBarTranslucent ? 1 : 0
                        borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"
                    }

                    Column {
                        id: logCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 8
                        spacing: 4

                        Text {
                            text: I18n.t("batEventsLog")
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 10
                            color: Theme.muted
                        }

                        Text {
                            visible: root.eventList.length === 0
                            text: I18n.t("batNoEvents")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            color: Theme.muted
                        }

                        Repeater {
                            model: root.eventList

                            delegate: Text {
                                required property var modelData
                                width: logCol.width
                                text: "[" + modelData.ts + "] " + modelData.msg
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                wrapMode: Text.Wrap
                                color: modelData.sev === "danger"
                                    ? Theme.dangerRed
                                    : (modelData.sev === "warn" ? Theme.lock : (modelData.sev === "ok" ? Theme.reboot : Theme.fg))
                            }
                        }
                    }
                }
            }
        }
    }
}
