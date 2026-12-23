import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    signal backRequested()
    signal closeRequested()

    // Dimensões intrínsecas dinâmicas com limite seguro para a altura máxima da DynamicBar (Regra 2 do GEMINI.md)
    readonly property real maxScreenHeight: 626
    readonly property real fixedHeaderSectionsHeight: headerRow.implicitHeight
        + displayModeSection.implicitHeight
        + (arrangeSection.visible ? (arrangeSection.implicitHeight + contentCol.spacing) : 0)
        + monitorsSectionLabel.implicitHeight
        + (contentCol.spacing * 2)
        + 6 // spacing interno da seção de monitores
        + 24 // margens superior e inferior (12 + 12)
    readonly property real maxAvailableMonitorsHeight: Math.max(120, maxScreenHeight - fixedHeaderSectionsHeight)

    implicitWidth: 360
    implicitHeight: Math.min(maxScreenHeight, Math.max(300, contentCol.implicitHeight + 24))

    focus: true

    Keys.onEscapePressed: {
        root.backRequested();
    }

    // Estados dos Monitores
    property bool isMirrored: false
    property string primaryMonitor: "eDP-1"
    property bool isLidClosed: false
    property var monitorsList: []
    property var monitorMap: ({})
    property var monitorNames: []
    property var expandedMonitors: ({})
    property var workspaceAssignments: ({})
    property string currentArrangement: "right"

    readonly property int expandedMonitorCount: {
        let count = 0;
        for (let i = 0; i < monitorNames.length; i++) {
            if (expandedMonitors && expandedMonitors[monitorNames[i]] === true) {
                count++;
            }
        }
        return count;
    }

    function isMonitorExpanded(name): bool {
        return Boolean(root.expandedMonitors && root.expandedMonitors[name] === true);
    }

    function toggleMonitorExpanded(name, cardIndex): void {
        if (!name || name.length === 0) return;
        let next = Object.assign({}, root.expandedMonitors || {});
        let opening = !(next[name] === true);
        next[name] = opening;
        root.expandedMonitors = next;

        if (opening) {
            Qt.callLater(() => root.scrollMonitorIntoView(cardIndex));
        }
    }

    function scrollMonitorIntoView(cardIndex): void {
        if (!monitorsRepeater || !monitorsFlick || cardIndex < 0 || cardIndex >= monitorsRepeater.count) return;
        let item = monitorsRepeater.itemAt(cardIndex);
        if (!item) return;
        let maxY = Math.max(0, monitorsFlick.contentHeight - monitorsFlick.height);
        if (maxY <= 0) {
            monitorsFlick.contentY = 0;
            return;
        }
        let targetY = Math.max(0, Math.min(maxY, item.y));
        monitorsFlick.contentY = targetY;
    }

    function syncMonitorsData(rawList): void {
        let list = Array.isArray(rawList) ? rawList : [];
        let map = {};
        let names = [];
        for (let i = 0; i < list.length; i++) {
            let m = list[i];
            if (m && m.name) {
                map[m.name] = m;
                names.push(m.name);
            }
        }
        root.monitorMap = map;
        root.monitorsList = list;

        let sameNames = (root.monitorNames.length === names.length);
        if (sameNames) {
            for (let i = 0; i < names.length; i++) {
                if (root.monitorNames[i] !== names[i]) {
                    sameNames = false;
                    break;
                }
            }
        }
        if (!sameNames) {
            root.monitorNames = names;
            // Remove estados expandidos de monitores desconectados
            let pruned = {};
            for (let i = 0; i < names.length; i++) {
                if (root.expandedMonitors && root.expandedMonitors[names[i]] === true) {
                    pruned[names[i]] = true;
                }
            }
            root.expandedMonitors = pruned;
        }
        root.currentArrangement = root.detectCurrentArrangement();
    }

    function refreshStatus(): void {
        if (!statusProc.running) {
            statusProc.running = true;
        }
    }

    function toggleMirror(): void {
        actionProc.command = [Theme.binDir + "/qs-display", "toggle-mirror"];
        actionProc.running = true;
    }

    function setPrimary(name): void {
        if (!name || name.length === 0 || name === root.primaryMonitor) return;
        root.primaryMonitor = name;
        actionProc.command = [Theme.binDir + "/qs-display", "set-primary", name];
        actionProc.running = true;
    }

    function setMode(name, mode): void {
        if (!name || !mode || mode.length === 0) return;
        actionProc.command = [Theme.binDir + "/qs-display", "set-mode", name, mode];
        actionProc.running = true;
    }

    function setScale(name, scaleVal): void {
        if (!name || !scaleVal) return;
        actionProc.command = [Theme.binDir + "/qs-display", "set-scale", name, scaleVal.toString()];
        actionProc.running = true;
    }

    function setLayout(n1, p1, n2, p2): void {
        if (!n1 || !p1 || !n2 || !p2) return;
        actionProc.command = [Theme.binDir + "/qs-display", "set-layout", n1, p1, n2, p2];
        actionProc.running = true;
    }

    function assignWorkspace(wsKey, monitorName): void {
        let key = String(wsKey);
        let isSpecial = (key === "special");
        if (!isSpecial) {
            let num = Number(wsKey);
            if (!Number.isInteger(num) || num < 1 || num > 10) return;
            key = String(num);
        }

        let currentOwner = (root.workspaceAssignments && root.workspaceAssignments[key]) ? root.workspaceAssignments[key] : "";
        let targetMonitor = (currentOwner === monitorName) ? "none" : monitorName;

        let next = Object.assign({}, root.workspaceAssignments || {});
        if (targetMonitor === "none") {
            delete next[key];
        } else {
            next[key] = targetMonitor;
        }
        root.workspaceAssignments = next;

        actionProc.command = [Theme.binDir + "/qs-display", "assign-ws", key, targetMonitor];
        actionProc.running = true;
    }

    function getAssignedWorkspacesFor(monitorName) {
        let list = [];
        if (!monitorName || !root.workspaceAssignments) return list;
        for (let ws = 1; ws <= 10; ws++) {
            if (root.workspaceAssignments[String(ws)] === monitorName) {
                list.push(ws);
            }
        }
        if (root.workspaceAssignments["special"] === monitorName) {
            list.push("S");
        }
        return list;
    }

    // Detecta arranjo espacial a partir das coordenadas x e y do Hyprland
    function detectCurrentArrangement() {
        if (!root.monitorsList || root.monitorsList.length < 2) return "right";
        let m0 = root.monitorsList[0];
        let m1 = root.monitorsList[1];
        let dx = (m1.x !== undefined ? m1.x : 0) - (m0.x !== undefined ? m0.x : 0);
        let dy = (m1.y !== undefined ? m1.y : 0) - (m0.y !== undefined ? m0.y : 0);
        if (Math.abs(dy) > Math.abs(dx)) {
            return (dy < 0) ? "top" : "bottom";
        } else {
            return (dx < 0) ? "left" : "right";
        }
    }

    // Coordenadas das caixas no canvas para cada orientação
    function getArrangementBoxCoords(arr) {
        let cx = 166;
        let cy = 63;
        let bw = 84;
        let bh = 48;
        let gap = 10;
        if (arr === "top") {
            // m1 Acima de m0
            return {
                m1: { x: cx - bw / 2, y: cy - bh - gap / 2 },
                m0: { x: cx - bw / 2, y: cy + gap / 2 }
            };
        } else if (arr === "bottom") {
            // m1 Abaixo de m0
            return {
                m0: { x: cx - bw / 2, y: cy - bh - gap / 2 },
                m1: { x: cx - bw / 2, y: cy + gap / 2 }
            };
        } else if (arr === "left") {
            // m1 à Esquerda de m0
            return {
                m1: { x: cx - bw - gap / 2, y: cy - bh / 2 },
                m0: { x: cx + gap / 2, y: cy - bh / 2 }
            };
        } else {
            // m1 à Direita de m0 (padrão)
            return {
                m0: { x: cx - bw - gap / 2, y: cy - bh / 2 },
                m1: { x: cx + gap / 2, y: cy - bh / 2 }
            };
        }
    }

    // Aplica o arranjo espacial no Hyprland
    function applyArrangement(arr): void {
        if (!root.monitorsList || root.monitorsList.length < 2) return;
        let m0 = root.monitorsList[0];
        let m1 = root.monitorsList[1];
        let s0 = (m0.scale && m0.scale > 0.2) ? m0.scale : 1.0;
        let s1 = (m1.scale && m1.scale > 0.2) ? m1.scale : 1.0;
        let w0 = Math.round((m0.width || 1920) / s0);
        let h0 = Math.round((m0.height || 1080) / s0);
        let w1 = Math.round((m1.width || 1920) / s1);
        let h1 = Math.round((m1.height || 1080) / s1);

        let p0 = "0x0";
        let p1 = "0x0";

        if (arr === "top") {
            // m1 Acima de m0: cursor para cima entra por baixo de m1
            p1 = "0x0";
            p0 = "0x" + h1;
        } else if (arr === "bottom") {
            // m1 Abaixo de m0: cursor para baixo entra por cima de m1
            p0 = "0x0";
            p1 = "0x" + h0;
        } else if (arr === "left") {
            // m1 à Esquerda de m0: cursor para esquerda entra pela direita de m1
            p1 = "0x0";
            p0 = w1 + "x0";
        } else {
            // m1 à Direita de m0: cursor para direita entra pela esquerda de m1
            p0 = "0x0";
            p1 = w0 + "x0";
        }

        root.currentArrangement = arr;
        root.setLayout(m0.name, p0, m1.name, p1);
    }

    // Função auxiliar para taxas de atualização suportadas na resolução ativa
    function getRefreshRatesForRes(modes, activeRes, currentRate) {
        if (!modes || !Array.isArray(modes) || modes.length === 0) {
            let r = Math.round(currentRate || 60);
            return [{ label: r + " Hz", fullMode: activeRes + "@" + (currentRate || 60) + "Hz", rate: r }];
        }
        let rates = [];
        let seen = {};
        for (let i = 0; i < modes.length; i++) {
            let parts = modes[i].split("@");
            if (parts.length === 2 && parts[0] === activeRes) {
                let rateStr = parts[1].replace("Hz", "");
                let rateNum = parseFloat(rateStr);
                let rounded = Math.round(rateNum);
                let label = rounded + " Hz";
                if (!seen[label]) {
                    seen[label] = true;
                    rates.push({
                        label: label,
                        fullMode: modes[i],
                        rate: rateNum
                    });
                }
            }
        }
        if (rates.length === 0) {
            let r = Math.round(currentRate || 60);
            return [{ label: r + " Hz", fullMode: activeRes + "@" + (currentRate || 60) + "Hz", rate: r }];
        }
        rates.sort(function(a, b) { return b.rate - a.rate; });
        return rates;
    }

    // Backend nativo em C (~/.local/bin/qs-display status)
    Process {
        id: statusProc
        command: [Theme.binDir + "/qs-display", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.mirrored !== undefined) {
                            root.isMirrored = parsed.mirrored;
                        }
                        if (parsed.primary !== undefined && parsed.primary.length > 0) {
                            root.primaryMonitor = parsed.primary;
                        }
                        if (parsed.lid_closed !== undefined) {
                            root.isLidClosed = parsed.lid_closed;
                        }
                        if (parsed.raw_monitors && Array.isArray(parsed.raw_monitors)) {
                            root.syncMonitorsData(parsed.raw_monitors);
                        }
                        if (parsed.workspace_assignments && typeof parsed.workspace_assignments === "object") {
                            root.workspaceAssignments = parsed.workspace_assignments;
                        }
                    } catch (e) {}
                }
            }
        }
    }

    // Processo de despacho de ações assíncronas
    Process {
        id: actionProc
        onExited: {
            pollTimer.restart();
        }
    }

    Timer {
        id: pollTimer
        interval: 300
        repeat: false
        onTriggered: root.refreshStatus()
    }

    // Monitoramento reativo de conexão/desconexão de telas via Wayland / Quickshell
    Connections {
        target: Quickshell
        function onScreensChanged() {
            root.refreshStatus();
        }
    }

    // Polling contínuo leve a cada 2s apenas enquanto a tela de monitores estiver visível
    Timer {
        id: liveTimer
        interval: 2000
        repeat: true
        running: root.visible
        onTriggered: root.refreshStatus()
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        root.refreshStatus();
    }

    // ==============================================================
    // LAYOUT PRINCIPAL DO MENU DE MONITORES (MacBook Aesthetic)
    // ==============================================================
    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 12

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Botão Voltar + Título)
        // ----------------------------------------------------------
        Row {
            id: headerRow
            width: parent.width
            height: 32
            spacing: 8

            // Botão Voltar (nf-fa-caret_left: ) - Apenas o ícone acendendo, sem contorno (Regra 8)
            Item {
                id: backBtn
                width: 24
                height: 32
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: "" // nf-fa-caret_left (U+F0D9)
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

            // Título
            Text {
                text: I18n.t("monitors")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }

            Item { Layout.fillWidth: true; width: 1 }

            // Resumo de Monitores Conectados
            Text {
                text: root.monitorsList.length > 0
                    ? (root.monitorsList.length + " " + (root.monitorsList.length > 1 ? I18n.t("connectedMonitors") : I18n.t("connected")))
                    : I18n.t("noMonitorsDetected")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                color: Theme.muted
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // ----------------------------------------------------------
        // 2. SELETOR DE MODO DE EXIBIÇÃO (Estendido vs Espelhado)
        // ----------------------------------------------------------
        Column {
            id: displayModeSection
            width: parent.width
            spacing: 6
            opacity: root.monitorsList.length >= 2 ? 1.0 : 0.40
            Behavior on opacity { NumberAnimation { duration: 150 } }

            Text {
                text: I18n.t("displayMode")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 11
                color: Theme.muted
            }

            Rectangle {
                width: parent.width
                height: 34
                radius: 10
                color: Theme.surface
                border.width: 0

                Row {
                    anchors.fill: parent
                    anchors.margins: 3
                    spacing: 4

                    // Botão Estendido (Palavra Única)
                    Rectangle {
                        width: (parent.width - 4) / 2
                        height: parent.height
                        radius: 8
                        color: (!root.isMirrored) ? Theme.accent : (extMouse.containsMouse ? Theme.surfaceHover : "transparent")
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 6

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "󰍺"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                color: (!root.isMirrored) ? Theme.bg : Theme.fg
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: I18n.t("displayExtendedMode") // "Estendido" / "Extended"
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: !root.isMirrored
                                font.pixelSize: 11
                                color: (!root.isMirrored) ? Theme.bg : Theme.fg
                            }
                        }

                        MouseArea {
                            id: extMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: root.monitorsList.length >= 2
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                if (root.isMirrored) {
                                    root.toggleMirror();
                                }
                            }
                        }
                    }

                    // Botão Espelhado (Palavra Única)
                    Rectangle {
                        width: (parent.width - 4) / 2
                        height: parent.height
                        radius: 8
                        color: root.isMirrored ? Theme.accent : (mirrorMouse.containsMouse ? Theme.surfaceHover : "transparent")
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 6

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "󰍹"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                color: root.isMirrored ? Theme.bg : Theme.fg
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: I18n.t("displayCloneMode") // "Espelhado" / "Mirror"
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: root.isMirrored
                                font.pixelSize: 11
                                color: root.isMirrored ? Theme.bg : Theme.fg
                            }
                        }

                        MouseArea {
                            id: mirrorMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: root.monitorsList.length >= 2
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                if (!root.isMirrored) {
                                    root.toggleMirror();
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 2.5. ORGANIZADOR VISUAL DE TELAS (Arranjo Espacial Arrastável)
        // ----------------------------------------------------------
        Column {
            id: arrangeSection
            width: parent.width
            spacing: 6
            visible: !root.isMirrored

            RowLayout {
                width: parent.width
                spacing: 6
                Text {
                    text: I18n.t("arrangeDisplays")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 11
                    color: Theme.muted
                    Layout.alignment: Qt.AlignVCenter
                }
                Item { Layout.fillWidth: true }
                Text {
                    visible: root.monitorsList.length >= 2
                    text: I18n.t("dragToArrange")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    color: Theme.muted
                    Layout.alignment: Qt.AlignVCenter
                }
            }

            // Canvas de Organização Interativa
            Rectangle {
                id: arrangeCanvas
                width: parent.width
                height: 126
                radius: 12
                color: Theme.surface
                border.width: 1
                border.color: Theme.surfaceBorder
                clip: true

                // Caso 1: Apenas 1 monitor conectado
                Item {
                    visible: root.monitorsList.length < 2
                    anchors.fill: parent

                    Column {
                        anchors.centerIn: parent
                        spacing: 8

                        Rectangle {
                            width: 88
                            height: 50
                            radius: 8
                            color: Theme.accentSurface
                            border.width: 1.5
                            border.color: Theme.accent
                            anchors.horizontalCenter: parent.horizontalCenter

                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: "󰌢"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: Theme.accent
                                }
                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.monitorsList.length > 0 ? root.monitorsList[0].name : "eDP-1"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: Theme.fg
                                }
                            }
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: I18n.t("dualDisplayRequired")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            color: Theme.muted
                        }
                    }
                }

                // Caso 2: Dois monitores conectados (Área Interativa de Arraste)
                Item {
                    id: multiScreenArea
                    visible: root.monitorsList.length >= 2
                    anchors.fill: parent

                    property string candidateDirection: root.currentArrangement
                    property bool isDragging: dragArea0.drag.active || dragArea1.drag.active

                    // Ghost / Indicador de Encaixe (Snap Target Outline)
                    Rectangle {
                        id: ghostBox
                        visible: multiScreenArea.isDragging
                        width: 84
                        height: 48
                        radius: 8
                        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.12)
                        border.width: 1.5
                        border.color: Theme.accent

                        readonly property var ghostPos: root.getArrangementBoxCoords(multiScreenArea.candidateDirection)
                        x: dragArea1.drag.active ? ghostPos.m1.x : ghostPos.m0.x
                        y: dragArea1.drag.active ? ghostPos.m1.y : ghostPos.m0.y

                        Behavior on x { NumberAnimation { duration: 80 } }
                        Behavior on y { NumberAnimation { duration: 80 } }
                    }

                    // Caixa da Tela 0
                    Rectangle {
                        id: screenBox0
                        width: 84
                        height: 48
                        radius: 8

                        readonly property var m0Data: (root.monitorsList.length > 0 ? root.monitorsList[0] : null)
                        readonly property bool isPrimary: m0Data && m0Data.name === root.primaryMonitor
                        readonly property var targetPos: root.getArrangementBoxCoords(root.currentArrangement).m0

                        x: dragArea0.drag.active ? x : targetPos.x
                        y: dragArea0.drag.active ? y : targetPos.y

                        Behavior on x { enabled: !dragArea0.drag.active; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        Behavior on y { enabled: !dragArea0.drag.active; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                        color: isPrimary ? Theme.accentSurface : Theme.surfaceHover
                        border.width: isPrimary ? 1.5 : 1
                        border.color: isPrimary ? Theme.accent : Theme.surfaceBorder

                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            Row {
                                anchors.horizontalCenter: parent.horizontalCenter
                                spacing: 4
                                Text {
                                    text: (screenBox0.m0Data && screenBox0.m0Data.is_internal) ? "󰌢" : "󰍹"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: screenBox0.isPrimary ? Theme.accent : Theme.fg
                                }
                                Text {
                                    text: screenBox0.m0Data ? screenBox0.m0Data.name : "Screen 1"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: screenBox0.isPrimary ? Theme.accent : Theme.fg
                                }
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: screenBox0.isPrimary ? I18n.t("primaryBadge") : I18n.t("secondaryBadge")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 8
                                color: Theme.muted
                            }
                        }

                        MouseArea {
                            id: dragArea0
                            anchors.fill: parent
                            drag.target: screenBox0
                            drag.minimumX: 8
                            drag.maximumX: arrangeCanvas.width - screenBox0.width - 8
                            drag.minimumY: 8
                            drag.maximumY: arrangeCanvas.height - screenBox0.height - 8
                            cursorShape: Qt.OpenHandCursor

                            onPositionChanged: {
                                if (drag.active) {
                                    let dx = screenBox0.x - screenBox1.x;
                                    let dy = screenBox0.y - screenBox1.y;
                                    if (Math.abs(dy) > Math.abs(dx)) {
                                        multiScreenArea.candidateDirection = (dy < 0) ? "bottom" : "top";
                                    } else {
                                        multiScreenArea.candidateDirection = (dx < 0) ? "right" : "left";
                                    }
                                }
                            }

                            onReleased: {
                                root.applyArrangement(multiScreenArea.candidateDirection);
                            }
                        }
                    }

                    // Caixa da Tela 1
                    Rectangle {
                        id: screenBox1
                        width: 84
                        height: 48
                        radius: 8

                        readonly property var m1Data: (root.monitorsList.length > 1 ? root.monitorsList[1] : null)
                        readonly property bool isPrimary: m1Data && m1Data.name === root.primaryMonitor
                        readonly property var targetPos: root.getArrangementBoxCoords(root.currentArrangement).m1

                        x: dragArea1.drag.active ? x : targetPos.x
                        y: dragArea1.drag.active ? y : targetPos.y

                        Behavior on x { enabled: !dragArea1.drag.active; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        Behavior on y { enabled: !dragArea1.drag.active; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                        color: isPrimary ? Theme.accentSurface : Theme.surfaceHover
                        border.width: isPrimary ? 1.5 : 1
                        border.color: isPrimary ? Theme.accent : Theme.surfaceBorder

                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            Row {
                                anchors.horizontalCenter: parent.horizontalCenter
                                spacing: 4
                                Text {
                                    text: (screenBox1.m1Data && screenBox1.m1Data.is_internal) ? "󰌢" : "󰍹"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: screenBox1.isPrimary ? Theme.accent : Theme.fg
                                }
                                Text {
                                    text: screenBox1.m1Data ? screenBox1.m1Data.name : "Screen 2"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: screenBox1.isPrimary ? Theme.accent : Theme.fg
                                }
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: screenBox1.isPrimary ? I18n.t("primaryBadge") : I18n.t("secondaryBadge")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 8
                                color: Theme.muted
                            }
                        }

                        MouseArea {
                            id: dragArea1
                            anchors.fill: parent
                            drag.target: screenBox1
                            drag.minimumX: 8
                            drag.maximumX: arrangeCanvas.width - screenBox1.width - 8
                            drag.minimumY: 8
                            drag.maximumY: arrangeCanvas.height - screenBox1.height - 8
                            cursorShape: Qt.OpenHandCursor

                            onPositionChanged: {
                                if (drag.active) {
                                    let dx = screenBox1.x - screenBox0.x;
                                    let dy = screenBox1.y - screenBox0.y;
                                    if (Math.abs(dy) > Math.abs(dx)) {
                                        multiScreenArea.candidateDirection = (dy < 0) ? "top" : "bottom";
                                    } else {
                                        multiScreenArea.candidateDirection = (dx < 0) ? "left" : "right";
                                    }
                                }
                            }

                            onReleased: {
                                root.applyArrangement(multiScreenArea.candidateDirection);
                            }
                        }
                    }
                }
            }

            // Botões rápidos de posicionamento direcional (Acima, Abaixo, Esquerda, Direita)
            Row {
                visible: root.monitorsList.length >= 2
                width: parent.width
                height: 26
                spacing: 4

                Repeater {
                    model: [
                        { dir: "top", label: I18n.t("positionTop"), icon: "󰁝" },
                        { dir: "bottom", label: I18n.t("positionBottom"), icon: "󰁅" },
                        { dir: "left", label: I18n.t("positionLeft"), icon: "󰁍" },
                        { dir: "right", label: I18n.t("positionRight"), icon: "󰁔" }
                    ]

                    delegate: Rectangle {
                        required property var modelData
                        required property int index

                        readonly property bool isSelected: root.currentArrangement === modelData.dir

                        width: (parent.width - 12) / 4
                        height: parent.height
                        radius: 6
                        color: isSelected ? Theme.accentSurface : (btnMouse.containsMouse ? Theme.surfaceHover : "transparent")
                        border.width: isSelected ? 1 : 0
                        border.color: isSelected ? Theme.accent : "transparent"

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 3
                            Text {
                                text: modelData.icon
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: isSelected ? Theme.accent : Theme.fg
                            }
                            Text {
                                text: modelData.label
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                font.bold: isSelected
                                color: isSelected ? Theme.accent : Theme.fg
                            }
                        }

                        MouseArea {
                            id: btnMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.applyArrangement(modelData.dir)
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 3. SELETOR DE MONITORES, RESOLUÇÃO E FREQUÊNCIA
        //    (Compactos por padrão estilo TimerScreen; seta expande detalhes;
        //     com 2+ expandidos ativa scroll exibindo 1 monitor expandido por vez)
        // ----------------------------------------------------------
        Column {
            id: monitorsSection
            width: parent.width
            spacing: 6

            Text {
                id: monitorsSectionLabel
                text: I18n.t("primaryDisplay")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 11
                color: Theme.muted
            }

            // Estado Vazio (quando nenhuma tela estiver conectada)
            Rectangle {
                visible: root.monitorNames.length === 0
                width: parent.width
                height: 48
                radius: 12
                color: Theme.surface

                Text {
                    anchors.centerIn: parent
                    text: I18n.t("noMonitorsDetected")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.muted
                }
            }

            // Área Rolável de Monitores Conectados (com scrollbar sutil quando excede 1 monitor expandido)
            Item {
                id: monitorsViewport
                visible: root.monitorNames.length > 0
                width: parent.width

                // Altura de referência para exibir estritamente 1 monitor expandido por vez quando 2+ estão abertos
                readonly property real singleExpandedCap: {
                    let _dep = root.expandedMonitorCount + monitorsListCol.implicitHeight;
                    let maxOne = 304;
                    if (monitorsRepeater && monitorsRepeater.count > 0) {
                        for (let i = 0; i < monitorsRepeater.count; i++) {
                            let it = monitorsRepeater.itemAt(i);
                            if (it && it.isExpanded && it.implicitHeight > 0) {
                                maxOne = it.implicitHeight;
                                break;
                            }
                        }
                    }
                    return Math.min(root.maxAvailableMonitorsHeight, maxOne);
                }

                readonly property real targetViewportHeight: root.expandedMonitorCount >= 2
                    ? Math.min(monitorsListCol.implicitHeight, singleExpandedCap)
                    : Math.min(monitorsListCol.implicitHeight, root.maxAvailableMonitorsHeight)

                implicitHeight: targetViewportHeight
                height: targetViewportHeight

                Behavior on height {
                    NumberAnimation { duration: 190; easing.type: Easing.OutCubic }
                }

                Flickable {
                    id: monitorsFlick
                    anchors.fill: parent
                    contentWidth: width
                    contentHeight: monitorsListCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true
                    interactive: contentHeight > height + 1

                    Behavior on contentY {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }

                    WheelHandler {
                        enabled: monitorsFlick.contentHeight > monitorsFlick.height + 1
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        onWheel: event => {
                            let maxY = Math.max(0, monitorsFlick.contentHeight - monitorsFlick.height);
                            if (maxY <= 0) return;
                            let step = -event.angleDelta.y * 0.45;
                            monitorsFlick.contentY = Math.max(0, Math.min(maxY, monitorsFlick.contentY + step));
                            event.accepted = true;
                        }
                    }

                    Column {
                        id: monitorsListCol
                        width: monitorsFlick.width - (scrollTrack.visible ? 7 : 0)
                        spacing: 8

                        Repeater {
                            id: monitorsRepeater
                            model: root.monitorNames

                            delegate: Rectangle {
                                id: monCard
                                required property string modelData
                                required property int index

                                readonly property string monName: modelData
                                readonly property var monData: (root.monitorMap && root.monitorMap[monName]) ? root.monitorMap[monName] : ({ name: monName })
                                readonly property bool isExpanded: root.isMonitorExpanded(monName)
                                readonly property bool isThisPrimary: root.primaryMonitor === monName
                                readonly property bool isLidOff: monName === "eDP-1" && root.isLidClosed
                                readonly property bool isInternal: (monData.is_internal !== undefined ? monData.is_internal : (monName.indexOf("eDP") !== -1))
                                readonly property string currentRes: monData.width && monData.height ? (monData.width + "x" + monData.height) : "1920x1080"
                                property double currentScale: (monData && monData.scale !== undefined) ? monData.scale : 1.0
                                property double currentRate: (monData && monData.refreshRate !== undefined) ? monData.refreshRate : 60.05

                                onMonDataChanged: {
                                    if (monData) {
                                        if (monData.scale !== undefined) monCard.currentScale = monData.scale;
                                        if (monData.refreshRate !== undefined) monCard.currentRate = monData.refreshRate;
                                    }
                                }

                                readonly property var availableRateList: root.getRefreshRatesForRes(monData.availableModes, monCard.currentRes, monCard.currentRate)
                                readonly property var assignedWsList: root.getAssignedWorkspacesFor(monCard.monName)
                                readonly property var availableScaleList: (!monCard.isThisPrimary || monCard.currentScale < 0.96)
                                    ? [
                                        { label: "80%", value: 0.8 },
                                        { label: "90%", value: 0.9 },
                                        { label: "100%", value: 1.0 },
                                        { label: "125%", value: 1.25 },
                                        { label: "150%", value: 1.5 },
                                        { label: "175%", value: 1.75 },
                                        { label: "200%", value: 2.0 }
                                    ]
                                    : [
                                        { label: "100%", value: 1.0 },
                                        { label: "125%", value: 1.25 },
                                        { label: "150%", value: 1.5 },
                                        { label: "175%", value: 1.75 },
                                        { label: "200%", value: 2.0 }
                                    ]
                                readonly property string compactSummary: monCard.currentRes
                                    + " · " + Math.round(monCard.currentRate) + "Hz"
                                    + " · " + Math.round(monCard.currentScale * 100) + "%"
                                    + (monCard.assignedWsList.length > 0 ? (" · WS " + monCard.assignedWsList.join(",")) : "")

                                width: monitorsListCol.width
                                implicitHeight: monCardCol.implicitHeight + 20
                                height: implicitHeight
                                radius: 12
                                color: Theme.surface
                                border.width: isThisPrimary ? 1 : 0
                                border.color: isThisPrimary ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.4) : "transparent"
                                clip: true

                                Column {
                                    id: monCardCol
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.margins: 10
                                    spacing: 8

                                    // Cabeçalho Compacto do Monitor (Ícone, Nome/Resumo, Principal e Seta de Expansão estilo TimerScreen)
                                    RowLayout {
                                        width: parent.width
                                        height: 30
                                        spacing: 8

                                        Rectangle {
                                            Layout.preferredWidth: 28
                                            Layout.preferredHeight: 28
                                            radius: 14
                                            color: monCard.isThisPrimary ? Theme.accent : Theme.surfaceHover
                                            Layout.alignment: Qt.AlignVCenter

                                            Text {
                                                anchors.centerIn: parent
                                                text: monCard.isInternal ? "󰌢" : "󰍹"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 13
                                                color: monCard.isThisPrimary ? Theme.bg : Theme.fg
                                                opacity: monCard.isLidOff ? 0.35 : 1.0
                                            }
                                        }

                                        Column {
                                            Layout.fillWidth: true
                                            Layout.alignment: Qt.AlignVCenter
                                            spacing: 1

                                            Row {
                                                spacing: 6
                                                Text {
                                                    text: monCard.monName
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.bold: true
                                                    font.pixelSize: 11
                                                    color: Theme.fg
                                                }
                                                Text {
                                                    text: monCard.isInternal ? I18n.t("internalDisplay") : I18n.t("externalDisplay")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    color: Theme.muted
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }

                                            Text {
                                                visible: !monCard.isExpanded || monCard.isLidOff
                                                text: monCard.isLidOff
                                                    ? (monCard.compactSummary + " · Off")
                                                    : monCard.compactSummary
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 8
                                                color: Theme.muted
                                                elide: Text.ElideRight
                                                width: parent.width
                                            }
                                        }

                                        // Botão/Badge de Monitor Principal
                                        Rectangle {
                                            id: primaryBtnArea
                                            Layout.alignment: Qt.AlignVCenter
                                            Layout.preferredWidth: monCard.isThisPrimary ? 66 : 22
                                            Layout.preferredHeight: 22
                                            radius: 11
                                            color: monCard.isThisPrimary ? Theme.accent : (priMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                            border.width: monCard.isThisPrimary ? 0 : 1.5
                                            border.color: monCard.isThisPrimary ? "transparent" : Theme.muted

                                            Behavior on color { ColorAnimation { duration: 150 } }

                                            Text {
                                                visible: monCard.isThisPrimary
                                                anchors.centerIn: parent
                                                text: "󰄬 " + I18n.t("primaryDisplay").split(" ")[0]
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.bold: true
                                                font.pixelSize: 9
                                                color: Theme.bg
                                            }

                                            Rectangle {
                                                visible: !monCard.isThisPrimary
                                                anchors.centerIn: parent
                                                width: 6
                                                height: 6
                                                radius: 3
                                                color: priMouse.containsMouse ? Theme.accent : Theme.muted
                                            }

                                            MouseArea {
                                                id: priMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: root.setPrimary(monCard.monName)
                                            }
                                        }

                                        // Seta para expandir/recolher detalhes do monitor (Regra 8: sem contorno/fundo, apenas o ícone acendendo)
                                        Item {
                                            Layout.alignment: Qt.AlignVCenter
                                            Layout.preferredWidth: 20
                                            Layout.preferredHeight: 22

                                            Text {
                                                anchors.centerIn: parent
                                                text: "\uf0da" // nf-fa-caret_right rotacionado para baixo (90°) ou cima (-90°)
                                                rotation: monCard.isExpanded ? -90 : 90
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
                                                onClicked: root.toggleMonitorExpanded(monCard.monName, monCard.index)
                                            }
                                        }
                                    }

                                    // Detalhes Expansíveis (Resolução, Escala e Frequência) — ocultos por padrão
                                    Column {
                                        id: detailsCol
                                        visible: monCard.isExpanded
                                        width: parent.width
                                        spacing: 8

                                        // Divisória sutil
                                        Rectangle {
                                            width: parent.width
                                            height: 1
                                            color: Theme.surfaceHover
                                        }

                                        // Controles de Resolução, Escala e Frequência
                                        Column {
                                            width: parent.width
                                            spacing: 6

                                            // Informações de Resolução (Informativo, apenas resolução atual)
                                            Rectangle {
                                                width: parent.width
                                                height: 28
                                                radius: 6
                                                color: Theme.surfaceHover
                                                border.width: 1
                                                border.color: Theme.surfaceBorder

                                                RowLayout {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: 8
                                                    anchors.rightMargin: 8
                                                    spacing: 6

                                                    Text {
                                                        text: "󰍹"
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 11
                                                        color: Theme.accent
                                                        Layout.alignment: Qt.AlignVCenter
                                                    }

                                                    Text {
                                                        text: I18n.t("resolution")
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 9
                                                        font.bold: true
                                                        color: Theme.muted
                                                        Layout.alignment: Qt.AlignVCenter
                                                    }

                                                    Item { Layout.fillWidth: true }

                                                    Text {
                                                        text: monCard.currentRes
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 10
                                                        font.bold: true
                                                        color: Theme.fg
                                                        Layout.alignment: Qt.AlignVCenter
                                                    }
                                                }
                                            }

                                            // Seletor de Escala (Display Scale)
                                            Column {
                                                width: parent.width
                                                spacing: 4

                                                Text {
                                                    text: I18n.t("displayScale")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    color: Theme.muted
                                                }

                                                Flow {
                                                    width: parent.width
                                                    spacing: 4

                                                    Repeater {
                                                        model: monCard.availableScaleList

                                                        delegate: Rectangle {
                                                            id: scalePill
                                                            required property var modelData
                                                            required property int index

                                                            readonly property bool isSelected: Math.abs(monCard.currentScale - modelData.value) < 0.04

                                                            width: scaleText.implicitWidth + 14
                                                            height: 22
                                                            radius: 6
                                                            color: isSelected ? Theme.accentSurface : (scaleMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                                            border.width: isSelected ? 1 : 0
                                                            border.color: isSelected ? Theme.accent : "transparent"

                                                            Behavior on color { ColorAnimation { duration: 150 } }

                                                            Text {
                                                                id: scaleText
                                                                anchors.centerIn: parent
                                                                text: scalePill.modelData.label
                                                                font.family: "JetBrainsMono Nerd Font"
                                                                font.pixelSize: 9
                                                                font.bold: scalePill.isSelected
                                                                color: scalePill.isSelected ? Theme.accent : Theme.fg
                                                            }

                                                            MouseArea {
                                                                id: scaleMouse
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    if (!scalePill.isSelected) {
                                                                        monCard.currentScale = scalePill.modelData.value;
                                                                        root.setScale(monCard.monName, scalePill.modelData.value);
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }

                                            // Seletor de Frequência (Taxa de Atualização)
                                            Column {
                                                width: parent.width
                                                spacing: 4

                                                Text {
                                                    text: I18n.t("refreshRate")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    color: Theme.muted
                                                }

                                                Flow {
                                                    width: parent.width
                                                    spacing: 4

                                                    Repeater {
                                                        model: monCard.availableRateList

                                                        delegate: Rectangle {
                                                            id: ratePill
                                                            required property var modelData
                                                            required property int index

                                                            readonly property bool isSelected: Math.abs(monCard.currentRate - modelData.rate) < 0.5

                                                            width: rateText.implicitWidth + 14
                                                            height: 22
                                                            radius: 6
                                                            color: isSelected ? Theme.accentSurface : (rateMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                                            border.width: isSelected ? 1 : 0
                                                            border.color: isSelected ? Theme.accent : "transparent"

                                                            Behavior on color { ColorAnimation { duration: 150 } }

                                                            Text {
                                                                id: rateText
                                                                anchors.centerIn: parent
                                                                text: ratePill.modelData.label
                                                                font.family: "JetBrainsMono Nerd Font"
                                                                font.pixelSize: 9
                                                                font.bold: ratePill.isSelected
                                                                color: ratePill.isSelected ? Theme.accent : Theme.fg
                                                            }

                                                            MouseArea {
                                                                id: rateMouse
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    if (!ratePill.isSelected && ratePill.modelData.fullMode) {
                                                                        monCard.currentRate = ratePill.modelData.rate;
                                                                        root.setMode(monCard.monName, ratePill.modelData.fullMode);
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // Seletor de Espaços de Trabalho Exclusivos (1..10)
                                            Column {
                                                width: parent.width
                                                spacing: 4

                                                Text {
                                                    text: I18n.t("assignedWorkspaces")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    color: Theme.muted
                                                }

                                                Grid {
                                                    width: parent.width
                                                    columns: 5
                                                    spacing: 4

                                                    Repeater {
                                                        model: 10

                                                        delegate: Rectangle {
                                                            id: wsPill
                                                            required property int index

                                                            readonly property int wsId: index + 1
                                                            readonly property string ownerMonitor: (root.workspaceAssignments && root.workspaceAssignments[String(wsId)])
                                                                ? root.workspaceAssignments[String(wsId)]
                                                                : ""
                                                            readonly property bool isAssignedHere: ownerMonitor === monCard.monName
                                                            readonly property bool isAssignedOther: ownerMonitor.length > 0 && ownerMonitor !== monCard.monName

                                                            width: Math.floor((parent.width - 16) / 5)
                                                            height: 22
                                                            radius: 6
                                                            color: isAssignedHere
                                                                ? Theme.accentSurface
                                                                : (wsMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                                            border.width: isAssignedHere ? 1 : (isAssignedOther ? 1 : 0)
                                                            border.color: isAssignedHere
                                                                ? Theme.accent
                                                                : (isAssignedOther ? Theme.surfaceBorder : "transparent")
                                                            opacity: isAssignedOther ? (wsMouse.containsMouse ? 0.75 : 0.35) : 1.0

                                                            Behavior on color { ColorAnimation { duration: 150 } }
                                                            Behavior on opacity { NumberAnimation { duration: 150 } }

                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: String(wsPill.wsId)
                                                                font.family: "JetBrainsMono Nerd Font"
                                                                font.pixelSize: 9
                                                                font.bold: wsPill.isAssignedHere
                                                                color: wsPill.isAssignedHere ? Theme.accent : (wsPill.isAssignedOther ? Theme.muted : Theme.fg)
                                                            }

                                                            MouseArea {
                                                                id: wsMouse
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: Qt.PointingHandCursor
                                                                onClicked: root.assignWorkspace(wsPill.wsId, monCard.monName)
                                                            }
                                                        }
                                                    }
                                                }

                                                // Seletor do Espaço de Trabalho Especial (special:magic / Super+S)
                                                Rectangle {
                                                    id: specialWsPill

                                                    readonly property string ownerMonitor: (root.workspaceAssignments && root.workspaceAssignments["special"])
                                                        ? root.workspaceAssignments["special"]
                                                        : ""
                                                    readonly property bool isAssignedHere: ownerMonitor === monCard.monName
                                                    readonly property bool isAssignedOther: ownerMonitor.length > 0 && ownerMonitor !== monCard.monName

                                                    width: parent.width
                                                    height: 24
                                                    radius: 6
                                                    color: isAssignedHere
                                                        ? Theme.accentSurface
                                                        : (specialWsMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                                    border.width: isAssignedHere ? 1 : (isAssignedOther ? 1 : 0)
                                                    border.color: isAssignedHere
                                                        ? Theme.accent
                                                        : (isAssignedOther ? Theme.surfaceBorder : "transparent")
                                                    opacity: isAssignedOther ? (specialWsMouse.containsMouse ? 0.75 : 0.35) : 1.0

                                                    Behavior on color { ColorAnimation { duration: 150 } }
                                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                                    RowLayout {
                                                        anchors.fill: parent
                                                        anchors.leftMargin: 8
                                                        anchors.rightMargin: 8
                                                        spacing: 6

                                                        Text {
                                                            text: "󰠱"
                                                            font.family: "JetBrainsMono Nerd Font"
                                                            font.pixelSize: 10
                                                            color: specialWsPill.isAssignedHere ? Theme.accent : (specialWsPill.isAssignedOther ? Theme.muted : Theme.fg)
                                                            Layout.alignment: Qt.AlignVCenter
                                                        }

                                                        Text {
                                                            text: I18n.t("specialWorkspace")
                                                            font.family: "JetBrainsMono Nerd Font"
                                                            font.pixelSize: 9
                                                            font.bold: specialWsPill.isAssignedHere
                                                            color: specialWsPill.isAssignedHere ? Theme.accent : (specialWsPill.isAssignedOther ? Theme.muted : Theme.fg)
                                                            Layout.fillWidth: true
                                                            Layout.alignment: Qt.AlignVCenter
                                                        }

                                                        Text {
                                                            text: "Super+S"
                                                            font.family: "JetBrainsMono Nerd Font"
                                                            font.pixelSize: 8
                                                            color: specialWsPill.isAssignedHere ? Theme.accent : Theme.muted
                                                            Layout.alignment: Qt.AlignVCenter
                                                        }
                                                    }

                                                    MouseArea {
                                                        id: specialWsMouse
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: root.assignWorkspace("special", monCard.monName)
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

                // Indicador sutil de barra de rolagem (visível somente quando o scroll está ativo)
                Rectangle {
                    id: scrollTrack
                    visible: monitorsFlick.contentHeight > monitorsFlick.height + 1
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 3
                    radius: 1.5
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                    Rectangle {
                        width: parent.width
                        radius: 1.5
                        color: Theme.accent
                        opacity: 0.65
                        height: Math.max(24, parent.height * (monitorsFlick.height / Math.max(1, monitorsFlick.contentHeight)))
                        y: (parent.height - height) * (monitorsFlick.contentY / Math.max(1, monitorsFlick.contentHeight - monitorsFlick.height))
                    }
                }
            }
        }
    }
}
