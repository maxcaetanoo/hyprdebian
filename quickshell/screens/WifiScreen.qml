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

    // Dimensões intrínsecas (Regra 2 do GEMINI.md: cálculo matemático dinâmico)
    implicitWidth: 360
    implicitHeight: Math.max(320, contentCol.implicitHeight + 24)

    focus: true

    Keys.onEscapePressed: event => {
        event.accepted = true;
        if (root.selectedSsid.length > 0) {
            root.selectedSsid = "";
            root.inputPassword = "";
            root.forceActiveFocus();
            return;
        }
        root.backRequested();
    }

    Keys.onPressed: event => {
        if (root.selectedSsid.length === 0 || !root.activePassInput || root.activePassInput.activeFocus) return;

        if (event.key === Qt.Key_Backspace) {
            event.accepted = true;
            if (root.activePassInput.text.length > 0) {
                root.activePassInput.text = root.activePassInput.text.slice(0, -1);
            }
            root.activePassInput.cursorPosition = root.activePassInput.text.length;
            root.activePassInput.forceActiveFocus();
            return;
        }

        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Escape) {
            event.accepted = true;
            root.activePassInput.text = root.activePassInput.text + event.text;
            root.activePassInput.cursorPosition = root.activePassInput.text.length;
            root.activePassInput.forceActiveFocus();
        }
    }

    // Estados da Rede
    property bool wifiEnabled: true
    property bool ethConnected: false
    property string ethIface: ""
    property string ethIp: ""
    property int ethSpeed: 0

    property bool wifiConnected: false
    property string wifiIface: "wlp3s0"
    property string wifiSsid: ""
    property string wifiBssid: ""
    property int wifiDbm: -100
    property int wifiPct: 0
    property int wifiFreq: 0
    property string wifiBand: "5 GHz"
    property string wifiBitrate: ""
    property string wifiIp: ""
    property string wifiSecurity: "WPA2"

    property var networkList: []
    property bool isScanning: false
    property string selectedSsid: ""
    property string connectingSsid: ""
    property string inputPassword: ""
    property var activePassInput: null
    property int passInputFocusedCount: 0
    readonly property bool isInputFocused: passInputFocusedCount > 0

    function connectToNetwork(ssid, password) {
        root.connectingSsid = ssid;
        root.selectedSsid = "";
        root.inputPassword = "";
        if (password && password.length > 0) {
            actionProc.command = ["qs-wifi", "connect", ssid, password];
        } else {
            actionProc.command = ["qs-wifi", "connect", ssid];
        }
        actionProc.running = true;
        connectTimeoutTimer.restart();
        pollTimer.restart();
    }

    function disconnectCurrentWifi() {
        actionProc.command = ["qs-wifi", "disconnect"];
        actionProc.running = true;
        root.selectedSsid = "";
        root.inputPassword = "";
        pollTimer.restart();
    }

    function forgetNetwork(ssid) {
        actionProc.command = ["qs-wifi", "forget", ssid];
        actionProc.running = true;
        root.selectedSsid = "";
        root.inputPassword = "";
        pollTimer.restart();
    }

    Timer {
        id: connectTimeoutTimer
        interval: 12000
        repeat: false
        onTriggered: {
            root.connectingSsid = "";
        }
    }

    Timer {
        id: connectingPollTimer
        interval: 1000
        running: root.connectingSsid.length > 0
        repeat: true
        onTriggered: {
            if (!wifiProc.running) {
                wifiProc.running = true;
            }
        }
    }

    // Backend nativo em C (~/.local/bin/qs-wifi)
    Process {
        id: wifiProc
        command: ["qs-wifi", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.wifi_enabled !== undefined) {
                            root.wifiEnabled = (parsed.wifi_enabled === 1);
                        }
                        if (parsed.ethernet !== undefined) {
                            root.ethConnected = (parsed.ethernet.connected === 1);
                            root.ethIface = parsed.ethernet.interface || "";
                            root.ethIp = parsed.ethernet.ip || "";
                            root.ethSpeed = parsed.ethernet.speed || 0;
                        }
                        if (parsed.wifi !== undefined) {
                            root.wifiConnected = (parsed.wifi.connected === 1);
                            root.wifiIface = parsed.wifi.interface || "wlp3s0";
                            root.wifiSsid = parsed.wifi.ssid || "";
                            root.wifiBssid = parsed.wifi.bssid || "";
                            root.wifiDbm = parsed.wifi.signal_dbm || -100;
                            root.wifiPct = parsed.wifi.signal_pct || 0;
                            root.wifiFreq = parsed.wifi.freq || 0;
                            root.wifiBand = parsed.wifi.band || "5 GHz";
                            root.wifiBitrate = parsed.wifi.bitrate || "";
                            root.wifiIp = parsed.wifi.ip || "";
                            root.wifiSecurity = parsed.wifi.security || "WPA2";
                        }
                        if (parsed.networks !== undefined && Array.isArray(parsed.networks)) {
                            // Não substitui a lista de redes enquanto o usuário digita senha para evitar recriação de delegates
                            if (root.selectedSsid.length === 0) {
                                root.networkList = parsed.networks;
                            }
                        }
                        if (root.connectingSsid.length > 0) {
                            if (root.wifiConnected && root.wifiSsid === root.connectingSsid) {
                                root.connectingSsid = "";
                                connectTimeoutTimer.stop();
                            }
                        }
                        root.isScanning = false;
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Processo de execução de comandos (toggle Wi-Fi / scan)
    Process {
        id: actionProc
        onExited: {
            pollTimer.restart();
        }
    }

    // Timer de atualização rápida após comandos
    Timer {
        id: pollTimer
        interval: 300
        repeat: false
        onTriggered: {
            if (!wifiProc.running) {
                wifiProc.running = true;
            }
        }
    }

    // Timer de atualização periódica da telemetria (pausado enquanto o usuário digita a senha)
    Timer {
        id: refreshTimer
        interval: 3000
        running: (root.selectedSsid.length === 0)
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!wifiProc.running) {
                wifiProc.running = true;
            }
        }
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        root.isScanning = true;
        wifiProc.running = true;
    }

    // Função utilitária para ícone de intensidade de sinal
    function getSignalIcon(pct) {
        if (pct >= 75) return "󰤨"; // 4 barras
        if (pct >= 50) return "󰤥"; // 3 barras
        if (pct >= 25) return "󰤢"; // 2 barras
        return "󰤟";                // 1 barra
    }

    // ==============================================================
    // LAYOUT PRINCIPAL DO MENU WI-FI (MacBook Aesthetic)
    // ==============================================================
    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Botão Voltar + Título + Botão Scan + Switch)
        // ----------------------------------------------------------
        Row {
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
                id: titleText
                text: I18n.t("wifi")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }

            // Espaçador expansível
            Item {
                width: Math.max(0, parent.width - backBtn.width - 8 - titleText.implicitWidth - 8 - (root.wifiEnabled ? (32 + 8) : 0) - 44)
                height: 1
            }

            // Botão Atualizar / Buscar Redes
            Rectangle {
                width: 32
                height: 32
                radius: 10
                color: scanMouse.containsMouse ? Theme.surfaceHover : "transparent"
                border.width: 0
                border.color: "transparent"
                anchors.verticalCenter: parent.verticalCenter
                visible: root.wifiEnabled

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    anchors.centerIn: parent
                    text: "󰑐" // nf-md-refresh
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: (scanMouse.containsMouse || root.isScanning) ? Theme.accent : Theme.muted

                    SequentialAnimation on opacity {
                        running: root.isScanning
                        loops: Animation.Infinite
                        NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                        NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                    }
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: scanMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.isScanning = true;
                        actionProc.command = ["qs-wifi", "scan"];
                        actionProc.running = true;
                        pollTimer.restart();
                    }
                }
            }

            // Switch Liga/Desliga Estilo macOS (Zero Bordas)
            Rectangle {
                id: switchTrack
                width: 44
                height: 24
                radius: 12
                color: root.wifiEnabled ? Theme.accent : Theme.surfaceHover
                border.width: 0
                border.color: "transparent"
                anchors.verticalCenter: parent.verticalCenter

                Behavior on color { ColorAnimation { duration: 180 } }

                // Thumb circular deslizante
                Rectangle {
                    id: switchThumb
                    width: 18
                    height: 18
                    radius: 9
                    color: root.wifiEnabled ? Theme.bg : Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                    x: root.wifiEnabled ? (parent.width - width - 3) : 3

                    Behavior on x {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }
                    Behavior on color { ColorAnimation { duration: 180 } }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.wifiEnabled = !root.wifiEnabled;
                        actionProc.command = ["qs-wifi", "toggle"];
                        actionProc.running = true;
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 2. REDE CABEADA (ETHERNET) - EXIBIDA APENAS SE CONECTADA
        // ----------------------------------------------------------
        Rectangle {
            id: ethCard
            width: parent.width
            height: root.ethConnected ? 54 : 0
            visible: root.ethConnected
            radius: 12
            color: ethMouse.containsMouse ? Theme.surfaceHover : Theme.surface
            border.width: 0
            border.color: "transparent"
            clip: true

            Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on color { ColorAnimation { duration: 150 } }

            MouseArea {
                id: ethMouse
                anchors.fill: parent
                hoverEnabled: true
            }

            Row {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 10
                anchors.verticalCenter: parent.verticalCenter

                // Ícone circular verde de cabeada
                Rectangle {
                    width: 34
                    height: 34
                    radius: 17
                    color: Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.20)
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "󰈀" // nf-md-ethernet
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 16
                        color: Theme.reboot
                    }
                }

                // Informações
                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - 70
                    spacing: 2

                    Text {
                        text: I18n.t("wired")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 12
                        color: Theme.fg
                    }

                    Text {
                        text: I18n.t("connected")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.muted
                        elide: Text.ElideRight
                        width: parent.width
                    }
                }

                // Indicador Conectado
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "󰄬" // nf-md-check
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: Theme.reboot
                }
            }
        }

        // ----------------------------------------------------------
        // 3. LISTA DE REDES WI-FI DISPONÍVEIS
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6
            visible: root.wifiEnabled

            Text {
                text: I18n.t("availableNetworks")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                // Altura dinâmica adaptada às redes e ao card de senha expandido (Regra 2)
                height: Math.min(270, Math.max(52, netCol.implicitHeight + 8))
                radius: 12
                color: Theme.surface
                border.width: 0
                border.color: "transparent"
                clip: true

                Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 6
                    contentWidth: width
                    contentHeight: netCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: netCol
                        width: parent.width
                        spacing: 4

                        Repeater {
                            id: networksRepeater
                            model: root.networkList

                            delegate: Rectangle {
                                id: netItem
                                width: parent.width

                                readonly property bool isCurrent: modelData.connected === true
                                readonly property bool isConnecting: root.connectingSsid === modelData.ssid
                                readonly property bool isSelected: root.selectedSsid === modelData.ssid
                                property bool showPass: false

                                onIsSelectedChanged: {
                                    if (isSelected && !isCurrent) {
                                        passInput.text = root.inputPassword;
                                        Qt.callLater(() => {
                                            passInput.forceActiveFocus();
                                        });
                                    }
                                }

                                // Altura dinâmica intrínseca: expande suavemente para senha ou desconexão
                                height: isCurrent
                                    ? (isSelected ? 76 : (isConnecting ? 44 : 38))
                                    : (isSelected ? 112 : 38)
                                radius: 8
                                color: isCurrent
                                    ? (itemMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.14))
                                    : ((itemMouse.containsMouse || isSelected) ? Theme.surfaceHover : "transparent")
                                border.width: 0
                                border.color: "transparent"
                                clip: true

                                Behavior on color { ColorAnimation { duration: 120 } }
                                Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                                Column {
                                    anchors.fill: parent
                                    anchors.margins: 6
                                    spacing: 6

                                    // 1. Linha Principal (Header da Rede)
                                    Item {
                                        width: parent.width
                                        height: isCurrent ? 28 : 26

                                        Row {
                                            anchors.fill: parent
                                            anchors.leftMargin: 4
                                            anchors.rightMargin: 4
                                            spacing: 10
                                            anchors.verticalCenter: parent.verticalCenter

                                            // Ícone de Intensidade de Sinal ou Spinner de Conexão
                                            Text {
                                                text: isConnecting ? "󰑐" : root.getSignalIcon(modelData.signal_pct !== undefined ? modelData.signal_pct : 70)
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: isCurrent ? 16 : 14
                                                color: (isCurrent || isConnecting) ? Theme.accent : (itemMouse.containsMouse ? Theme.fg : Theme.muted)
                                                anchors.verticalCenter: parent.verticalCenter

                                                SequentialAnimation on opacity {
                                                    running: isConnecting
                                                    loops: Animation.Infinite
                                                    NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                                    NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                                }

                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }

                                            // Nome da Rede (SSID) e Subtítulo simplificado
                                            Column {
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: parent.width - 64
                                                spacing: 1

                                                Text {
                                                    text: modelData.ssid
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.bold: isCurrent
                                                    font.pixelSize: isCurrent ? 12 : 11
                                                    color: Theme.fg
                                                    elide: Text.ElideRight
                                                    width: parent.width
                                                }

                                                Text {
                                                    visible: isConnecting || isCurrent
                                                    text: isConnecting ? I18n.t("connecting") : I18n.t("connected")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 9
                                                    color: Theme.muted
                                                    elide: Text.ElideRight
                                                    width: parent.width
                                                }
                                            }

                                            // Ícone de Cadeado se for rede protegida (e não salva)
                                            Text {
                                                visible: !isCurrent && !isConnecting && !modelData.saved && (modelData.security && modelData.security !== "Open")
                                                text: "󰌾" // nf-md-lock
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 11
                                                color: Theme.muted
                                                anchors.verticalCenter: parent.verticalCenter
                                            }

                                            // Checkmark para a rede conectada
                                            Text {
                                                visible: isCurrent
                                                text: "󰄬" // nf-md-check
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 14
                                                font.bold: true
                                                color: Theme.accent
                                                anchors.verticalCenter: parent.verticalCenter
                                            }
                                        }

                                        // MouseArea exclusivo para o cabeçalho do item
                                        MouseArea {
                                            id: itemMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton

                                            onClicked: mouse => {
                                                if (isConnecting) return;

                                                if (mouse.button === Qt.RightButton) {
                                                    // Clique direito: se for salva, permite esquecer
                                                    if (modelData.saved && !isCurrent) {
                                                        root.forgetNetwork(modelData.ssid);
                                                    }
                                                    return;
                                                }

                                                if (isCurrent) {
                                                    root.selectedSsid = (root.selectedSsid === modelData.ssid ? "" : modelData.ssid);
                                                    return;
                                                }

                                                if (modelData.saved || modelData.security === "Open") {
                                                    // Conexão direta imediata para rede salva ou aberta
                                                    root.connectToNetwork(modelData.ssid, "");
                                                } else {
                                                    // Rede protegida e não salva: abre prompt de senha
                                                    if (root.selectedSsid === modelData.ssid) {
                                                        root.selectedSsid = "";
                                                        root.inputPassword = "";
                                                    } else {
                                                        root.inputPassword = "";
                                                        root.selectedSsid = modelData.ssid;
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // 2. Área Expansível para Rede Conectada (Botão Desconectar)
                                    Item {
                                        width: parent.width
                                        height: 30
                                        visible: isCurrent && isSelected
                                        opacity: visible ? 1.0 : 0.0

                                        Behavior on opacity { NumberAnimation { duration: 150 } }

                                        Row {
                                            anchors.right: parent.right
                                            anchors.rightMargin: 4
                                            anchors.verticalCenter: parent.verticalCenter
                                            spacing: 8

                                            Rectangle {
                                                width: discText.implicitWidth + 20
                                                height: 26
                                                radius: 6
                                                color: discMouse.containsMouse ? Qt.rgba(Theme.power.r, Theme.power.g, Theme.power.b, 0.20) : Theme.surface
                                                border.width: 0
                                                border.color: "transparent"

                                                Behavior on color { ColorAnimation { duration: 120 } }

                                                Row {
                                                    anchors.centerIn: parent
                                                    spacing: 6

                                                    Text {
                                                        text: "󰤮"
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 11
                                                        color: discMouse.containsMouse ? Theme.power : Theme.fg
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }

                                                    Text {
                                                        id: discText
                                                        text: I18n.t("disconnect")
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 11
                                                        color: discMouse.containsMouse ? Theme.power : Theme.fg
                                                        anchors.verticalCenter: parent.verticalCenter
                                                    }
                                                }

                                                MouseArea {
                                                    id: discMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: root.disconnectCurrentWifi()
                                                }
                                            }
                                        }
                                    }

                                    // 3. Área Expansível para Entrada de Senha (Redes Protegidas)
                                    Column {
                                        width: parent.width
                                        spacing: 6
                                        visible: !isCurrent && isSelected
                                        opacity: visible ? 1.0 : 0.0

                                        Behavior on opacity { NumberAnimation { duration: 150 } }

                                        // Campo de entrada de senha
                                        Rectangle {
                                            width: parent.width
                                            height: 30
                                            radius: 6
                                            color: Theme.bg
                                            border.width: 0
                                            border.color: "transparent"

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 8
                                                anchors.rightMargin: 8
                                                spacing: 6

                                                TextInput {
                                                    id: passInput
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    verticalAlignment: TextInput.AlignVCenter
                                                    color: Theme.fg
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 11
                                                    echoMode: netItem.showPass ? TextInput.Normal : TextInput.Password
                                                    clip: true
                                                    selectByMouse: true
                                                    text: root.inputPassword

                                                    property bool wasFocused: false
                                                    onVisibleChanged: {
                                                        if (visible && isSelected && !isCurrent) {
                                                            root.activePassInput = passInput;
                                                            Qt.callLater(() => {
                                                                if (isSelected && !isCurrent) {
                                                                    passInput.forceActiveFocus();
                                                                }
                                                            });
                                                        } else if (root.activePassInput === passInput) {
                                                            root.activePassInput = null;
                                                        }
                                                    }
                                                    onActiveFocusChanged: {
                                                        if (activeFocus !== wasFocused) {
                                                            wasFocused = activeFocus;
                                                            root.passInputFocusedCount = Math.max(0, root.passInputFocusedCount + (activeFocus ? 1 : -1));
                                                        }
                                                    }
                                                    Component.onDestruction: {
                                                        if (root.activePassInput === passInput) {
                                                            root.activePassInput = null;
                                                        }
                                                        if (wasFocused) {
                                                            wasFocused = false;
                                                            root.passInputFocusedCount = Math.max(0, root.passInputFocusedCount - 1);
                                                        }
                                                    }

                                                    Keys.onEscapePressed: event => {
                                                        event.accepted = true;
                                                        root.selectedSsid = "";
                                                        root.inputPassword = "";
                                                        root.forceActiveFocus();
                                                    }

                                                    onTextChanged: {
                                                        root.inputPassword = text;
                                                    }

                                                    Text {
                                                        anchors.fill: parent
                                                        verticalAlignment: Text.AlignVCenter
                                                        text: I18n.t("enterPassword")
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 11
                                                        color: Theme.muted
                                                        visible: !passInput.text && !passInput.activeFocus
                                                    }

                                                    onAccepted: {
                                                        if (passInput.text.length > 0) {
                                                            root.connectToNetwork(modelData.ssid, passInput.text);
                                                        }
                                                    }
                                                }

                                                // Botão Olho (Alternar visibilidade da senha)
                                                Rectangle {
                                                    width: 22
                                                    height: 22
                                                    radius: 4
                                                    color: "transparent"
                                                    border.width: 0
                                                    Layout.alignment: Qt.AlignVCenter

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: netItem.showPass ? "󰈈" : "󰈉"
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 13
                                                        color: eyeMouse.containsMouse ? Theme.fg : Theme.muted
                                                    }

                                                    MouseArea {
                                                        id: eyeMouse
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: {
                                                            netItem.showPass = !netItem.showPass;
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // Botões Cancelar e Conectar
                                        Row {
                                            anchors.right: parent.right
                                            spacing: 8

                                            Rectangle {
                                                width: cancelText.implicitWidth + 16
                                                height: 24
                                                radius: 6
                                                color: cancelMouse.containsMouse ? Theme.surface : "transparent"
                                                border.width: 0
                                                border.color: "transparent"

                                                Behavior on color { ColorAnimation { duration: 120 } }

                                                Text {
                                                    id: cancelText
                                                    anchors.centerIn: parent
                                                    text: I18n.t("cancel")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 11
                                                    color: Theme.fg
                                                }

                                                MouseArea {
                                                    id: cancelMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        root.selectedSsid = "";
                                                        root.inputPassword = "";
                                                    }
                                                }
                                            }

                                            Rectangle {
                                                width: connectText.implicitWidth + 18
                                                height: 24
                                                radius: 6
                                                color: connectMouse.containsMouse ? Qt.darker(Theme.accent, 1.1) : Theme.accent
                                                border.width: 0
                                                border.color: "transparent"

                                                Behavior on color { ColorAnimation { duration: 120 } }

                                                Text {
                                                    id: connectText
                                                    anchors.centerIn: parent
                                                    text: I18n.t("connect")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.bold: true
                                                    font.pixelSize: 11
                                                    color: Theme.bg
                                                }

                                                MouseArea {
                                                    id: connectMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        root.connectToNetwork(modelData.ssid, passInput.text);
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Indicador discreto quando lista vazia (Minimalista: Ícone opaco sem textos)
                        Item {
                            width: parent.width
                            height: 52
                            visible: networksRepeater.count === 0

                            Item {
                                anchors.centerIn: parent
                                width: 44
                                height: 44

                                Text {
                                    anchors.centerIn: parent
                                    text: root.isScanning ? "󰑐" : "󰤮"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 26
                                    color: root.isScanning ? Theme.accent : Theme.muted

                                    SequentialAnimation on opacity {
                                        running: root.isScanning
                                        loops: Animation.Infinite
                                        NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                        NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                    }
                                }

                                Rectangle {
                                    width: 8
                                    height: 8
                                    radius: 4
                                    visible: !root.isScanning
                                    color: Theme.surfaceHover
                                    anchors.bottom: parent.bottom
                                    anchors.right: parent.right
                                    border.width: 1.5
                                    border.color: Theme.surface
                                    opacity: 0.7
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 4. ESTADO DESATIVADO (Minimalista: Ícone opaco sem textos)
        // ----------------------------------------------------------
        Rectangle {
            width: parent.width
            height: 72
            radius: 12
            color: Theme.surface
            border.width: 0
            border.color: "transparent"
            visible: !root.wifiEnabled

            Item {
                anchors.centerIn: parent
                width: 44
                height: 44

                Text {
                    anchors.centerIn: parent
                    text: "󰤮" // nf-md-wifi_off
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 28
                    color: Theme.muted
                    opacity: 0.35
                }

                // Sinalização sutil de desconectado / desligado
                Rectangle {
                    width: 8
                    height: 8
                    radius: 4
                    color: Theme.surfaceHover
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    border.width: 1.5
                    border.color: Theme.surface
                    opacity: 0.7
                }
            }

            TapHandler {
                onTapped: {
                    root.wifiEnabled = true;
                    actionProc.command = ["qs-wifi", "toggle"];
                    actionProc.running = true;
                }
            }
        }
    }
}
