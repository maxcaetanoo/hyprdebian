import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import ".."

Item {
    id: root

    // Modos de visualização: "password" (padrão) e "power" (ao clicar no ícone de usuário/senha)
    property string viewMode: "password"
    property int passwordLength: hiddenInput.text.length
    property bool isAuthenticating: false
    property bool isError: false
    property string passToVerify: ""
    property int focusAttempts: 0

    // Estado paralelo e independente do leitor de impressão digital (nunca bloqueia a senha)
    property bool hasFingerprintSensor: false
    property bool isFingerprintListening: false
    property bool isFingerprintError: false
    property bool isFingerprintExhausted: false
    property int fingerprintBusyRetries: 0

    // Máquina de estados biométrica estilo Dynamic Island (idle -> expanding -> filling -> collapsing | error)
    property string biometricStage: "idle"
    property string biometricOutcome: "none"
    property real biometricRingProgress: 0.0

    readonly property bool isBiometricActive: biometricStage !== "idle"
    readonly property bool isBiometricExpanded: biometricStage === "expanding" || biometricStage === "filling" || biometricStage === "error"
    readonly property color biometricGreen: "#30d158"
    readonly property color biometricRingColor: (biometricOutcome === "error")
        ? Theme.dangerRed
        : ((biometricOutcome === "retry") ? Theme.lock : biometricGreen)

    // Índice da opção de energia selecionada (0: Desligar, 1: Reiniciar, 2: Sair da Sessão)
    property int powerIndex: 0
    property bool powerIntroActive: false

    // ==============================================================
    // CÁLCULO DINÂMICO DE DIMENSÕES (Regra 2 do GEMINI.md)
    // ==============================================================
    readonly property real passwordWidth: Math.max(44, contentRow.implicitWidth + 28)
    readonly property real powerWidth: 152
    readonly property real biometricSquareSize: 116

    signal unlockRequested()
    signal shakeRequested()
    signal activityDetected()

    implicitWidth: isBiometricExpanded
        ? biometricSquareSize
        : ((viewMode === "power" && !isBiometricActive) ? powerWidth : passwordWidth)
    implicitHeight: isBiometricExpanded ? biometricSquareSize : 38

    focus: root.viewMode === "power"
    Keys.priority: Keys.BeforeItem

    Behavior on biometricRingProgress {
        enabled: root.isBiometricExpanded
        NumberAnimation { duration: 360; easing.type: Easing.InOutCubic }
    }

    function stopBiometricTimers(): void {
        biometricExpandTimer.stop();
        biometricHoldTimer.stop();
        biometricCollapseTimer.stop();
        biometricErrorResetTimer.stop();
    }

    function resetBiometricVisual(): void {
        root.stopBiometricTimers();
        root.biometricStage = "idle";
        root.biometricOutcome = "none";
        root.biometricRingProgress = 0.0;
        root.isFingerprintError = false;
    }

    function triggerBiometricSuccess(): void {
        if (root.biometricOutcome === "success") return;
        root.stopFingerprintAuth();
        root.stopBiometricTimers();
        if (authProc.running) {
            authProc.running = false;
        }
        hiddenInput.text = "";
        root.passToVerify = "";
        root.isAuthenticating = false;
        root.isError = false;
        root.viewMode = "password";
        root.biometricOutcome = "success";
        root.biometricRingProgress = 0.0;
        root.biometricStage = "expanding";
        biometricExpandTimer.restart();
    }

    function triggerBiometricFeedback(isErrorState: bool): void {
        if (root.biometricOutcome === "success") return;
        root.stopBiometricTimers();
        root.viewMode = "password";
        root.isFingerprintError = isErrorState;
        root.biometricOutcome = isErrorState ? "error" : "retry";
        root.biometricRingProgress = 0.0;
        root.biometricStage = "error";
        root.biometricRingProgress = 1.0;
        if (isErrorState) {
            root.shakeRequested();
        }
        biometricErrorResetTimer.restart();
    }

    function startFingerprintAuth(): void {
        if (root.viewMode !== "password" || !root.visible) return;
        if (fprintProc.running) return;
        fprintRetryTimer.stop();
        root.isFingerprintError = false;
        root.isFingerprintExhausted = false;
        fprintProc.running = true;
    }

    function stopFingerprintAuth(): void {
        fprintRetryTimer.stop();
        fprintErrorResetTimer.stop();
        notificationPostUnlockFprintTimer.stop();
        root.isFingerprintListening = false;
        root.isFingerprintError = false;
        if (fprintProc.running) {
            fprintProc.running = false;
        }
    }

    function completeUnlock(): void {
        if (NotificationHistory.isUnlockingNotificationsOnly) {
            NotificationHistory.isUnlockingNotificationsOnly = false;
            NotificationHistory.isLockNotificationsUnlocked = true;
            root.stopFingerprintAuth();
            root.stopBiometricTimers();
            if (authProc.running) {
                authProc.running = false;
            }
            hiddenInput.text = "";
            root.isAuthenticating = false;
            root.isError = false;
            root.isFingerprintError = false;
            root.powerIntroActive = false;
            root.biometricStage = "idle";
            root.biometricOutcome = "none";
            root.biometricRingProgress = 0.0;
            root.passToVerify = "";
            hiddenInput.forceActiveFocus();
            // Aguarda 2.5s antes de rearmar a digital para evitar duplo match imediato com o dedo ainda encostado
            notificationPostUnlockFprintTimer.restart();
            return;
        }

        root.stopFingerprintAuth();
        root.stopBiometricTimers();
        if (authProc.running) {
            authProc.running = false;
        }
        hiddenInput.text = "";
        root.isAuthenticating = false;
        root.isError = false;
        root.isFingerprintError = false;
        root.powerIntroActive = false;
        root.biometricStage = "idle";
        root.biometricOutcome = "none";
        root.biometricRingProgress = 0.0;
        root.passToVerify = "";
        root.unlockRequested();
    }

    function resetAndFocus(): void {
        root.activityDetected();
        root.resetBiometricVisual();
        root.viewMode = "password";
        root.powerIntroActive = false;
        btnShutdown.itemReady = false;
        btnReboot.itemReady = false;
        btnLogout.itemReady = false;
        hiddenInput.text = "";
        root.passToVerify = "";
        root.isAuthenticating = false;
        root.isError = false;
        root.focusAttempts = 0;
        root.fingerprintBusyRetries = 0;
        hiddenInput.forceActiveFocus();
        if (!hiddenInput.activeFocus) {
            focusWatcherTimer.restart();
        }
        root.startFingerprintAuth();
    }

    function openPowerView(): void {
        root.activityDetected();
        root.stopFingerprintAuth();
        root.powerIntroActive = false;
        btnShutdown.itemReady = false;
        btnReboot.itemReady = false;
        btnLogout.itemReady = false;
        root.viewMode = "power";
        root.powerIndex = 0;
        root.forceActiveFocus();
        powerIntroTimer.restart();
    }

    Timer {
        id: powerIntroTimer
        interval: 10
        repeat: false
        onTriggered: {
            if (root.viewMode === "power") {
                root.powerIntroActive = true;
            }
        }
    }

    function submitPassword(): void {
        root.activityDetected();
        if (root.isAuthenticating) return;
        if (hiddenInput.text.length === 0) return;

        root.passToVerify = hiddenInput.text;
        root.isAuthenticating = true;
        root.isError = false;

        authProc.running = true;
    }

    function handleAuthFailure(): void {
        root.isAuthenticating = false;
        root.isError = true;
        root.passToVerify = "";
        root.shakeRequested();
        errorResetTimer.restart();
    }

    function executePowerOption(index: int): void {
        root.activityDetected();
        root.stopFingerprintAuth();
        let action = "";
        switch (index) {
            case 0: action = "shutdown"; break;
            case 1: action = "reboot"; break;
            case 2: action = "logout"; break;
        }
        if (action.length > 0) {
            sessionProc.command = [Theme.binDir + "/qs-session", action];
            sessionProc.startDetached();
        }
    }

    Component.onCompleted: {
        root.resetAndFocus();
    }

    Component.onDestruction: {
        root.stopFingerprintAuth();
    }

    Connections {
        target: NotificationHistory
        function onIsUnlockingNotificationsOnlyChanged() {
            if (NotificationHistory.isUnlockingNotificationsOnly && root.visible) {
                root.viewMode = "password";
                root.activityDetected();
                hiddenInput.forceActiveFocus();
                if (!hiddenInput.activeFocus) {
                    focusWatcherTimer.restart();
                }
                root.startFingerprintAuth();
            }
        }
    }

    onVisibleChanged: {
        if (root.visible && root.viewMode === "password") {
            root.startFingerprintAuth();
        } else if (!root.visible) {
            root.stopFingerprintAuth();
        }
    }

    Keys.onPressed: event => {
        root.activityDetected();
        if (root.viewMode === "power") {
            if (event.key === Qt.Key_Escape) {
                root.viewMode = "password";
                root.resetAndFocus();
                event.accepted = true;
            } else if (event.key === Qt.Key_Left) {
                root.powerIndex = (root.powerIndex + 2) % 3;
                event.accepted = true;
            } else if (event.key === Qt.Key_Right) {
                root.powerIndex = (root.powerIndex + 1) % 3;
                event.accepted = true;
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                root.executePowerOption(root.powerIndex);
                event.accepted = true;
            }
        }
    }

    // Timer de retenção e garantia de foco exclusivo no input de senha
    Timer {
        id: focusWatcherTimer
        interval: 35
        repeat: true
        running: false
        onTriggered: {
            root.focusAttempts++;
            if (root.viewMode === "password") {
                hiddenInput.forceActiveFocus();
                if (hiddenInput.activeFocus || root.focusAttempts >= 10) {
                    stop();
                }
            } else {
                root.forceActiveFocus();
                if (root.activeFocus || root.focusAttempts >= 10) {
                    stop();
                }
            }
        }
    }

    // Timer para restaurar o estado após erro de senha
    Timer {
        id: errorResetTimer
        interval: 500
        repeat: false
        onTriggered: {
            hiddenInput.text = "";
            root.isError = false;
            hiddenInput.forceActiveFocus();
        }
    }

    // Timers da coreografia biométrica estilo Dynamic Island (expandir -> preencher anel verde -> retornar -> desbloquear)
    Timer {
        id: biometricExpandTimer
        interval: 230
        repeat: false
        onTriggered: {
            if (root.biometricOutcome !== "success") return;
            root.biometricStage = "filling";
            root.biometricRingProgress = 1.0;
            biometricHoldTimer.restart();
        }
    }

    Timer {
        id: biometricHoldTimer
        interval: 520
        repeat: false
        onTriggered: {
            if (root.biometricOutcome !== "success") return;
            root.biometricStage = "collapsing";
            biometricCollapseTimer.restart();
        }
    }

    Timer {
        id: biometricCollapseTimer
        interval: 240
        repeat: false
        onTriggered: {
            root.completeUnlock();
        }
    }

    Timer {
        id: biometricErrorResetTimer
        interval: 680
        repeat: false
        onTriggered: {
            if (root.biometricOutcome === "success") return;
            root.resetBiometricVisual();
            hiddenInput.forceActiveFocus();
        }
    }

    // Timer para restaurar a cor do estado biométrico legado
    Timer {
        id: fprintErrorResetTimer
        interval: 550
        repeat: false
        onTriggered: {
            root.isFingerprintError = false;
        }
    }

    // Reintento único caso o dispositivo biométrico ainda esteja liberando sessão anterior
    Timer {
        id: fprintRetryTimer
        interval: 900
        repeat: false
        onTriggered: {
            if (root.viewMode === "password" && root.visible && !fprintProc.running) {
                fprintProc.running = true;
            }
        }
    }

    // Cooldown após desbloquear notificações na tela de bloqueio para evitar segundo desbloqueio acidental
    Timer {
        id: notificationPostUnlockFprintTimer
        interval: 2500
        repeat: false
        onTriggered: {
            if (root.viewMode === "password" && root.visible) {
                root.startFingerprintAuth();
            }
        }
    }

    // Canal 1: Backend nativo em C (~/.local/bin/qs-auth) para autenticação imediata por senha via PAM
    Process {
        id: authProc
        command: [Theme.binDir + "/qs-auth"]
        stdinEnabled: true

        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.authenticated === true) {
                        root.completeUnlock();
                    } else {
                        root.handleAuthFailure();
                    }
                } catch (e) {
                    root.handleAuthFailure();
                }
            }
        }

        onStarted: {
            if (root.passToVerify.length > 0) {
                authProc.write(root.passToVerify + "\n");
            }
        }

        onExited: exitCode => {
            if (exitCode !== 0 && root.isAuthenticating) {
                root.handleAuthFailure();
            }
        }
    }

    // Canal 2: Backend nativo em C (~/.local/bin/qs-auth fingerprint) via D-Bus em paralelo (zero bloqueio da senha)
    Process {
        id: fprintProc
        command: [Theme.binDir + "/qs-auth", "fingerprint"]

        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.authenticated === true) {
                        root.activityDetected();
                        root.triggerBiometricSuccess();
                        return;
                    }
                    let st = parsed.status || "";
                    if (st === "listening") {
                        root.hasFingerprintSensor = true;
                        root.isFingerprintListening = true;
                        root.isFingerprintExhausted = false;
                        root.fingerprintBusyRetries = 0;
                    } else if (st === "retry") {
                        root.activityDetected();
                        root.hasFingerprintSensor = true;
                        root.triggerBiometricFeedback(false);
                    } else if (st === "no-match") {
                        root.activityDetected();
                        root.hasFingerprintSensor = true;
                        root.triggerBiometricFeedback(true);
                    } else if (st === "exhausted") {
                        root.activityDetected();
                        root.hasFingerprintSensor = true;
                        root.isFingerprintListening = false;
                        root.isFingerprintExhausted = true;
                        root.triggerBiometricFeedback(true);
                    } else if (st === "busy") {
                        root.hasFingerprintSensor = true;
                        root.isFingerprintListening = false;
                        if (root.fingerprintBusyRetries < 3) {
                            root.fingerprintBusyRetries++;
                            fprintRetryTimer.restart();
                        }
                    } else if (st === "unavailable") {
                        root.hasFingerprintSensor = false;
                        root.isFingerprintListening = false;
                    }
                } catch (e) {}
            }
        }

        onExited: {
            root.isFingerprintListening = false;
        }
    }

    // Processo para executar ações de energia (~/.local/bin/qs-session)
    Process {
        id: sessionProc
    }

    // Input invisível capturando teclado nativo com suporte a acentos, dead keys e backspace
    TextInput {
        id: hiddenInput
        width: 0
        height: 0
        opacity: 0
        focus: root.viewMode === "password"
        readOnly: root.isAuthenticating || root.viewMode !== "password"
        echoMode: TextInput.NoEcho

        onTextChanged: {
            root.activityDetected();
            if (root.biometricStage === "error") {
                root.resetBiometricVisual();
            }
        }

        onAccepted: root.submitPassword()

        Keys.onEscapePressed: {
            root.activityDetected();
            hiddenInput.text = "";
            if (NotificationHistory.isUnlockingNotificationsOnly) {
                NotificationHistory.isUnlockingNotificationsOnly = false;
                NotificationHistory.pendingLockExpandNotifId = "";
                WidgetManager.pendingLockExpandMedia = false;
            }
        }
    }

    // ==============================================================
    // 1. MODO SENHA COMPACTO (Somente usuário + bolinhas; sem ícone fixo de digital)
    // ==============================================================
    Item {
        id: passwordContainer
        anchors.centerIn: parent
        width: contentRow.implicitWidth
        height: parent.height
        visible: opacity > 0.01
        opacity: (root.viewMode === "password" && root.biometricStage === "idle") ? 1.0 : 0.0
        scale: (root.viewMode === "password" && root.biometricStage === "idle") ? 1.0 : 0.72

        Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

        Row {
            id: contentRow
            anchors.centerIn: parent
            spacing: 10

            // Grupo de Senha (ícone de usuário + bolinhas dinâmicas; clicar abre opções de energia)
            Item {
                id: userPasswordGroup
                implicitWidth: userDotsRow.implicitWidth
                implicitHeight: 26
                width: userDotsRow.implicitWidth
                height: 26
                anchors.verticalCenter: parent.verticalCenter

                Row {
                    id: userDotsRow
                    anchors.centerIn: parent
                    spacing: 10

                    // Ícone de usuário padronizado nf-fa-user (\uf007)
                    Text {
                        id: userIcon
                        text: "\uf007"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 15
                        renderType: Text.CurveRendering
                        color: root.isError
                            ? Theme.powerOff
                            : (root.isAuthenticating ? Theme.accent : Theme.fg)
                        anchors.verticalCenter: parent.verticalCenter

                        Behavior on color {
                            ColorAnimation { duration: 150 }
                        }

                        // Pulsação suave do ícone durante a verificação de credenciais
                        SequentialAnimation on opacity {
                            running: root.isAuthenticating
                            loops: Animation.Infinite
                            NumberAnimation { to: 0.35; duration: 300; easing.type: Easing.InOutQuad }
                            NumberAnimation { to: 1.0; duration: 300; easing.type: Easing.InOutQuad }
                        }
                    }

                    // Ícone discreto quando aguardando digital para liberar visualização das notificações
                    Text {
                        visible: NotificationHistory.isUnlockingNotificationsOnly && root.passwordLength === 0
                        text: "󰈷"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        renderType: Text.CurveRendering
                        color: Theme.accent
                        anchors.verticalCenter: parent.verticalCenter

                        SequentialAnimation on opacity {
                            running: NotificationHistory.isUnlockingNotificationsOnly && root.passwordLength === 0
                            loops: Animation.Infinite
                            NumberAnimation { to: 0.35; duration: 700; easing.type: Easing.InOutSine }
                            NumberAnimation { to: 1.0; duration: 700; easing.type: Easing.InOutSine }
                        }
                    }

                    // Fila de bolinhas representativas da senha (aumenta dinamicamente a cada tecla digitada)
                    Row {
                        id: dotsContainer
                        spacing: 6
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root.passwordLength > 0

                        Repeater {
                            model: root.passwordLength

                            Rectangle {
                                width: 7
                                height: 7
                                radius: 3.5
                                color: root.isError ? Theme.powerOff : Theme.accent
                                anchors.verticalCenter: parent.verticalCenter
                                scale: 1.0

                                Behavior on color {
                                    ColorAnimation { duration: 150 }
                                }

                                Component.onCompleted: {
                                    popAnim.restart();
                                }

                                NumberAnimation on scale {
                                    id: popAnim
                                    from: 0.2
                                    to: 1.0
                                    duration: 160
                                    easing.type: Easing.OutBack
                                    easing.overshoot: 1.25
                                }
                            }
                        }
                    }
                }

                // Ao clicar na área do usuário/senha: abre opções de desligar, reiniciar e sair da sessão
                MouseArea {
                    anchors.fill: parent
                    anchors.margins: -4
                    enabled: root.viewMode === "password" && root.biometricStage === "idle"
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.openPowerView();
                    }
                }
            }
        }
    }

    // ==============================================================
    // 1B. ANIMAÇÃO BIOMÉTRICA ESTILO DYNAMIC ISLAND (Quadrado + Anel de Carregamento Verde ao Redor)
    // ==============================================================
    Item {
        id: biometricContainer
        anchors.centerIn: parent
        width: 72
        height: 72
        visible: opacity > 0.01
        opacity: root.isBiometricExpanded ? 1.0 : 0.0
        scale: root.isBiometricExpanded
            ? (root.biometricStage === "filling" ? 1.03 : 1.0)
            : 0.62

        Behavior on opacity { NumberAnimation { duration: root.isBiometricExpanded ? 200 : 150; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 240; easing.type: Easing.OutBack; easing.overshoot: 1.15 } }

        // Trilha circular base ao redor do ícone de digital (Shape.CurveRenderer: zero serrilhado)
        Shape {
            anchors.centerIn: parent
            width: 68
            height: 68
            preferredRendererType: Shape.CurveRenderer
            antialiasing: true

            ShapePath {
                strokeColor: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16)
                strokeWidth: 4.2
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap

                PathAngleArc {
                    centerX: 34
                    centerY: 34
                    radiusX: 29
                    radiusY: 29
                    startAngle: -90
                    sweepAngle: 360
                }
            }
        }

        // Anel de carregamento circular preenchido ao redor da digital (0 -> 360 graus)
        Shape {
            id: biometricRingShape
            anchors.centerIn: parent
            width: 68
            height: 68
            visible: root.biometricRingProgress > 0.005
            preferredRendererType: Shape.CurveRenderer
            antialiasing: true

            ShapePath {
                strokeColor: root.biometricRingColor
                strokeWidth: 4.2
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap

                PathAngleArc {
                    centerX: 34
                    centerY: 34
                    radiusX: 29
                    radiusY: 29
                    startAngle: -90
                    sweepAngle: 360 * Math.max(0.0, Math.min(1.0, root.biometricRingProgress))
                }
            }
        }

        // Glifo central de impressão digital (substitui o ícone de usuário durante a leitura)
        Text {
            id: biometricGlyph
            anchors.centerIn: parent
            text: "󰈷"
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 30
            renderType: Text.CurveRendering
            color: (root.biometricOutcome === "error")
                ? Theme.dangerRed
                : ((root.biometricOutcome === "retry")
                    ? Theme.lock
                    : ((root.biometricOutcome === "success" && root.biometricRingProgress > 0.85) ? root.biometricGreen : Theme.fg))
            scale: (root.biometricOutcome === "success" && root.biometricRingProgress > 0.85) ? 1.08 : 1.0

            Behavior on color { ColorAnimation { duration: 160 } }
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.3 } }
        }
    }

    // ==============================================================
    // 2. MODO ENERGIA: Desligar, Reiniciar e Sair da Sessão
    // ==============================================================
    Item {
        id: powerContainer
        anchors.centerIn: parent
        width: powerButtonsRow.implicitWidth
        height: parent.height
        visible: opacity > 0.01
        opacity: (root.viewMode === "power" && !root.isBiometricActive) ? 1.0 : 0.0
        scale: (root.viewMode === "power" && !root.isBiometricActive) ? 1.0 : 0.88

        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 260; easing.type: Easing.OutBack; easing.overshoot: 1.15 } }

        Row {
            id: powerButtonsRow
            anchors.centerIn: parent
            spacing: 12

            // 1. DESLIGAR (Vermelho)
            Item {
                id: btnShutdown
                width: 32
                height: 32

                readonly property bool isCurrent: root.powerIndex === 0 || hoverShutdown.hovered
                readonly property color activeColor: Theme.powerOff
                property bool isPressed: false
                property bool itemReady: false

                Timer {
                    interval: 0
                    running: root.powerIntroActive
                    onTriggered: btnShutdown.itemReady = true
                }

                Text {
                    anchors.centerIn: parent
                    text: ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    font.bold: true
                    renderType: Text.CurveRendering

                    opacity: btnShutdown.itemReady ? 1.0 : 0.0
                    scale: !btnShutdown.itemReady ? 0.35 : (btnShutdown.isPressed ? 0.90 : (btnShutdown.isCurrent ? 1.25 : 1.0))
                    color: btnShutdown.isCurrent ? btnShutdown.activeColor : Theme.muted

                    Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                    Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
                    Behavior on color { ColorAnimation { duration: 180 } }
                }

                HoverHandler {
                    id: hoverShutdown
                    onHoveredChanged: if (hovered) { root.activityDetected(); root.powerIndex = 0; }
                }

                TapHandler {
                    onPressedChanged: btnShutdown.isPressed = pressed
                    onTapped: root.executePowerOption(0)
                }
            }

            // 2. REINICIAR (Verde)
            Item {
                id: btnReboot
                width: 32
                height: 32

                readonly property bool isCurrent: root.powerIndex === 1 || hoverReboot.hovered
                readonly property color activeColor: Theme.reboot
                property bool isPressed: false
                property bool itemReady: false

                Timer {
                    interval: 25
                    running: root.powerIntroActive
                    onTriggered: btnReboot.itemReady = true
                }

                Text {
                    anchors.centerIn: parent
                    text: ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    font.bold: true
                    renderType: Text.CurveRendering

                    opacity: btnReboot.itemReady ? 1.0 : 0.0
                    scale: !btnReboot.itemReady ? 0.35 : (btnReboot.isPressed ? 0.90 : (btnReboot.isCurrent ? 1.25 : 1.0))
                    color: btnReboot.isCurrent ? btnReboot.activeColor : Theme.muted

                    Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                    Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
                    Behavior on color { ColorAnimation { duration: 180 } }
                }

                HoverHandler {
                    id: hoverReboot
                    onHoveredChanged: if (hovered) { root.activityDetected(); root.powerIndex = 1; }
                }

                TapHandler {
                    onPressedChanged: btnReboot.isPressed = pressed
                    onTapped: root.executePowerOption(1)
                }
            }

            // 3. SAIR DA SESSÃO (Azul)
            Item {
                id: btnLogout
                width: 32
                height: 32

                readonly property bool isCurrent: root.powerIndex === 2 || hoverLogout.hovered
                readonly property color activeColor: Theme.logout
                property bool isPressed: false
                property bool itemReady: false

                Timer {
                    interval: 50
                    running: root.powerIntroActive
                    onTriggered: btnLogout.itemReady = true
                }

                Text {
                    anchors.centerIn: parent
                    text: ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    font.bold: true
                    renderType: Text.CurveRendering

                    opacity: btnLogout.itemReady ? 1.0 : 0.0
                    scale: !btnLogout.itemReady ? 0.35 : (btnLogout.isPressed ? 0.90 : (btnLogout.isCurrent ? 1.25 : 1.0))
                    color: btnLogout.isCurrent ? btnLogout.activeColor : Theme.muted

                    Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                    Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
                    Behavior on color { ColorAnimation { duration: 180 } }
                }

                HoverHandler {
                    id: hoverLogout
                    onHoveredChanged: if (hovered) { root.activityDetected(); root.powerIndex = 2; }
                }

                TapHandler {
                    onPressedChanged: btnLogout.isPressed = pressed
                    onTapped: root.executePowerOption(2)
                }
            }
        }
    }
}
