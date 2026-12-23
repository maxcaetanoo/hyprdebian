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

    // Dimensões intrínsecas (Regra 2 do GEMINI.md: cálculo dinâmico baseado em conteúdo)
    implicitWidth: 360
    implicitHeight: Math.max(320, contentCol.implicitHeight + 24)

    focus: true

    Keys.onEscapePressed: {
        root.stopScan();
        root.backRequested();
    }

    onVisibleChanged: {
        if (!visible) {
            root.stopScan();
        }
    }

    Component.onDestruction: {
        root.stopScan();
    }

    // Estados do Bluetooth
    property bool btPowered: true
    property bool isScanning: false
    property string controllerName: "thinkpad"
    property var connectedDevice: null
    property var pairedList: []
    property var availableList: []
    property string connectingMac: ""
    property bool autoConnectAttempted: false
    property bool manualDisconnect: false

    // Ícone de dispositivo simplificado e elegante
    function getDeviceGlyph(name, icon) {
        let n = (name || "").toLowerCase();
        let ic = (icon || "").toLowerCase();
        if (n.includes("ep10") || n.includes("baseus") || n.includes("fone") || n.includes("head") ||
            ic.includes("headset") || ic.includes("audio-card") || ic.includes("headphones")) {
            return "󰋋"; // nf-md-headphones
        }
        if (n.includes("tv") || ic.includes("tv")) {
            return "󰚥"; // nf-md-television
        }
        if (n.includes("mouse") || ic.includes("mouse")) {
            return "󰍽"; // nf-md-mouse
        }
        if (n.includes("teclado") || n.includes("keyboard") || ic.includes("keyboard")) {
            return "󰌌"; // nf-md-keyboard
        }
        if (n.includes("phone") || n.includes("celular") || n.includes("galaxy") || n.includes("iphone") || ic.includes("phone")) {
            return "󰏲"; // nf-md-cellphone
        }
        if (n.includes("pc") || n.includes("laptop") || n.includes("thinkpad") || n.includes("debianmaster") || ic.includes("computer")) {
            return "󰌢"; // nf-md-laptop
        }
        return "󰂯"; // nf-md-bluetooth
    }

    // Ícone de nível de bateria (idêntico ao HomeScreen.qml - FontAwesome via JetBrainsMono Nerd Font)
    function getBatteryGlyph(pct) {
        if (pct < 0) return "";
        if (pct < 15) return "\uf244"; // nf-fa-battery_empty ()
        if (pct < 40) return "\uf243"; // nf-fa-battery_quarter ()
        if (pct < 65) return "\uf242"; // nf-fa-battery_half ()
        if (pct < 90) return "\uf241"; // nf-fa-battery_three_quarters ()
        return "\uf240";               // nf-fa-battery_full ()
    }

    // Filtro estrito: Garante que apenas nomes normais/humanos apareçam (Rejeita MACs anônimos de beacons)
    function isValidDeviceName(name) {
        if (!name || typeof name !== "string") return false;
        let s = name.trim();
        if (s.length < 2) return false;
        // Rejeita formato de MAC (XX-XX-XX-XX-XX-XX ou XX:XX:XX:XX:XX:XX)
        if (/^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$/.test(s)) return false;
        // Rejeita se tiver apenas caracteres hex e separadores
        let clean = s.replace(/[:_\-\s]/g, "");
        if (clean.length >= 10 && /^[0-9A-Fa-f]+$/.test(clean) && !/[g-zG-Z]/.test(s)) return false;
        // Rejeita se tiver separadores de MAC (- ou : ou _) sem nenhuma letra além de hex
        if (/[:\-_]/.test(s) && !/[g-zG-Z]/.test(s)) return false;
        return true;
    }

    // Ações de Conexão e Controle
    function connectDevice(mac) {
        root.connectingMac = mac;
        root.stopScan();
        actionProc.command = [Theme.binDir + "/qs-bluetooth", "connect", mac];
        actionProc.running = true;
        connectTimeoutTimer.restart();
    }

    function disconnectDevice(mac) {
        root.manualDisconnect = true;
        root.connectingMac = "";
        if (mac && mac.length > 0) {
            actionProc.command = [Theme.binDir + "/qs-bluetooth", "disconnect", mac];
        } else {
            actionProc.command = [Theme.binDir + "/qs-bluetooth", "disconnect"];
        }
        actionProc.running = true;
        autoConnectCooldownTimer.restart();
    }

    function pairDevice(mac) {
        root.connectingMac = mac;
        root.stopScan();
        actionProc.command = [Theme.binDir + "/qs-bluetooth", "pair", mac];
        actionProc.running = true;
        connectTimeoutTimer.restart();
    }

    function removeDevice(mac) {
        actionProc.command = [Theme.binDir + "/qs-bluetooth", "remove", mac];
        actionProc.running = true;

        // Atualização otimista imediata na UI
        let paired = [];
        for (let j = 0; j < root.pairedList.length; j++) {
            if (root.pairedList[j].mac !== mac) paired.push(root.pairedList[j]);
        }
        root.pairedList = paired;

        if (root.connectedDevice && root.connectedDevice.mac === mac) {
            root.connectedDevice = null;
        }
        pollTimer.restart();
    }

    function setPower(on) {
        root.btPowered = on;
        root.autoConnectAttempted = false;
        root.manualDisconnect = false;
        if (!on) {
            root.stopScan();
            root.connectedDevice = null;
            root.connectingMac = "";
            actionProc.command = [Theme.binDir + "/qs-bluetooth", "off"];
        } else {
            actionProc.command = [Theme.binDir + "/qs-bluetooth", "on"];
            root.startScan();
        }
        actionProc.running = true;
        pollTimer.restart();
        osdProc.command = ["quickshell", "ipc", "call", "osd", "bluetooth", on ? "1" : "0", root.connectedDevice ? root.connectedDevice.name : ""];
        osdProc.running = true;
    }

    function togglePower() {
        root.setPower(!root.btPowered);
    }

    function startScan() {
        if (!root.btPowered) return;
        root.isScanning = true;
        scanProc.running = false;
        scanProc.running = true;
    }

    function stopScan() {
        root.isScanning = false;
        scanProc.running = false;
    }

    function handleScanLine(line) {
        if (!line || !line.includes("Device ")) return;

        let parts = line.split("Device ");
        if (parts.length < 2) return;
        let rest = parts[1].trim();
        let tokens = rest.split(/\s+/);
        if (tokens.length < 1) return;
        let mac = tokens[0].trim();
        if (mac.length !== 17 || !mac.includes(":")) return;

        // Auto-conexão se for um dispositivo pareado por perto!
        if (root.btPowered && !root.manualDisconnect && !root.connectedDevice && root.connectingMac === "") {
            for (let p = 0; p < root.pairedList.length; p++) {
                if (root.pairedList[p].mac && root.pairedList[p].mac.toLowerCase() === mac.toLowerCase()) {
                    root.connectDevice(mac);
                    return;
                }
            }
        }

        let name = tokens.slice(1).join(" ").trim();
        if (name.startsWith("Name: ")) {
            name = name.substring(6).trim();
        }

        // Rejeita dispositivos anônimos ou com endereço MAC no lugar de nome
        if (!root.isValidDeviceName(name)) return;

        // Não adiciona nos disponíveis se já estiver pareado ou conectado
        if (root.connectedDevice && root.connectedDevice.mac && root.connectedDevice.mac.toLowerCase() === mac.toLowerCase()) return;
        for (let i = 0; i < root.pairedList.length; i++) {
            if (root.pairedList[i].mac && root.pairedList[i].mac.toLowerCase() === mac.toLowerCase()) return;
        }

        // Atualiza ou insere na lista de disponíveis
        let currentAvail = root.availableList.slice();
        let found = false;
        for (let j = 0; j < currentAvail.length; j++) {
            if (currentAvail[j].mac.toLowerCase() === mac.toLowerCase()) {
                if (name.length > 0) {
                    currentAvail[j].name = name;
                }
                found = true;
                break;
            }
        }
        if (!found) {
            currentAvail.push({
                mac: mac,
                name: name,
                icon: "bluetooth",
                battery: -1,
                connected: false,
                paired: false,
                trusted: false
            });
        }
        root.availableList = currentAvail;
    }

    Timer {
        id: connectTimeoutTimer
        interval: 15000
        repeat: false
        onTriggered: {
            root.connectingMac = "";
        }
    }

    Timer {
        id: autoConnectCooldownTimer
        interval: 10000
        repeat: false
        onTriggered: {
            root.manualDisconnect = false;
        }
    }

    // Processo de varredura Bluetooth sob demanda (10s de busca controlada)
    Process {
        id: scanProc
        command: ["bluetoothctl", "--timeout", "10", "scan", "on"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    root.handleScanLine(trimmed);
                }
            }
        }
        onExited: {
            root.isScanning = false;
            if (!btProc.running) {
                btProc.running = true;
            }
        }
    }

    // Backend nativo em C (~/.local/bin/qs-bluetooth)
    Process {
        id: btProc
        command: [Theme.binDir + "/qs-bluetooth", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.powered !== undefined) {
                            root.btPowered = parsed.powered;
                        }
                        if (parsed.controller !== undefined) {
                            root.controllerName = parsed.controller;
                        }
                        root.connectedDevice = parsed.connected_device || null;
                        root.pairedList = parsed.paired_devices || [];

                        // Limpa dispositivos pareados da lista de disponíveis
                        let filteredAvail = [];
                        for (let k = 0; k < root.availableList.length; k++) {
                            let a = root.availableList[k];
                            let isP = false;
                            for (let p = 0; p < root.pairedList.length; p++) {
                                if (root.pairedList[p].mac === a.mac) {
                                    isP = true;
                                    break;
                                }
                            }
                            if (!isP && (!root.connectedDevice || root.connectedDevice.mac !== a.mac)) {
                                filteredAvail.push(a);
                            }
                        }
                        root.availableList = filteredAvail;

                        // Carrega apenas dispositivos disponíveis válidos
                        if (parsed.available_devices && Array.isArray(parsed.available_devices)) {
                            for (let i = 0; i < parsed.available_devices.length; i++) {
                                let d = parsed.available_devices[i];
                                if (root.isValidDeviceName(d.name)) {
                                    root.handleScanLine("Device " + d.mac + " " + d.name);
                                }
                            }
                        }

                        if (root.connectingMac.length > 0) {
                            let nowPaired = false;
                            if (root.connectedDevice && root.connectedDevice.mac === root.connectingMac) {
                                nowPaired = true;
                            }
                            for (let m = 0; m < root.pairedList.length; m++) {
                                if (root.pairedList[m].mac === root.connectingMac) {
                                    nowPaired = true;
                                    break;
                                }
                            }
                            if (nowPaired) {
                                root.connectingMac = "";
                                connectTimeoutTimer.stop();
                            }
                        }

                        // Auto-conectar ao dispositivo pareado por perto se o Bluetooth estiver ligado e sem dispositivo conectado
                        if (root.btPowered && !root.manualDisconnect && !root.connectedDevice && root.connectingMac === "" && root.pairedList.length > 0 && !root.autoConnectAttempted) {
                            root.autoConnectAttempted = true;
                            root.connectDevice(root.pairedList[0].mac);
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Processo de execução de ações
    Process {
        id: actionProc
        onExited: {
            pollTimer.restart();
        }
    }

    Process {
        id: osdProc
    }

    // Timer de atualização rápida após comandos
    Timer {
        id: pollTimer
        interval: 600
        repeat: false
        onTriggered: {
            if (!btProc.running) {
                btProc.running = true;
            }
        }
    }

    // Timer periódico de telemetria
    Timer {
        id: refreshTimer
        interval: 4000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!btProc.running) {
                btProc.running = true;
            }
        }
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        btProc.running = true;
        if (root.btPowered) {
            root.startScan();
        }
    }

    // ----------------------------------------------------------
    // CONTEÚDO PRINCIPAL (MacBook Aesthetic - Alinhado com WifiScreen)
    // ----------------------------------------------------------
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
                    onClicked: {
                        root.stopScan();
                        root.backRequested();
                    }
                }
            }

            // Título
            Text {
                id: titleText
                text: I18n.t("bluetooth")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }

            // Espaçador expansível simétrico
            Item {
                width: Math.max(0, parent.width - backBtn.width - 8 - titleText.implicitWidth - 8 - (root.btPowered ? (32 + 8) : 0) - 44)
                height: 1
            }

            // Botão Atualizar / Buscar Dispositivos (Scan)
            Rectangle {
                width: 32
                height: 32
                radius: 10
                color: scanMouse.containsMouse ? Theme.surfaceHover : "transparent"
                border.width: 0
                border.color: "transparent"
                anchors.verticalCenter: parent.verticalCenter
                visible: root.btPowered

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
                        if (root.isScanning) {
                            root.stopScan();
                        } else {
                            root.startScan();
                        }
                    }
                }
            }

            // Switch Liga/Desliga Estilo macOS (Zero Bordas)
            Rectangle {
                id: switchTrack
                width: 44
                height: 24
                radius: 12
                color: root.btPowered ? Theme.accent : Theme.surfaceHover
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
                    color: root.btPowered ? Theme.bg : Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                    x: root.btPowered ? (parent.width - width - 3) : 3

                    Behavior on x {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }
                    Behavior on color { ColorAnimation { duration: 180 } }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.togglePower()
                }
            }
        }

        // ----------------------------------------------------------
        // 2. DISPOSITIVOS PAREADOS (FÁCIL CONEXÃO EM 1 CLIQUE)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6
            visible: root.btPowered && root.pairedList.length > 0

            Text {
                text: I18n.t("pairedDevices")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                height: Math.min(240, pairedCol.implicitHeight + 12)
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
                    contentHeight: pairedCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: pairedCol
                        width: parent.width
                        spacing: 4

                        Repeater {
                            model: root.pairedList

                            delegate: Rectangle {
                                id: pairedRow
                                width: parent.width
                                height: 38
                                radius: 8

                                readonly property bool isCurrent: modelData.connected === true || (root.connectedDevice && root.connectedDevice.mac === modelData.mac)
                                readonly property bool isConnecting: root.connectingMac === modelData.mac
                                readonly property int batteryLevel: {
                                    if (root.connectedDevice && root.connectedDevice.mac === modelData.mac && root.connectedDevice.battery !== undefined && root.connectedDevice.battery !== null && root.connectedDevice.battery >= 0) {
                                        return root.connectedDevice.battery;
                                    }
                                    if (modelData.battery !== undefined && modelData.battery !== null && modelData.battery >= 0) {
                                        return modelData.battery;
                                    }
                                    return -1;
                                }
                                readonly property bool hasBattery: isCurrent && batteryLevel >= 0
                                readonly property color batteryColor: {
                                    if (batteryLevel < 15) return Theme.powerOff; // Vermelho abaixo de 15%
                                    if (batteryLevel < 30) return Theme.lock;     // Amarelo abaixo de 30%
                                    return Theme.reboot;                          // Verde em todo o restante
                                }

                                color: isCurrent
                                    ? (pairedMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16))
                                    : (pairedMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                border.width: 0
                                border.color: "transparent"

                                Behavior on color { ColorAnimation { duration: 120 } }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    // Ícone do dispositivo (Destaque em Accent se conectado)
                                    Text {
                                        text: isConnecting ? "󰑐" : root.getDeviceGlyph(modelData.name, modelData.icon)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: isCurrent ? Theme.accent : (isConnecting ? Theme.accent : Theme.muted)
                                        Layout.alignment: Qt.AlignVCenter

                                        SequentialAnimation on opacity {
                                            running: isConnecting
                                            loops: Animation.Infinite
                                            NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                            NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                        }
                                    }

                                    // Nome do dispositivo (APENAS o nome, sem textos extras)
                                    Text {
                                        text: modelData.name && modelData.name.length > 0 ? modelData.name : modelData.mac
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        font.bold: isCurrent
                                        color: isCurrent ? Theme.accent : Theme.fg
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    // Indicador de bateria (Apenas para o dispositivo conectado caso tenha bateria)
                                    Row {
                                        visible: pairedRow.hasBattery
                                        spacing: 4
                                        Layout.alignment: Qt.AlignVCenter

                                        Text {
                                            text: root.getBatteryGlyph(pairedRow.batteryLevel)
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            color: pairedRow.batteryColor
                                            anchors.verticalCenter: parent.verticalCenter
                                        }

                                        Text {
                                            text: pairedRow.batteryLevel + "%"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: Theme.fg
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    // Indicador visual de conectado (Checkmark sutil)
                                    Text {
                                        visible: isCurrent
                                        text: "󰄬"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 13
                                        color: Theme.accent
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    // Botão Excluir / Desparear (Ícone de lixeira)
                                    Rectangle {
                                        id: deleteBtn
                                        width: 24
                                        height: 24
                                        radius: 6
                                        color: deleteMouse.containsMouse ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18) : "transparent"
                                        border.width: 0
                                        border.color: "transparent"
                                        Layout.alignment: Qt.AlignVCenter

                                        Behavior on color { ColorAnimation { duration: 120 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰆴" // nf-md-delete
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: deleteMouse.containsMouse ? Theme.dangerRed : Theme.muted

                                            Behavior on color { ColorAnimation { duration: 120 } }
                                        }

                                        MouseArea {
                                            id: deleteMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.removeDevice(modelData.mac)
                                        }
                                    }
                                }

                                // Clique na linha: Conecta com extrema facilidade (ou desconecta se já ativo)
                                MouseArea {
                                    id: pairedMouse
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.right: parent.right
                                    anchors.rightMargin: 36
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (pairedRow.isCurrent) {
                                            root.disconnectDevice(modelData.mac);
                                        } else {
                                            root.connectDevice(modelData.mac);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 3. DISPOSITIVOS DISPONÍVEIS (CLIQUE NO NOME PARA PAREAR)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6
            visible: root.btPowered && (root.availableList.length > 0 || root.isScanning)

            Row {
                anchors.left: parent.left
                anchors.leftMargin: 2
                spacing: 6

                Text {
                    text: I18n.t("availableDevices")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: "󰑐"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.accent
                    visible: root.isScanning
                    anchors.verticalCenter: parent.verticalCenter
                    SequentialAnimation on opacity {
                        running: root.isScanning
                        loops: Animation.Infinite
                        NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                        NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                    }
                }
            }

            Rectangle {
                width: parent.width
                height: Math.min(220, Math.max(52, availCol.implicitHeight + 12))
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
                    contentHeight: availCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: availCol
                        width: parent.width
                        spacing: 4

                        // Indicador discreto buscando quando lista está vazia
                        Item {
                            width: parent.width
                            height: 44
                            visible: root.availableList.length === 0 && root.isScanning

                            Text {
                                anchors.centerIn: parent
                                text: "󰑐"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 16
                                color: Theme.accent
                                opacity: 0.6
                                SequentialAnimation on opacity {
                                    running: root.isScanning
                                    loops: Animation.Infinite
                                    NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                    NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                }
                            }
                        }

                        Repeater {
                            model: root.availableList

                            delegate: Rectangle {
                                width: parent.width
                                height: 38
                                radius: 8

                                readonly property bool isConnecting: root.connectingMac === modelData.mac

                                color: availMouse.containsMouse ? Theme.surfaceHover : "transparent"
                                border.width: 0
                                border.color: "transparent"

                                Behavior on color { ColorAnimation { duration: 120 } }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    // Ícone do dispositivo
                                    Text {
                                        text: isConnecting ? "󰑐" : root.getDeviceGlyph(modelData.name, modelData.icon)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 14
                                        color: isConnecting ? Theme.accent : Theme.muted
                                        Layout.alignment: Qt.AlignVCenter

                                        SequentialAnimation on opacity {
                                            running: isConnecting
                                            loops: Animation.Infinite
                                            NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                            NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                        }
                                    }

                                    // Apenas o nome do dispositivo (Sem MAC ou textos extras)
                                    Text {
                                        text: modelData.name && modelData.name.length > 0 ? modelData.name : modelData.mac
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    // Indicador de pareamento (ícone link sutil ou spinner)
                                    Text {
                                        text: isConnecting ? "󰑐" : "󱘖" // nf-md-link_variant ou spinner
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: isConnecting ? Theme.accent : Theme.muted
                                        opacity: isConnecting ? 1.0 : (availMouse.containsMouse ? 0.8 : 0.3)
                                        Layout.alignment: Qt.AlignVCenter

                                        SequentialAnimation on opacity {
                                            running: isConnecting
                                            loops: Animation.Infinite
                                            NumberAnimation { from: 1.0; to: 0.2; duration: 400; easing.type: Easing.InOutQuad }
                                            NumberAnimation { from: 0.2; to: 1.0; duration: 400; easing.type: Easing.InOutQuad }
                                        }
                                    }
                                }

                                // Ao clicar na linha / nome: tenta parear diretamente
                                MouseArea {
                                    id: availMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (!isConnecting) {
                                            root.pairDevice(modelData.mac);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 4. ESTADO VAZIO (Minimalista: Ícone opaco sem textos)
        // ----------------------------------------------------------
        Rectangle {
            width: parent.width
            height: 72
            visible: root.btPowered && root.pairedList.length === 0 && root.availableList.length === 0 && !root.isScanning
            radius: 12
            color: Theme.surface
            border.width: 0
            border.color: "transparent"

            Item {
                anchors.centerIn: parent
                width: 44
                height: 44

                Text {
                    anchors.centerIn: parent
                    text: "󰂯"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 28
                    color: Theme.muted
                    opacity: 0.35
                }

                // Sinalização sutil de nada conectado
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

            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.startScan()
            }
        }

        // ----------------------------------------------------------
        // 5. ESTADO DESATIVADO (Minimalista: Ícone opaco sem textos)
        // ----------------------------------------------------------
        Rectangle {
            width: parent.width
            height: 72
            visible: !root.btPowered
            radius: 12
            color: Theme.surface
            border.width: 0
            border.color: "transparent"

            Item {
                anchors.centerIn: parent
                width: 44
                height: 44

                Text {
                    anchors.centerIn: parent
                    text: "󰂲"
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

            MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.setPower(true);
                }
            }
        }
    }
}
