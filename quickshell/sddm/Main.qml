import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.VirtualKeyboard
import Qt5Compat.GraphicalEffects as GE

Item {
    id: root
    width: 1920
    height: 1080

    // Carregamento dedicado da JetBrainsMono Nerd Font para independência total do sistema
    FontLoader {
        id: nerdFontRegular
        source: "fonts/JetBrainsMonoNerdFont-Regular.ttf"
    }

    FontLoader {
        id: nerdFontBold
        source: "fonts/JetBrainsMonoNerdFont-Bold.ttf"
    }

    // Conexão com sddm e modelos
    property int selectedSessionIndex: (typeof sessionModel !== "undefined" && sessionModel.lastIndex >= 0) ? sessionModel.lastIndex : 0
    property var sessionNames: []
    property var userList: []
    property string selectedUsername: (userList.length > 0 && root.selectedUserIndex < userList.length)
        ? userList[root.selectedUserIndex].name
        : ((typeof userModel !== "undefined" && userModel.lastUser) ? userModel.lastUser : "")
    property int selectedUserIndex: (typeof userModel !== "undefined" && userModel.lastIndex >= 0) ? userModel.lastIndex : 0

    readonly property bool hasFingerprintSensor: Boolean(Theme.hasFingerprint)
    property bool isAuthenticating: false
    property bool isError: false
    property bool isFingerprintListening: false
    property bool isAutoBootListen: false
    property bool isFingerprintError: false
    property bool isFingerprintExhausted: false
    property int fingerprintFailCount: 0
    readonly property int maxFingerprintFailures: 4
    property bool currentRoundSawMismatch: false
    property bool currentRoundTimedOut: false
    property bool currentRoundUnavailable: false
    property bool pendingPasswordSubmit: false
    property bool hasSessionLoggedIn: false
    property bool isUserMenuOpen: false
    property bool isSessionMenuOpen: false
    property bool isVirtualKeyboardOpen: false

    // Máquina de estados biométrica estilo Dynamic Island (idle -> expanding -> filling -> collapsing | error)
    property string biometricStage: "idle"
    property string biometricOutcome: "none"
    property real biometricRingProgress: 0.0

    readonly property bool isBiometricActive: biometricStage !== "idle"
    readonly property bool isBiometricExpanded: biometricStage === "expanding" || biometricStage === "filling" || biometricStage === "error"
    readonly property color biometricGreen: "#30d158"
    readonly property color biometricErrorRed: Theme.dangerRed
    readonly property color biometricWarnAmber: Theme.lock
    readonly property color biometricRingColor: (biometricOutcome === "error")
        ? biometricErrorRed
        : ((biometricOutcome === "retry") ? biometricWarnAmber : biometricGreen)

    // Modos de visualização da DynamicBar: "password" (padrão) e "power" (ao clicar na área da senha)
    property string viewMode: "password"
    property int powerIndex: 0
    property bool powerIntroActive: false

    // Cálculo dinâmico de dimensões da DynamicBar (Idêntico ao LockScreen.qml e PowerScreen.qml do Quickshell)
    readonly property int passwordLength: hiddenInput.text.length
    readonly property real passwordWidth: Math.max(44, contentRow.implicitWidth + 28)
    readonly property real powerWidth: 196
    readonly property real biometricSquareSize: 116

    readonly property real barWidth: isBiometricExpanded
        ? biometricSquareSize
        : ((viewMode === "power" && !isBiometricActive) ? powerWidth : passwordWidth)
    readonly property real barHeight: isBiometricExpanded ? biometricSquareSize : 38
    readonly property real barRadius: isBiometricExpanded ? 28 : 19

    Behavior on biometricRingProgress {
        enabled: root.isBiometricExpanded
        NumberAnimation { duration: 360; easing.type: Easing.InOutCubic }
    }

    // Rastreador das sessões disponíveis via Instantiator
    Instantiator {
        id: sessionInstantiator
        model: (typeof sessionModel !== "undefined") ? sessionModel : null
        onObjectAdded: (idx, obj) => {
            let arr = root.sessionNames.slice();
            arr[idx] = obj.name;
            root.sessionNames = arr;
        }
        delegate: QtObject {
            property string name: model.name || ""
            property string type: model.type || ""
        }
    }

    // Rastreador dos usuários disponíveis via Instantiator
    Instantiator {
        id: userInstantiator
        model: (typeof userModel !== "undefined") ? userModel : null
        onObjectAdded: (idx, obj) => {
            let arr = root.userList.slice();
            arr[idx] = { name: obj.name, realName: obj.realName };
            root.userList = arr;
        }
        delegate: QtObject {
            property string name: model.name || ""
            property string realName: (model.realName && model.realName.length > 0) ? model.realName : model.name
        }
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
        root.stopBiometricTimers();
        fprintRearmTimer.stop();
        bootFprintRearmTimer.stop();
        hiddenInput.text = "";
        root.isAuthenticating = false;
        root.isError = false;
        root.fingerprintFailCount = 0;
        root.isFingerprintExhausted = false;
        root.viewMode = "password";
        root.isUserMenuOpen = false;
        root.isSessionMenuOpen = false;
        root.biometricOutcome = "success";
        if (root.biometricStage === "expanding") {
            root.biometricStage = "filling";
            Qt.callLater(() => {
                root.biometricRingProgress = 1.0;
            });
            biometricHoldTimer.restart();
        } else {
            root.biometricRingProgress = 0.0;
            root.biometricStage = "expanding";
            biometricExpandTimer.restart();
        }
    }

    function triggerBiometricFeedback(isErrorState: bool): void {
        if (root.biometricOutcome === "success") return;
        root.stopBiometricTimers();
        root.viewMode = "password";
        root.isFingerprintError = isErrorState;
        root.biometricOutcome = isErrorState ? "error" : "retry";
        root.biometricRingProgress = 0.0;
        root.biometricStage = "error";
        Qt.callLater(() => {
            if (root.biometricStage === "error") {
                root.biometricRingProgress = 1.0;
            }
        });
        if (isErrorState) {
            shakeAnimation.restart();
        }
        biometricErrorResetTimer.restart();
    }

    function resetAndFocus(): void {
        root.resetBiometricVisual();
        root.viewMode = "password";
        root.powerIntroActive = false;
        btnShutdown.itemReady = false;
        btnReboot.itemReady = false;
        btnSuspend.itemReady = false;
        btnVirtualKeyboard.itemReady = false;
        hiddenInput.text = "";
        root.isAuthenticating = false;
        root.isError = false;
        root.isFingerprintExhausted = false;
        root.fingerprintFailCount = 0;
        root.currentRoundSawMismatch = false;
        root.currentRoundTimedOut = false;
        root.currentRoundUnavailable = false;
        root.isUserMenuOpen = false;
        root.isSessionMenuOpen = false;
        hiddenInput.forceActiveFocus();
    }

    function openPowerView(): void {
        root.powerIntroActive = false;
        btnShutdown.itemReady = false;
        btnReboot.itemReady = false;
        btnSuspend.itemReady = false;
        btnVirtualKeyboard.itemReady = false;
        root.viewMode = "power";
        root.powerIndex = 0;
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

    function startFingerprintLogin(isAuto: bool): void {
        if (!root.hasFingerprintSensor) return;
        if (root.hasSessionLoggedIn) return;
        if (root.isAuthenticating || root.isFingerprintListening) return;
        if (hiddenInput.text.length > 0) return;

        fprintRearmTimer.stop();
        bootFprintRearmTimer.stop();
        if (!isAuto && root.isFingerprintExhausted) {
            root.fingerprintFailCount = 0;
            root.isFingerprintExhausted = false;
        }
        root.currentRoundSawMismatch = false;
        root.currentRoundTimedOut = false;
        root.currentRoundUnavailable = false;
        root.isError = false;
        root.isFingerprintError = false;
        root.isAutoBootListen = isAuto;
        root.isFingerprintListening = true;
        if (typeof sddm !== "undefined") {
            sddm.login(root.selectedUsername, "", root.selectedSessionIndex);
        }
    }

    function submitLogin(): void {
        if (root.hasSessionLoggedIn) return;

        if (hiddenInput.text.length === 0) {
            if (root.hasFingerprintSensor) {
                root.startFingerprintLogin(false);
            }
            return;
        }

        if (root.isFingerprintListening) {
            root.pendingPasswordSubmit = true;
            root.isAuthenticating = true;
            root.isError = false;
            return;
        }

        if (root.isAuthenticating) return;

        root.isAuthenticating = true;
        root.isError = false;
        if (typeof sddm !== "undefined") {
            sddm.login(root.selectedUsername, hiddenInput.text, root.selectedSessionIndex);
        }
    }

    function executePowerAction(idx: int): void {
        switch (idx) {
            case 0:
                if (typeof sddm !== "undefined" && sddm.canPowerOff) sddm.powerOff();
                break;
            case 1:
                if (typeof sddm !== "undefined" && sddm.canReboot) sddm.reboot();
                break;
            case 2:
                if (typeof sddm !== "undefined" && sddm.canSuspend) sddm.suspend();
                break;
            case 3:
                root.isVirtualKeyboardOpen = !root.isVirtualKeyboardOpen;
                if (root.isVirtualKeyboardOpen) {
                    hiddenInput.forceActiveFocus();
                }
                break;
        }
    }

    Component.onCompleted: {
        root.resetAndFocus();
        if (root.hasFingerprintSensor) {
            bootFingerprintTimer.start();
        }
    }

    // Inicia escuta biométrica automática ao abrir a tela do SDDM (apenas se houver sensor de digital + PAM ativo)
    Timer {
        id: bootFingerprintTimer
        interval: 350
        repeat: false
        onTriggered: {
            if (root.hasFingerprintSensor && !root.hasSessionLoggedIn && root.viewMode === "password" && hiddenInput.text.length === 0) {
                root.startFingerprintLogin(true);
            }
        }
    }

    Timer {
        id: biometricExpandTimer
        interval: 120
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
        interval: 480
        repeat: false
        onTriggered: {
            if (root.biometricOutcome !== "success") return;
            root.biometricStage = "collapsing";
            biometricCollapseTimer.restart();
        }
    }

    Timer {
        id: biometricCollapseTimer
        interval: 200
        repeat: false
        onTriggered: {
            root.biometricStage = "idle";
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

    Timer {
        id: fprintErrorTimer
        interval: 650
        repeat: false
        onTriggered: {
            root.isFingerprintError = false;
        }
    }

    // Rearma a digital automaticamente após falha até completar 1 tentativa + 3 novas tentativas (4 ao todo)
    Timer {
        id: fprintRearmTimer
        interval: 550
        repeat: false
        onTriggered: {
            if (root.hasFingerprintSensor
                && !root.hasSessionLoggedIn
                && root.viewMode === "password"
                && hiddenInput.text.length === 0
                && root.fingerprintFailCount < root.maxFingerprintFailures) {
                root.startFingerprintLogin(false);
            }
        }
    }

    // Rearma a escuta silenciosa quando expirar o timeout de inatividade sem toque no sensor
    Timer {
        id: bootFprintRearmTimer
        interval: 350
        repeat: false
        onTriggered: {
            if (root.hasFingerprintSensor
                && !root.hasSessionLoggedIn
                && root.viewMode === "password"
                && hiddenInput.text.length === 0
                && !root.isFingerprintExhausted) {
                root.startFingerprintLogin(true);
            }
        }
    }

    // Conexões com os sinais do SDDM
    Connections {
        target: (typeof sddm !== "undefined") ? sddm : null
        ignoreUnknownSignals: true

        function onInformationMessage(message) {
            if (!root.hasFingerprintSensor || !root.isFingerprintListening || root.pendingPasswordSubmit || !message) return;
            let low = String(message).toLowerCase();
            if (low.includes("recognized") || low.includes("reconhecida")) {
                root.triggerBiometricSuccess();
            } else if (low.includes("unavailable") || low.includes("indisponível") || low.includes("indisponivel")) {
                root.currentRoundUnavailable = true;
            } else if (low.includes("timed out") || low.includes("tempo esgotado") || low.includes("timeout")) {
                root.currentRoundTimedOut = true;
            } else if (low.includes("failed") || low.includes("not recognized") || low.includes("não reconhecida") || low.includes("mismatch") || low.includes("no match")) {
                root.currentRoundSawMismatch = true;
                root.fingerprintFailCount++;
                root.triggerBiometricFeedback(true);
            } else if (low.includes("exhausted") || low.includes("esgotad")) {
                root.currentRoundSawMismatch = true;
                root.triggerBiometricFeedback(true);
            } else if (low.includes("again") || low.includes("novamente") || low.includes("too fast") || low.includes("too short") || low.includes("not centered") || low.includes("remove your finger")) {
                root.triggerBiometricFeedback(false);
            }
        }

        function onLoginFailed() {
            if (root.hasFingerprintSensor && root.isFingerprintListening) {
                root.isFingerprintListening = false;
                root.isAutoBootListen = false;

                if (root.pendingPasswordSubmit && hiddenInput.text.length > 0) {
                    root.pendingPasswordSubmit = false;
                    root.isAuthenticating = true;
                    root.isError = false;
                    sddm.login(root.selectedUsername, hiddenInput.text, root.selectedSessionIndex);
                    return;
                }

                root.pendingPasswordSubmit = false;
                root.isAuthenticating = false;

                if ((root.currentRoundTimedOut || root.currentRoundUnavailable) && !root.currentRoundSawMismatch && hiddenInput.text.length === 0) {
                    bootFprintRearmTimer.interval = root.currentRoundUnavailable ? 1500 : 350;
                    bootFprintRearmTimer.restart();
                    hiddenInput.forceActiveFocus();
                    return;
                }

                if (!root.currentRoundSawMismatch) {
                    root.fingerprintFailCount++;
                    if (hiddenInput.text.length === 0) {
                        root.triggerBiometricFeedback(true);
                    }
                }

                if (root.fingerprintFailCount < root.maxFingerprintFailures && hiddenInput.text.length === 0) {
                    fprintRearmTimer.restart();
                } else {
                    root.isFingerprintExhausted = true;
                }
                hiddenInput.forceActiveFocus();
                return;
            }

            root.pendingPasswordSubmit = false;
            root.isAuthenticating = false;
            root.isError = true;
            shakeAnimation.restart();
            errorResetTimer.restart();
        }

        function onLoginSucceeded() {
            let usedFingerprint = root.hasFingerprintSensor && (root.isFingerprintListening || hiddenInput.text.length === 0) && !root.pendingPasswordSubmit;
            root.hasSessionLoggedIn = true;
            bootFingerprintTimer.stop();
            fprintRearmTimer.stop();
            bootFprintRearmTimer.stop();
            root.isFingerprintListening = false;
            root.isAutoBootListen = false;
            root.pendingPasswordSubmit = false;
            root.isAuthenticating = false;
            if (usedFingerprint) {
                root.triggerBiometricSuccess();
            }
        }
    }

    Timer {
        id: errorResetTimer
        interval: 650
        repeat: false
        onTriggered: {
            hiddenInput.text = "";
            root.isError = false;
            hiddenInput.forceActiveFocus();
        }
    }

    component SddmLiquidGlass: Item {
        id: rootGlass

        property Item sceneSource: null
        property real glassX: 0
        property real glassY: 0
        property real radius: 19
        property color fillColor: Theme.surface
        property color solidBorderColor: Theme.surfaceBorder
        property color errorBorderColor: "transparent"

        readonly property real safeRadius: Math.max(0, Math.min(rootGlass.radius, rootGlass.width * 0.5, rootGlass.height * 0.5))
        readonly property real insetW: Math.max(0, rootGlass.width - Theme.barGlassRimWidth)
        readonly property real insetH: Math.max(0, rootGlass.height - Theme.barGlassRimWidth)
        readonly property real rimHalf: Theme.barGlassRimWidth * 0.5
        readonly property real rimRadius: Math.max(0, Math.min(rootGlass.radius - rimHalf, insetW * 0.5, insetH * 0.5))
        readonly property real arcRadius: Math.max(1, Math.min(rootGlass.radius - rimHalf, insetW * 0.495, insetH * 0.495))

        anchors.fill: parent
        enabled: false
        z: -1

        // 1. Blur em tempo real do plano de fundo mascarado analiticamente (0 custo no modo Sólido)
        Loader {
            anchors.fill: parent
            active: Theme.isBarTranslucent && rootGlass.sceneSource !== null && rootGlass.visible && rootGlass.width > 4 && rootGlass.height > 4
            enabled: false

            sourceComponent: Item {
                anchors.fill: parent
                enabled: false

                ShaderEffectSource {
                    id: blurSrc
                    sourceItem: rootGlass.sceneSource
                    sourceRect: Qt.rect(rootGlass.glassX, rootGlass.glassY, rootGlass.width, rootGlass.height)
                    live: true
                    visible: false
                }

                Shape {
                    id: glassMask
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    antialiasing: true
                    layer.enabled: true
                    visible: false

                    ShapePath {
                        strokeColor: "transparent"
                        strokeWidth: 0
                        fillColor: "#ffffff"

                        PathRectangle {
                            width: glassMask.width
                            height: glassMask.height
                            radius: rootGlass.safeRadius
                        }
                    }
                }

                MultiEffect {
                    anchors.fill: parent
                    source: blurSrc
                    blurEnabled: true
                    blur: 0.72
                    blurMax: 32
                    autoPaddingEnabled: false
                    maskEnabled: true
                    maskSource: glassMask
                    maskThresholdMin: 0.3
                    maskSpreadAtMin: 0.7
                }
            }
        }

        // 2. Camada base (Theme.barGlassBg translúcido ou Theme.bg sólido) + borda de erro/sólida
        Shape {
            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            antialiasing: true
            enabled: false

            ShapePath {
                strokeColor: rootGlass.errorBorderColor.a > 0.01
                    ? rootGlass.errorBorderColor
                    : (Theme.isBarTranslucent ? "transparent" : rootGlass.solidBorderColor)
                strokeWidth: (rootGlass.errorBorderColor.a > 0.01 || !Theme.isBarTranslucent) ? 1 : 0
                fillColor: rootGlass.fillColor

                PathRectangle {
                    x: (rootGlass.errorBorderColor.a > 0.01 || !Theme.isBarTranslucent) ? 0.5 : 0
                    y: (rootGlass.errorBorderColor.a > 0.01 || !Theme.isBarTranslucent) ? 0.5 : 0
                    width: Math.max(0, rootGlass.width - ((rootGlass.errorBorderColor.a > 0.01 || !Theme.isBarTranslucent) ? 1 : 0))
                    height: Math.max(0, rootGlass.height - ((rootGlass.errorBorderColor.a > 0.01 || !Theme.isBarTranslucent) ? 1 : 0))
                    radius: Math.max(0, Math.min(rootGlass.radius, rootGlass.width * 0.5, rootGlass.height * 0.5))
                }
            }
        }

        // 3. Véu fosco, borda 1px Liquid Glass e realces especulares 1:1 com DynamicBar
        Loader {
            anchors.fill: parent
            active: Theme.isBarTranslucent && rootGlass.visible && rootGlass.width > 4 && rootGlass.height > 4
            enabled: false

            sourceComponent: Item {
                anchors.fill: parent
                enabled: false

                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    antialiasing: true

                    ShapePath {
                        strokeColor: "transparent"
                        strokeWidth: 0
                        fillColor: Theme.barGlassFrost

                        PathRectangle {
                            width: rootGlass.width
                            height: rootGlass.height
                            radius: rootGlass.safeRadius
                        }
                    }
                }

                Shape {
                    x: rootGlass.rimHalf
                    y: rootGlass.rimHalf
                    width: rootGlass.insetW
                    height: rootGlass.insetH
                    preferredRendererType: Shape.CurveRenderer
                    antialiasing: true
                    visible: rootGlass.errorBorderColor.a <= 0.01 && rootGlass.insetW > 2 && rootGlass.insetH > 2

                    ShapePath {
                        strokeColor: Theme.barGlassRim
                        strokeWidth: Theme.barGlassRimWidth
                        fillColor: "transparent"

                        PathRectangle {
                            width: rootGlass.insetW
                            height: rootGlass.insetH
                            radius: rootGlass.rimRadius
                        }
                    }

                    ShapePath {
                        strokeColor: Theme.barGlassSheenLine
                        strokeWidth: Theme.barGlassRimWidth
                        capStyle: ShapePath.RoundCap
                        fillColor: "transparent"

                        startX: 0
                        startY: rootGlass.arcRadius

                        PathArc {
                            x: rootGlass.arcRadius
                            y: 0
                            radiusX: rootGlass.arcRadius
                            radiusY: rootGlass.arcRadius
                            direction: PathArc.Clockwise
                        }

                        PathLine {
                            x: Math.max(rootGlass.arcRadius, rootGlass.insetW - rootGlass.arcRadius)
                            y: 0
                        }

                        PathArc {
                            x: rootGlass.insetW
                            y: rootGlass.arcRadius
                            radiusX: rootGlass.arcRadius
                            radiusY: rootGlass.arcRadius
                            direction: PathArc.Clockwise
                        }
                    }

                    ShapePath {
                        strokeColor: Theme.barGlassSpecularBottom
                        strokeWidth: Theme.barGlassRimWidth
                        capStyle: ShapePath.RoundCap
                        fillColor: "transparent"

                        startX: 0
                        startY: rootGlass.insetH - rootGlass.arcRadius

                        PathArc {
                            x: rootGlass.arcRadius
                            y: rootGlass.insetH
                            radiusX: rootGlass.arcRadius
                            radiusY: rootGlass.arcRadius
                            direction: PathArc.Counterclockwise
                        }

                        PathLine {
                            x: Math.max(rootGlass.arcRadius, rootGlass.insetW - rootGlass.arcRadius)
                            y: rootGlass.insetH
                        }

                        PathArc {
                            x: rootGlass.insetW
                            y: rootGlass.insetH - rootGlass.arcRadius
                            radiusX: rootGlass.arcRadius
                            radiusY: rootGlass.arcRadius
                            direction: PathArc.Counterclockwise
                        }
                    }
                }
            }
        }
    }

    component SddmGlassTimeGlyph: Item {
        id: glyphRoot

        property string text: ""
        property string fontFamily: "Quicksand"
        property int fontSize: 120
        property int fontWeight: Font.Bold
        property real letterSpacing: 0
        property color tintColor: "#ffffff"
        property real glassOpacity: 0.36
        property real solidOpacity: 0.65
        property bool isGlassMode: true
        property real extraBottomAlpha: 0.0

        readonly property real topInkOffset: (glyphMetrics.tightBoundingRect.height > 0 && solidGlyphLbl.baselineOffset > 0)
            ? (solidGlyphLbl.baselineOffset + glyphMetrics.tightBoundingRect.y)
            : 0
        readonly property real tightH: (glyphMetrics.tightBoundingRect.height > 0)
            ? Math.ceil(glyphMetrics.tightBoundingRect.height)
            : solidGlyphLbl.implicitHeight
        readonly property real glyphY: -Math.round(glyphRoot.topInkOffset)
        readonly property real solidEffAlpha: Math.max(0.12, glyphRoot.solidOpacity - glyphRoot.extraBottomAlpha)

        width: solidGlyphLbl.implicitWidth
        height: Math.max(20, glyphRoot.tightH + 1)

        TextMetrics {
            id: glyphMetrics
            font: solidGlyphLbl.font
            text: glyphRoot.text
        }

        // Sombra suave de profundidade para ancorar sobre o papel de parede
        Text {
            y: glyphRoot.glyphY + 3
            text: glyphRoot.text
            font.family: glyphRoot.fontFamily
            font.pixelSize: glyphRoot.fontSize
            font.weight: glyphRoot.fontWeight
            font.letterSpacing: glyphRoot.letterSpacing
            renderType: Text.CurveRendering
            color: Qt.rgba(0, 0, 0, glyphRoot.isGlassMode
                ? (0.14 + 0.16 * glyphRoot.glassOpacity)
                : (0.28 * glyphRoot.solidEffAlpha))
        }

        Text {
            id: solidGlyphLbl
            y: glyphRoot.glyphY
            text: glyphRoot.text
            font.family: glyphRoot.fontFamily
            font.pixelSize: glyphRoot.fontSize
            font.weight: glyphRoot.fontWeight
            font.letterSpacing: glyphRoot.letterSpacing
            renderType: Text.CurveRendering
            opacity: glyphRoot.isGlassMode ? 0.0 : 1.0
            color: Qt.rgba(
                glyphRoot.tintColor.r,
                glyphRoot.tintColor.g,
                glyphRoot.tintColor.b,
                glyphRoot.solidEffAlpha
            )
        }

        // Liquid Glass estilo macOS/iOS 1:1 com GlassTimeGlyph.qml via OpacityMask
        Loader {
            anchors.fill: solidGlyphLbl
            active: glyphRoot.isGlassMode && glyphRoot.width > 4 && glyphRoot.height > 4

            sourceComponent: Item {
                id: glassGlyphHost
                anchors.fill: parent

                readonly property real alphaBase: Math.max(0.05, Math.min(0.90, glyphRoot.glassOpacity))
                readonly property color specHighlight: Qt.rgba(
                    Math.min(1.0, glyphRoot.tintColor.r * 0.45 + 0.55),
                    Math.min(1.0, glyphRoot.tintColor.g * 0.45 + 0.55),
                    Math.min(1.0, glyphRoot.tintColor.b * 0.45 + 0.55),
                    1.0
                )
                readonly property color rimHue: Qt.rgba(
                    Math.min(1.0, glyphRoot.tintColor.r * 0.58 + 0.42),
                    Math.min(1.0, glyphRoot.tintColor.g * 0.58 + 0.42),
                    Math.min(1.0, glyphRoot.tintColor.b * 0.58 + 0.42),
                    1.0
                )

                Text {
                    id: mainMaskItem
                    anchors.fill: parent
                    visible: false
                    text: glyphRoot.text
                    font.family: glyphRoot.fontFamily
                    font.pixelSize: glyphRoot.fontSize
                    font.weight: glyphRoot.fontWeight
                    font.letterSpacing: glyphRoot.letterSpacing
                    renderType: Text.CurveRendering
                    color: "#ffffff"
                }

                Rectangle {
                    id: bodyGradSrc
                    anchors.fill: parent
                    visible: false
                    gradient: Gradient {
                        GradientStop { position: 0.00; color: Qt.rgba(glyphRoot.tintColor.r, glyphRoot.tintColor.g, glyphRoot.tintColor.b, Math.min(0.92, glassGlyphHost.alphaBase * 1.12 + 0.04)) }
                        GradientStop { position: 0.28; color: Qt.rgba(glyphRoot.tintColor.r, glyphRoot.tintColor.g, glyphRoot.tintColor.b, glassGlyphHost.alphaBase * 0.42) }
                        GradientStop { position: 0.65; color: Qt.rgba(glyphRoot.tintColor.r, glyphRoot.tintColor.g, glyphRoot.tintColor.b, glassGlyphHost.alphaBase * 0.22) }
                        GradientStop { position: 1.00; color: Qt.rgba(glyphRoot.tintColor.r, glyphRoot.tintColor.g, glyphRoot.tintColor.b, Math.min(0.90, glassGlyphHost.alphaBase * 0.85 + 0.03)) }
                    }
                }

                GE.OpacityMask {
                    anchors.fill: parent
                    source: bodyGradSrc
                    maskSource: mainMaskItem
                    smooth: true
                }

                Item {
                    id: shiftedDownMask
                    anchors.fill: parent
                    visible: false
                    Text {
                        x: 1.2
                        y: 2.2
                        width: parent.width
                        height: parent.height
                        text: glyphRoot.text
                        font.family: glyphRoot.fontFamily
                        font.pixelSize: glyphRoot.fontSize
                        font.weight: glyphRoot.fontWeight
                        font.letterSpacing: glyphRoot.letterSpacing
                        renderType: Text.CurveRendering
                        color: "#ffffff"
                    }
                }

                Rectangle {
                    id: topBevelSrc
                    anchors.fill: parent
                    visible: false
                    gradient: Gradient {
                        GradientStop { position: 0.00; color: Qt.rgba(glassGlyphHost.specHighlight.r, glassGlyphHost.specHighlight.g, glassGlyphHost.specHighlight.b, 0.90) }
                        GradientStop { position: 0.45; color: Qt.rgba(glassGlyphHost.specHighlight.r, glassGlyphHost.specHighlight.g, glassGlyphHost.specHighlight.b, 0.55) }
                        GradientStop { position: 1.00; color: Qt.rgba(glassGlyphHost.specHighlight.r, glassGlyphHost.specHighlight.g, glassGlyphHost.specHighlight.b, 0.24) }
                    }
                }

                GE.OpacityMask {
                    id: topBevelCut
                    anchors.fill: parent
                    visible: false
                    source: topBevelSrc
                    maskSource: shiftedDownMask
                    invert: true
                    smooth: true
                }

                GE.OpacityMask {
                    anchors.fill: parent
                    source: topBevelCut
                    maskSource: mainMaskItem
                    smooth: true
                }

                Item {
                    id: shiftedUpMask
                    anchors.fill: parent
                    visible: false
                    Text {
                        x: -1.0
                        y: -1.6
                        width: parent.width
                        height: parent.height
                        text: glyphRoot.text
                        font.family: glyphRoot.fontFamily
                        font.pixelSize: glyphRoot.fontSize
                        font.weight: glyphRoot.fontWeight
                        font.letterSpacing: glyphRoot.letterSpacing
                        renderType: Text.CurveRendering
                        color: "#ffffff"
                    }
                }

                Rectangle {
                    id: bottomBevelSrc
                    anchors.fill: parent
                    visible: false
                    gradient: Gradient {
                        GradientStop { position: 0.00; color: Qt.rgba(1.0, 1.0, 1.0, 0.10) }
                        GradientStop { position: 0.60; color: Qt.rgba(1.0, 1.0, 1.0, 0.26) }
                        GradientStop { position: 1.00; color: Qt.rgba(glyphRoot.tintColor.r, glyphRoot.tintColor.g, glyphRoot.tintColor.b, 0.56) }
                    }
                }

                GE.OpacityMask {
                    id: bottomBevelCut
                    anchors.fill: parent
                    visible: false
                    source: bottomBevelSrc
                    maskSource: shiftedUpMask
                    invert: true
                    smooth: true
                }

                GE.OpacityMask {
                    anchors.fill: parent
                    source: bottomBevelCut
                    maskSource: mainMaskItem
                    smooth: true
                }

                Text {
                    id: rimOutlineMask
                    anchors.fill: parent
                    visible: false
                    text: glyphRoot.text
                    font.family: glyphRoot.fontFamily
                    font.pixelSize: glyphRoot.fontSize
                    font.weight: glyphRoot.fontWeight
                    font.letterSpacing: glyphRoot.letterSpacing
                    renderType: Text.CurveRendering
                    color: "#00ffffff"
                    style: Text.Outline
                    styleColor: "#ffffff"
                }

                Rectangle {
                    id: rimGradSrc
                    anchors.fill: parent
                    visible: false
                    gradient: Gradient {
                        GradientStop { position: 0.00; color: Qt.rgba(glassGlyphHost.rimHue.r, glassGlyphHost.rimHue.g, glassGlyphHost.rimHue.b, 0.80) }
                        GradientStop { position: 0.42; color: Qt.rgba(glassGlyphHost.rimHue.r, glassGlyphHost.rimHue.g, glassGlyphHost.rimHue.b, 0.34) }
                        GradientStop { position: 0.80; color: Qt.rgba(glyphRoot.tintColor.r, glyphRoot.tintColor.g, glyphRoot.tintColor.b, 0.28) }
                        GradientStop { position: 1.00; color: Qt.rgba(glassGlyphHost.rimHue.r, glassGlyphHost.rimHue.g, glassGlyphHost.rimHue.b, 0.54) }
                    }
                }

                GE.OpacityMask {
                    anchors.fill: parent
                    source: rimGradSrc
                    maskSource: rimOutlineMask
                    smooth: true
                }
            }
        }
    }

    // 1. Plano de Fundo + Relógio de Profundidade + Recorte IA + Vinheta (1:1 LockWindow.qml)
    Item {
        id: bgLayer
        anchors.fill: parent

        property var clockNow: new Date()

        Timer {
            interval: 1000
            repeat: true
            running: true
            onTriggered: {
                let d = new Date();
                if (d.getMinutes() !== bgLayer.clockNow.getMinutes()) {
                    bgLayer.clockNow = d;
                }
            }
        }

        function resolveClockTint(key): color {
            switch (key) {
                case "white":
                case "glass": return Qt.rgba(1.0, 1.0, 1.0, 1.0);
                case "black": return Qt.rgba(0.05, 0.05, 0.08, 1.0);
                case "accent": return Theme.accent;
                case "fg": return Theme.fg;
                case "color1": return Theme.color1;
                case "color2": return Theme.color2;
                case "color3": return Theme.color3;
                case "color5": return Theme.color5;
                case "color6": return Theme.color6;
                default: return Qt.rgba(1.0, 1.0, 1.0, 1.0);
            }
        }

        function formatClockDate(now): string {
            let isPt = (Theme.locale === "pt-BR");
            if (Theme.dateFormat === "numeric") {
                return isPt ? Qt.formatDate(now, "dd/MM/yyyy") : Qt.formatDate(now, "MM/dd/yyyy");
            }
            if (Theme.dateFormat === "short") {
                let dPt = ["Dom", "Seg", "Ter", "Qua", "Qui", "Sex", "Sáb"];
                let mPt = ["Jan", "Fev", "Mar", "Abr", "Mai", "Jun", "Jul", "Ago", "Set", "Out", "Nov", "Dez"];
                let dEn = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
                let mEn = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
                let dn = isPt ? dPt[now.getDay()] : dEn[now.getDay()];
                let mn = isPt ? mPt[now.getMonth()] : mEn[now.getMonth()];
                let dd = String(now.getDate()).padStart(2, "0");
                let out = isPt ? (dn + ", " + dd + " " + mn) : (dn + ", " + mn + " " + dd);
                return (Theme.clockModel === "editorial") ? out.toUpperCase() : out;
            }
            let dPtF = ["Domingo", "Segunda-feira", "Terça-feira", "Quarta-feira", "Quinta-feira", "Sexta-feira", "Sábado"];
            let mPtF = ["Janeiro", "Fevereiro", "Março", "Abril", "Maio", "Junho", "Julho", "Agosto", "Setembro", "Outubro", "Novembro", "Dezembro"];
            let dEnF = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];
            let mEnF = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
            let dnF = isPt ? dPtF[now.getDay()] : dEnF[now.getDay()];
            let mnF = isPt ? mPtF[now.getMonth()] : mEnF[now.getMonth()];
            let ddF = String(now.getDate()).padStart(2, "0");
            let fullOut = isPt ? (dnF + ", " + ddF + " de " + mnF) : (dnF + ", " + mnF + " " + ddF);
            return (Theme.clockModel === "editorial") ? fullOut.toUpperCase() : fullOut;
        }

        Image {
            id: bgWallpaper
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            source: (typeof config !== "undefined" && config.background) ? config.background : "background.jpg"
            asynchronous: true
            cache: true
            smooth: true
            mipmap: true
        }

        // Camada de Relógio + Data 1:1 com DepthClockOverlay.qml (atrás do recorte IA)
        Item {
            id: sddmDepthClock
            readonly property bool isHorizontalDate: Theme.datePosition === "left" || Theme.datePosition === "right"
            readonly property bool showDate: Theme.datePosition !== "hidden"
            readonly property real baseFactor: (Theme.clockModel === "stacked" || Theme.clockModel === "minimal")
                ? 0.122
                : (Theme.clockModel === "editorial" ? 0.150 : 0.146)
            readonly property int clockPx: Math.max(48, Math.round(bgLayer.height * baseFactor * Theme.clockScale))
            readonly property int datePx: Math.max(12, Math.round(bgLayer.height * 0.020 * Math.sqrt(Theme.clockScale)))
            readonly property color baseTint: bgLayer.resolveClockTint(Theme.clockColorKey)
            readonly property color dateBase: (Theme.dateColorKey === "same" || !Theme.dateColorKey)
                ? baseTint
                : bgLayer.resolveClockTint(Theme.dateColorKey)
            readonly property real effDateAlpha: Math.min(1.0, ((Theme.clockColorKey === "glass" || Theme.clockTranslucent)
                ? (Theme.clockGlassOpacity + 0.14)
                : (Theme.clockSolidOpacity + 0.06)))
            readonly property color dateColor: Qt.rgba(dateBase.r, dateBase.g, dateBase.b, effDateAlpha)

            visible: Theme.lockClockEnabled
            z: 2
            width: Math.max(120, sddmClockGrid.implicitWidth)
            height: Math.max(56, sddmClockGrid.implicitHeight)
            x: Math.max(20, Math.min(bgLayer.width - width - 20, Math.round(bgLayer.width * Theme.clockXRatio - width / 2)))
            y: Math.max(20, Math.min(bgLayer.height - height - 20, Math.round(bgLayer.height * Theme.clockYRatio - height / 2)))

            Grid {
                id: sddmClockGrid
                anchors.centerIn: parent
                columns: sddmDepthClock.isHorizontalDate ? 3 : 1
                spacing: sddmDepthClock.isHorizontalDate ? 10 : 5
                horizontalItemAlignment: Grid.AlignHCenter
                verticalItemAlignment: Grid.AlignVCenter

                Text {
                    visible: sddmDepthClock.showDate && (Theme.datePosition === "above" || Theme.datePosition === "left")
                    text: bgLayer.formatClockDate(bgLayer.clockNow)
                    font.family: Theme.clockFont || "Quicksand"
                    font.pixelSize: sddmDepthClock.datePx
                    font.weight: (Theme.clockModel === "minimal") ? Font.Medium : Font.DemiBold
                    font.letterSpacing: (Theme.clockModel === "editorial") ? 2.0 : 0.2
                    renderType: Text.CurveRendering
                    color: sddmDepthClock.dateColor
                }

                Item {
                    width: (Theme.clockModel === "stacked") ? stackedSddmCol.implicitWidth : inlineSddmTime.width
                    height: (Theme.clockModel === "stacked") ? stackedSddmCol.implicitHeight : inlineSddmTime.height

                    SddmGlassTimeGlyph {
                        id: inlineSddmTime
                        visible: Theme.clockModel !== "stacked"
                        text: Qt.formatTime(bgLayer.clockNow, "HH:mm")
                        fontFamily: Theme.clockFont || "Quicksand"
                        fontSize: sddmDepthClock.clockPx
                        fontWeight: (Theme.clockModel === "minimal") ? Font.Light : Font.Bold
                        letterSpacing: (Theme.clockModel === "minimal")
                            ? -2
                            : ((Theme.clockModel === "editorial") ? -Math.round(sddmDepthClock.clockPx * 0.02) : -Math.round(sddmDepthClock.clockPx * 0.03))
                        tintColor: sddmDepthClock.baseTint
                        glassOpacity: Theme.clockGlassOpacity
                        solidOpacity: Theme.clockSolidOpacity
                        isGlassMode: Theme.clockTranslucent
                    }

                    Column {
                        id: stackedSddmCol
                        visible: Theme.clockModel === "stacked"
                        spacing: 5

                        SddmGlassTimeGlyph {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: Qt.formatTime(bgLayer.clockNow, "HH")
                            fontFamily: Theme.clockFont || "Quicksand"
                            fontSize: sddmDepthClock.clockPx
                            fontWeight: Font.Bold
                            tintColor: sddmDepthClock.baseTint
                            glassOpacity: Theme.clockGlassOpacity
                            solidOpacity: Theme.clockSolidOpacity
                            isGlassMode: Theme.clockTranslucent
                        }

                        SddmGlassTimeGlyph {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: Qt.formatTime(bgLayer.clockNow, "mm")
                            fontFamily: Theme.clockFont || "Quicksand"
                            fontSize: sddmDepthClock.clockPx
                            fontWeight: Font.Bold
                            tintColor: sddmDepthClock.baseTint
                            glassOpacity: Theme.clockGlassOpacity
                            solidOpacity: Theme.clockSolidOpacity
                            isGlassMode: Theme.clockTranslucent
                            extraBottomAlpha: 0.12
                        }
                    }
                }

                Text {
                    visible: sddmDepthClock.showDate && (Theme.datePosition === "below" || Theme.datePosition === "right")
                    text: bgLayer.formatClockDate(bgLayer.clockNow)
                    font.family: Theme.clockFont || "Quicksand"
                    font.pixelSize: sddmDepthClock.datePx
                    font.weight: (Theme.clockModel === "minimal") ? Font.Medium : Font.DemiBold
                    font.letterSpacing: (Theme.clockModel === "editorial") ? 2.0 : 0.2
                    renderType: Text.CurveRendering
                    color: sddmDepthClock.dateColor
                }
            }
        }

        // Recorte IA do Primeiro Plano sobre o Relógio (quando disponível para o wallpaper ativo)
        Image {
            anchors.fill: parent
            z: 5
            fillMode: Image.PreserveAspectCrop
            source: (Theme.lockClockEnabled && Theme.depthEffectEnabled && Theme.hasDepthMask) ? "depth_mask.png" : ""
            visible: Theme.lockClockEnabled && Theme.depthEffectEnabled && Theme.hasDepthMask && status === Image.Ready
            asynchronous: true
            cache: true
            smooth: true
        }

        // Vinheta radial sutil 1:1 com LockWindow.qml (preserva centro vivo e escurece apenas as bordas)
        Shape {
            anchors.fill: parent
            z: 6
            enabled: false
            visible: width > 0 && height > 0

            ShapePath {
                strokeColor: "transparent"
                strokeWidth: 0
                fillGradient: RadialGradient {
                    centerX: bgLayer.width * 0.5
                    centerY: bgLayer.height * 0.5
                    focalX: bgLayer.width * 0.5
                    focalY: bgLayer.height * 0.5
                    centerRadius: Math.max(bgLayer.width, bgLayer.height) * 0.72

                    GradientStop { position: 0.00; color: Qt.rgba(0, 0, 0, 0.00) }
                    GradientStop { position: 0.58; color: Qt.rgba(0, 0, 0, 0.00) }
                    GradientStop { position: 0.78; color: Qt.rgba(0, 0, 0, 0.10) }
                    GradientStop { position: 0.94; color: Qt.rgba(0, 0, 0, 0.34) }
                    GradientStop { position: 1.00; color: Qt.rgba(0, 0, 0, 0.44) }
                }

                PathRectangle {
                    width: bgLayer.width
                    height: bgLayer.height
                }
            }
        }
    }

    // Área global de clique para recuperar foco e fechar menus flutuantes
    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onClicked: {
            root.isUserMenuOpen = false;
            root.isSessionMenuOpen = false;
            if (root.viewMode === "power") {
                root.viewMode = "password";
                root.powerIntroActive = false;
            }
            hiddenInput.forceActiveFocus();
        }
    }

    // Input invisível capturando teclado nativo com suporte a dead keys, acentos e backspace
    TextInput {
        id: hiddenInput
        width: 0
        height: 0
        opacity: 0
        focus: root.viewMode === "password"
        readOnly: (root.isAuthenticating && !root.isFingerprintListening) || root.viewMode !== "password"
        echoMode: TextInput.NoEcho
        inputMethodHints: Qt.ImhHiddenText | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase

        onTextChanged: {
            if (hiddenInput.text.length > 0) {
                fprintRearmTimer.stop();
                bootFprintRearmTimer.stop();
            }
            if (root.biometricStage === "error") {
                root.resetBiometricVisual();
            }
        }

        onAccepted: root.submitLogin()

        Keys.onEscapePressed: {
            if (root.isVirtualKeyboardOpen) {
                root.isVirtualKeyboardOpen = false;
            } else if (root.isUserMenuOpen) {
                root.isUserMenuOpen = false;
            } else if (root.isSessionMenuOpen) {
                root.isSessionMenuOpen = false;
            } else if (root.viewMode === "power") {
                root.viewMode = "password";
                root.powerIntroActive = false;
                hiddenInput.text = "";
            } else {
                hiddenInput.text = "";
            }
        }
    }

    // Captura de teclas para navegação no Modo Energia quando ativo
    Item {
        focus: root.viewMode === "power"
        Keys.priority: Keys.BeforeItem

        Keys.onPressed: event => {
            if (root.viewMode === "power") {
                if (event.key === Qt.Key_Escape) {
                    root.viewMode = "password";
                    root.powerIntroActive = false;
                    hiddenInput.forceActiveFocus();
                    event.accepted = true;
                } else if (event.key === Qt.Key_Left) {
                    root.powerIndex = (root.powerIndex + 3) % 4;
                    event.accepted = true;
                } else if (event.key === Qt.Key_Right) {
                    root.powerIndex = (root.powerIndex + 1) % 4;
                    event.accepted = true;
                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                    root.executePowerAction(root.powerIndex);
                    event.accepted = true;
                }
            }
        }
    }

    // ==============================================================
    // 2. DYNAMIC BAR: Cápsula Flutuante no Topo Central (Idêntica à DynamicBar.qml)
    // ==============================================================
    Item {
        id: dynamicBar
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 5
        width: root.barWidth
        height: root.barHeight

        property real radius: root.barRadius

        Behavior on width {
            NumberAnimation { duration: 200; easing.type: root.isBiometricExpanded ? Easing.OutBack : Easing.OutCubic; easing.overshoot: 1.12 }
        }
        Behavior on height {
            NumberAnimation { duration: 200; easing.type: root.isBiometricExpanded ? Easing.OutBack : Easing.OutCubic; easing.overshoot: 1.10 }
        }
        Behavior on radius {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }

        SddmLiquidGlass {
            sceneSource: bgLayer
            glassX: dynamicBar.x + barShake.x
            glassY: dynamicBar.y
            radius: dynamicBar.radius
            errorBorderColor: (root.isError || root.isFingerprintError) ? root.biometricErrorRed : "transparent"
        }

        // Animação elástica de Shake horizontal ao falhar login (Regra do Ecossistema)
        transform: Translate {
            id: barShake
            x: 0
        }

        SequentialAnimation {
            id: shakeAnimation
            NumberAnimation { target: barShake; property: "x"; to: -12; duration: 40; easing.type: Easing.InOutQuad }
            NumberAnimation { target: barShake; property: "x"; to: 10; duration: 40; easing.type: Easing.InOutQuad }
            NumberAnimation { target: barShake; property: "x"; to: -7; duration: 40; easing.type: Easing.InOutQuad }
            NumberAnimation { target: barShake; property: "x"; to: 5; duration: 40; easing.type: Easing.InOutQuad }
            NumberAnimation { target: barShake; property: "x"; to: 0; duration: 40; easing.type: Easing.InOutQuad }
        }

        // 2.1 MODO SENHA COMPACTO: Ícone de Usuário + Bolinhas de Senha (sem ícone fixo de digital)
        Item {
            id: passwordContent
            anchors.centerIn: parent
            width: contentRow.implicitWidth
            height: parent.height
            visible: opacity > 0.01
            opacity: (root.viewMode === "password" && root.biometricStage === "idle") ? 1.0 : 0.0
            scale: (root.viewMode === "password" && root.biometricStage === "idle") ? 1.0 : 0.72

            Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

            // Área de clique de fundo da pílula: abre menu de usuários ou menu de energia
            MouseArea {
                anchors.fill: parent
                enabled: root.viewMode === "password" && root.biometricStage === "idle"
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    if (typeof userModel !== "undefined" && userModel.count > 1) {
                        root.isUserMenuOpen = !root.isUserMenuOpen;
                        return;
                    }
                    root.viewMode = "power";
                    root.powerIndex = 0;
                    root.openPowerView();
                }
            }

            Row {
                id: contentRow
                anchors.centerIn: parent
                spacing: 10

                // Grupo de Usuário + Bolinhas de Senha
                Item {
                    id: userPasswordGroup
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
                            font.family: nerdFontRegular.name
                            font.pixelSize: 15
                            renderType: Text.CurveRendering
                            color: root.isError
                                ? Theme.powerOff
                                : (root.isAuthenticating ? Theme.accent : Theme.fg)
                            anchors.verticalCenter: parent.verticalCenter

                            Behavior on color { ColorAnimation { duration: 150 } }

                            // Pulsação suave do ícone durante verificação de credenciais
                            SequentialAnimation on opacity {
                                running: root.isAuthenticating
                                loops: Animation.Infinite
                                NumberAnimation { to: 0.35; duration: 300; easing.type: Easing.InOutQuad }
                                NumberAnimation { to: 1.0; duration: 300; easing.type: Easing.InOutQuad }
                            }
                        }

                        // Bolinhas representativas da senha (compacto estilo LockScreen.qml: sem ícone fixo de digital)
                        Row {
                            id: dotsRow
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

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Component.onCompleted: popAnim.restart()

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
                }
            }
        }

        // 2.1B ANIMAÇÃO BIOMÉTRICA ESTILO DYNAMIC ISLAND (Quadrado + Anel de Carregamento Verde ao Redor)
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

            Behavior on opacity { NumberAnimation { duration: root.isBiometricExpanded ? 180 : 140; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.15 } }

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

            Shape {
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

            Text {
                anchors.centerIn: parent
                text: "󰈷"
                font.family: nerdFontRegular.name
                font.pixelSize: 30
                renderType: Text.CurveRendering
                color: (root.biometricOutcome === "error")
                    ? root.biometricErrorRed
                    : ((root.biometricOutcome === "retry")
                        ? root.biometricWarnAmber
                        : ((root.biometricOutcome === "success" && root.biometricRingProgress > 0.85) ? root.biometricGreen : Theme.fg))
                scale: (root.biometricOutcome === "success" && root.biometricRingProgress > 0.85) ? 1.08 : 1.0

                Behavior on color { ColorAnimation { duration: 160 } }
                Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.3 } }
            }
        }

        // 2.2 MODO ENERGIA: Desligar, Reiniciar, Suspender e Teclado Virtual (padrão PowerScreen.qml)
        Item {
            id: powerContent
            anchors.centerIn: parent
            width: powerButtonsRow.implicitWidth
            height: parent.height
            visible: opacity > 0.01
            opacity: (root.viewMode === "power" && !root.isBiometricActive) ? 1.0 : 0.0
            scale: (root.viewMode === "power" && !root.isBiometricActive) ? 1.0 : 0.88

            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.15 } }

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
                        font.family: nerdFontBold.name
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
                        onHoveredChanged: if (hovered) root.powerIndex = 0
                    }

                    TapHandler {
                        onPressedChanged: btnShutdown.isPressed = pressed
                        onTapped: root.executePowerAction(0)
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
                        font.family: nerdFontBold.name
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
                        onHoveredChanged: if (hovered) root.powerIndex = 1
                    }

                    TapHandler {
                        onPressedChanged: btnReboot.isPressed = pressed
                        onTapped: root.executePowerAction(1)
                    }
                }

                // 3. SUSPENDER (Azul)
                Item {
                    id: btnSuspend
                    width: 32
                    height: 32
                    readonly property bool isCurrent: root.powerIndex === 2 || hoverSuspend.hovered
                    readonly property color activeColor: Theme.suspend
                    property bool isPressed: false
                    property bool itemReady: false

                    Timer {
                        interval: 50
                        running: root.powerIntroActive
                        onTriggered: btnSuspend.itemReady = true
                    }

                    Text {
                        anchors.centerIn: parent
                        text: ""
                        font.family: nerdFontBold.name
                        font.pixelSize: 16
                        font.bold: true
                        renderType: Text.CurveRendering

                        opacity: btnSuspend.itemReady ? 1.0 : 0.0
                        scale: !btnSuspend.itemReady ? 0.35 : (btnSuspend.isPressed ? 0.90 : (btnSuspend.isCurrent ? 1.25 : 1.0))
                        color: btnSuspend.isCurrent ? btnSuspend.activeColor : Theme.muted

                        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
                        Behavior on color { ColorAnimation { duration: 180 } }
                    }

                    HoverHandler {
                        id: hoverSuspend
                        onHoveredChanged: if (hovered) root.powerIndex = 2
                    }

                    TapHandler {
                        onPressedChanged: btnSuspend.isPressed = pressed
                        onTapped: root.executePowerAction(2)
                    }
                }

                // 4. TECLADO VIRTUAL (Ícone Nerd Font nf-fa-keyboard_o \uf11c)
                Item {
                    id: btnVirtualKeyboard
                    width: 32
                    height: 32
                    readonly property bool isCurrent: root.powerIndex === 3 || hoverKeyboard.hovered || root.isVirtualKeyboardOpen
                    readonly property color activeColor: Theme.accent
                    property bool isPressed: false
                    property bool itemReady: false

                    Timer {
                        interval: 75
                        running: root.powerIntroActive
                        onTriggered: btnVirtualKeyboard.itemReady = true
                    }

                    Text {
                        anchors.centerIn: parent
                        text: "\uf11c"
                        font.family: nerdFontBold.name
                        font.pixelSize: 16
                        font.bold: true
                        renderType: Text.CurveRendering

                        opacity: btnVirtualKeyboard.itemReady ? 1.0 : 0.0
                        scale: !btnVirtualKeyboard.itemReady ? 0.35 : (btnVirtualKeyboard.isPressed ? 0.90 : (btnVirtualKeyboard.isCurrent ? 1.25 : 1.0))
                        color: (btnVirtualKeyboard.isCurrent || root.isVirtualKeyboardOpen) ? btnVirtualKeyboard.activeColor : Theme.muted

                        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                        Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
                        Behavior on color { ColorAnimation { duration: 180 } }
                    }

                    HoverHandler {
                        id: hoverKeyboard
                        onHoveredChanged: if (hovered) root.powerIndex = 3
                    }

                    TapHandler {
                        onPressedChanged: btnVirtualKeyboard.isPressed = pressed
                        onTapped: root.executePowerAction(3)
                    }
                }
            }
        }
    }

    // ==============================================================
    // 3. LISTA DE USUÁRIOS SOBRE A ÁREA DA SENHA (Múltiplos Usuários)
    // ==============================================================
    // Conforme especificado pelo usuário: "caso tenha multiplos usuarios no computador deve aparecer uma lista sobre a area da senha"
    Item {
        id: userMenuContainer
        anchors.top: dynamicBar.bottom
        anchors.topMargin: 8
        anchors.horizontalCenter: dynamicBar.horizontalCenter
        visible: (typeof userModel !== "undefined" && userModel.count > 1) && (root.isUserMenuOpen || userHover.hovered)
        opacity: visible ? 1.0 : 0.0

        Behavior on opacity { NumberAnimation { duration: 180 } }

        Item {
            id: userMenuCard
            width: 220
            height: userColumn.implicitHeight + 16

            SddmLiquidGlass {
                sceneSource: bgLayer
                glassX: userMenuContainer.x
                glassY: userMenuContainer.y
                radius: 14
            }

            HoverHandler { id: userHover }

            Column {
                id: userColumn
                anchors.top: parent.top
                anchors.topMargin: 8
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width - 16
                spacing: 4

                Repeater {
                    model: (typeof userModel !== "undefined") ? userModel : null

                    delegate: Rectangle {
                        width: parent.width
                        height: 32
                        radius: 8
                        readonly property bool isSelected: model.name === root.selectedUsername
                        color: itemMouse.containsMouse ? Theme.surfaceHover : (isSelected ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.18) : "transparent")

                        Behavior on color { ColorAnimation { duration: 120 } }

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8

                            Text {
                                text: ""
                                font.family: nerdFontRegular.name
                                font.pixelSize: 13
                                color: isSelected ? Theme.accent : Theme.muted
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: (model.realName && model.realName.length > 0) ? model.realName : model.name
                                font.family: nerdFontRegular.name
                                font.pixelSize: 12
                                font.bold: isSelected
                                color: isSelected ? Theme.accent : Theme.fg
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            id: itemMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.selectedUsername = model.name;
                                root.selectedUserIndex = index;
                                root.isUserMenuOpen = false;
                                root.fingerprintFailCount = 0;
                                root.isFingerprintExhausted = false;
                                hiddenInput.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }
    }

    // ==============================================================
    // 4. SELETOR DE INTERFACES NO CENTRO INFERIOR (Hyprland / KDE / etc.)
    // ==============================================================
    Item {
        id: sessionContainer
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 24
        anchors.horizontalCenter: parent.horizontalCenter
        width: sessionPill.width
        height: sessionPill.height
        opacity: root.hasSessionLoggedIn ? 0.0 : 1.0

        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

        // Menu flutuante de sessões (abre para cima)
        Item {
            id: sessionDropdown
            anchors.bottom: sessionPill.top
            anchors.bottomMargin: 8
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(sessionPill.width, 240)
            height: sessionCol.implicitHeight + 16
            visible: root.isSessionMenuOpen
            opacity: visible ? 1.0 : 0.0

            Behavior on opacity { NumberAnimation { duration: 150 } }

            SddmLiquidGlass {
                sceneSource: bgLayer
                glassX: sessionContainer.x + sessionDropdown.x
                glassY: sessionContainer.y + sessionDropdown.y
                radius: 14
            }

            Column {
                id: sessionCol
                anchors.top: parent.top
                anchors.topMargin: 8
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width - 16
                spacing: 4

                Repeater {
                    model: (typeof sessionModel !== "undefined") ? sessionModel : null

                    delegate: Rectangle {
                        width: parent.width
                        height: 32
                        radius: 8
                        readonly property bool isSelected: index === root.selectedSessionIndex
                        color: sessMouse.containsMouse ? Theme.surfaceHover : (isSelected ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.18) : "transparent")

                        Behavior on color { ColorAnimation { duration: 120 } }

                        Row {
                            anchors.left: parent.left
                            anchors.leftMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8

                            // Ícone correspondente (Hyprland / KDE / Wayland / X11)
                            Text {
                                text: {
                                    let nm = (model.name || "").toLowerCase();
                                    if (nm.includes("hyprland")) return "";
                                    if (nm.includes("plasma") || nm.includes("kde")) return "";
                                    return "󰍹";
                                }
                                font.family: nerdFontRegular.name
                                font.pixelSize: 14
                                color: isSelected ? Theme.accent : Theme.muted
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: model.name || "Default Session"
                                font.family: nerdFontRegular.name
                                font.pixelSize: 12
                                font.bold: isSelected
                                color: isSelected ? Theme.accent : Theme.fg
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            id: sessMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.selectedSessionIndex = index;
                                root.isSessionMenuOpen = false;
                                hiddenInput.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }

        // Pílula / Cápsula do Seletor de Sessão Ativa
        Item {
            id: sessionPill
            anchors.centerIn: parent
            width: sessionRow.implicitWidth + 24
            height: 34

            SddmLiquidGlass {
                sceneSource: bgLayer
                glassX: sessionContainer.x
                glassY: sessionContainer.y
                radius: 17
                fillColor: sessionPillMouse.containsMouse ? Theme.surfaceHover : Theme.surface
            }

            Row {
                id: sessionRow
                anchors.centerIn: parent
                spacing: 8

                // Ícone correspondente ao compositor Wayland / Hyprland ()
                Text {
                    text: {
                        let nm = (root.sessionNames[root.selectedSessionIndex] || "").toLowerCase();
                        if (nm.includes("hyprland")) return "";
                        if (nm.includes("plasma") || nm.includes("kde")) return "";
                        return "󰍹";
                    }
                    font.family: nerdFontRegular.name
                    font.pixelSize: 14
                    color: Theme.accent
                    anchors.verticalCenter: parent.verticalCenter
                }

                // Nome da interface / sessão atual
                Text {
                    text: root.sessionNames[root.selectedSessionIndex] || "Hyprland (uwsm)"
                    font.family: nerdFontRegular.name
                    font.pixelSize: 12
                    font.bold: true
                    color: Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }

                // Seta indicativa
                Text {
                    text: root.isSessionMenuOpen ? "" : ""
                    font.family: nerdFontRegular.name
                    font.pixelSize: 11
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            MouseArea {
                id: sessionPillMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.isSessionMenuOpen = !root.isSessionMenuOpen;
                    root.isUserMenuOpen = false;
                }
            }
        }
    }

    // ==============================================================
    // 4. PAINEL DE TECLADO VIRTUAL (Qt Quick Virtual Keyboard)
    // Controlado estritamente via clique no ícone de teclado no menu de energia
    // ==============================================================
    InputPanel {
        id: virtualKeyboardPanel
        z: 99
        anchors.left: parent.left
        anchors.right: parent.right
        y: (root.isVirtualKeyboardOpen && active) ? (parent.height - height) : parent.height
        visible: root.isVirtualKeyboardOpen
        active: root.isVirtualKeyboardOpen

        Behavior on y {
            NumberAnimation { duration: 250; easing.type: Easing.OutCubic }
        }

        onActiveChanged: {
            if (!active && root.isVirtualKeyboardOpen) {
                root.isVirtualKeyboardOpen = false;
            }
        }
    }
}
