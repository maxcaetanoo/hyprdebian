import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import ".."
import "../i18n"
import "../components"

PanelWindow {
    id: root

    property string actionId: ""
    property string messageText: ""
    property string targetUser: ""
    property bool dualMode: false
    property bool fingerprintActive: false
    property bool authBusy: false
    property string statusInfoText: ""
    property string errorText: ""
    property int shakeToken: 0
    property string biometricOutcome: "none"
    property int biometricToken: 0

    property string biometricStage: "idle"
    property real biometricRingProgress: 0.0

    readonly property bool isBiometricActive: biometricStage !== "idle"
    readonly property bool isBiometricExpanded: biometricStage === "expanding" || biometricStage === "filling" || biometricStage === "error"
    readonly property color biometricGreen: "#30d158"
    readonly property color biometricRingColor: (biometricOutcome === "error")
        ? Theme.dangerRed
        : ((biometricOutcome === "retry") ? Theme.lock : biometricGreen)

    signal passwordSubmitted(string password)
    signal retryFingerprintRequested()
    signal biometricFinishRequested()
    signal cancelRequested()

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    color: "transparent"

    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "qs-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    mask: Region {
        item: backdropRect
    }

    onShakeTokenChanged: {
        if (shakeToken > 0) {
            shakeAnim.restart();
            passwordInput.text = "";
            passwordInput.forceActiveFocus();
        }
    }

    onBiometricTokenChanged: {
        if (biometricToken <= 0) return;
        if (biometricOutcome === "success") {
            root.triggerBiometricSuccess();
        } else if (biometricOutcome === "retry") {
            root.triggerBiometricFeedback(false);
        } else if (biometricOutcome === "error") {
            root.triggerBiometricFeedback(true);
        }
    }

    onVisibleChanged: {
        if (visible) {
            root.resetBiometricVisual();
            passwordInput.text = "";
            Qt.callLater(() => passwordInput.forceActiveFocus());
        } else {
            root.stopBiometricTimers();
        }
    }

    Component.onCompleted: {
        Qt.callLater(() => passwordInput.forceActiveFocus());
    }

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
        root.biometricRingProgress = 0.0;
    }

    function triggerBiometricSuccess(): void {
        if (root.biometricStage === "filling" || root.biometricStage === "collapsing") return;
        root.stopBiometricTimers();
        passwordInput.text = "";
        root.biometricRingProgress = 0.0;
        root.biometricStage = "expanding";
        biometricExpandTimer.restart();
    }

    function triggerBiometricFeedback(isErrorState: bool): void {
        if (root.biometricOutcome === "success") return;
        root.stopBiometricTimers();
        root.biometricRingProgress = 0.0;
        root.biometricStage = "error";
        root.biometricRingProgress = 1.0;
        if (isErrorState) {
            shakeAnim.restart();
        }
        biometricErrorResetTimer.restart();
    }

    function submitCurrentPassword(): void {
        if (root.authBusy || root.isBiometricActive) return;
        let pw = passwordInput.text;
        if (pw.length === 0) {
            if (root.dualMode && !root.fingerprintActive) {
                root.retryFingerprintRequested();
            }
            return;
        }
        root.passwordSubmitted(pw);
    }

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
            root.biometricFinishRequested();
        }
    }

    Timer {
        id: biometricErrorResetTimer
        interval: 680
        repeat: false
        onTriggered: {
            if (root.biometricOutcome === "success") return;
            root.resetBiometricVisual();
            passwordInput.forceActiveFocus();
        }
    }

    Rectangle {
        id: backdropRect
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.42)

        Keys.onEscapePressed: event => {
            event.accepted = true;
            if (root.biometricOutcome === "success" && root.isBiometricActive) return;
            root.cancelRequested();
        }

        MouseArea {
            anchors.fill: parent
            onClicked: passwordInput.forceActiveFocus()
        }

        GlassOuterShadow {
            anchors.fill: cardContainer
            active: cardContainer.opacity > 0.05
            radius: cardContainer.radius
            opacity: cardContainer.opacity
            z: 0
        }

        Item {
            id: cardContainer

            property real shakeOffset: 0
            readonly property real normalWidth: Math.max(380, Math.min(440, innerColumn.implicitWidth + 44))
            readonly property real normalHeight: innerColumn.implicitHeight + 40
            readonly property real radius: root.isBiometricExpanded
                ? 28
                : (root.biometricStage === "collapsing" ? 19 : 22)

            anchors.centerIn: parent
            anchors.horizontalCenterOffset: shakeOffset
            implicitWidth: root.isBiometricExpanded
                ? 116
                : (root.biometricStage === "collapsing" ? 44 : normalWidth)
            implicitHeight: root.isBiometricExpanded
                ? 116
                : (root.biometricStage === "collapsing" ? 38 : normalHeight)
            width: implicitWidth
            height: implicitHeight
            z: 1

            Behavior on width { NumberAnimation { duration: 220; easing.type: root.isBiometricExpanded ? Easing.OutBack : Easing.OutCubic; easing.overshoot: 1.08 } }
            Behavior on height { NumberAnimation { duration: 220; easing.type: root.isBiometricExpanded ? Easing.OutBack : Easing.OutCubic; easing.overshoot: 1.08 } }
            Behavior on radius { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

            SmoothRect {
                anchors.fill: parent
                color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surfaceSolid
                borderColor: root.errorText.length > 0 ? Theme.powerOff : Theme.surfaceBorder
                borderWidth: (!Theme.isBarTranslucent || root.errorText.length > 0) ? 1 : 0
                radius: cardContainer.radius
            }

            LiquidGlassOverlay {
                active: Theme.isBarTranslucent
                radius: cardContainer.radius
                showRim: root.errorText.length === 0
            }

            SequentialAnimation {
                id: shakeAnim
                NumberAnimation { target: cardContainer; property: "shakeOffset"; to: -10; duration: 45; easing.type: Easing.OutQuad }
                NumberAnimation { target: cardContainer; property: "shakeOffset"; to: 10; duration: 60; easing.type: Easing.InOutQuad }
                NumberAnimation { target: cardContainer; property: "shakeOffset"; to: -7; duration: 55; easing.type: Easing.InOutQuad }
                NumberAnimation { target: cardContainer; property: "shakeOffset"; to: 5; duration: 50; easing.type: Easing.InOutQuad }
                NumberAnimation { target: cardContainer; property: "shakeOffset"; to: 0; duration: 45; easing.type: Easing.InQuad }
            }

            // Bloqueia propagação de cliques do card para o fundo
            MouseArea {
                anchors.fill: parent
                onClicked: passwordInput.forceActiveFocus()
            }

            // Conteúdo padrão do prompt Polkit (ocultado suavemente durante leitura biométrica)
            Item {
                id: promptContentWrapper
                anchors.fill: parent
                visible: opacity > 0.01
                opacity: root.isBiometricActive ? 0.0 : 1.0
                scale: root.isBiometricActive ? 0.78 : 1.0

                Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                ColumnLayout {
                    id: innerColumn
                    anchors.fill: parent
                    anchors.margins: 20
                    spacing: 14

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 12

                        Rectangle {
                            width: 40
                            height: 40
                            radius: 20
                            color: Theme.surfaceHover
                            border.width: 1
                            border.color: Theme.surfaceBorder

                            Text {
                                anchors.centerIn: parent
                                text: "󰌋"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 20
                                color: Theme.fg
                            }

                            MouseArea {
                                anchors.fill: parent
                                enabled: root.dualMode && !root.isBiometricActive
                                cursorShape: root.dualMode ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: {
                                    if (!root.fingerprintActive) {
                                        root.retryFingerprintRequested();
                                    }
                                    passwordInput.forceActiveFocus();
                                }
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Text {
                                Layout.fillWidth: true
                                text: I18n.t("polkitTitle")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 15
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                            }

                            Text {
                                Layout.fillWidth: true
                                visible: root.targetUser.length > 0
                                text: I18n.t("polkitUserLabel") + " " + root.targetUser
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: Theme.muted
                                elide: Text.ElideRight
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 396
                        visible: root.messageText.length > 0
                        text: root.messageText
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: Theme.fg
                        wrapMode: Text.Wrap
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 396
                        visible: root.actionId.length > 0
                        text: root.actionId
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.muted
                        elide: Text.ElideMiddle
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 40
                        radius: 12
                        color: Theme.surfaceHover
                        border.width: 1.5
                        border.color: root.errorText.length > 0
                            ? Theme.powerOff
                            : (passwordInput.activeFocus ? Theme.accent : Theme.surfaceBorder)

                        Behavior on border.color { ColorAnimation { duration: 150 } }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            spacing: 8

                            TextInput {
                                id: passwordInput
                                Layout.fillWidth: true
                                echoMode: TextInput.Password
                                passwordCharacter: "•"
                                color: Theme.fg
                                selectionColor: Theme.accent
                                selectedTextColor: Theme.bg
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                focus: true
                                enabled: !root.authBusy && !root.isBiometricActive
                                clip: true

                                onTextChanged: {
                                    if (root.biometricStage === "error") {
                                        root.resetBiometricVisual();
                                    }
                                }

                                Keys.onEscapePressed: event => {
                                    event.accepted = true;
                                    if (root.biometricOutcome === "success" && root.isBiometricActive) return;
                                    root.cancelRequested();
                                }
                                Keys.onReturnPressed: event => {
                                    event.accepted = true;
                                    root.submitCurrentPassword();
                                }
                                Keys.onEnterPressed: event => {
                                    event.accepted = true;
                                    root.submitCurrentPassword();
                                }

                                Text {
                                    anchors.fill: parent
                                    verticalAlignment: Text.AlignVCenter
                                    visible: passwordInput.text.length === 0
                                    text: I18n.t("polkitPasswordPlaceholder")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    color: Theme.muted
                                }
                            }
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.maximumWidth: 396
                        text: root.errorText.length > 0
                            ? root.errorText
                            : (root.statusInfoText.length > 0 ? root.statusInfoText : I18n.t("polkitPasswordHint"))
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: root.errorText.length > 0 ? Theme.powerOff : Theme.muted
                        wrapMode: Text.Wrap
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        Item { Layout.fillWidth: true }

                        Rectangle {
                            implicitWidth: Math.max(88, cancelLabel.implicitWidth + 24)
                            height: 34
                            radius: 10
                            color: cancelMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 1
                            border.color: Theme.surfaceBorder

                            Text {
                                id: cancelLabel
                                anchors.centerIn: parent
                                text: I18n.t("polkitCancel")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: Theme.fg
                            }

                            MouseArea {
                                id: cancelMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                enabled: !(root.biometricOutcome === "success" && root.isBiometricActive)
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.cancelRequested()
                            }
                        }

                        Rectangle {
                            implicitWidth: Math.max(106, authLabel.implicitWidth + 26)
                            height: 34
                            radius: 10
                            color: root.authBusy
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55)
                                : Theme.accent

                            Text {
                                id: authLabel
                                anchors.centerIn: parent
                                text: I18n.t("polkitAuthenticate")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                font.bold: true
                                color: Theme.bg
                            }

                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                enabled: !root.authBusy && !root.isBiometricActive
                                onClicked: root.submitCurrentPassword()
                            }
                        }
                    }
                }
            }

            // Anel circular de carregamento verde ao redor da digital ao colocar o dedo no sensor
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
        }
    }
}
