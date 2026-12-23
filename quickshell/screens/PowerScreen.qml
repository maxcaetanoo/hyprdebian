import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    signal closeRequested()

    // 4 botões de 32px + 3 espaçamentos de 12px + 32px de respiro lateral (16px em cada lado)
    // Cálculo intrínseco matemático conforme a Regra 2 do GEMINI.md: 32*4 + 12*3 + 32 = 196
    implicitWidth: 196
    implicitHeight: 38

    // Índice selecionado via teclado (0: Desligar, 1: Reiniciar, 2: Bloquear Tela, 3: Sair da Sessão)
    property int selectedIndex: 0

    // Foco prioritário de teclado
    focus: true

    // Estado de animação escalonada estilo iOS (Staggered Spring Pop-in)
    property bool introActive: false
    property int focusAttempts: 0

    function resetAndFocus() {
        root.selectedIndex = 0;
        root.introActive = false;
        btnShutdown.itemReady = false;
        btnReboot.itemReady = false;
        btnLock.itemReady = false;
        btnLogout.itemReady = false;
        root.focusAttempts = 0;
        root.forceActiveFocus();
        if (!root.activeFocus) {
            focusWatcherTimer.restart();
        }
        introTimer.restart();
    }

    Component.onCompleted: {
        root.resetAndFocus();
    }

    onActiveFocusChanged: {
        if (activeFocus) focusWatcherTimer.stop();
    }

    // Timer de retenção de foco temporário com limite de tentativas (evita loops em segundo plano)
    Timer {
        id: focusWatcherTimer
        interval: 35
        repeat: true
        running: false
        onTriggered: {
            root.focusAttempts++;
            root.forceActiveFocus();
            if (root.activeFocus || root.focusAttempts >= 8) {
                stop();
            }
        }
    }

    Timer {
        id: introTimer
        interval: 10
        repeat: false
        onTriggered: root.introActive = true
    }

    // Backend nativo em C (~/.local/bin/qs-session)
    Process {
        id: sessionProc
    }

    // Timer de tolerância (100ms) para feedback tátil antes de recolher a interface
    Timer {
        id: closeDelayTimer
        interval: 100
        repeat: false
        onTriggered: root.closeRequested()
    }

    function executeOption(index) {
        let action = "";
        switch (index) {
            case 0: action = "shutdown"; break;
            case 1: action = "reboot"; break;
            case 2: action = "lock"; break;
            case 3: action = "logout"; break;
        }
        if (action.length > 0) {
            sessionProc.command = [Theme.binDir + "/qs-session", action];
            sessionProc.startDetached();
            closeDelayTimer.restart();
        }
    }

    // Navegação via Teclado responsiva entre as 4 opções
    Keys.onLeftPressed: {
        root.selectedIndex = (root.selectedIndex + 3) % 4;
    }

    Keys.onRightPressed: {
        root.selectedIndex = (root.selectedIndex + 1) % 4;
    }

    Keys.onReturnPressed: root.executeOption(root.selectedIndex)
    Keys.onEnterPressed: root.executeOption(root.selectedIndex)
    Keys.onSpacePressed: root.executeOption(root.selectedIndex)

    Keys.onEscapePressed: {
        root.closeRequested();
    }

    // Linha contendo os 3 botões de ação centralizados
    Row {
        id: buttonRow
        anchors.centerIn: parent
        spacing: 12

        // 1. DESLIGAR (Vermelho)
        Item {
            id: btnShutdown
            width: 32
            height: 32

            readonly property bool isCurrent: root.selectedIndex === 0 || hoverShutdown.hovered
            readonly property color activeColor: Theme.powerOff
            property bool isPressed: false

            property bool itemReady: false
            Timer {
                interval: 0
                running: root.introActive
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
                onHoveredChanged: if (hovered) root.selectedIndex = 0
            }

            TapHandler {
                onPressedChanged: btnShutdown.isPressed = pressed
                onTapped: root.executeOption(0)
            }
        }

        // 2. REINICIAR (Verde)
        Item {
            id: btnReboot
            width: 32
            height: 32

            readonly property bool isCurrent: root.selectedIndex === 1 || hoverReboot.hovered
            readonly property color activeColor: Theme.reboot
            property bool isPressed: false

            property bool itemReady: false
            Timer {
                interval: 25
                running: root.introActive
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
                onHoveredChanged: if (hovered) root.selectedIndex = 1
            }

            TapHandler {
                onPressedChanged: btnReboot.isPressed = pressed
                onTapped: root.executeOption(1)
            }
        }

        // 3. BLOQUEAR TELA (Amarelo / Lock)
        Item {
            id: btnLock
            width: 32
            height: 32

            readonly property bool isCurrent: root.selectedIndex === 2 || hoverLock.hovered
            readonly property color activeColor: Theme.lock
            property bool isPressed: false

            property bool itemReady: false
            Timer {
                interval: 50
                running: root.introActive
                onTriggered: btnLock.itemReady = true
            }

            Text {
                anchors.centerIn: parent
                text: ""
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 16
                font.bold: true
                renderType: Text.CurveRendering

                opacity: btnLock.itemReady ? 1.0 : 0.0
                scale: !btnLock.itemReady ? 0.35 : (btnLock.isPressed ? 0.90 : (btnLock.isCurrent ? 1.25 : 1.0))
                color: btnLock.isCurrent ? btnLock.activeColor : Theme.muted

                Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 280; easing.type: Easing.OutBack; easing.overshoot: 1.35 } }
                Behavior on color { ColorAnimation { duration: 180 } }
            }

            HoverHandler {
                id: hoverLock
                onHoveredChanged: if (hovered) root.selectedIndex = 2
            }

            TapHandler {
                onPressedChanged: btnLock.isPressed = pressed
                onTapped: root.executeOption(2)
            }
        }

        // 4. SAIR DA SESSÃO (Azul)
        Item {
            id: btnLogout
            width: 32
            height: 32

            readonly property bool isCurrent: root.selectedIndex === 3 || hoverLogout.hovered
            readonly property color activeColor: Theme.logout
            property bool isPressed: false

            property bool itemReady: false
            Timer {
                interval: 75
                running: root.introActive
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
                onHoveredChanged: if (hovered) root.selectedIndex = 3
            }

            TapHandler {
                onPressedChanged: btnLogout.isPressed = pressed
                onTapped: root.executeOption(3)
            }
        }
    }
}
