import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    signal closeRequested()

    // Dimensões intrínsecas calculadas matematicamente pelo conteúdo ativo (Regra 2 do GEMINI.md)
    implicitWidth: 420
    implicitHeight: Math.max(180, contentCol.implicitHeight + 28)
    width: implicitWidth
    height: implicitHeight

    focus: true
    Keys.priority: Keys.BeforeItem
    property int focusAttempts: 0

    // Aba ativa: "task" (Timer de Tarefas), "simple" (Timer Simples), "stopwatch" (Cronômetro), "alarms" (Alarmes)
    property string activeTab: "task"
    // ID do timer cujos detalhes estão expandidos no momento (vazio = todos compactos)
    property string expandedTimerId: ""
    onExpandedTimerIdChanged: {
        root.alertCountDirty = false;
        if (root.expandedTimerId !== "" && root.activeTimersMap[root.expandedTimerId]) {
            root.inputAlertCount = String(root.activeTimersMap[root.expandedTimerId].alerts_triggered || 0);
        } else {
            root.inputAlertCount = "";
        }
    }
    // Lista reativa de todos os timers ativos em paralelo
    property var activeTimers: []

    // Mapeamento e lista estável de IDs dos timers ativos para evitar recriação destrutiva dos delegados a cada 1s
    property var activeTimersMap: ({})
    property var activeTimerIds: []

    function syncActiveTimerIds() {
        let newIds = [];
        if (Array.isArray(root.activeTimers)) {
            for (let i = 0; i < root.activeTimers.length; i++) {
                let t = root.activeTimers[i];
                if (!t || !t.id) continue;
                if (root.activeTab === "task" && t.type === "task") newIds.push(t.id);
                else if (root.activeTab === "simple" && t.type === "simple") newIds.push(t.id);
            }
        }
        let same = (root.activeTimerIds.length === newIds.length);
        if (same) {
            for (let j = 0; j < newIds.length; j++) {
                if (root.activeTimerIds[j] !== newIds[j]) {
                    same = false;
                    break;
                }
            }
        }
        if (!same) {
            root.activeTimerIds = newIds;
        }
    }

    onActiveTimersChanged: root.syncActiveTimerIds()
    onActiveTabChanged: root.syncActiveTimerIds()

    readonly property var currentTabActiveTimers: {
        if (!Array.isArray(root.activeTimers)) return [];
        let list = [];
        for (let i = 0; i < root.activeTimers.length; i++) {
            let t = root.activeTimers[i];
            if (!t) continue;
            if (root.activeTab === "task" && t.type === "task") list.push(t);
            else if (root.activeTab === "simple" && t.type === "simple") list.push(t);
        }
        return list;
    }

    readonly property var currentTabSavedTimers: {
        if (!Array.isArray(root.savedTimers)) return [];
        let list = [];
        for (let i = 0; i < root.savedTimers.length; i++) {
            let t = root.savedTimers[i];
            if (!t) continue;
            let tType = (t.type && String(t.type).length > 0)
                ? String(t.type)
                : ((t.alert_seconds > 0) ? "task" : "simple");
            if (root.activeTab === "task" && tType === "task") {
                list.push(t);
            } else if (root.activeTab === "simple" && tType === "simple") {
                list.push(t);
            }
        }
        return list;
    }

    readonly property bool hasActiveTaskTimer: {
        if (!Array.isArray(root.activeTimers)) return false;
        for (let i = 0; i < root.activeTimers.length; i++) {
            if (root.activeTimers[i] && root.activeTimers[i].type === "task") return true;
        }
        return false;
    }

    readonly property bool hasActiveSimpleTimer: {
        if (!Array.isArray(root.activeTimers)) return false;
        for (let i = 0; i < root.activeTimers.length; i++) {
            if (root.activeTimers[i] && root.activeTimers[i].type === "simple") return true;
        }
        return false;
    }

    readonly property bool isCurrentTabTimerActive: root.activeTimerIds.length > 0

    readonly property bool isTimerDetailsExpanded: {
        if (root.expandedTimerId === "") return false;
        for (let i = 0; i < root.activeTimerIds.length; i++) {
            if (root.activeTimerIds[i] === root.expandedTimerId) return true;
        }
        return false;
    }

    readonly property bool hasEnabledAlarm: {
        if (!Array.isArray(root.alarmsList)) return false;
        for (let i = 0; i < root.alarmsList.length; i++) {
            if (root.alarmsList[i] && root.alarmsList[i].enabled === 1) return true;
        }
        return false;
    }

    onTimerActiveChanged: {
        if (!root.timerActive) {
            root.expandedTimerId = "";
        }
    }

    // Estado reativo sincronizado com o backend C (~/.local/bin/qs-timer json)
    property bool timerActive: false
    property bool timerRunning: false
    property bool timerPaused: false
    property bool timerCompleted: false
    property bool timerRecovered: false
    property string timerType: "task"
    property string timerName: ""
    property string timerPhase: "idle"
    property int totalSeconds: 3600
    property int elapsedSeconds: 0
    property int remainingSeconds: 3600
    property int alertIntervalSeconds: 180
    property int currentAlertRemaining: 180
    property int alertsTriggered: 0
    property int totalAlerts: 20
    property int pauseDurationSeconds: 60
    property int currentPauseRemaining: 60
    property int totalPauseElapsedSeconds: 0
    property int totalPausePlannedSeconds: 1200
    property string elapsedStr: "00:00:00"
    property string remainingStr: "01:00:00"
    property string totalStr: "01:00:00"
    property string alertIntervalStr: "00:03:00"
    property string nextAlertStr: "00:03:00"
    property string pauseDurationStr: "00:01:00"
    property string currentPauseRemainingStr: "00:01:00"
    property string totalPauseElapsedStr: "00:00:00"
    property string totalPausePlannedStr: "00:20:00"
    property string startTimeStr: "--:--:--"
    property string endTimeStr: "--:--:--"

    // Estado de recuperação de desligamento/suspensão
    property bool canRecover: false
    property string recoverName: ""
    property string recoverElapsedStr: "00:00:00"
    property string recoverTotalStr: "01:00:00"

    // Estado do Cronômetro
    property bool swRunning: false
    property int swElapsedSeconds: 0
    property string swElapsedStr: "00:00:00"
    property var swLaps: []

    // Listas persistidas no cache JSON (~/.cache/quickshell/timers.json)
    property var savedTimers: []
    property var alarmsList: []

    // Campos de configuração do formulário
    property string inputName: "Tarefa 1h"
    property string inputTotal: "1h"
    property string inputAlert: "3m"
    property string inputPause: "1m"
    property string inputAlertStart: "0"

    // Campos de ajuste em tempo real (quantidade digitada + seleção de minutos ou horas)
    property string inputAdjustAmount: "5"
    property string adjustUnit: "m"
    property string alertAdjustMode: "offset" // "offset" = só altera contagem; "sync" = sincroniza tempo decorrido até o alerta
    property string inputAlertCount: ""
    property bool alertCountDirty: false
    property bool isAlertCountFieldFocused: false

    // Campos de novo alarme
    property string inputAlarmTime: "08:00"
    property string inputAlarmName: ""
    property int focusedRepeaterInputCount: 0

    readonly property bool isInputFocused: nameField.activeFocus || totalField.activeFocus || alertField.activeFocus || pauseField.activeFocus || alertStartField.activeFocus || alarmTimeInput.activeFocus || alarmNameInput.activeFocus || (focusedRepeaterInputCount > 0)

    onIsInputFocusedChanged: {
        if (isInputFocused) {
            focusWatcherTimer.stop();
        }
    }

    function resetAndFocus() {
        root.focusAttempts = 0;
        root.forceActiveFocus();
        if (!root.activeFocus && !root.isInputFocused) {
            focusWatcherTimer.restart();
        }
        root.refreshState();
    }

    Component.onCompleted: {
        root.resetAndFocus();
    }

    onActiveFocusChanged: {
        if (activeFocus) {
            focusWatcherTimer.stop();
        }
    }

    Timer {
        id: focusWatcherTimer
        interval: 35
        repeat: true
        running: false
        onTriggered: {
            if (root.activeFocus || root.isInputFocused) {
                stop();
                return;
            }
            root.focusAttempts++;
            root.forceActiveFocus();
            if (root.activeFocus || root.isInputFocused || root.focusAttempts >= 10) {
                stop();
            }
        }
    }

    // Processo para leitura de estado em JSON do backend em C
    Process {
        id: statusProc
        command: [Theme.binDir + "/qs-timer", "json"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = (data || "").trim();
                if (trimmed.length === 0) return;
                try {
                    let p = JSON.parse(trimmed);
                    root.timerActive = (p.active === 1);
                    root.timerRunning = (p.running === 1);
                    root.timerPaused = (p.paused === 1);
                    root.timerCompleted = (p.completed === 1);
                    root.timerRecovered = (p.recovered === 1);
                    root.timerType = p.type || "task";
                    root.timerName = p.name || "";
                    root.timerPhase = p.phase || "idle";
                    root.totalSeconds = p.total_seconds || 0;
                    root.elapsedSeconds = p.elapsed_seconds || 0;
                    root.remainingSeconds = p.remaining_seconds || 0;
                    root.alertIntervalSeconds = p.alert_interval_seconds || 0;
                    root.currentAlertRemaining = p.current_alert_remaining || 0;
                    root.alertsTriggered = p.alerts_triggered || 0;
                    root.totalAlerts = p.total_alerts || 0;
                    root.pauseDurationSeconds = p.pause_duration_seconds || 0;
                    root.currentPauseRemaining = p.current_pause_remaining || 0;
                    root.totalPauseElapsedSeconds = p.total_pause_elapsed_seconds || 0;
                    root.totalPausePlannedSeconds = p.total_pause_planned_seconds || 0;
                    root.elapsedStr = p.elapsed_str || "00:00:00";
                    root.remainingStr = p.remaining_str || "00:00:00";
                    root.totalStr = p.total_str || "00:00:00";
                    root.alertIntervalStr = p.alert_interval_str || "00:00:00";
                    root.nextAlertStr = p.next_alert_str || "00:00:00";
                    root.pauseDurationStr = p.pause_duration_str || "00:00:00";
                    root.currentPauseRemainingStr = p.current_pause_remaining_str || "00:00:00";
                    root.totalPauseElapsedStr = p.total_pause_elapsed_str || "00:00:00";
                    root.totalPausePlannedStr = p.total_pause_planned_str || "00:00:00";
                    root.startTimeStr = p.start_time_str || "--:--:--";
                    root.endTimeStr = p.end_time_str || "--:--:--";

                    root.canRecover = (p.can_recover === 1);
                    root.recoverName = p.recover_name || "";
                    root.recoverElapsedStr = p.recover_elapsed_str || "00:00:00";
                    root.recoverTotalStr = p.recover_total_str || "00:00:00";

                    root.swRunning = (p.sw_running === 1);
                    root.swElapsedSeconds = p.sw_elapsed_seconds || 0;
                    root.swElapsedStr = p.sw_elapsed_str || "00:00:00";
                    root.swLaps = Array.isArray(p.sw_laps) ? p.sw_laps : [];

                    root.savedTimers = Array.isArray(p.saved_timers) ? p.saved_timers : [];
                    root.alarmsList = Array.isArray(p.alarms) ? p.alarms : [];
                    let rawActive = Array.isArray(p.active_timers) ? p.active_timers : [];
                    let newMap = {};
                    for (let i = 0; i < rawActive.length; i++) {
                        let itm = rawActive[i];
                        if (itm && itm.id) {
                            newMap[itm.id] = itm;
                        }
                    }
                    root.activeTimersMap = newMap;
                    root.activeTimers = rawActive;
                    root.syncActiveTimerIds();
                    if (root.expandedTimerId !== "") {
                        let foundExp = false;
                        for (let i = 0; i < root.activeTimers.length; i++) {
                            if (root.activeTimers[i] && root.activeTimers[i].id === root.expandedTimerId) {
                                foundExp = true;
                                break;
                            }
                        }
                        if (!foundExp) root.expandedTimerId = "";
                    }
                    if (!root.alertCountDirty && !root.isAlertCountFieldFocused && root.expandedTimerId !== "" && newMap[root.expandedTimerId]) {
                        root.inputAlertCount = String(newMap[root.expandedTimerId].alerts_triggered || 0);
                    }
                } catch (e) {
                    // ignora linha parcial
                }
            }
        }
    }

    // Processo para disparo de comandos ao backend C
    Process {
        id: actionProc
        onExited: {
            root.refreshState();
        }
    }

    function refreshState() {
        if (!statusProc.running) {
            statusProc.running = true;
        }
    }

    function runCommand(args) {
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-timer"].concat(args);
        actionProc.running = true;
    }

    function applyAlertCount(targetTimerId) {
        let raw = root.inputAlertCount.trim();
        if (raw.length === 0) return;
        let val = parseInt(raw, 10);
        if (isNaN(val) || val < 0) return;
        root.alertCountDirty = false;
        let args = ["set-alerts"];
        if (root.alertAdjustMode === "sync") {
            args.push("--sync");
        }
        args.push(String(val), targetTimerId);
        root.runCommand(args);
    }

    // Atualização em tempo real (1s) apenas enquanto a tela estiver visível (Economia de Recursos - Seção 3 do GEMINI.md)
    Timer {
        id: pollTimer
        interval: 1000
        running: root.visible
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refreshState()
    }

    // Fechamento via Tecla Escape (Regra 7 do GEMINI.md - Zero botão X)
    Keys.onEscapePressed: event => {
        event.accepted = true;
        root.closeRequested();
    }

    Keys.onTabPressed: event => {
        event.accepted = true;
        if (root.activeTab === "task") root.activeTab = "simple";
        else if (root.activeTab === "simple") root.activeTab = "stopwatch";
        else if (root.activeTab === "stopwatch") root.activeTab = "alarms";
        else root.activeTab = "task";
    }

    Keys.onPressed: event => {
        if (root.isInputFocused) return;

        let targetInput = null;
        if ((root.activeTab === "task" || root.activeTab === "simple") && !(root.isCurrentTabTimerActive && root.isTimerDetailsExpanded)) {
            targetInput = nameField;
        } else if (root.activeTab === "alarms") {
            targetInput = alarmNameInput;
        }
        if (!targetInput || targetInput.activeFocus) return;

        if (event.key === Qt.Key_Backspace) {
            event.accepted = true;
            if (targetInput.text.length > 0) {
                targetInput.text = targetInput.text.slice(0, -1);
            }
            targetInput.cursorPosition = targetInput.text.length;
            targetInput.forceActiveFocus();
            return;
        }

        // Inicia digitação direta no campo de texto ativo ao pressionar qualquer caractere imprimível (padrão WallpaperMenuScreen)
        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Space && event.key !== Qt.Key_Escape) {
            event.accepted = true;
            targetInput.text = targetInput.text + event.text;
            targetInput.cursorPosition = targetInput.text.length;
            targetInput.forceActiveFocus();
        }
    }

    // ==============================================================
    // CONTAINER PRINCIPAL
    // ==============================================================
    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 14
        width: 392
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO E SELETOR DE MODO (4 ABAS)
        // ----------------------------------------------------------
        RowLayout {
            width: parent.width
            height: 28
            spacing: 8

            Text {
                text: "󰔛"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 16
                color: Theme.accent
                Layout.alignment: Qt.AlignVCenter
            }

            Text {
                text: root.activeTab === "task"
                    ? I18n.t("taskTimer")
                    : (root.activeTab === "simple"
                        ? I18n.t("simpleTimer")
                        : (root.activeTab === "stopwatch" ? I18n.t("stopwatch") : I18n.t("alarms")))
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 14
                font.bold: true
                color: Theme.fg
                Layout.alignment: Qt.AlignVCenter
            }

            Item { Layout.fillWidth: true }

            // Botão para testar o alerta sonoro de sino de cozinha
            Rectangle {
                height: 24
                width: testBellRow.implicitWidth + 16
                radius: 8
                color: testBellMouse.containsMouse ? Theme.surfaceHover : Theme.surface
                Layout.alignment: Qt.AlignVCenter

                Behavior on color { ColorAnimation { duration: 150 } }

                Row {
                    id: testBellRow
                    anchors.centerIn: parent
                    spacing: 5
                    Text {
                        text: "󰂚"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: testBellMouse.containsMouse ? Theme.accent : Theme.muted
                    }
                    Text {
                        text: I18n.t("testBell")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: testBellMouse.containsMouse ? Theme.accent : Theme.muted
                    }
                }

                MouseArea {
                    id: testBellMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.runCommand(["test-sound"])
                }
            }
        }

        // Barra Segmentada das 4 Abas
        Rectangle {
            width: parent.width
            height: 34
            radius: 10
            color: Theme.surface

            Row {
                anchors.fill: parent
                anchors.margins: 3
                spacing: 3

                Repeater {
                    model: [
                        { id: "task",      icon: "󰔛", labelKey: "taskTimer" },
                        { id: "simple",    icon: "󰔟", labelKey: "simpleTimer" },
                        { id: "stopwatch", icon: "󰄉", labelKey: "stopwatch" },
                        { id: "alarms",    icon: "󰀠", labelKey: "alarms" }
                    ]

                    delegate: Rectangle {
                        readonly property bool isSelected: root.activeTab === modelData.id
                        width: (parent.width - 9) / 4
                        height: parent.height
                        radius: 8
                        color: isSelected
                            ? Theme.accent
                            : (tabMouse.containsMouse ? Theme.surfaceHover : "transparent")

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 4

                            Text {
                                text: modelData.icon
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: isSelected ? Theme.bg : Theme.fg
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: I18n.t(modelData.labelKey)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                color: isSelected ? Theme.bg : Theme.fg
                                elide: Text.ElideRight
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            id: tabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.activeTab = modelData.id;
                                if (modelData.id === "simple") {
                                    root.inputAlert = "0s";
                                    root.inputPause = "0s";
                                    if (root.inputName === "Tarefa 1h") {
                                        root.inputName = I18n.t("simpleTimer");
                                        root.inputTotal = "10m";
                                    }
                                } else if (modelData.id === "task") {
                                    if (root.inputAlert === "0s") {
                                        root.inputAlert = "3m";
                                        root.inputPause = "1m";
                                        root.inputTotal = "1h";
                                        root.inputName = "Tarefa 1h";
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 1.5. LINHAS FINAS DE ALERTA DE OUTRAS ABAS EM ATIVIDADE (Sem detalhes)
        // ----------------------------------------------------------
        Column {
            id: otherAreasAlertCol
            width: parent.width
            spacing: 5
            visible: taskOtherLine.visible || simpleOtherLine.visible || swOtherLine.visible || alarmOtherLine.visible

            // Linha fina: Timer de Tarefas ativo em outra aba
            Rectangle {
                id: taskOtherLine
                visible: root.hasActiveTaskTimer && root.activeTab !== "task"
                width: parent.width
                height: visible ? 26 : 0
                radius: 8
                color: taskOtherMouse.containsMouse ? Theme.surfaceHover : Theme.surface

                Behavior on color { ColorAnimation { duration: 150 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 6

                    Text {
                        text: "󰔛"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Theme.accent
                    }

                    Text {
                        text: I18n.t("otherTaskTimerActive")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: Theme.fg
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }

                    Text {
                        text: "\uf0da" // nf-fa-caret_right (Regra 8)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: taskOtherMouse.containsMouse ? Theme.accent : Theme.muted
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }

                MouseArea {
                    id: taskOtherMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.activeTab = "task"
                }
            }

            // Linha fina: Timer Simples ativo em outra aba
            Rectangle {
                id: simpleOtherLine
                visible: root.hasActiveSimpleTimer && root.activeTab !== "simple"
                width: parent.width
                height: visible ? 26 : 0
                radius: 8
                color: simpleOtherMouse.containsMouse ? Theme.surfaceHover : Theme.surface

                Behavior on color { ColorAnimation { duration: 150 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 6

                    Text {
                        text: "󰔟"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Theme.accent
                    }

                    Text {
                        text: I18n.t("otherSimpleTimerActive")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: Theme.fg
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }

                    Text {
                        text: "\uf0da" // nf-fa-caret_right (Regra 8)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: simpleOtherMouse.containsMouse ? Theme.accent : Theme.muted
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }

                MouseArea {
                    id: simpleOtherMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.activeTab = "simple"
                }
            }

            // Linha fina: Cronômetro ativo em outra aba
            Rectangle {
                id: swOtherLine
                visible: (root.swRunning || root.swElapsedSeconds > 0) && root.activeTab !== "stopwatch"
                width: parent.width
                height: visible ? 26 : 0
                radius: 8
                color: swOtherMouse.containsMouse ? Theme.surfaceHover : Theme.surface

                Behavior on color { ColorAnimation { duration: 150 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 6

                    Text {
                        text: "󰄉"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Theme.accent
                    }

                    Text {
                        text: I18n.t("otherStopwatchActive")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: Theme.fg
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }

                    Text {
                        text: "\uf0da" // nf-fa-caret_right (Regra 8)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: swOtherMouse.containsMouse ? Theme.accent : Theme.muted
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }

                MouseArea {
                    id: swOtherMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.activeTab = "stopwatch"
                }
            }

            // Linha fina: Alarme ativo em outra aba
            Rectangle {
                id: alarmOtherLine
                visible: root.hasEnabledAlarm && root.activeTab !== "alarms"
                width: parent.width
                height: visible ? 26 : 0
                radius: 8
                color: alarmOtherMouse.containsMouse ? Theme.surfaceHover : Theme.surface

                Behavior on color { ColorAnimation { duration: 150 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 6

                    Text {
                        text: "󰀠"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Theme.accent
                    }

                    Text {
                        text: I18n.t("otherAlarmActive")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: Theme.fg
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                    }

                    Text {
                        text: "\uf0da" // nf-fa-caret_right (Regra 8)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: alarmOtherMouse.containsMouse ? Theme.accent : Theme.muted
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }

                MouseArea {
                    id: alarmOtherMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.activeTab = "alarms"
                }
            }
        }

        // ----------------------------------------------------------
        // 2. PAINÉIS DE TIMERS EM ATIVIDADE (Múltiplos Timers Simultâneos; Compactos por padrão com Seta de Expansão)
        // ----------------------------------------------------------
        Column {
            id: activeTimersCol
            visible: root.isCurrentTabTimerActive
            width: parent.width
            spacing: 8

            Repeater {
                model: root.activeTimerIds

                delegate: Rectangle {
                    id: activeTimerCard
                    readonly property string timerId: String(modelData)
                    readonly property var instData: (root.activeTimersMap && root.activeTimersMap[timerId]) ? root.activeTimersMap[timerId] : ({})
                    readonly property bool isExpanded: root.expandedTimerId === timerId
                    readonly property string instType: instData.type || "task"
                    readonly property bool instPaused: instData.paused === 1
                    readonly property bool instCompleted: instData.completed === 1
                    readonly property bool instRecovered: instData.recovered === 1
                    readonly property string instPhase: instData.phase || "work"

                    width: activeTimersCol.width
                    implicitHeight: activeInnerCol.implicitHeight + 22
                    radius: 14
                    color: Theme.surface
                    border.width: instPhase === "pause" ? 1.5 : 0
                    border.color: instPhase === "pause" ? Theme.lock : "transparent"

                    Column {
                        id: activeInnerCol
                        anchors.top: parent.top
                        anchors.topMargin: 11
                        anchors.left: parent.left
                        anchors.leftMargin: 14
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        spacing: 8

                        // Cabeçalho Compacto do Timer Ativo: Nome (com +1 se repetido) + Status + Restante + Controles + Seta
                        RowLayout {
                            width: parent.width
                            spacing: 6

                            Text {
                                text: "󰔛"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                color: activeTimerCard.instPhase === "pause" ? Theme.lock : Theme.accent
                                opacity: activeTimerCard.instPaused ? 0.40 : 1.0
                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }

                            Text {
                                text: (instData.name && instData.name.length > 0)
                                    ? instData.name
                                    : (activeTimerCard.instType === "simple" ? I18n.t("simpleTimer") : I18n.t("taskTimer"))
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                                Layout.fillWidth: true

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.expandedTimerId = (activeTimerCard.isExpanded ? "" : timerId)
                                }
                            }

                            // Tempo restante (ou Início -> Término no Timer Simples concluído) visível na linha compacta quando recolhido
                            Text {
                                visible: !activeTimerCard.isExpanded
                                text: (activeTimerCard.instType === "simple" && activeTimerCard.instCompleted)
                                    ? ((instData.start_time_str || "--:--:--") + " → " + (instData.end_time_str || "--:--:--"))
                                    : (instData.remaining_str || "00:00:00")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: (activeTimerCard.instType === "simple" && activeTimerCard.instCompleted) ? 10 : 12
                                font.bold: true
                                color: (activeTimerCard.instType === "simple" && activeTimerCard.instCompleted)
                                    ? Theme.muted
                                    : (activeTimerCard.instPhase === "pause" ? Theme.lock : Theme.accent)

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.expandedTimerId = (activeTimerCard.isExpanded ? "" : timerId)
                                }
                            }

                            // Badge de Recuperado (se veio de desligamento/suspensão)
                            Rectangle {
                                visible: activeTimerCard.instRecovered && activeTimerCard.isExpanded
                                height: 18
                                width: recBadgeText.implicitWidth + 10
                                radius: 6
                                color: Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.20)

                                Text {
                                    id: recBadgeText
                                    anchors.centerIn: parent
                                    text: "↺ " + I18n.t("timerRecovered")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    color: Theme.lock
                                }
                            }

                            // Badge de Fase Atual
                            Rectangle {
                                height: 20
                                width: phaseText.implicitWidth + 10
                                radius: 6
                                color: activeTimerCard.instCompleted
                                    ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.22)
                                    : (activeTimerCard.instPaused
                                        ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)
                                        : (activeTimerCard.instPhase === "pause"
                                            ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.22)
                                            : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)))

                                Text {
                                    id: phaseText
                                    anchors.centerIn: parent
                                    text: activeTimerCard.instCompleted
                                        ? I18n.t("timerCompleted")
                                        : (activeTimerCard.instPaused
                                            ? I18n.t("timerPaused")
                                            : (activeTimerCard.instPhase === "pause"
                                                ? (I18n.t("inAlertPause") + " (" + (instData.current_pause_remaining_str || "00:00:00") + ")")
                                                : I18n.t("countingTask")))
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    color: activeTimerCard.instCompleted
                                        ? Theme.reboot
                                        : (activeTimerCard.instPaused
                                            ? Theme.muted
                                            : (activeTimerCard.instPhase === "pause" ? Theme.lock : Theme.accent))
                                }
                            }

                            // Botão rápido Pausar/Retomar no modo compacto
                            Rectangle {
                                visible: !activeTimerCard.isExpanded && !(activeTimerCard.instType === "simple" && activeTimerCard.instCompleted)
                                width: 24
                                height: 22
                                radius: 6
                                color: compactPauseMouse.containsMouse ? Theme.surfaceHover : "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    text: activeTimerCard.instPaused ? "󰐊" : "󰏤"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: compactPauseMouse.containsMouse ? Theme.accent : Theme.fg
                                }

                                MouseArea {
                                    id: compactPauseMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.runCommand(["toggle", timerId])
                                }
                            }

                            // Botão rápido Repetir no modo compacto quando o Timer Simples estiver concluído
                            Rectangle {
                                visible: !activeTimerCard.isExpanded && activeTimerCard.instType === "simple" && activeTimerCard.instCompleted
                                width: 24
                                height: 22
                                radius: 6
                                color: compactRepeatMouse.containsMouse ? Theme.accentSurface : "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰑐"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: compactRepeatMouse.containsMouse ? Theme.accent : Theme.fg
                                }

                                MouseArea {
                                    id: compactRepeatMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.runCommand(["reset", timerId])
                                }
                            }

                            // Botão rápido Parar no modo compacto (Regra 7: ícone 󰓛, zero botão X)
                            Rectangle {
                                visible: !activeTimerCard.isExpanded
                                width: 24
                                height: 22
                                radius: 6
                                color: compactStopMouse.containsMouse
                                    ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                                    : "transparent"

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰓛"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: compactStopMouse.containsMouse ? Theme.powerOff : Theme.muted
                                }

                                MouseArea {
                                    id: compactStopMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.runCommand(["stop", timerId])
                                }
                            }

                            // Seta para expandir/recolher os detalhes para baixo (Regra 8: sem contorno/fundo, apenas o ícone acendendo)
                            Item {
                                width: 20
                                height: 22

                                Text {
                                    anchors.centerIn: parent
                                    text: "\uf0da" // nf-fa-caret_right rotacionado para baixo (90°) ou cima (-90°)
                                    rotation: activeTimerCard.isExpanded ? -90 : 90
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: expandArrowMouse.containsMouse ? Theme.accent : Theme.muted

                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on rotation { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                }

                                MouseArea {
                                    id: expandArrowMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.expandedTimerId = (activeTimerCard.isExpanded ? "" : timerId);
                                    }
                                }
                            }
                        }

                        // Barra de Progresso Fina (Visível tanto no modo compacto quanto no expandido)
                        Rectangle {
                            width: parent.width
                            height: activeTimerCard.isExpanded ? 6 : 4
                            radius: height / 2
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)

                            Rectangle {
                                height: parent.height
                                radius: parent.radius
                                width: (instData.total_seconds > 0)
                                    ? Math.min(parent.width, Math.max(0, parent.width * ((instData.elapsed_seconds || 0) / instData.total_seconds)))
                                    : 0
                                color: activeTimerCard.instCompleted
                                    ? Theme.reboot
                                    : (activeTimerCard.instPhase === "pause" ? Theme.lock : Theme.accent)

                                Behavior on width { NumberAnimation { duration: 250; easing.type: Easing.OutCubic } }
                            }
                        }

                        // Área Expansível de Detalhes Completos (Revelada ao clicar na seta, ocultando a área de Novo Timer)
                        Column {
                            id: expandedDetailsCol
                            visible: activeTimerCard.isExpanded
                            width: parent.width
                            spacing: 8

                            // Mostrador Principal de Tempo Decorrido e Tempo Total
                            RowLayout {
                                visible: !(activeTimerCard.instType === "simple" && activeTimerCard.instCompleted)
                                width: parent.width
                                spacing: 8

                                Column {
                                    spacing: 1
                                    Text {
                                        text: I18n.t("elapsedTime")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                    }
                                    Row {
                                        spacing: 6
                                        Text {
                                            text: instData.elapsed_str || "00:00:00"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 22
                                            font.bold: true
                                            color: activeTimerCard.instPhase === "pause" ? Theme.lock : Theme.accent
                                        }
                                        Text {
                                            text: "/ " + (instData.total_str || "00:00:00")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            color: Theme.muted
                                            anchors.bottom: parent.bottom
                                            anchors.bottomMargin: 3
                                        }
                                    }
                                }

                                Item { Layout.fillWidth: true }

                                Column {
                                    spacing: 1
                                    Layout.alignment: Qt.AlignRight
                                    Text {
                                        text: I18n.t("remainingTime")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        anchors.right: parent.right
                                    }
                                    Text {
                                        text: instData.remaining_str || "00:00:00"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        font.bold: true
                                        color: Theme.fg
                                        anchors.right: parent.right
                                    }
                                }
                            }

                            // Barra de Ajuste de Tempo em Tempo Real (Quantidade digitada + Minutos/Horas + Diminuir/Aumentar)
                            Column {
                                visible: !activeTimerCard.instCompleted
                                width: parent.width
                                spacing: 4

                                Text {
                                    text: I18n.t("adjustRunningTime")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    color: Theme.muted
                                }

                                RowLayout {
                                    width: parent.width
                                    height: 28
                                    spacing: 6

                                    // Botão Diminuir (-)
                                    Rectangle {
                                        width: 34
                                        height: 28
                                        radius: 8
                                        color: decTimeMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰍴"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            color: decTimeMouse.containsMouse ? Theme.accent : Theme.fg
                                        }

                                        MouseArea {
                                            id: decTimeMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                let v = parseInt(root.inputAdjustAmount.trim(), 10);
                                                if (!isNaN(v) && v > 0) {
                                                    root.runCommand(["adjust", "-" + v + root.adjustUnit, timerId]);
                                                }
                                            }
                                        }
                                    }

                                    // Campo de Quantidade Digitada
                                    Rectangle {
                                        width: 64
                                        height: 28
                                        radius: 8
                                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                                        border.width: adjustAmountInput.activeFocus ? 1 : 0
                                        border.color: Theme.accent

                                        TextInput {
                                            id: adjustAmountInput
                                            anchors.fill: parent
                                            horizontalAlignment: TextInput.AlignHCenter
                                            verticalAlignment: TextInput.AlignVCenter
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            font.bold: true
                                            color: Theme.accent
                                            selectByMouse: true
                                            validator: IntValidator { bottom: 1; top: 999 }
                                            property bool wasFocused: false
                                            onActiveFocusChanged: {
                                                if (activeFocus !== wasFocused) {
                                                    wasFocused = activeFocus;
                                                    root.focusedRepeaterInputCount = Math.max(0, root.focusedRepeaterInputCount + (activeFocus ? 1 : -1));
                                                }
                                            }
                                            Component.onDestruction: {
                                                if (wasFocused) {
                                                    wasFocused = false;
                                                    root.focusedRepeaterInputCount = Math.max(0, root.focusedRepeaterInputCount - 1);
                                                }
                                            }
                                            text: root.inputAdjustAmount
                                            onTextChanged: {
                                                if (root.inputAdjustAmount !== text) {
                                                    root.inputAdjustAmount = text;
                                                }
                                            }
                                            Keys.onReturnPressed: {
                                                let v = parseInt(root.inputAdjustAmount.trim(), 10);
                                                if (!isNaN(v) && v > 0) {
                                                    root.runCommand(["adjust", "+" + v + root.adjustUnit, timerId]);
                                                }
                                            }
                                        }
                                    }

                                    // Seleção de Minutos ou Horas
                                    Rectangle {
                                        Layout.fillWidth: true
                                        height: 28
                                        radius: 8
                                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)

                                        Row {
                                            anchors.fill: parent
                                            anchors.margins: 2
                                            spacing: 2

                                            // Minutos
                                            Rectangle {
                                                width: (parent.width - 2) / 2
                                                height: parent.height
                                                radius: 6
                                                color: root.adjustUnit === "m"
                                                    ? Theme.accent
                                                    : (minUnitMouse.containsMouse ? Theme.surfaceHover : "transparent")

                                                Behavior on color { ColorAnimation { duration: 130 } }

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: I18n.t("minutesUnit")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 10
                                                    font.bold: true
                                                    color: root.adjustUnit === "m" ? Theme.bg : Theme.fg
                                                }

                                                MouseArea {
                                                    id: minUnitMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.adjustUnit = "m"
                                                }
                                            }

                                            // Horas
                                            Rectangle {
                                                width: (parent.width - 2) / 2
                                                height: parent.height
                                                radius: 6
                                                color: root.adjustUnit === "h"
                                                    ? Theme.accent
                                                    : (hrUnitMouse.containsMouse ? Theme.surfaceHover : "transparent")

                                                Behavior on color { ColorAnimation { duration: 130 } }

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: I18n.t("hoursUnit")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 10
                                                    font.bold: true
                                                    color: root.adjustUnit === "h" ? Theme.bg : Theme.fg
                                                }

                                                MouseArea {
                                                    id: hrUnitMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.adjustUnit = "h"
                                                }
                                            }
                                        }
                                    }

                                    // Botão Aumentar (+)
                                    Rectangle {
                                        width: 34
                                        height: 28
                                        radius: 8
                                        color: incTimeMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰐕"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            color: incTimeMouse.containsMouse ? Theme.bg : Theme.accent
                                        }

                                        MouseArea {
                                            id: incTimeMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                let v = parseInt(root.inputAdjustAmount.trim(), 10);
                                                if (!isNaN(v) && v > 0) {
                                                    root.runCommand(["adjust", "+" + v + root.adjustUnit, timerId]);
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Ajuste da Contagem Inicial / Atual de Alertas (em tempo real para Timer de Tarefas)
                            Column {
                                visible: !activeTimerCard.instCompleted && activeTimerCard.instType === "task"
                                width: parent.width
                                spacing: 4

                                RowLayout {
                                    width: parent.width
                                    spacing: 6

                                    Text {
                                        text: I18n.t("setAlertCount")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: Theme.muted
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        readonly property int remainingAlertsCount: Math.max(0, (instData.total_alerts || 0) - (instData.alerts_triggered || 0))
                                        text: (instData.alerts_triggered || 0) + " / " + (instData.total_alerts || 1) +
                                              "  •  " + I18n.t("remainingAlertsPrefix") + ": " + remainingAlertsCount
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: Theme.accent
                                    }
                                }

                                RowLayout {
                                    width: parent.width
                                    height: 28
                                    spacing: 5

                                    // Botão -1 alerta
                                    Rectangle {
                                        width: 28
                                        height: 28
                                        radius: 8
                                        color: decAlertMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰍴"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            color: decAlertMouse.containsMouse ? Theme.accent : Theme.fg
                                        }

                                        MouseArea {
                                            id: decAlertMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                root.alertCountDirty = false;
                                                let args = ["set-alerts"];
                                                if (root.alertAdjustMode === "sync") args.push("--sync");
                                                args.push("-1", timerId);
                                                root.runCommand(args);
                                            }
                                        }
                                    }

                                    // Campo para digitar o valor exato do alerta atual
                                    Rectangle {
                                        width: 52
                                        height: 28
                                        radius: 8
                                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                                        border.width: alertCountInput.activeFocus ? 1 : 0
                                        border.color: Theme.accent

                                        TextInput {
                                            id: alertCountInput
                                            anchors.fill: parent
                                            horizontalAlignment: TextInput.AlignHCenter
                                            verticalAlignment: TextInput.AlignVCenter
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            font.bold: true
                                            color: Theme.accent
                                            selectByMouse: true
                                            validator: IntValidator { bottom: 0; top: 999999 }
                                            property bool wasFocused: false
                                            onActiveFocusChanged: {
                                                if (activeFocus !== wasFocused) {
                                                    wasFocused = activeFocus;
                                                    root.isAlertCountFieldFocused = activeFocus;
                                                    root.focusedRepeaterInputCount = Math.max(0, root.focusedRepeaterInputCount + (activeFocus ? 1 : -1));
                                                }
                                            }
                                            Component.onDestruction: {
                                                if (wasFocused) {
                                                    wasFocused = false;
                                                    root.isAlertCountFieldFocused = false;
                                                    root.focusedRepeaterInputCount = Math.max(0, root.focusedRepeaterInputCount - 1);
                                                }
                                            }
                                            text: root.inputAlertCount
                                            onTextChanged: {
                                                if (root.inputAlertCount !== text) {
                                                    root.inputAlertCount = text;
                                                    if (activeFocus) {
                                                        root.alertCountDirty = true;
                                                    }
                                                }
                                            }
                                            Keys.onReturnPressed: root.applyAlertCount(timerId)
                                            Keys.onEnterPressed: root.applyAlertCount(timerId)
                                        }
                                    }

                                    // Botão +1 alerta
                                    Rectangle {
                                        width: 28
                                        height: 28
                                        radius: 8
                                        color: incAlertMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰐕"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            color: incAlertMouse.containsMouse ? Theme.accent : Theme.fg
                                        }

                                        MouseArea {
                                            id: incAlertMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                root.alertCountDirty = false;
                                                let args = ["set-alerts"];
                                                if (root.alertAdjustMode === "sync") args.push("--sync");
                                                args.push("+1", timerId);
                                                root.runCommand(args);
                                            }
                                        }
                                    }

                                    // Seletor de Modo: Só Nº (mantém tempo) ou Com tempo (sincroniza o progresso do timer)
                                    Rectangle {
                                        Layout.fillWidth: true
                                        height: 28
                                        radius: 8
                                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)

                                        Row {
                                            anchors.fill: parent
                                            anchors.margins: 2
                                            spacing: 2

                                            Rectangle {
                                                width: (parent.width - 2) / 2
                                                height: parent.height
                                                radius: 6
                                                color: root.alertAdjustMode === "offset"
                                                    ? Theme.accent
                                                    : (modeOffsetMouse.containsMouse ? Theme.surfaceHover : "transparent")

                                                Behavior on color { ColorAnimation { duration: 130 } }

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: I18n.t("alertModeCountOnly")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    font.bold: true
                                                    color: root.alertAdjustMode === "offset" ? Theme.bg : Theme.fg
                                                }

                                                MouseArea {
                                                    id: modeOffsetMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.alertAdjustMode = "offset"
                                                }
                                            }

                                            Rectangle {
                                                width: (parent.width - 2) / 2
                                                height: parent.height
                                                radius: 6
                                                color: root.alertAdjustMode === "sync"
                                                    ? Theme.accent
                                                    : (modeSyncMouse.containsMouse ? Theme.surfaceHover : "transparent")

                                                Behavior on color { ColorAnimation { duration: 130 } }

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: I18n.t("alertModeSyncTime")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    font.bold: true
                                                    color: root.alertAdjustMode === "sync" ? Theme.bg : Theme.fg
                                                }

                                                MouseArea {
                                                    id: modeSyncMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.alertAdjustMode = "sync"
                                                }
                                            }
                                        }
                                    }

                                    // Botão Aplicar contagem digitada
                                    Rectangle {
                                        width: Math.max(58, applyAlertsText.implicitWidth + 16)
                                        height: 28
                                        radius: 8
                                        color: applyAlertsMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            id: applyAlertsText
                                            anchors.centerIn: parent
                                            text: I18n.t("applyValue")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 10
                                            font.bold: true
                                            color: applyAlertsMouse.containsMouse ? Theme.bg : Theme.accent
                                        }

                                        MouseArea {
                                            id: applyAlertsMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.applyAlertCount(timerId)
                                        }
                                    }
                                }
                            }

                            // Grade de Retornos Obrigatórios (Apenas 1 palavra por área)
                            Grid {
                                width: parent.width
                                columns: 2
                                rowSpacing: 6
                                columnSpacing: 8

                                // 1. Alertas (apenas Timer de Tarefas)
                                Rectangle {
                                    visible: activeTimerCard.instType === "task"
                                    width: (parent.width - 8) / 2
                                    height: 40
                                    radius: 8
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.leftMargin: 10
                                        spacing: 1

                                        Text {
                                            text: I18n.t("alertsCount")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 9
                                            color: Theme.muted
                                        }
                                        Text {
                                            text: (instData.alerts_triggered || 0) + " / " + (instData.total_alerts || 1) +
                                                  ((instData.alert_interval_seconds > 0 && !activeTimerCard.instCompleted) ? ("  •  -" + (instData.next_alert_str || "00:00:00")) : "")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: Theme.fg
                                        }
                                    }
                                }

                                // 2. Pausas (apenas Timer de Tarefas)
                                Rectangle {
                                    visible: activeTimerCard.instType === "task"
                                    width: (parent.width - 8) / 2
                                    height: 40
                                    radius: 8
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)

                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.leftMargin: 10
                                        spacing: 1

                                        Text {
                                            text: I18n.t("totalPauseTime")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 9
                                            color: Theme.muted
                                        }
                                        Text {
                                            text: (instData.pause_duration_seconds > 0)
                                                ? ((instData.total_pause_elapsed_str || "00:00:00") + " / " + (instData.total_pause_planned_str || "00:00:00"))
                                                : I18n.t("noPause")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: activeTimerCard.instPhase === "pause" ? Theme.lock : Theme.fg
                                        }
                                    }
                                }

                                // 3. Horário de Início
                                Rectangle {
                                    width: (parent.width - 8) / 2
                                    height: 36
                                    radius: 8
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)

                                    Row {
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.leftMargin: 10
                                        spacing: 6

                                        Text {
                                            text: "󰅐"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: Theme.accent
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Column {
                                            spacing: 0
                                            Text {
                                                text: I18n.t("startTime")
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 9
                                                color: Theme.muted
                                            }
                                            Text {
                                                text: instData.start_time_str || "--:--:--"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 11
                                                font.bold: true
                                                color: Theme.fg
                                            }
                                        }
                                    }
                                }

                                // 4. Hora do Final do Timer
                                Rectangle {
                                    width: (parent.width - 8) / 2
                                    height: 36
                                    radius: 8
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)

                                    Row {
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.leftMargin: 10
                                        spacing: 6

                                        Text {
                                            text: "󰄉"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: Theme.reboot
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Column {
                                            spacing: 0
                                            Text {
                                                text: I18n.t("endTime")
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 9
                                                color: Theme.muted
                                            }
                                            Text {
                                                text: instData.end_time_str || "--:--:--"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 11
                                                font.bold: true
                                                color: Theme.accent
                                            }
                                        }
                                    }
                                }
                            }

                            // Botões de Controle do Timer Ativo (Pausar/Retomar, Reiniciar, Parar)
                            Row {
                                visible: !(activeTimerCard.instType === "simple" && activeTimerCard.instCompleted)
                                width: parent.width
                                spacing: 8

                                // Pausar / Retomar
                                Rectangle {
                                    width: (parent.width - 16) / 3
                                    height: 32
                                    radius: 9
                                    color: pauseBtnMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: activeTimerCard.instPaused ? "󰐊" : "󰏤"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: pauseBtnMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                        Text {
                                            text: activeTimerCard.instPaused ? I18n.t("resumeTimer") : I18n.t("pauseTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: pauseBtnMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                    }

                                    MouseArea {
                                        id: pauseBtnMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.runCommand(["toggle", timerId])
                                    }
                                }

                                // Reiniciar
                                Rectangle {
                                    width: (parent.width - 16) / 3
                                    height: 32
                                    radius: 9
                                    color: resetBtnMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰑐"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: Theme.fg
                                        }
                                        Text {
                                            text: I18n.t("resetTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: Theme.fg
                                        }
                                    }

                                    MouseArea {
                                        id: resetBtnMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.runCommand(["reset", timerId])
                                    }
                                }

                                // Parar (Ícone de quadrado de parada 󰓛 — estritamente zero botão X conforme Regra 7)
                                Rectangle {
                                    width: (parent.width - 16) / 3
                                    height: 32
                                    radius: 9
                                    color: stopBtnMouse.containsMouse
                                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.22)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰓛"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: stopBtnMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                        Text {
                                            text: I18n.t("stopTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: stopBtnMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                    }

                                    MouseArea {
                                        id: stopBtnMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.runCommand(["stop", timerId])
                                    }
                                }
                            }

                            // Botões de Conclusão Exclusivos do Timer Simples (Repetir e Finalizar)
                            Row {
                                visible: activeTimerCard.instType === "simple" && activeTimerCard.instCompleted
                                width: parent.width
                                spacing: 8

                                // Repetir
                                Rectangle {
                                    width: (parent.width - 8) / 2
                                    height: 32
                                    radius: 9
                                    color: simpleRepeatMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰑐"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: simpleRepeatMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                        Text {
                                            text: I18n.t("repeatTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: simpleRepeatMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                    }

                                    MouseArea {
                                        id: simpleRepeatMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.runCommand(["reset", timerId])
                                    }
                                }

                                // Finalizar
                                Rectangle {
                                    width: (parent.width - 8) / 2
                                    height: 32
                                    radius: 9
                                    color: simpleFinishMouse.containsMouse
                                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.22)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰓛"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: simpleFinishMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                        Text {
                                            text: I18n.t("finishTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: simpleFinishMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                    }

                                    MouseArea {
                                        id: simpleFinishMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.runCommand(["stop", timerId])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 3. BANNER DE RECUPERAÇÃO DE ÚLTIMO TIMER (Quando inativo e houver snapshot)
        // ----------------------------------------------------------
        Rectangle {
            visible: (root.activeTab === "task" || root.activeTab === "simple") && !root.timerActive && root.canRecover
            width: parent.width
            height: visible ? 38 : 0
            radius: 10
            color: recMouse.containsMouse
                ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.24)
                : Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.14)

            Behavior on color { ColorAnimation { duration: 150 } }

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                spacing: 8

                Text {
                    text: "󰑓"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: Theme.lock
                }

                Text {
                    text: I18n.t("recoverLastTimer") + ": " + root.recoverName + " (" + root.recoverElapsedStr + " / " + root.recoverTotalStr + ")"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    color: Theme.fg
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
            }

            MouseArea {
                id: recMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.runCommand(["recover"])
            }
        }

        // ----------------------------------------------------------
        // 4. CONFIGURAÇÃO DE NOVO TIMER (Ocultada quando os detalhes do Timer ativo estão expandidos)
        // ----------------------------------------------------------
        Rectangle {
            visible: (root.activeTab === "task" || root.activeTab === "simple") && !(root.isCurrentTabTimerActive && root.isTimerDetailsExpanded)
            width: parent.width
            implicitHeight: visible ? (configInnerCol.implicitHeight + 22) : 0
            radius: 14
            color: Theme.surface

            Column {
                id: configInnerCol
                anchors.top: parent.top
                anchors.topMargin: 11
                anchors.left: parent.left
                anchors.leftMargin: 12
                anchors.right: parent.right
                anchors.rightMargin: 12
                spacing: 8

                // Linha 1: Nome do Timer
                RowLayout {
                    width: parent.width
                    spacing: 8

                    Text {
                        text: I18n.t("timerName") + ":"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: Theme.muted
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 28
                        radius: 8
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                        border.width: nameField.activeFocus ? 1 : 0
                        border.color: Theme.accent

                        TextInput {
                            id: nameField
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: Theme.fg
                            selectByMouse: true
                            text: root.inputName
                            onTextChanged: root.inputName = text
                        }
                    }
                }

                // Linha 2: Tempo Total, Intervalo de Alerta, Pausa Pós-Alerta e Contagem Inicial
                Row {
                    width: parent.width
                    spacing: 8

                    // Campo Tempo Total
                    Column {
                        width: root.activeTab === "task" ? ((parent.width - 24) / 4) : parent.width
                        spacing: 3

                        Text {
                            text: I18n.t("totalTime")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            font.bold: true
                            color: Theme.muted
                        }

                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 8
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                            border.width: totalField.activeFocus ? 1 : 0
                            border.color: Theme.accent

                            TextInput {
                                id: totalField
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.accent
                                selectByMouse: true
                                text: root.inputTotal
                                onTextChanged: root.inputTotal = text
                            }
                        }
                    }

                    // Campo Intervalo de Alerta (apenas para Timer de Tarefas)
                    Column {
                        visible: root.activeTab === "task"
                        width: (parent.width - 24) / 4
                        spacing: 3

                        Text {
                            text: I18n.t("alertInterval")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            font.bold: true
                            color: Theme.muted
                        }

                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 8
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                            border.width: alertField.activeFocus ? 1 : 0
                            border.color: Theme.accent

                            TextInput {
                                id: alertField
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.fg
                                selectByMouse: true
                                text: root.inputAlert
                                onTextChanged: root.inputAlert = text
                            }
                        }
                    }

                    // Campo Pausa Pós-Alerta (apenas para Timer de Tarefas)
                    Column {
                        visible: root.activeTab === "task"
                        width: (parent.width - 24) / 4
                        spacing: 3

                        Text {
                            text: I18n.t("pauseAfterAlert")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            font.bold: true
                            color: Theme.muted
                        }

                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 8
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                            border.width: pauseField.activeFocus ? 1 : 0
                            border.color: Theme.accent

                            TextInput {
                                id: pauseField
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.lock
                                selectByMouse: true
                                text: root.inputPause
                                onTextChanged: root.inputPause = text
                            }
                        }
                    }

                    // Campo Contagem Inicial de Alertas (apenas para Timer de Tarefas)
                    Column {
                        visible: root.activeTab === "task"
                        width: (parent.width - 24) / 4
                        spacing: 3

                        Text {
                            text: I18n.t("alertStartCount")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            font.bold: true
                            color: Theme.muted
                        }

                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 8
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                            border.width: alertStartField.activeFocus ? 1 : 0
                            border.color: Theme.accent

                            TextInput {
                                id: alertStartField
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.accent
                                selectByMouse: true
                                validator: IntValidator { bottom: 0; top: 999999 }
                                text: root.inputAlertStart
                                onTextChanged: root.inputAlertStart = text
                            }
                        }
                    }
                }

                // Linha 3: Botões Iniciar e Salvar no Cache JSON
                Row {
                    width: parent.width
                    spacing: 8

                    // Botão Iniciar Timer
                    Rectangle {
                        width: (parent.width - 8) * 0.62
                        height: 32
                        radius: 9
                        color: startNewMouse.containsMouse ? Theme.accent : Theme.accentSurface

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 6
                            Text {
                                text: "󰐊"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: startNewMouse.containsMouse ? Theme.bg : Theme.accent
                            }
                            Text {
                                text: I18n.t("startTimer")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: startNewMouse.containsMouse ? Theme.bg : Theme.accent
                            }
                        }

                        MouseArea {
                            id: startNewMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                let nm = root.inputName.trim();
                                if (root.activeTab === "simple") {
                                    root.runCommand(["simple", nm.length > 0 ? nm : I18n.t("simpleTimer"), root.inputTotal.trim()]);
                                } else {
                                    let startVal = Math.max(0, parseInt(root.inputAlertStart.trim(), 10) || 0);
                                    root.runCommand([
                                        "task",
                                        nm.length > 0 ? nm : I18n.t("taskTimer"),
                                        root.inputTotal.trim(),
                                        root.inputAlert.trim(),
                                        root.inputPause.trim(),
                                        String(startVal)
                                    ]);
                                }
                            }
                        }
                    }

                    // Botão Salvar no Cache JSON (~/.cache/quickshell/timers.json)
                    Rectangle {
                        width: (parent.width - 8) * 0.38
                        height: 32
                        radius: 9
                        color: savePresetMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 5
                            Text {
                                text: "󰆓"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: savePresetMouse.containsMouse ? Theme.accent : Theme.fg
                            }
                            Text {
                                text: I18n.t("savePreset")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: savePresetMouse.containsMouse ? Theme.accent : Theme.fg
                            }
                        }

                        MouseArea {
                            id: savePresetMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                let nm = root.inputName.trim();
                                if (nm.length === 0) nm = (root.activeTab === "simple") ? I18n.t("simpleTimer") : I18n.t("taskTimer");
                                let al = (root.activeTab === "simple") ? "0s" : root.inputAlert.trim();
                                let pa = (root.activeTab === "simple") ? "0s" : root.inputPause.trim();
                                let st = (root.activeTab === "simple") ? 0 : Math.max(0, parseInt(root.inputAlertStart.trim(), 10) || 0);
                                root.runCommand(["save", nm, root.inputTotal.trim(), al, pa, String(st)]);
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 5. LISTA DE TIMERS SALVOS EM CACHE JSON (Requisito 4)
        // ----------------------------------------------------------
        Column {
            visible: (root.activeTab === "task" || root.activeTab === "simple") && !(root.isCurrentTabTimerActive && root.isTimerDetailsExpanded) && root.currentTabSavedTimers.length > 0
            width: parent.width
            spacing: 5

            Text {
                text: I18n.t("savedTimers")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 10
                font.bold: true
                color: Theme.muted
            }

            Repeater {
                model: root.currentTabSavedTimers.slice(0, 4)

                delegate: Rectangle {
                    width: contentCol.width
                    height: 38
                    radius: 10
                    color: presetRowMouse.containsMouse ? Theme.surfaceHover : Theme.surface

                    Behavior on color { ColorAnimation { duration: 150 } }

                    MouseArea {
                        id: presetRowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.inputName = modelData.name;
                            root.inputTotal = modelData.total_str;
                            root.inputAlert = modelData.alert_str;
                            root.inputPause = modelData.pause_str;
                            root.inputAlertStart = String(modelData.alert_start || 0);
                            root.runCommand(["load", modelData.id]);
                        }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 8
                        spacing: 8

                        Text {
                            text: "󰐊"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: presetRowMouse.containsMouse ? Theme.accent : Theme.muted
                        }

                        Column {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: modelData.name
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                                width: parent.width
                            }

                            Text {
                                text: modelData.total_str +
                                      (modelData.alert_seconds > 0
                                          ? ("  •  󰂚 " + modelData.alert_str +
                                             (modelData.pause_seconds > 0 ? ("  •  +" + modelData.pause_str) : "") +
                                             ((modelData.alert_start || 0) > 0 ? ("  •  #" + modelData.alert_start) : ""))
                                          : "")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: Theme.muted
                                elide: Text.ElideRight
                                width: parent.width
                            }
                        }

                        // Botão Lixeira para excluir do cache JSON (Regra 7: ícone de lixeira, zero X)
                        Rectangle {
                            width: 24
                            height: 24
                            radius: 6
                            color: delPresetMouse.containsMouse ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18) : "transparent"

                            Text {
                                anchors.centerIn: parent
                                text: "󰩺"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: delPresetMouse.containsMouse ? Theme.dangerRed : Theme.muted
                            }

                            MouseArea {
                                id: delPresetMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.runCommand(["delete", modelData.id])
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 6. ABA CRONÔMETRO (STOPWATCH - Requisito 8)
        // ----------------------------------------------------------
        Rectangle {
            visible: root.activeTab === "stopwatch"
            width: parent.width
            implicitHeight: visible ? (swCol.implicitHeight + 24) : 0
            radius: 14
            color: Theme.surface

            Column {
                id: swCol
                anchors.top: parent.top
                anchors.topMargin: 12
                anchors.left: parent.left
                anchors.leftMargin: 14
                anchors.right: parent.right
                anchors.rightMargin: 14
                spacing: 12

                // Mostrador Digital do Cronômetro
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.swElapsedStr
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 30
                    font.bold: true
                    color: root.swRunning ? Theme.accent : Theme.fg
                }

                // Controles do Cronômetro
                Row {
                    width: parent.width
                    spacing: 8

                    // Iniciar / Pausar
                    Rectangle {
                        width: (parent.width - 16) / 3
                        height: 34
                        radius: 9
                        color: swToggleMouse.containsMouse ? Theme.accent : Theme.accentSurface

                        Row {
                            anchors.centerIn: parent
                            spacing: 6
                            Text {
                                text: root.swRunning ? "󰏤" : "󰐊"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: swToggleMouse.containsMouse ? Theme.bg : Theme.accent
                            }
                            Text {
                                text: root.swRunning ? I18n.t("pauseTimer") : I18n.t("startTimer")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: swToggleMouse.containsMouse ? Theme.bg : Theme.accent
                            }
                        }

                        MouseArea {
                            id: swToggleMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.runCommand(["sw-toggle"])
                        }
                    }

                    // Registrar Volta (Lap)
                    Rectangle {
                        width: (parent.width - 16) / 3
                        height: 34
                        radius: 9
                        color: swLapMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                        Row {
                            anchors.centerIn: parent
                            spacing: 6
                            Text {
                                text: "󰈻"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: Theme.fg
                            }
                            Text {
                                text: I18n.t("lap")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.fg
                            }
                        }

                        MouseArea {
                            id: swLapMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.runCommand(["sw-lap"])
                        }
                    }

                    // Zerar Cronômetro
                    Rectangle {
                        width: (parent.width - 16) / 3
                        height: 34
                        radius: 9
                        color: swResetMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                        Row {
                            anchors.centerIn: parent
                            spacing: 6
                            Text {
                                text: "󰑐"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: Theme.fg
                            }
                            Text {
                                text: I18n.t("resetTimer")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.fg
                            }
                        }

                        MouseArea {
                            id: swResetMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.runCommand(["sw-reset"])
                        }
                    }
                }

                // Lista de Voltas (Laps)
                Column {
                    visible: root.swLaps.length > 0
                    width: parent.width
                    spacing: 4

                    Repeater {
                        model: root.swLaps.slice(0, 5)
                        delegate: Rectangle {
                            width: swCol.width
                            height: 26
                            radius: 6
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                Text {
                                    text: I18n.t("lap") + " #" + modelData.index
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 10
                                    color: Theme.muted
                                }
                                Item { Layout.fillWidth: true }
                                Text {
                                    text: modelData.str
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    font.bold: true
                                    color: Theme.fg
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 7. ABA ALARMES EM HORÁRIOS ESPECÍFICOS (Requisito 8 & Regra 9)
        // ----------------------------------------------------------
        Column {
            visible: root.activeTab === "alarms"
            width: parent.width
            spacing: 8

            // Caixa de adição de novo alarme (HH:MM + Nome)
            Rectangle {
                width: parent.width
                height: 46
                radius: 12
                color: Theme.surface

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8

                    // Campo HH:MM
                    Rectangle {
                        width: 72
                        height: 30
                        radius: 8
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                        border.width: alarmTimeInput.activeFocus ? 1 : 0
                        border.color: Theme.accent

                        TextInput {
                            id: alarmTimeInput
                            anchors.fill: parent
                            horizontalAlignment: TextInput.AlignHCenter
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            font.bold: true
                            color: Theme.accent
                            selectByMouse: true
                            text: root.inputAlarmTime
                            onTextChanged: root.inputAlarmTime = text
                        }
                    }

                    // Campo Nome do Alarme
                    Rectangle {
                        Layout.fillWidth: true
                        height: 30
                        radius: 8
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                        border.width: alarmNameInput.activeFocus ? 1 : 0
                        border.color: Theme.accent

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            anchors.leftMargin: 8
                            visible: alarmNameInput.text.length === 0 && !alarmNameInput.activeFocus
                            text: I18n.t("alarmNamePlaceholder")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.muted
                        }

                        TextInput {
                            id: alarmNameInput
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: Theme.fg
                            selectByMouse: true
                            text: root.inputAlarmName
                            onTextChanged: root.inputAlarmName = text
                        }
                    }

                    // Botão Adicionar Alarme
                    Rectangle {
                        width: addAlarmRow.implicitWidth + 18
                        height: 30
                        radius: 8
                        color: addAlarmMouse.containsMouse ? Theme.accent : Theme.accentSurface

                        Row {
                            id: addAlarmRow
                            anchors.centerIn: parent
                            spacing: 4
                            Text {
                                text: "󰐕"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: addAlarmMouse.containsMouse ? Theme.bg : Theme.accent
                            }
                            Text {
                                text: I18n.t("addAlarm")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                font.bold: true
                                color: addAlarmMouse.containsMouse ? Theme.bg : Theme.accent
                            }
                        }

                        MouseArea {
                            id: addAlarmMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                let t = root.inputAlarmTime.trim();
                                let n = root.inputAlarmName.trim();
                                if (t.length > 0) {
                                    root.runCommand(["alarm-add", t, n.length > 0 ? n : I18n.t("alarm")]);
                                    root.inputAlarmName = "";
                                }
                            }
                        }
                    }
                }
            }

            // Estado Vazio de Alarmes
            Rectangle {
                visible: root.alarmsList.length === 0
                width: parent.width
                height: 52
                radius: 12
                color: Theme.surface

                Text {
                    anchors.centerIn: parent
                    text: I18n.t("noAlarms")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.muted
                }
            }

            // Lista de Alarmes Cadastrados (Regra 9 do GEMINI.md: Toggle por atenuação suave de opacidade)
            Repeater {
                model: root.alarmsList.slice(0, 5)

                delegate: Rectangle {
                    readonly property bool isOn: (modelData.enabled === 1)
                    width: contentCol.width
                    height: 44
                    radius: 10
                    color: Theme.surface

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 10

                        // Botão Liga/Desliga do Alarme (Regra 9: mesmo ícone 󰀠, opacidade 1.0 vs 0.35, zero vermelho!)
                        Rectangle {
                            width: 30
                            height: 30
                            radius: 15
                            color: isOn ? Theme.accent : Theme.surfaceHover

                            Behavior on color { ColorAnimation { duration: 150 } }

                            Text {
                                anchors.centerIn: parent
                                text: "󰀠"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 14
                                color: isOn ? Theme.bg : Theme.fg
                                opacity: isOn ? 1.0 : 0.35

                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.runCommand(["alarm-toggle", modelData.id])
                            }
                        }

                        // Horário e Nome do Alarme
                        Column {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                text: modelData.time
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 14
                                font.bold: true
                                color: isOn ? Theme.fg : Theme.muted
                            }

                            Text {
                                text: modelData.name
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: Theme.muted
                                elide: Text.ElideRight
                                width: parent.width
                            }
                        }

                        // Rótulo de Estado (Ligado / Desligado)
                        Text {
                            text: isOn ? I18n.t("on") : I18n.t("off")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.bold: true
                            color: isOn ? Theme.accent : Theme.muted
                        }

                        // Botão Excluir Alarme (Lixeira 󰩺 - Regra 7)
                        Rectangle {
                            width: 26
                            height: 26
                            radius: 6
                            color: delAlarmMouse.containsMouse ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18) : "transparent"

                            Text {
                                anchors.centerIn: parent
                                text: "󰩺"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: delAlarmMouse.containsMouse ? Theme.dangerRed : Theme.muted
                            }

                            MouseArea {
                                id: delAlarmMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.runCommand(["alarm-delete", modelData.id])
                            }
                        }
                    }
                }
            }
        }
    }
}
