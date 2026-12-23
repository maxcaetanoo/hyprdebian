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

    // Índice de foco de navegação via teclado
    // 0 = Temporizador (0s/3s/5s)
    // 1 = Tela Inteira
    // 2 = Área de Seleção
    // 3 = Cabeçalho de Janelas (Expandir/Recolher)
    // 4 = Selecionar Janela na Tela (Cursor)
    // 5..N = Janelas específicas abertas
    property int focusIndex: 1

    // Estado do Temporizador (0 = Imediato, 3 = 3s, 5 = 5s)
    property int selectedDelay: 0

    // Verificação de Programas / Dependências
    property bool depsChecked: false
    property bool depsReady: true
    property var missingDeps: []

    // Lista de Janelas Abertas
    property var openWindows: []
    property bool isWindowListExpanded: true

    readonly property int totalFocusItems: {
        let count = 4; // 0: Timer, 1: Full, 2: Area, 3: WinHeader
        if (root.isWindowListExpanded) {
            count += 1; // 4: Slurp Window
            count += root.openWindows.length; // 5..N: Janelas
        }
        return count;
    }

    Keys.onEscapePressed: {
        root.backRequested();
    }

    Keys.onUpPressed: {
        if (root.focusIndex > 0) {
            root.focusIndex--;
        } else {
            root.focusIndex = root.totalFocusItems - 1;
        }
    }

    Keys.onDownPressed: {
        if (root.focusIndex < root.totalFocusItems - 1) {
            root.focusIndex++;
        } else {
            root.focusIndex = 0;
        }
    }

    Keys.onLeftPressed: {
        if (root.focusIndex === 0) {
            // Ciclo do temporizador para a esquerda: 5s -> 3s -> 0s
            if (root.selectedDelay === 5) root.selectedDelay = 3;
            else if (root.selectedDelay === 3) root.selectedDelay = 0;
            else root.selectedDelay = 5;
        }
    }

    Keys.onRightPressed: {
        if (root.focusIndex === 0) {
            // Ciclo do temporizador para a direita: 0s -> 3s -> 5s
            if (root.selectedDelay === 0) root.selectedDelay = 3;
            else if (root.selectedDelay === 3) root.selectedDelay = 5;
            else root.selectedDelay = 0;
        }
    }

    Keys.onReturnPressed: root.triggerFocusedAction()
    Keys.onEnterPressed: root.triggerFocusedAction()
    Keys.onSpacePressed: root.triggerFocusedAction()

    function triggerFocusedAction() {
        if (root.focusIndex === 0) {
            // Alterna temporizador
            if (root.selectedDelay === 0) root.selectedDelay = 3;
            else if (root.selectedDelay === 3) root.selectedDelay = 5;
            else root.selectedDelay = 0;
        } else if (root.focusIndex === 1) {
            root.takeScreenshot("full", "");
        } else if (root.focusIndex === 2) {
            root.takeScreenshot("area", "");
        } else if (root.focusIndex === 3) {
            root.isWindowListExpanded = !root.isWindowListExpanded;
        } else if (root.focusIndex === 4) {
            root.takeScreenshot("window", "");
        } else {
            let winIdx = root.focusIndex - 5;
            if (winIdx >= 0 && winIdx < root.openWindows.length) {
                let win = root.openWindows[winIdx];
                root.takeScreenshot("window", win.address || win.geom);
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
        if (!checkProc.running) checkProc.running = true;
        if (!windowsProc.running) windowsProc.running = true;
    }

    function takeScreenshot(type, geom) {
        let args = [Theme.binDir + "/qs-screen", "screenshot", type];
        if (geom && geom.length > 0) {
            args.push(geom);
        }
        args.push(root.selectedDelay.toString());
        actionProc.command = args;
        actionProc.startDetached();
        closeDelayTimer.restart();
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

    // Processo de verificação de ferramentas instaladas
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
                        root.depsReady = !!parsed.screenshotReady;
                        root.missingDeps = parsed.missing || [];
                    } catch(e) {}
                }
            }
        }
    }

    // Processo de listagem de janelas abertas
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
                text: I18n.t("screenshot")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // ----------------------------------------------------------
        // 2. BANNER DE DEPENDÊNCIAS (Alerta se faltar programa)
        // ----------------------------------------------------------
        Rectangle {
            visible: root.depsChecked && !root.depsReady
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
        // 3. SELETOR DE TEMPORIZADOR ESTILO IPHONE (Segmented Control)
        // ----------------------------------------------------------
        Rectangle {
            id: timerBar
            width: parent.width
            height: 34
            radius: 10
            color: Qt.rgba(1, 1, 1, 0.05)
            border.width: (root.focusIndex === 0) ? 1.5 : 0
            border.color: (root.focusIndex === 0) ? Theme.accent : "transparent"

            Behavior on border.color { ColorAnimation { duration: 150 } }

            Row {
                anchors.fill: parent
                anchors.margins: 3
                spacing: 3

                // Opção 0s
                Rectangle {
                    width: (parent.width - 6) / 3
                    height: parent.height
                    radius: 8
                    color: root.selectedDelay === 0 ? Theme.accent : (d0Mouse.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent")

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: I18n.t("captureImmediate")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: root.selectedDelay === 0
                        color: root.selectedDelay === 0 ? Theme.bg : Theme.fg
                    }

                    MouseArea {
                        id: d0Mouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.focusIndex = 0;
                            root.selectedDelay = 0;
                        }
                    }
                }

                // Opção 3s
                Rectangle {
                    width: (parent.width - 6) / 3
                    height: parent.height
                    radius: 8
                    color: root.selectedDelay === 3 ? Theme.accent : (d3Mouse.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent")

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: I18n.t("capture3s")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: root.selectedDelay === 3
                        color: root.selectedDelay === 3 ? Theme.bg : Theme.fg
                    }

                    MouseArea {
                        id: d3Mouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.focusIndex = 0;
                            root.selectedDelay = 3;
                        }
                    }
                }

                // Opção 5s
                Rectangle {
                    width: (parent.width - 6) / 3
                    height: parent.height
                    radius: 8
                    color: root.selectedDelay === 5 ? Theme.accent : (d5Mouse.containsMouse ? Qt.rgba(1, 1, 1, 0.08) : "transparent")

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: I18n.t("capture5s")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: root.selectedDelay === 5
                        color: root.selectedDelay === 5 ? Theme.bg : Theme.fg
                    }

                    MouseArea {
                        id: d5Mouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.focusIndex = 0;
                            root.selectedDelay = 5;
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 4. OPÇÃO 1: TELA INTEIRA (Card Estilo iOS)
        // ----------------------------------------------------------
        Rectangle {
            id: fullCard
            width: parent.width
            height: 42
            radius: 12
            color: (root.focusIndex === 1)
                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                : (fullMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(1, 1, 1, 0.04))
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
                        text: "󰹑" // nf-md-monitor_screenshot
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 16
                        color: (root.focusIndex === 1) ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: I18n.t("captureFullScreen")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            MouseArea {
                id: fullMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.focusIndex = 1;
                    root.takeScreenshot("full", "");
                }
            }
        }

        // ----------------------------------------------------------
        // 5. OPÇÃO 2: ÁREA DE SELEÇÃO (Card Estilo iOS)
        // ----------------------------------------------------------
        Rectangle {
            id: areaCard
            width: parent.width
            height: 42
            radius: 12
            color: (root.focusIndex === 2)
                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                : (areaMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(1, 1, 1, 0.04))
            border.width: (root.focusIndex === 2) ? 1.5 : 1
            border.color: (root.focusIndex === 2) ? Theme.accent : Qt.rgba(255, 255, 255, 0.06)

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
                        text: "󰩭" // nf-md-select_drag
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 16
                        color: (root.focusIndex === 2) ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: I18n.t("captureArea")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            MouseArea {
                id: areaMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.focusIndex = 2;
                    root.takeScreenshot("area", "");
                }
            }
        }

        // ----------------------------------------------------------
        // 6. OPÇÃO 3: ESCOLHER JANELA (Container Estilo iOS)
        // ----------------------------------------------------------
        Rectangle {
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
                    color: (root.focusIndex === 3)
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                        : (winHeaderMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: (root.focusIndex === 3) ? 1.5 : 0
                    border.color: (root.focusIndex === 3) ? Theme.accent : "transparent"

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
                            text: I18n.t("chooseWindow")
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
                            root.focusIndex = 3;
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
                    color: (root.focusIndex === 4)
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.15)
                        : (slurpMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: (root.focusIndex === 4) ? 1.5 : 0
                    border.color: (root.focusIndex === 4) ? Theme.accent : "transparent"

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
                            root.focusIndex = 4;
                            root.takeScreenshot("window", "");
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
                            readonly property int myFocusIndex: 5 + index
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
                                    root.takeScreenshot("window", modelData.address || modelData.geom);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
