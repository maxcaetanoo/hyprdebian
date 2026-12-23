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

    // Dimensões intrínsecas (Regra 2 do GEMINI.md: cálculo dinâmico baseado no conteúdo)
    implicitWidth: 360
    implicitHeight: Math.min(540, Math.max(340, contentCol.implicitHeight + 24))

    focus: true

    Keys.onEscapePressed: {
        root.backRequested();
    }

    // Estados de Áudio
    property string defaultSink: ""
    property string defaultSource: ""
    property var sinksList: []
    property var sourcesList: []

    // Controle de expansão de área de teste e ajustes
    property string expandedOutputId: ""
    property string expandedInputId: ""

    // Dispositivo selecionado na UI (Padrão neutro idêntico ao BluetoothScreen: só muda para destaque quando selecionado)
    property string selectedOutputId: ""
    property string selectedInputId: ""

    // Dispositivo atualmente em teste sonoro
    property string testingOutputId: ""
    property string testingSourceId: ""

    // Ações do backend nativo em C
    function selectSink(device, port) {
        actionProc.command = ["qs-audio", "select-sink", device, port || ""];
        actionProc.running = true;
        pollTimer.restart();
    }

    function selectSource(device, port) {
        actionProc.command = ["qs-audio", "select-source", device, port || ""];
        actionProc.running = true;
        pollTimer.restart();
    }

    function setSinkVolume(device, pct) {
        // Atualização otimista imediata na UI
        let s = root.sinksList.slice();
        for (let i = 0; i < s.length; i++) {
            if (s[i].device === device) {
                s[i].volume = pct;
                if (s[i].muted && pct > 0) s[i].muted = 0;
            }
        }
        root.sinksList = s;
        actionProc.command = ["qs-audio", "set-sink-volume", device, String(pct)];
        actionProc.running = true;
    }

    function toggleSinkMute(device) {
        let s = root.sinksList.slice();
        for (let i = 0; i < s.length; i++) {
            if (s[i].device === device) {
                s[i].muted = s[i].muted ? 0 : 1;
            }
        }
        root.sinksList = s;
        actionProc.command = ["qs-audio", "toggle-sink-mute", device];
        actionProc.running = true;
    }

    function setSourceVolume(device, pct) {
        let s = root.sourcesList.slice();
        for (let i = 0; i < s.length; i++) {
            if (s[i].device === device) {
                s[i].volume = pct;
                if (s[i].muted && pct > 0) s[i].muted = 0;
            }
        }
        root.sourcesList = s;
        actionProc.command = ["qs-audio", "set-source-volume", device, String(pct)];
        actionProc.running = true;
    }

    function toggleSourceMute(device) {
        let s = root.sourcesList.slice();
        for (let i = 0; i < s.length; i++) {
            if (s[i].device === device) {
                s[i].muted = s[i].muted ? 0 : 1;
            }
        }
        root.sourcesList = s;
        actionProc.command = ["qs-audio", "toggle-source-mute", device];
        actionProc.running = true;
    }

    function testSink(id, device, port) {
        root.testingOutputId = id;
        testProc.command = ["qs-audio", "test-sink", device, port || ""];
        testProc.running = true;
        testResetTimer.interval = 1800;
        testResetTimer.restart();
    }

    function testSource(id, device, port) {
        root.testingSourceId = id;
        testProc.command = ["qs-audio", "test-source", device, port || ""];
        testProc.running = true;
        testResetTimer.interval = 4600; // 2s gravação + 2s reprodução
        testResetTimer.restart();
    }

    function getDeviceDisplayName(dev) {
        if (!dev) return "";
        let desc = dev.description || dev.device || "";
        if (desc === "Speakers") return I18n.t("speakers");
        if (desc === "Headphones") return I18n.t("headphones");
        if (desc === "Internal Microphone") return I18n.t("internalMic");
        if (desc === "Headset / External Mic") return I18n.t("headsetMic");
        return desc;
    }

    // Timer para reset de feedback de teste
    Timer {
        id: testResetTimer
        repeat: false
        onTriggered: {
            root.testingOutputId = "";
            root.testingSourceId = "";
        }
    }

    // Backend nativo em C (~/.local/bin/qs-audio status)
    Process {
        id: audioProc
        command: ["qs-audio", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.default_sink !== undefined) {
                            root.defaultSink = parsed.default_sink;
                        }
                        if (parsed.default_source !== undefined) {
                            root.defaultSource = parsed.default_source;
                        }
                        if (parsed.sinks !== undefined && Array.isArray(parsed.sinks)) {
                            root.sinksList = parsed.sinks;
                        }
                        if (parsed.sources !== undefined && Array.isArray(parsed.sources)) {
                            root.sourcesList = parsed.sources;
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Processo de execução de comandos assíncronos
    Process {
        id: actionProc
        onExited: {
            pollTimer.restart();
        }
    }

    // Processo isolado para testes sonoros (não bloqueia UI)
    Process {
        id: testProc
    }

    Timer {
        id: pollTimer
        interval: 200
        repeat: false
        onTriggered: {
            if (!audioProc.running) {
                audioProc.running = true;
            }
        }
    }

    // Atualização periódica leve
    Timer {
        id: refreshTimer
        interval: 2500
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!audioProc.running) {
                audioProc.running = true;
            }
        }
    }

    // Monitoramento em tempo real de plug/unplug de cabos e conexão/desconexão de Bluetooth
    Process {
        id: subscribeProc
        command: ["pactl", "subscribe"]
        running: true
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                if (data.indexOf("sink") !== -1 || data.indexOf("source") !== -1 || data.indexOf("server") !== -1 || data.indexOf("card") !== -1) {
                    pollTimer.restart();
                }
            }
        }
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        audioProc.running = true;
    }

    // ==============================================================
    // LAYOUT PRINCIPAL DO MENU DE ÁUDIO (Estética idêntica ao Wi-Fi e Bluetooth)
    // ==============================================================
    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Botão Voltar + Título + Botão Atualizar)
        // ----------------------------------------------------------
        Row {
            width: parent.width
            height: 32
            spacing: 8

            // Botão Voltar (nf-fa-caret_left: ) - Sem contorno, apenas o ícone acendendo (Regra 8)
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
                id: titleText
                text: I18n.t("audio")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }

            // Espaçador expansível simétrico
            Item {
                width: Math.max(0, parent.width - backBtn.width - 8 - titleText.implicitWidth - 8 - 32)
                height: 1
            }

            // Botão Atualizar Status de Áudio
            Rectangle {
                width: 32
                height: 32
                radius: 10
                color: refreshMouse.containsMouse ? Theme.surfaceHover : "transparent"
                border.width: 0
                border.color: "transparent"
                anchors.verticalCenter: parent.verticalCenter

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    anchors.centerIn: parent
                    text: "󰑐" // nf-md-refresh
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: refreshMouse.containsMouse ? Theme.accent : Theme.muted

                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: refreshMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (!audioProc.running) {
                            audioProc.running = true;
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 2. DISPOSITIVOS DE SAÍDA (Alto-falantes, Fones, etc.)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6

            Text {
                text: I18n.t("outputDevices")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                height: Math.min(260, Math.max(48, outCol.implicitHeight + 12))
                radius: 12
                color: Theme.surface
                border.width: 0
                border.color: "transparent"
                clip: true

                Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 6
                    contentWidth: width
                    contentHeight: outCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: outCol
                        width: parent.width
                        spacing: 4

                        Repeater {
                            model: root.sinksList

                            delegate: Rectangle {
                                id: sinkItem
                                width: parent.width

                                readonly property bool isSelected: root.selectedOutputId === modelData.id
                                readonly property bool isExpanded: root.expandedOutputId === modelData.id || isSelected
                                readonly property bool isTesting: root.testingOutputId === modelData.id

                                height: isExpanded ? 108 : 38
                                radius: 8

                                color: isSelected
                                    ? (sinkMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16))
                                    : (sinkMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                border.width: 0
                                border.color: "transparent"
                                clip: true

                                Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                Behavior on color { ColorAnimation { duration: 120 } }

                                Column {
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    spacing: 6

                                    // Linha Principal (Header do Dispositivo - Altura 26)
                                    Item {
                                        width: parent.width
                                        height: 26

                                        RowLayout {
                                            anchors.fill: parent
                                            spacing: 8

                                            // Ícone do dispositivo (Padrão: Theme.muted; acende em Theme.accent apenas se selecionado)
                                            Text {
                                                text: modelData.icon || "󰕾"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 15
                                                color: isSelected ? Theme.accent : Theme.muted
                                                opacity: modelData.muted ? 0.35 : 1.0
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on opacity { NumberAnimation { duration: 150 } }
                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Nome do Dispositivo (Padrão: Theme.fg; acende em Theme.accent apenas se selecionado)
                                            Text {
                                                text: root.getDeviceDisplayName(modelData)
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 12
                                                font.bold: isSelected
                                                color: isSelected ? Theme.accent : Theme.fg
                                                elide: Text.ElideRight
                                                Layout.fillWidth: true
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Checkmark sutil se for o ativo no sistema
                                            Text {
                                                visible: modelData.is_active === 1
                                                text: "󰄬"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.bold: true
                                                font.pixelSize: 13
                                                color: isSelected ? Theme.accent : Theme.muted
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Percentual de Volume badge (Neutro, atenuação suave se mudo - Regra 9)
                                            Text {
                                                text: modelData.muted ? I18n.t("mute") : (modelData.volume + "%")
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.bold: true
                                                font.pixelSize: 10
                                                color: Theme.muted
                                                opacity: modelData.muted ? 0.40 : 1.0
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on opacity { NumberAnimation { duration: 150 } }
                                            }

                                            // Botão de expandir área oculta (Caret sem contorno - Regra 8)
                                            Item {
                                                id: expandSinkBtn
                                                width: 20
                                                height: 20
                                                Layout.alignment: Qt.AlignVCenter

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: isExpanded ? "" : ""
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 13
                                                    color: expandSinkMouse.containsMouse ? Theme.accent : Theme.muted

                                                    Behavior on color { ColorAnimation { duration: 120 } }
                                                }

                                                MouseArea {
                                                    id: expandSinkMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        if (root.expandedOutputId === modelData.id) {
                                                            root.expandedOutputId = "";
                                                        } else {
                                                            root.expandedOutputId = modelData.id;
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // Clique na linha: seleciona o dispositivo imediatamente e expande/recolhe
                                        MouseArea {
                                            id: sinkMouse
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            anchors.right: parent.right
                                            anchors.rightMargin: 26
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (root.selectedOutputId === modelData.id) {
                                                    root.selectedOutputId = "";
                                                    root.expandedOutputId = "";
                                                } else {
                                                    root.selectedOutputId = modelData.id;
                                                    root.expandedOutputId = modelData.id;
                                                    root.selectSink(modelData.device, modelData.port);
                                                }
                                            }
                                        }
                                    }

                                    // Área Oculta Expansível (Slider de Volume + Botão de Teste)
                                    Column {
                                        width: parent.width
                                        spacing: 8
                                        visible: sinkItem.height > 44
                                        opacity: isExpanded ? 1.0 : 0.0

                                        Behavior on opacity { NumberAnimation { duration: 150 } }

                                        // Slider de volume individual
                                        Row {
                                            width: parent.width
                                            height: 16
                                            spacing: 8

                                            // Ícone mute clicável (atenuação de opacidade - Regra 9)
                                            Item {
                                                width: 16
                                                height: 16
                                                anchors.verticalCenter: parent.verticalCenter

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: "󰕾"
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 12
                                                    color: Theme.fg
                                                    opacity: modelData.muted ? 0.35 : 1.0

                                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.toggleSinkMute(modelData.device)
                                                }
                                            }

                                            // Barra deslizante de volume
                                            Item {
                                                width: parent.width - 24
                                                height: 14
                                                anchors.verticalCenter: parent.verticalCenter

                                                Rectangle {
                                                    anchors.fill: parent
                                                    radius: 7
                                                    color: Theme.surfaceHover
                                                }

                                                Rectangle {
                                                    width: modelData.muted ? 0 : Math.max(14, Math.min(parent.width, parent.width * (modelData.volume / 100)))
                                                    height: parent.height
                                                    radius: 7
                                                    color: modelData.muted ? Theme.muted : Theme.accent

                                                    Behavior on width {
                                                        enabled: !sinkSliderMouse.pressed
                                                        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                                                    }
                                                }

                                                MouseArea {
                                                    id: sinkSliderMouse
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor

                                                    function updateVol(mx) {
                                                        let ratio = Math.max(0.0, Math.min(1.0, mx / width));
                                                        let pct = Math.round(ratio * 100);
                                                        root.setSinkVolume(modelData.device, pct);
                                                    }

                                                    onPressed: mouse => updateVol(mouse.x)
                                                    onPositionChanged: mouse => {
                                                        if (pressed && (mouse.buttons & Qt.LeftButton)) {
                                                            updateVol(mouse.x);
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // Botão Elegante de Teste de Áudio
                                        Rectangle {
                                            width: parent.width
                                            height: 28
                                            radius: 7
                                            color: testSinkMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)
                                            border.width: isTesting ? 1 : 0
                                            border.color: isTesting ? Theme.accent : "transparent"

                                            Behavior on color { ColorAnimation { duration: 120 } }

                                            Row {
                                                anchors.centerIn: parent
                                                spacing: 6

                                                Text {
                                                    text: isTesting ? "󰓃" : "󰐊"
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 12
                                                    color: isTesting ? Theme.accent : (testSinkMouse.containsMouse ? Theme.accent : Theme.muted)
                                                    anchors.verticalCenter: parent.verticalCenter

                                                    SequentialAnimation on opacity {
                                                        running: isTesting
                                                        loops: Animation.Infinite
                                                        NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                                        NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                                    }
                                                }

                                                Text {
                                                    text: isTesting ? I18n.t("testingAudio") : I18n.t("testAudio")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.bold: true
                                                    font.pixelSize: 10
                                                    color: isTesting ? Theme.accent : (testSinkMouse.containsMouse ? Theme.fg : Theme.fgMuted)
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }

                                            MouseArea {
                                                id: testSinkMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    root.testSink(modelData.id, modelData.device, modelData.port);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Placeholder se vazio
                        Item {
                            visible: !root.sinksList || root.sinksList.length === 0
                            width: parent.width
                            height: 38

                            Text {
                                anchors.centerIn: parent
                                text: I18n.t("noAudioOutputDevices")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: Theme.muted
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 3. DISPOSITIVOS DE ENTRADA (Microfones)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6

            Text {
                text: I18n.t("inputDevices")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                height: Math.min(260, Math.max(48, srcCol.implicitHeight + 12))
                radius: 12
                color: Theme.surface
                border.width: 0
                border.color: "transparent"
                clip: true

                Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 6
                    contentWidth: width
                    contentHeight: srcCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: srcCol
                        width: parent.width
                        spacing: 4

                        Repeater {
                            model: root.sourcesList

                            delegate: Rectangle {
                                id: srcItem
                                width: parent.width

                                readonly property bool isSelected: root.selectedInputId === modelData.id
                                readonly property bool isExpanded: root.expandedInputId === modelData.id || isSelected
                                readonly property bool isTesting: root.testingSourceId === modelData.id

                                height: isExpanded ? 108 : 38
                                radius: 8

                                color: isSelected
                                    ? (srcMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16))
                                    : (srcMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                border.width: 0
                                border.color: "transparent"
                                clip: true

                                Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                Behavior on color { ColorAnimation { duration: 120 } }

                                Column {
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    spacing: 6

                                    // Linha Principal (Header do Microfone - Altura 26)
                                    Item {
                                        width: parent.width
                                        height: 26

                                        RowLayout {
                                            anchors.fill: parent
                                            spacing: 8

                                            // Ícone do microfone (Padrão: Theme.muted; acende em Theme.accent apenas se selecionado)
                                            Text {
                                                text: modelData.icon || "󰍬"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 15
                                                color: isSelected ? Theme.accent : Theme.muted
                                                opacity: modelData.muted ? 0.35 : 1.0
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on opacity { NumberAnimation { duration: 150 } }
                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Nome do Microfone (Padrão: Theme.fg; acende em Theme.accent apenas se selecionado)
                                            Text {
                                                text: root.getDeviceDisplayName(modelData)
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 12
                                                font.bold: isSelected
                                                color: isSelected ? Theme.accent : Theme.fg
                                                elide: Text.ElideRight
                                                Layout.fillWidth: true
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Checkmark sutil se for o ativo no sistema
                                            Text {
                                                visible: modelData.is_active === 1
                                                text: "󰄬"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.bold: true
                                                font.pixelSize: 13
                                                color: isSelected ? Theme.accent : Theme.muted
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Percentual de Volume badge (Neutro, atenuação suave se mudo - Regra 9)
                                            Text {
                                                text: modelData.muted ? I18n.t("mute") : (modelData.volume + "%")
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.bold: true
                                                font.pixelSize: 10
                                                color: Theme.muted
                                                opacity: modelData.muted ? 0.40 : 1.0
                                                Layout.alignment: Qt.AlignVCenter

                                                Behavior on opacity { NumberAnimation { duration: 150 } }
                                            }

                                            // Botão de expandir área oculta (Caret sem contorno - Regra 8)
                                            Item {
                                                id: expandSrcBtn
                                                width: 20
                                                height: 20
                                                Layout.alignment: Qt.AlignVCenter

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: isExpanded ? "" : ""
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 13
                                                    color: expandSrcMouse.containsMouse ? Theme.accent : Theme.muted

                                                    Behavior on color { ColorAnimation { duration: 120 } }
                                                }

                                                MouseArea {
                                                    id: expandSrcMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        if (root.expandedInputId === modelData.id) {
                                                            root.expandedInputId = "";
                                                        } else {
                                                            root.expandedInputId = modelData.id;
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // Clique na linha: seleciona o microfone imediatamente e expande/recolhe
                                        MouseArea {
                                            id: srcMouse
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            anchors.right: parent.right
                                            anchors.rightMargin: 26
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (root.selectedInputId === modelData.id) {
                                                    root.selectedInputId = "";
                                                    root.expandedInputId = "";
                                                } else {
                                                    root.selectedInputId = modelData.id;
                                                    root.expandedInputId = modelData.id;
                                                    root.selectSource(modelData.device, modelData.port);
                                                }
                                            }
                                        }
                                    }

                                    // Área Oculta Expansível (Slider de Sensibilidade + Botão de Teste)
                                    Column {
                                        width: parent.width
                                        spacing: 8
                                        visible: srcItem.height > 44
                                        opacity: isExpanded ? 1.0 : 0.0

                                        Behavior on opacity { NumberAnimation { duration: 150 } }

                                        // Slider de sensibilidade individual
                                        Row {
                                            width: parent.width
                                            height: 16
                                            spacing: 8

                                            // Ícone mute clicável (atenuação de opacidade - Regra 9)
                                            Item {
                                                width: 16
                                                height: 16
                                                anchors.verticalCenter: parent.verticalCenter

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: "󰍬"
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 12
                                                    color: Theme.fg
                                                    opacity: modelData.muted ? 0.35 : 1.0

                                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.toggleSourceMute(modelData.device)
                                                }
                                            }

                                            // Barra deslizante de sensibilidade
                                            Item {
                                                width: parent.width - 24
                                                height: 14
                                                anchors.verticalCenter: parent.verticalCenter

                                                Rectangle {
                                                    anchors.fill: parent
                                                    radius: 7
                                                    color: Theme.surfaceHover
                                                }

                                                Rectangle {
                                                    width: modelData.muted ? 0 : Math.max(14, Math.min(parent.width, parent.width * (modelData.volume / 100)))
                                                    height: parent.height
                                                    radius: 7
                                                    color: modelData.muted ? Theme.muted : Theme.accent

                                                    Behavior on width {
                                                        enabled: !srcSliderMouse.pressed
                                                        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                                                    }
                                                }

                                                MouseArea {
                                                    id: srcSliderMouse
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor

                                                    function updateVol(mx) {
                                                        let ratio = Math.max(0.0, Math.min(1.0, mx / width));
                                                        let pct = Math.round(ratio * 100);
                                                        root.setSourceVolume(modelData.device, pct);
                                                    }

                                                    onPressed: mouse => updateVol(mouse.x)
                                                    onPositionChanged: mouse => {
                                                        if (pressed && (mouse.buttons & Qt.LeftButton)) {
                                                            updateVol(mouse.x);
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // Botão Elegante de Teste de Microfone
                                        Rectangle {
                                            width: parent.width
                                            height: 28
                                            radius: 7
                                            color: testSrcMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)
                                            border.width: isTesting ? 1 : 0
                                            border.color: isTesting ? Theme.accent : "transparent"

                                            Behavior on color { ColorAnimation { duration: 120 } }

                                            Row {
                                                anchors.centerIn: parent
                                                spacing: 6

                                                Text {
                                                    text: "󰍬"
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 12
                                                    color: isTesting ? Theme.accent : (testSrcMouse.containsMouse ? Theme.accent : Theme.muted)
                                                    anchors.verticalCenter: parent.verticalCenter

                                                    SequentialAnimation on opacity {
                                                        running: isTesting
                                                        loops: Animation.Infinite
                                                        NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                                        NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                                    }
                                                }

                                                Text {
                                                    text: isTesting ? I18n.t("recordingMic") : I18n.t("testMic")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.bold: true
                                                    font.pixelSize: 10
                                                    color: isTesting ? Theme.accent : (testSrcMouse.containsMouse ? Theme.fg : Theme.fgMuted)
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }

                                            MouseArea {
                                                id: testSrcMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    root.testSource(modelData.id, modelData.device, modelData.port);
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Placeholder se vazio
                        Item {
                            visible: !root.sourcesList || root.sourcesList.length === 0
                            width: parent.width
                            height: 38

                            Text {
                                anchors.centerIn: parent
                                text: I18n.t("noAudioInputDevices")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: Theme.muted
                            }
                        }
                    }
                }
            }
        }
    }
}
