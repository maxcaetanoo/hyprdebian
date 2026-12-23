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

    // Dimensões intrínsecas dinâmicas (Regra 2 do GEMINI.md)
    implicitWidth: 360
    implicitHeight: contentCol.implicitHeight + 24

    focus: true

    // Estados de Gravação
    property bool isRecording: false
    property bool isPaused: false
    property string formattedDuration: "00:00"
    property int durationSec: 0
    property string activeType: ""
    property bool withAudio: false

    // Verificação de Programas / Dependências
    property bool depsChecked: false
    property bool depsReady: true
    property var missingDeps: []

    // Lista de Janelas Abertas
    property var openWindows: []
    property bool isWindowListExpanded: true

    // Índice de foco de navegação via teclado
    // Quando gravando: 0 = Play/Pause, 1 = Stop
    // Quando inativo: 0 = Áudio, 1 = Tela Inteira, 2 = Janela Header, 3 = Janela Slurp, 4..N = Janelas
    property int focusIndex: 1
    property int recFocusIndex: 0

    readonly property int totalFocusItems: {
        let count = 3; // 0: Audio, 1: Full, 2: WinHeader
        if (root.isWindowListExpanded) {
            count += 1; // 3: Slurp Window
            count += root.openWindows.length; // 4..N: Janelas
        }
        return count;
    }

    Keys.onEscapePressed: {
        root.backRequested();
    }

    Keys.onUpPressed: {
        if (root.isRecording) return;
        if (root.focusIndex > 0) {
            root.focusIndex--;
        } else {
            root.focusIndex = root.totalFocusItems - 1;
        }
    }

    Keys.onDownPressed: {
        if (root.isRecording) return;
        if (root.focusIndex < root.totalFocusItems - 1) {
            root.focusIndex++;
        } else {
            root.focusIndex = 0;
        }
    }

    Keys.onLeftPressed: {
        if (root.isRecording) {
            root.recFocusIndex = 0;
        }
    }

    Keys.onRightPressed: {
        if (root.isRecording) {
            root.recFocusIndex = 1;
        }
    }

    Keys.onReturnPressed: root.triggerFocusedAction()
    Keys.onEnterPressed: root.triggerFocusedAction()
    Keys.onSpacePressed: root.triggerFocusedAction()

    Keys.onPressed: event => {
        if (root.isRecording) {
            if (event.key === Qt.Key_P) {
                if (root.isPaused) root.resumeRecord();
                else root.pauseRecord();
                event.accepted = true;
            } else if (event.key === Qt.Key_S) {
                root.stopRecord();
                event.accepted = true;
            }
        }
    }

    function triggerFocusedAction() {
        if (root.isRecording) {
            if (root.recFocusIndex === 0) {
                if (root.isPaused) root.resumeRecord();
                else root.pauseRecord();
            } else {
                root.stopRecord();
            }
        } else {
            if (root.focusIndex === 0) {
                root.withAudio = !root.withAudio;
            } else if (root.focusIndex === 1) {
                root.startRecord("full", "");
            } else if (root.focusIndex === 2) {
                root.isWindowListExpanded = !root.isWindowListExpanded;
            } else if (root.focusIndex === 3) {
                root.startRecord("window", "");
            } else {
                let winIdx = root.focusIndex - 4;
                if (winIdx >= 0 && winIdx < root.openWindows.length) {
                    let win = root.openWindows[winIdx];
                    root.startRecord("window", win.address || win.geom);
                }
            }
        }
    }

    function getAppGlyph(cls) {
        if (!cls) return "󰖲";
        let c = cls.toLowerCase();
        if (c.indexOf("chrome") !== -1 || c.indexOf("chromium") !== -1 || c.indexOf("browser") !== -1) return "󰊯";
        if (c.indexOf("kitty") !== -1 || c.indexOf("terminal") !== -1 || c.indexOf("alacritty") !== -1) return "󰄛";
        if (c.indexOf("dolphin") !== -1 || c.indexOf("nautilus") !== -1 || c.indexOf("thunar") !== -1) return "󰉋";
        if (c.indexOf("code") !== -1 || c.indexOf("vsc") !== -1) return "󰨞";
        if (c.indexOf("spot") !== -1 || c.indexOf("music") !== -1) return "󰓇";
        return "󰖲";
    }

    function refreshStatus() {
        if (!statusProc.running) statusProc.running = true;
        if (!checkProc.running) checkProc.running = true;
        if (!windowsProc.running) windowsProc.running = true;
    }

    function startRecord(type, geom) {
        let args = [Theme.binDir + "/qs-screen", "record", type];
        if (geom && geom.length > 0) {
            args.push(geom);
        }
        args.push(root.withAudio ? "audio" : "noaudio");
        actionProc.command = args;
        actionProc.startDetached();
        closeDelayTimer.restart();
    }

    function pauseRecord() {
        actionProc.command = [Theme.binDir + "/qs-screen", "record", "pause"];
        actionProc.startDetached();
        pollTimer.restart();
    }

    function resumeRecord() {
        actionProc.command = [Theme.binDir + "/qs-screen", "record", "resume"];
        actionProc.startDetached();
        pollTimer.restart();
    }

    function stopRecord() {
        actionProc.command = [Theme.binDir + "/qs-screen", "record", "stop"];
        actionProc.startDetached();
        pollTimer.restart();
    }

    Timer {
        id: closeDelayTimer
        interval: 80
        repeat: false
        onTriggered: root.closeRequested()
    }

    Process {
        id: actionProc
    }

    // Consulta de status de gravação
    Process {
        id: statusProc
        command: [Theme.binDir + "/qs-screen", "record", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.isRecording = !!parsed.recording;
                        root.isPaused = !!parsed.paused;
                        if (parsed.formatted) root.formattedDuration = parsed.formatted;
                        if (parsed.duration !== undefined) root.durationSec = parsed.duration;
                        if (parsed.type) root.activeType = parsed.type;
                    } catch(e) {}
                }
            }
        }
    }

    // Verificação de ferramentas instaladas
    Process {
        id: checkProc
        command: [Theme.binDir + "/qs-screen", "check"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.depsChecked = true;
                        root.depsReady = !!parsed.recordReady;
                        root.missingDeps = parsed.missing || [];
                    } catch(e) {}
                }
            }
        }
    }

    // Listagem de janelas abertas
    Process {
        id: windowsProc
        command: [Theme.binDir + "/qs-screen", "windows"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (Array.isArray(parsed)) {
                            root.openWindows = parsed;
                        }
                    } catch(e) {}
                }
            }
        }
    }

    Timer {
        id: pollTimer
        interval: 300
        repeat: false
        onTriggered: root.refreshStatus()
    }

    Timer {
        id: liveStatusTimer
        interval: 1000
        repeat: true
        running: root.visible
        onTriggered: root.refreshStatus()
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        root.refreshStatus();
    }

    onVisibleChanged: {
        if (visible) {
            root.forceActiveFocus();
            root.refreshStatus();
        }
    }

    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Botão Voltar + Título)
        // ----------------------------------------------------------
        Row {
            width: parent.width
            height: 32
            spacing: 8

            // Botão Voltar (nf-fa-caret_left: ) - Sem contorno (Regra 8)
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
                text: I18n.t("screenRecord")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // ----------------------------------------------------------
        // 2. BANNER DE DEPENDÊNCIAS (Alerta se faltar wf-recorder)
        // ----------------------------------------------------------
        Rectangle {
            visible: root.depsChecked && !root.depsReady && !root.isRecording
            width: parent.width
            height: depCol.implicitHeight + 14
            radius: 12
            color: Qt.rgba(0.9, 0.4, 0.2, 0.15)
            border.width: 1
            border.color: "#e5c07b"

            Column {
                id: depCol
                anchors.fill: parent
                anchors.margins: 8
                spacing: 4

                Row {
                    spacing: 6
                    Text {
                        text: "󰀦"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: "#e5c07b"
                    }
                    Text {
                        text: I18n.t("missingDepsTitle")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: "#e5c07b"
                    }
                }

                Text {
                    text: I18n.t("missingDepsDesc")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    color: Theme.fg
                    wrapMode: Text.WordWrap
                    width: parent.width
                }
            }
        }

        // ----------------------------------------------------------
        // 3. CONTROLES DE GRAVAÇÃO ATIVA (Estética iOS: Play / Pause / Stop + Duração)
        // ----------------------------------------------------------
        Rectangle {
            visible: root.isRecording
            width: parent.width
            height: root.isRecording ? 42 : 0
            radius: 12
            color: root.isPaused ? Qt.rgba(1, 1, 1, 0.05) : Qt.rgba(1, 0.27, 0.23, 0.10)
            border.width: 1
            border.color: root.isPaused ? Qt.rgba(255, 255, 255, 0.12) : Qt.rgba(255, 69, 58, 0.35)

            Behavior on color { ColorAnimation { duration: 150 } }
            Behavior on border.color { ColorAnimation { duration: 150 } }

            Item {
                anchors.fill: parent
                anchors.leftMargin: 12
                anchors.rightMargin: 10

                // Indicador e Tempo de Gravação (Apenas no RecordScreen)
                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8

                    Rectangle {
                        id: recDot
                        width: 10; height: 10; radius: 5
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.isPaused ? "#ffffff" : "#ff453a"
                        opacity: root.isPaused ? 0.38 : 1.0

                        Behavior on color { ColorAnimation { duration: 150 } }
                        Behavior on opacity { NumberAnimation { duration: 150 } }

                        SequentialAnimation on opacity {
                            running: root.isRecording && !root.isPaused
                            loops: Animation.Infinite
                            NumberAnimation { from: 1.0; to: 0.30; duration: 600 }
                            NumberAnimation { from: 0.30; to: 1.0; duration: 600 }
                        }
                    }

                    Text {
                        text: root.formattedDuration
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 13
                        color: "#ffffff"
                        opacity: root.isPaused ? 0.45 : 1.0
                        anchors.verticalCenter: parent.verticalCenter

                        Behavior on opacity { NumberAnimation { duration: 150 } }
                    }

                    Text {
                        visible: root.isPaused
                        text: I18n.t("pause")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 9
                        color: "#ffffff"
                        opacity: 0.40
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                // Botões Autoexplicativos estilo iOS: Play/Pause e Stop (Acessíveis via Teclado)
                Row {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8

                    // Botão Play / Pause (Estilo circular iOS)
                    Rectangle {
                        width: 30; height: 30; radius: 15
                        color: (root.recFocusIndex === 0)
                            ? Qt.rgba(1, 1, 1, 0.28)
                            : (pauseMouse.containsMouse
                                ? (root.isPaused ? Qt.rgba(1, 1, 1, 0.25) : Qt.rgba(1, 1, 1, 0.20))
                                : (root.isPaused ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.10)))
                        border.width: (root.recFocusIndex === 0) ? 1.5 : 0
                        border.color: Theme.accent

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: root.isPaused ? "󰐊" : "󰏤"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            color: "#ffffff"
                        }

                        MouseArea {
                            id: pauseMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.recFocusIndex = 0;
                                if (root.isPaused) {
                                    root.resumeRecord();
                                } else {
                                    root.pauseRecord();
                                }
                            }
                        }
                    }

                    // Botão Stop (Estilo circular vermelho iOS)
                    Rectangle {
                        width: 30; height: 30; radius: 15
                        color: stopMouse.containsMouse ? "#e0352a" : "#ff453a"
                        border.width: (root.recFocusIndex === 1) ? 1.5 : 0
                        border.color: "#ffffff"

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰓛"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: "#ffffff"
                        }

                        MouseArea {
                            id: stopMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.recFocusIndex = 1;
                                root.stopRecord();
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 4. ALTERNÂNCIA DE ÁUDIO (Interruptor Estilo iOS)
        // ----------------------------------------------------------
        Rectangle {
            visible: !root.isRecording
            width: parent.width
            height: 42
            radius: 12
            color: (root.focusIndex === 0)
                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                : (audioRowMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(1, 1, 1, 0.04))
            border.width: (root.focusIndex === 0) ? 1.5 : 1
            border.color: (root.focusIndex === 0) ? Theme.accent : Qt.rgba(255, 255, 255, 0.06)

            Behavior on color { ColorAnimation { duration: 150 } }
            Behavior on border.color { ColorAnimation { duration: 150 } }

            Item {
                anchors.fill: parent
                anchors.margins: 8

                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 10

                    Text {
                        text: "󰍬" // nf-md-microphone
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 16
                        color: root.withAudio ? Theme.accent : Theme.fg
                        opacity: root.withAudio ? 1.0 : 0.38
                        anchors.verticalCenter: parent.verticalCenter

                        Behavior on opacity { NumberAnimation { duration: 150 } }
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    Text {
                        text: I18n.t("recordingAudio")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                // Switch Visual Estilo iOS
                Rectangle {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 36
                    height: 20
                    radius: 10
                    color: root.withAudio ? Theme.accent : Qt.rgba(1, 1, 1, 0.15)

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Rectangle {
                        width: 16
                        height: 16
                        radius: 8
                        color: root.withAudio ? Theme.bg : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                        x: root.withAudio ? parent.width - width - 2 : 2

                        Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                    }
                }
            }

            MouseArea {
                id: audioRowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.focusIndex = 0;
                    root.withAudio = !root.withAudio;
                }
            }
        }

        // ----------------------------------------------------------
        // 5. OPÇÃO 1: GRAVAR TELA INTEIRA (Card Estilo iOS)
        // ----------------------------------------------------------
        Rectangle {
            visible: !root.isRecording
            width: parent.width
            height: 42
            radius: 12
            color: (root.focusIndex === 1)
                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                : (recFullMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(1, 1, 1, 0.04))
            border.width: (root.focusIndex === 1) ? 1.5 : 1
            border.color: (root.focusIndex === 1) ? Theme.accent : Qt.rgba(255, 255, 255, 0.06)

            Behavior on color { ColorAnimation { duration: 150 } }
            Behavior on border.color { ColorAnimation { duration: 150 } }

            Item {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10

                Row {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 10

                    Text {
                        text: "" // nf-fa-video_camera (Gravador de Vídeo)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 16
                        color: (root.focusIndex === 1) ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: I18n.t("recordingFullScreen")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            MouseArea {
                id: recFullMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.focusIndex = 1;
                    root.startRecord("full", "");
                }
            }
        }

        // ----------------------------------------------------------
        // 6. OPÇÃO 2: ESCOLHER JANELA PARA GRAVAR (Container Estilo iOS)
        // ----------------------------------------------------------
        Rectangle {
            visible: !root.isRecording
            width: parent.width
            height: winSecCol.implicitHeight + 12
            radius: 12
            color: Qt.rgba(1, 1, 1, 0.04)
            border.width: 1
            border.color: Qt.rgba(255, 255, 255, 0.06)

            Column {
                id: winSecCol
                anchors.fill: parent
                anchors.margins: 6
                spacing: 5

                // Cabeçalho da Seção de Janelas (Expandir/Recolher)
                Rectangle {
                    id: winHeaderCard
                    width: parent.width
                    height: 36
                    radius: 8
                    color: (root.focusIndex === 2)
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                        : (winHeaderMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: (root.focusIndex === 2) ? 1.5 : 0
                    border.color: (root.focusIndex === 2) ? Theme.accent : "transparent"

                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on border.color { ColorAnimation { duration: 150 } }

                    Row {
                        anchors.fill: parent
                        anchors.leftMargin: 6
                        anchors.rightMargin: 8
                        spacing: 8

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "󰖲" // nf-md-dock_window
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 15
                            color: Theme.accent
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: I18n.t("recordingWindow")
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 11
                            color: Theme.fg
                        }

                        // Badge com quantidade
                        Rectangle {
                            height: 16
                            width: countText.implicitWidth + 8
                            radius: 4
                            color: Qt.rgba(255, 255, 255, 0.08)
                            anchors.verticalCenter: parent.verticalCenter

                            Text {
                                id: countText
                                anchors.centerIn: parent
                                text: root.openWindows.length.toString()
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                color: Theme.muted
                            }
                        }

                        Item { Layout.fillWidth: true; width: 1 }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.isWindowListExpanded ? "" : ""
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            color: Theme.muted
                        }
                    }

                    MouseArea {
                        id: winHeaderMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.focusIndex = 2;
                            root.isWindowListExpanded = !root.isWindowListExpanded;
                        }
                    }
                }

                // Opção Interativa: Selecionar Clicando na Janela (Cursor)
                Rectangle {
                    visible: root.isWindowListExpanded
                    width: parent.width
                    height: 32
                    radius: 8
                    color: (root.focusIndex === 3)
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                        : (slurpMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: (root.focusIndex === 3) ? 1.5 : 0
                    border.color: (root.focusIndex === 3) ? Theme.accent : "transparent"

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Row {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 8

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "󰩭"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 14
                            color: Theme.accent
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: I18n.t("selectOnScreen")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.fg
                        }

                        Item { Layout.fillWidth: true; width: 1 }
                    }

                    MouseArea {
                        id: slurpMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.focusIndex = 3;
                            root.startRecord("window", "");
                        }
                    }
                }

                // Lista de Janelas Detectadas
                Column {
                    visible: root.isWindowListExpanded
                    width: parent.width
                    spacing: 3

                    Repeater {
                        model: root.openWindows

                        Rectangle {
                            id: winItemRect
                            readonly property int myFocusIndex: 4 + index
                            readonly property bool isFocused: root.focusIndex === myFocusIndex

                            width: parent.width
                            height: 34
                            radius: 8
                            color: isFocused
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                                : (itemMouse.containsMouse ? Theme.surfaceHover : "transparent")
                            border.width: isFocused ? 1.5 : 0
                            border.color: isFocused ? Theme.accent : "transparent"

                            Behavior on color { ColorAnimation { duration: 150 } }

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                spacing: 8

                                // Ícone do Aplicativo
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: root.getAppGlyph(modelData.class)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 15
                                    color: isFocused ? Theme.accent : Theme.fg
                                }

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.class || "App"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: isFocused ? Theme.accent : Theme.fg
                                    elide: Text.ElideRight
                                    width: 140
                                }

                                Item { Layout.fillWidth: true; width: 1 }

                                Rectangle {
                                    visible: !!modelData.workspace
                                    height: 14
                                    width: wsBadgeText.implicitWidth + 8
                                    radius: 3
                                    color: Qt.rgba(255, 255, 255, 0.08)
                                    anchors.verticalCenter: parent.verticalCenter

                                    Text {
                                        id: wsBadgeText
                                        anchors.centerIn: parent
                                        text: (modelData.workspace === "special:magic") ? "Magic" : ("WS " + modelData.workspace)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 8
                                        color: Theme.muted
                                    }
                                }
                            }

                            MouseArea {
                                id: itemMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.focusIndex = winItemRect.myFocusIndex;
                                    root.startRecord("window", modelData.address || modelData.geom);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
