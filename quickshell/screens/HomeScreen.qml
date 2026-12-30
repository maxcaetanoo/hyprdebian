import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import ".."
import "../components"

Item {
    id: root

    property bool isBarExpanded: false

    signal toggleControlCenterRequested()
    signal toggleTimerRequested()
    signal toggleCalendarRequested()
    signal openRecordMenuRequested()
    signal openBatteryMonitorRequested()

    onIsBarExpandedChanged: {
        if (isBarExpanded) {
            root.refreshMinimizedWindows();
        }
    }

    // ==============================================================
    // CÁLCULO DINÂMICO DE DIMENSÕES (Adaptação Física Exata)
    // ==============================================================
    // Largura adicional do indicador de gravação (se ativo)
    readonly property real recWidth: root.isRecording ? (recItem.implicitWidth + 8) : 0

    // Largura compacta: itens centralizados + indicador de gravação + 18px em cada canto (total 36px)
    readonly property real compactWidth: clockGroup.implicitWidth + recWidth + (root.hasBattery ? (14 + batteryGroup.implicitWidth) : 0) + 36

    // Largura expandida: relógio + indicador de gravação + vão elástico + bateria (se houver) + 32px de margens
    readonly property real baseExpandedWidth: clockGroup.implicitWidth + recWidth + (root.hasBattery ? (84 + batteryGroup.implicitWidth) : 72) + 32

    // Terceira camada: ícones centralizados das janelas minimizadas (32x32 por slot para comportar scale 1.25 + rotação +20° sem corte)
    readonly property bool hasMinimizedWindows: root.minimizedWindows.length > 0
    readonly property int minSlotSize: 32
    readonly property int minSlotSpacing: 8
    readonly property real minimizedTrayWidth: root.hasMinimizedWindows
        ? (root.minimizedWindows.length * minSlotSize + Math.max(0, root.minimizedWindows.length - 1) * minSlotSpacing + 32)
        : 0
    readonly property real expandedWidth: Math.max(baseExpandedWidth, Math.min(480, minimizedTrayWidth))

    // Prontidão geométrica real: conteúdos só ficam visíveis após a DynamicBar atingir tamanho suficiente para comportá-los
    readonly property bool primaryContentFits: root.currentTime.length > 0
        && root.width >= (root.compactWidth - 2)
        && root.height >= 42
    readonly property bool expandedRowFits: root.isBarExpanded
        && root.width >= (root.baseExpandedWidth - 2)
        && root.height >= 68
    readonly property bool minimizedTrayFits: root.isBarExpanded
        && root.hasMinimizedWindows
        && root.width >= (root.expandedWidth - 2)
        && root.height >= 104

    implicitWidth: isBarExpanded ? expandedWidth : compactWidth
    implicitHeight: isBarExpanded ? (hasMinimizedWindows ? 108 : 70) : 44 // Altura condensada padronizada em 44px para alinhamento exato com exclusiveZone

    property var minimizedWindows: []

    property string currentTime: ""
    property var currentDate: new Date()
    property bool hasBattery: false
    property string batteryPercent: "0%"
    property int batteryLevel: 0
    property bool isCharging: false

    // Estado da Gravação de Tela (sincronizado com qs-screen record status)
    property bool isRecording: false
    property bool isRecordPaused: false
    property string formattedRecordDuration: "00:00"

    // Estado em tempo real dos Timers ativos (sincronizado com qs-timer json)
    property var runningTimers: []
    property int activeTimerPage: 0 // 0 = Relógio, 1..N = Timers em andamento
    property double lastWheelMs: 0

    readonly property bool hasActiveTimer: root.runningTimers.length > 0
    readonly property bool displayingTimer: root.hasActiveTimer && root.activeTimerPage > 0 && root.activeTimerPage <= root.runningTimers.length
    readonly property var currentTimerItem: root.displayingTimer ? root.runningTimers[root.activeTimerPage - 1] : null

    readonly property bool timerPaused: root.currentTimerItem ? (root.currentTimerItem.paused === 1) : false
    readonly property string timerName: root.currentTimerItem ? (root.currentTimerItem.name || "") : ""
    readonly property string timerType: root.currentTimerItem ? (root.currentTimerItem.type || "task") : "task"
    readonly property string timerPhase: root.currentTimerItem ? (root.currentTimerItem.phase || "work") : "idle"
    readonly property string timerRemainingStr: root.currentTimerItem ? (root.currentTimerItem.remaining_str || "00:00:00") : "00:00:00"
    readonly property string timerPauseRemainingStr: root.currentTimerItem ? (root.currentTimerItem.current_pause_remaining_str || "00:00:00") : "00:00:00"
    readonly property int timerPauseDurationSec: root.currentTimerItem ? (root.currentTimerItem.pause_duration_seconds || 0) : 0
    readonly property int timerAlertsTriggered: root.currentTimerItem ? (root.currentTimerItem.alerts_triggered || 0) : 0
    readonly property int timerTotalAlerts: root.currentTimerItem ? (root.currentTimerItem.total_alerts || 1) : 1

    function handleBarWheel(deltaY) {
        if (!root.hasActiveTimer || deltaY === 0) return;
        let nowMs = Date.now();
        if (nowMs - root.lastWheelMs < 150) return;
        root.lastWheelMs = nowMs;

        // Sem loop infinito: rolar para cima (deltaY > 0) sempre vai ao relógio (0) e para baixo (deltaY < 0) ao timer (1..N)
        let maxPage = root.runningTimers.length;
        if (deltaY < 0) {
            root.activeTimerPage = Math.min(maxPage, root.activeTimerPage + 1);
        } else {
            root.activeTimerPage = Math.max(0, root.activeTimerPage - 1);
        }
    }

    function toggleCurrentTimerPlayPause() {
        if (!root.hasActiveTimer) return;
        let target = root.currentTimerItem || root.runningTimers[0];
        if (!target) return;

        let targetId = target.id ? String(target.id) : "";
        timerToggleProc.running = false;
        timerToggleProc.command = targetId.length > 0
            ? [Theme.binDir + "/qs-timer", "toggle", targetId]
            : [Theme.binDir + "/qs-timer", "toggle"];
        timerToggleProc.running = true;
    }

    Process {
        id: timerToggleProc
        onExited: {
            if (!timerPollProc.running) {
                timerPollProc.running = true;
            }
        }
    }

    WheelHandler {
        enabled: root.hasActiveTimer
        onWheel: event => {
            root.handleBarWheel(event.angleDelta.y);
        }
    }

    readonly property color iosGreen: Theme.isDark ? "#30d158" : "#28cd41"
    readonly property color batteryColor: {
        if (isCharging) return root.iosGreen;        // Verde estilo iOS durante o carregamento
        if (batteryLevel < 20) return Theme.powerOff; // Vermelho abaixo de 20%
        if (batteryLevel <= 30) return Theme.lock;    // Amarelo até 30%
        return Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.38 : 0.24);
    }

    // Atualização em tempo real de data e hora
    function updateClock() {
        let d = new Date();
        let h = String(d.getHours()).padStart(2, '0');
        let m = String(d.getMinutes()).padStart(2, '0');
        let s = String(d.getSeconds()).padStart(2, '0');
        root.currentTime = h + ":" + m + ":" + s;
        root.currentDate = d;
    }

    // Telemetria rápida do estado do Timer via backend qs-timer
    Process {
        id: timerPollProc
        command: [Theme.binDir + "/qs-timer", "json"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0 && trimmed.startsWith("{")) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        let prevCount = root.runningTimers.length;
                        let prevRunningCount = 0;
                        for (let i = 0; i < root.runningTimers.length; i++) {
                            if (root.runningTimers[i] && root.runningTimers[i].paused !== 1) {
                                prevRunningCount++;
                            }
                        }

                        let activeList = [];
                        let pausedList = [];
                        if (Array.isArray(parsed.active_timers)) {
                            for (let i = 0; i < parsed.active_timers.length; i++) {
                                let t = parsed.active_timers[i];
                                if (t && t.active === 1 && t.completed !== 1 && (!t.type || t.type === "task")) {
                                    if (t.paused === 1) {
                                        pausedList.push(t);
                                    } else {
                                        activeList.push(t);
                                    }
                                }
                            }
                        } else if (parsed.active === 1 && parsed.completed !== 1 && (!parsed.type || parsed.type === "task")) {
                            if (parsed.paused === 1) {
                                pausedList.push(parsed);
                            } else {
                                activeList.push(parsed);
                            }
                        }

                        // Prioriza sempre timers ativos (em execução) antes dos pausados
                        let list = activeList.concat(pausedList);
                        root.runningTimers = list;

                        if (list.length === 0) {
                            root.activeTimerPage = 0;
                        } else if (prevCount === 0 && list.length > 0) {
                            root.activeTimerPage = 1;
                        } else if (prevRunningCount === 0 && activeList.length > 0 && root.activeTimerPage > 0) {
                            root.activeTimerPage = 1;
                        } else if (list.length > prevCount) {
                            root.activeTimerPage = activeList.length > 0 ? activeList.length : list.length;
                        } else if (root.activeTimerPage > list.length) {
                            root.activeTimerPage = list.length;
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    property int pollTickCount: 0

    Timer {
        interval: 1000
        running: root.visible
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.updateClock();
            root.pollTickCount = (root.pollTickCount + 1) % 60;
            // Timer ativo: consulta a cada 1s; sem timer ativo: consulta a cada 5s (poupa forks na CPU)
            if ((root.runningTimers.length > 0 || (root.pollTickCount % 5) === 0) && !timerPollProc.running) {
                timerPollProc.running = true;
            }
            // Gravação ativa: consulta a cada 1s; inativa: a cada 5s
            if ((root.isRecording || (root.pollTickCount % 5) === 0) && !recStatusProc.running) {
                recStatusProc.running = true;
            }
        }
    }

    // Telemetria do status de gravação de tela via backend qs-screen
    Process {
        id: recStatusProc
        command: [Theme.binDir + "/qs-screen", "record", "status"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0 && trimmed.startsWith("{")) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.isRecording = !!parsed.recording;
                        root.isRecordPaused = !!parsed.paused;
                        if (parsed.formatted) root.formattedRecordDuration = parsed.formatted;
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Telemetria rápida de bateria via backend qs-battery
    Process {
        id: batProc
        command: [Theme.binDir + "/qs-battery"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        let hb = (parsed.hasBattery === true || parsed.has_battery === 1);
                        if (parsed.hasBattery === undefined && parsed.has_battery === undefined) {
                            hb = (parsed.status !== undefined && parsed.status !== "None" && parsed.status !== "Unknown");
                        }
                        root.hasBattery = hb;
                        if (parsed.percent !== undefined) {
                            root.batteryLevel = parsed.percent;
                            root.batteryPercent = parsed.percent + "%";
                        }
                        if (parsed.charging !== undefined) {
                            root.isCharging = hb && (parsed.charging === 1);
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Timer de atualização rápida da bateria (a cada 5s enquanto visível)
    Timer {
        interval: 5000
        running: root.visible
        repeat: true
        triggeredOnStart: true
        onTriggered: batProc.running = true
    }

    function refreshMinimizedWindows(): void {
        if (!minWindowsProc.running) {
            minWindowsProc.running = true;
        }
    }

    function restoreMinimizedWindow(address): void {
        if (!address || address.length === 0) return;
        restoreMinProc.running = false;
        restoreMinProc.command = [Theme.binDir + "/qs-windows", "focus", address];
        restoreMinProc.running = true;
    }

    function resolveMinimizedIcon(winData): string {
        if (!winData) return "";
        if (winData.icon && winData.icon.length > 0) {
            return "file://" + winData.icon;
        }
        let c1 = winData.class || "";
        let c2 = winData.initialClass || "";
        let entry = (c1.length > 0 ? DesktopEntries.heuristicLookup(c1) : null)
                 || (c2.length > 0 ? DesktopEntries.heuristicLookup(c2) : null);
        if (entry && entry.icon && entry.icon.length > 0) {
            let p = Quickshell.iconPath(entry.icon, true);
            if (p && p.length > 0) return p;
        }
        if (c1.length > 0) {
            let p1 = Quickshell.iconPath(c1, true) || Quickshell.iconPath(c1.toLowerCase(), true);
            if (p1 && p1.length > 0) return p1;
        }
        return "";
    }

    // Consulta event-driven das janelas minimizadas (sem polling contínuo desnecessário)
    Process {
        id: minWindowsProc
        command: [Theme.binDir + "/qs-windows", "list"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    let all = Array.isArray(parsed.windows) ? parsed.windows : [];
                    let mins = [];
                    for (let i = 0; i < all.length; i++) {
                        if (all[i] && all[i].isMinimized === true) {
                            mins.push(all[i]);
                        }
                    }
                    root.minimizedWindows = mins;
                } catch (e) {}
            }
        }
    }

    Process {
        id: restoreMinProc
        onExited: root.refreshMinimizedWindows()
    }

    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (!event) return;
            let n = event.name || "";
            if (n === "movewindow" || n === "movewindowv2" || n === "closewindow" || n === "openwindow") {
                root.refreshMinimizedWindows();
            }
        }
    }

    Connections {
        target: Theme
        function onIconThemeChanged() {
            root.refreshMinimizedWindows();
        }
    }

    onVisibleChanged: {
        if (root.visible) {
            root.updateClock();
            batProc.running = true;
            if (!timerPollProc.running) {
                timerPollProc.running = true;
            }
            if (!recStatusProc.running) {
                recStatusProc.running = true;
            }
            root.refreshMinimizedWindows();
        }
    }

    Component.onCompleted: {
        root.updateClock();
        batProc.running = true;
        timerPollProc.running = true;
        recStatusProc.running = true;
        root.refreshMinimizedWindows();
    }

    // ==============================================================
    // 1. LINHA PRINCIPAL SINCRONIZADA (O vão elástico empurra ambos juntos)
    // ==============================================================
    Row {
        id: topRow
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: root.isBarExpanded ? 11 : Math.round((44 - implicitHeight) / 2)
        z: 5 // Camada superior
        visible: opacity > 0.01
        opacity: root.primaryContentFits ? 1.0 : 0.0

        Behavior on anchors.topMargin {
            NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
            NumberAnimation {
                duration: root.primaryContentFits ? 180 : 100
                easing.type: Easing.OutCubic
            }
        }

        // Relógio / Timer em andamento (Rolável via scroll quando há timer ativo; clicável no modo expandido)
        Item {
            id: clockGroup
            readonly property real activeContentWidth: root.displayingTimer ? timerInfoRow.implicitWidth : clockRow.implicitWidth
            implicitWidth: (root.hasActiveTimer ? (pageDots.width + 6) : 0) + activeContentWidth
            implicitHeight: Math.max(clockRow.implicitHeight, timerInfoRow.implicitHeight)
            width: implicitWidth
            height: implicitHeight
            anchors.verticalCenter: parent.verticalCenter

            Rectangle {
                anchors.fill: parent
                anchors.leftMargin: -6
                anchors.rightMargin: -6
                anchors.topMargin: -3
                anchors.bottomMargin: -3
                radius: 6
                color: (root.isBarExpanded && clockMouse.containsMouse) ? Theme.surfaceHover : "transparent"

                Behavior on color {
                    ColorAnimation { duration: 150 }
                }
            }

            // Indicador sutil de páginas roláveis (Relógio <-> Timer) quando há timer ativo
            Column {
                id: pageDots
                spacing: 3
                width: 4
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                visible: root.hasActiveTimer

                Rectangle {
                    width: 4
                    height: 4
                    radius: 2
                    color: !root.displayingTimer ? Theme.accent : Theme.muted
                    opacity: !root.displayingTimer ? 1.0 : 0.35
                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }

                Rectangle {
                    width: 4
                    height: 4
                    radius: 2
                    color: root.displayingTimer ? Theme.accent : Theme.muted
                    opacity: root.displayingTimer ? 1.0 : 0.35
                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }
            }

            // Viewport com rolagem vertical fluida entre Relógio e Timer
            Item {
                id: rollViewport
                anchors.left: parent.left
                anchors.leftMargin: root.hasActiveTimer ? (pageDots.width + 6) : 0
                anchors.verticalCenter: parent.verticalCenter
                width: clockGroup.activeContentWidth
                height: parent.height
                clip: true

                // Visão 1: Relógio
                Row {
                    id: clockRow
                    spacing: 6
                    height: parent.height
                    y: root.displayingTimer ? -parent.height : 0
                    opacity: root.displayingTimer ? 0.0 : 1.0
                    visible: opacity > 0.01

                    Behavior on y {
                        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                    }
                    Behavior on opacity {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }

                    Text {
                        text: "\udb82\udd54" // 󰥔 nf-md-clock
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: (root.isBarExpanded && clockMouse.containsMouse) ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter

                        Behavior on color {
                            ColorAnimation { duration: 150 }
                        }
                    }

                    Text {
                        text: root.currentTime
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 13
                        color: (root.isBarExpanded && clockMouse.containsMouse) ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter

                        Behavior on color {
                            ColorAnimation { duration: 150 }
                        }
                    }
                }

                // Visão 2: Timer em Andamento (Tempo restante + Alertas até aqui)
                Row {
                    id: timerInfoRow
                    spacing: 8
                    height: parent.height
                    y: root.displayingTimer ? 0 : parent.height
                    opacity: root.displayingTimer ? 1.0 : 0.0
                    visible: opacity > 0.01

                    Behavior on y {
                        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                    }
                    Behavior on opacity {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }

                    // Tempo restante para terminar
                    Row {
                        spacing: 5
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            text: "󰔛" // nf-md-timer (Regra 9: mantém sempre o ícone primário)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            color: (root.isBarExpanded && clockMouse.containsMouse)
                                ? Theme.accent
                                : (root.timerPhase === "pause" ? Theme.lock : Theme.accent)
                            opacity: root.timerPaused ? 0.40 : 1.0
                            anchors.verticalCenter: parent.verticalCenter

                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        Text {
                            text: (root.timerPhase === "pause" && root.timerPauseDurationSec > 0)
                                ? (root.timerRemainingStr + " (" + root.timerPauseRemainingStr + ")")
                                : root.timerRemainingStr
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 13
                            color: (root.isBarExpanded && clockMouse.containsMouse) ? Theme.accent : Theme.fg
                            opacity: root.timerPaused ? 0.40 : 1.0
                            anchors.verticalCenter: parent.verticalCenter

                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }
                    }

                    // Quantidade de alertas até aqui
                    Row {
                        spacing: 4
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            text: "󰂚" // nf-md-bell
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: Theme.accent
                            opacity: root.timerPaused ? 0.40 : 1.0
                            anchors.verticalCenter: parent.verticalCenter

                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        Text {
                            text: root.timerAlertsTriggered + "/" + Math.max(1, root.timerTotalAlerts)
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 12
                            color: (root.isBarExpanded && clockMouse.containsMouse) ? Theme.accent : Theme.fg
                            opacity: root.timerPaused ? 0.40 : 1.0
                            anchors.verticalCenter: parent.verticalCenter

                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }
                    }
                }
            }

            MouseArea {
                id: clockMouse
                anchors.fill: parent
                anchors.margins: -4
                enabled: root.isBarExpanded || root.hasActiveTimer
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                cursorShape: (root.isBarExpanded || root.displayingTimer) ? Qt.PointingHandCursor : Qt.ArrowCursor
                onWheel: wheel => {
                    root.handleBarWheel(wheel.angleDelta.y);
                    wheel.accepted = true;
                }
                onClicked: mouse => {
                    if (mouse.button === Qt.RightButton) {
                        if (root.hasActiveTimer) {
                            root.toggleCurrentTimerPlayPause();
                        }
                    } else if (root.isBarExpanded) {
                        root.toggleTimerRequested();
                    }
                }
            }
        }

        // Indicador de Gravação de Tela (Apenas o círculo de gravação sem detalhes adicionais)
        Item {
            id: recItem
            visible: root.isRecording
            implicitWidth: 16
            implicitHeight: 16
            width: root.isRecording ? implicitWidth : 0
            height: implicitHeight
            anchors.verticalCenter: parent.verticalCenter
            clip: true

            Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

            // Círculo de gravação estilo iOS (Pulsante vermelho quando gravando, branco opaco atenuado na pausa)
            Rectangle {
                id: recCircle
                width: 10
                height: 10
                radius: 5
                anchors.centerIn: parent
                color: root.isRecordPaused ? "#ffffff" : "#ff453a"
                opacity: root.isRecordPaused ? 0.38 : 1.0
                scale: recMouse.containsMouse ? 1.25 : 1.0

                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on color { ColorAnimation { duration: 150 } }
                Behavior on opacity { NumberAnimation { duration: 150 } }

                SequentialAnimation on opacity {
                    running: root.isRecording && !root.isRecordPaused
                    loops: Animation.Infinite
                    NumberAnimation { from: 1.0; to: 0.25; duration: 600 }
                    NumberAnimation { from: 0.25; to: 1.0; duration: 600 }
                }
            }

            MouseArea {
                id: recMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.openRecordMenuRequested();
                }
            }
        }

        // Vão elástico central com física Jelly overshoot (empurra relógio e bateria juntos!)
        Item {
            id: middleSpacer
            height: 1
            visible: root.hasBattery || root.isBarExpanded
            width: root.isBarExpanded ? (root.hasBattery ? 84 : 72) : (root.hasBattery ? 14 : 0)

            Behavior on width {
                NumberAnimation {
                    duration: 380
                    easing.type: Easing.OutBack
                    easing.overshoot: root.isBarExpanded ? 1.35 : 1.10
                }
            }
        }

        // Bateria animada de tamanho fixo (oculta em desktops sem bateria)
        Item {
            visible: root.hasBattery
            width: root.hasBattery ? batteryGroup.implicitWidth : 0
            height: root.hasBattery ? Math.max(22, batteryGroup.implicitHeight) : 0
            anchors.verticalCenter: parent.verticalCenter

            readonly property string batDisplayMode: Theme.barBatteryMode

            Rectangle {
                anchors.fill: parent
                anchors.leftMargin: -5
                anchors.rightMargin: -5
                anchors.topMargin: -2
                anchors.bottomMargin: -2
                radius: 6
                color: (root.isBarExpanded && batteryPillMouse.containsMouse) ? Theme.surfaceHover : "transparent"

                Behavior on color {
                    ColorAnimation { duration: 150 }
                }
            }

            Row {
                id: batteryGroup
                spacing: 5
                anchors.centerIn: parent

                // Ícone animado de bateria (tamanho sempre idêntico carregando ou descarregando)
                Row {
                    spacing: 1.5
                    anchors.verticalCenter: parent.verticalCenter

                    Item {
                        id: batteryCapsule
                        width: 33
                        height: 14
                        anchors.verticalCenter: parent.verticalCenter

                        readonly property real fillRatio: Math.max(0.08, Math.min(1.0, root.batteryLevel / 100.0))

                        // Fundo translúcido da bateria
                        SmoothRect {
                            anchors.fill: parent
                            radius: 4
                            color: Theme.isDark
                                ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                        }

                        // Camada de preenchimento animada (recortada dentro da cápsula)
                        Item {
                            id: fillClipBox
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            clip: true
                            width: Math.round(batteryCapsule.width * batteryCapsule.fillRatio)

                            Behavior on width {
                                NumberAnimation { duration: 420; easing.type: Easing.OutCubic }
                            }

                            SequentialAnimation on opacity {
                                running: root.visible && !root.isCharging && root.batteryLevel < 20
                                loops: Animation.Infinite
                                onRunningChanged: {
                                    if (!running) fillClipBox.opacity = 1.0;
                                }
                                NumberAnimation { to: 0.55; duration: 750; easing.type: Easing.InOutSine }
                                NumberAnimation { to: 1.0; duration: 750; easing.type: Easing.InOutSine }
                            }

                            SmoothRect {
                                width: batteryCapsule.width
                                height: batteryCapsule.height
                                radius: 4
                                opacity: root.isCharging ? (Theme.isDark ? 0.72 : 0.45) : ((root.batteryLevel <= 30) ? (Theme.isDark ? 0.68 : 0.46) : 1.0)
                                color: root.batteryColor
                                Behavior on color { ColorAnimation { duration: 200 } }
                            }

                            // Onda líquida de carregamento (ativa apenas quando visível e carregando)
                            Rectangle {
                                id: chargeShimmer
                                visible: root.visible && root.isCharging
                                y: 0
                                width: 14
                                height: batteryCapsule.height
                                rotation: 12
                                gradient: Gradient {
                                    orientation: Gradient.Horizontal
                                    GradientStop { position: 0.0; color: "transparent" }
                                    GradientStop { position: 0.5; color: Qt.rgba(1.0, 1.0, 1.0, 0.40) }
                                    GradientStop { position: 1.0; color: "transparent" }
                                }

                                SequentialAnimation on x {
                                    running: root.visible && root.isCharging
                                    loops: Animation.Infinite
                                    PropertyAction { value: -16 }
                                    NumberAnimation { to: batteryCapsule.width + 6; duration: 1250; easing.type: Easing.OutCubic }
                                    PauseAnimation { duration: 550 }
                                }
                            }
                        }

                        // Sombra sutil sob texto no modo "inside"
                        Row {
                            visible: Theme.barBatteryMode === "inside"
                            anchors.centerIn: parent
                            anchors.verticalCenterOffset: 1
                            spacing: 1
                            z: 2
                            opacity: Theme.isDark ? 0.55 : 0.28

                            Item {
                                visible: root.isCharging
                                width: 6.5
                                height: 10
                            }

                            Text {
                                text: String(root.batteryLevel)
                                font.family: "JetBrainsMono Nerd Font"
                                font.weight: Font.Black
                                font.pixelSize: 14
                                color: Theme.bg
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        // Camada interna: números grandes em negrito (modo "inside") OU apenas raio central (modos "outside"/"icon")
                        Row {
                            anchors.centerIn: parent
                            spacing: 1
                            z: 3

                            Shape {
                                id: fgBoltShape
                                visible: root.isCharging
                                width: (Theme.barBatteryMode === "inside") ? 6.5 : 8
                                height: (Theme.barBatteryMode === "inside") ? 10.5 : 11
                                anchors.verticalCenter: parent.verticalCenter
                                preferredRendererType: Shape.CurveRenderer
                                antialiasing: true

                                ShapePath {
                                    strokeColor: "transparent"
                                    strokeWidth: 0
                                    fillColor: Theme.fg
                                    startX: fgBoltShape.width * 0.58
                                    startY: fgBoltShape.height * 0.04

                                    PathLine { x: fgBoltShape.width * 0.14; y: fgBoltShape.height * 0.56 }
                                    PathLine { x: fgBoltShape.width * 0.48; y: fgBoltShape.height * 0.56 }
                                    PathLine { x: fgBoltShape.width * 0.36; y: fgBoltShape.height * 0.96 }
                                    PathLine { x: fgBoltShape.width * 0.86; y: fgBoltShape.height * 0.44 }
                                    PathLine { x: fgBoltShape.width * 0.52; y: fgBoltShape.height * 0.44 }
                                    PathLine { x: fgBoltShape.width * 0.58; y: fgBoltShape.height * 0.04 }
                                }
                            }

                            Text {
                                visible: Theme.barBatteryMode === "inside"
                                text: String(root.batteryLevel)
                                font.family: "JetBrainsMono Nerd Font"
                                font.weight: Font.Black
                                font.pixelSize: 14
                                color: Theme.fg
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }

                    // Pino positivo lateral da bateria
                    SmoothRect {
                        width: 2.2
                        height: 6
                        radius: 1.1
                        anchors.verticalCenter: parent.verticalCenter
                        color: (root.isCharging && root.batteryLevel >= 100)
                            ? root.iosGreen
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.45)
                        Behavior on color { ColorAnimation { duration: 200 } }
                    }
                }

                // Percentual externo (visível apenas no modo "outside")
                Text {
                    visible: Theme.barBatteryMode === "outside"
                    text: root.batteryPercent
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 13
                    color: root.isCharging ? root.iosGreen : Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                    Behavior on color { ColorAnimation { duration: 150 } }
                }
            }

            MouseArea {
                id: batteryPillMouse
                anchors.fill: parent
                enabled: root.hasBattery && root.isBarExpanded
                hoverEnabled: true
                cursorShape: root.isBarExpanded ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (root.isBarExpanded) {
                        root.openBatteryMonitorRequested();
                    }
                }
            }
        }
    }

    // ==============================================================
    // 2. DATA (Surge com animação elástica escalonada estilo iOS ao expandir — clique abre o Calendário)
    // ==============================================================
    Item {
        id: dateGroup
        z: 2
        x: 16
        y: 44 // Posição vertical estável: 12px após a linha superior de 26px + respiro
        width: dateRow.implicitWidth
        height: Math.max(20, dateRow.implicitHeight)
        transformOrigin: Item.Left // Emerge a partir da esquerda com efeito orgânico

        visible: opacity > 0.01
        opacity: root.expandedRowFits ? 1.0 : 0.0
        scale: root.expandedRowFits ? 1.0 : 0.60

        Behavior on opacity {
            NumberAnimation {
                duration: root.expandedRowFits ? 220 : 120
                easing.type: Easing.OutCubic
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: root.expandedRowFits ? 280 : 120
                easing.type: root.expandedRowFits ? Easing.OutBack : Easing.OutCubic
                easing.overshoot: 1.30 // Spring idêntico ao iPhone
            }
        }

        Row {
            id: dateRow
            spacing: 6
            anchors.verticalCenter: parent.verticalCenter

            Text {
                text: "󰸗"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 13
                color: Theme.accent
                anchors.verticalCenter: parent.verticalCenter
            }

            Text {
                text: I18n.formatShortDate(root.currentDate)
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 12
                font.bold: true
                color: dateMouse.containsMouse ? Theme.accent : Theme.fg
                anchors.verticalCenter: parent.verticalCenter

                Behavior on color { ColorAnimation { duration: 150 } }
            }
        }

        MouseArea {
            id: dateMouse
            anchors.fill: parent
            anchors.margins: -4
            enabled: root.expandedRowFits
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.toggleCalendarRequested()
        }
    }

    // ==============================================================
    // 3. BOTÃO DE ABERTURA DA CENTRAL DE CONTROLE (Abaixo da Bateria no Modo Expandido)
    // ==============================================================
    Item {
        id: menuBtn
        z: 2
        anchors.right: parent.right
        anchors.rightMargin: 16
        y: 44 // Alinhado verticalmente com a Data
        width: 24
        height: 20
        transformOrigin: Item.Right

        visible: opacity > 0.01
        opacity: root.expandedRowFits ? 1.0 : 0.0
        scale: root.expandedRowFits ? 1.0 : 0.60

        Behavior on opacity {
            NumberAnimation {
                duration: root.expandedRowFits ? 220 : 120
                easing.type: Easing.OutCubic
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: root.expandedRowFits ? 280 : 120
                easing.type: root.expandedRowFits ? Easing.OutBack : Easing.OutCubic
                easing.overshoot: 1.30
            }
        }

        Rectangle {
            id: menuBtnBg
            anchors.fill: parent
            radius: 6
            color: menuMouse.containsMouse ? Theme.surfaceHover : "transparent"
            border.width: 0
            border.color: "transparent"

            Behavior on color {
                ColorAnimation { duration: 150 }
            }
        }

        Text {
            anchors.centerIn: parent
            text: "󰍜" // nf-md-menu
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 14
            color: menuMouse.containsMouse ? Theme.accent : Theme.fg
            Behavior on color {
                ColorAnimation { duration: 150 }
            }
        }

        MouseArea {
            id: menuMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                root.toggleControlCenterRequested();
            }
        }
    }

    // ==============================================================
    // 4. TERCEIRA CAMADA: ÍCONES CENTRALIZADOS DAS JANELAS MINIMIZADAS
    // ==============================================================
    Item {
        id: minimizedTrayContainer
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        y: 68
        height: root.minSlotSize
        z: 3
        transformOrigin: Item.Top

        visible: opacity > 0.01
        opacity: root.minimizedTrayFits ? 1.0 : 0.0
        scale: root.minimizedTrayFits ? 1.0 : 0.72

        Behavior on opacity {
            NumberAnimation {
                duration: root.minimizedTrayFits ? 220 : 120
                easing.type: Easing.OutCubic
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: root.minimizedTrayFits ? 280 : 120
                easing.type: root.minimizedTrayFits ? Easing.OutBack : Easing.OutCubic
                easing.overshoot: 1.25
            }
        }

        Row {
            id: minimizedIconsRow
            anchors.centerIn: parent
            spacing: root.minSlotSpacing

            Repeater {
                model: root.minimizedWindows

                delegate: Item {
                    id: minIconItem
                    required property var modelData
                    readonly property string iconSource: root.resolveMinimizedIcon(modelData)

                    width: root.minSlotSize
                    height: root.minSlotSize

                    Item {
                        anchors.centerIn: parent
                        width: 18
                        height: 18
                        transformOrigin: Item.Center
                        rotation: minIconMouse.containsMouse ? 20 : 0
                        scale: minIconMouse.containsMouse ? 1.25 : 1.0

                        Behavior on rotation {
                            NumberAnimation { duration: 170; easing.type: Easing.OutBack; easing.overshoot: 1.25 }
                        }
                        Behavior on scale {
                            NumberAnimation { duration: 170; easing.type: Easing.OutBack; easing.overshoot: 1.25 }
                        }

                        Image {
                            id: minImg
                            anchors.fill: parent
                            source: minIconItem.iconSource
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            mipmap: true
                            asynchronous: true
                            visible: status === Image.Ready
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: !minImg.visible
                            text: "󰖲"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 15
                            color: minIconMouse.containsMouse ? Theme.accent : Theme.fg
                            Behavior on color { ColorAnimation { duration: 140 } }
                        }
                    }

                    MouseArea {
                        id: minIconMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.restoreMinimizedWindow(minIconItem.modelData.address)
                    }
                }
            }
        }
    }
}
