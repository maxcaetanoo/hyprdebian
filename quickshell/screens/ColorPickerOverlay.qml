import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import ".."
import "../i18n"

// Tela modal de Extração de Cor do Sistema (Conta-Gotas / Eyedropper)
// - Transparente ao vivo sobre TODOS os workspaces (WlrLayer.Overlay + Exclusive):
//   permite trocar de workspace (ex: Super+1/2/3/4) mantendo bloqueio total de cliques nas janelas!
// - Backend nativo em C (~/.local/bin/qs-colorpick) lê pixels em <0.05ms para a lupa 9x9 ao vivo
//   e captura o pixel exato em tempo real no clique via grim.
PanelWindow {
    id: root

    readonly property bool isActive: StickyNotesStore.isColorPickerActive

    property bool isCapturingSnapshot: false
    property bool isPicking: false
    property bool hasFrame: false
    property real cursorX: root.width > 0 ? root.width / 2 : 960
    property real cursorY: root.height > 0 ? root.height / 2 : 540
    property string sampledHex: "#89b4fa"
    property color sampledColor: "#89b4fa"
    property var loupeGrid: []
    property int lastSampleMs: 0

    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    color: "transparent"

    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: root.isActive ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    screen: {
        let screens = Quickshell.screens;
        if (!screens || screens.length === 0) return null;
        if (WidgetManager.preferredMonitorName.length > 0) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i].name === WidgetManager.preferredMonitorName) return screens[i];
            }
        }
        for (let i = 0; i < screens.length; i++) {
            if (screens[i].name === "eDP-1") return screens[i];
        }
        return screens[0];
    }

    visible: root.isActive

    mask: Region {
        item: root.isActive ? pickerStage : emptyMask
    }

    onIsActiveChanged: {
        if (isActive) {
            root.isPicking = false;
            root.hasFrame = false;
            root.loupeGrid = [];
            root.lastSampleMs = 0;
            pickerDaemon.running = false;
            pickerDaemon.running = true;
            requestFreshCapture(40);
            Qt.callLater(() => {
                if (root.isActive) pickerStage.forceActiveFocus();
            });
        } else {
            captureDelayTimer.stop();
            workspaceSettleTimer.stop();
            root.isCapturingSnapshot = false;
            root.isPicking = false;
            root.hasFrame = false;
            if (pickerDaemon.running) {
                pickerDaemon.write("quit\n");
                pickerDaemon.running = false;
            }
        }
    }

    // Atualiza o quadro da lupa automaticamente ao mudar de workspace ou special workspace (ex: Super+1/2/3/4)
    Connections {
        target: Hyprland
        function onFocusedWorkspaceChanged() {
            root.scheduleWorkspaceRefresh();
        }
        function onRawEvent(event) {
            if (!event || !event.name) return;
            let nm = event.name;
            if (nm === "workspace" || nm === "workspacev2"
                || nm === "activespecial" || nm === "activespecialv2"
                || nm === "focusedmon" || nm === "focusedmonv2") {
                root.scheduleWorkspaceRefresh();
            }
        }
    }

    function scheduleWorkspaceRefresh(): void {
        if (!root.isActive || root.isPicking) return;
        // Limpa o quadro anterior imediatamente para não exibir o papel de parede do workspace antigo durante o slide
        root.hasFrame = false;
        root.loupeGrid = [];
        loupeCanvas.requestPaint();
        captureDelayTimer.stop();
        // Aguarda a animação workspaceJelly do Hyprland (speed 6.2 = ~620ms) concluir antes de recapturar
        workspaceSettleTimer.interval = WidgetManager.gameModeEnabled ? 120 : 680;
        workspaceSettleTimer.restart();
    }

    function requestFreshCapture(delayMs): void {
        if (!root.isActive) return;
        root.isCapturingSnapshot = true;
        captureDelayTimer.interval = Math.max(16, delayMs || 40);
        captureDelayTimer.restart();
    }

    function requestSample(mx, my): void {
        if (!root.isActive || !root.hasFrame || root.isPicking || !pickerDaemon.running) return;
        let now = Date.now();
        if (now - root.lastSampleMs < 16) return; // Máx ~60Hz (econômico na Intel UHD 620)
        root.lastSampleMs = now;
        pickerDaemon.write("sample " + Math.round(mx) + " " + Math.round(my) + "\n");
    }

    function commitPick(mx, my): void {
        if (!root.isActive || root.isPicking) return;
        root.isPicking = true;
        root.cursorX = mx;
        root.cursorY = my;

        let ox = (root.screen && root.screen.x !== undefined) ? root.screen.x : 0;
        let oy = (root.screen && root.screen.y !== undefined) ? root.screen.y : 0;
        let gx = Math.round(ox + mx);
        let gy = Math.round(oy + my);
        let lx = Math.round(mx);
        let ly = Math.round(my);

        // Oculta visual do conta-gotas por 1 frame para garantir que grim capture o pixel 100% limpo
        pickTriggerTimer.gx = gx;
        pickTriggerTimer.gy = gy;
        pickTriggerTimer.lx = lx;
        pickTriggerTimer.ly = ly;
        pickTriggerTimer.restart();
    }

    function cancelPicker(): void {
        StickyNotesStore.cancelColorPicker();
    }

    Timer {
        id: workspaceSettleTimer
        interval: 680
        repeat: false
        onTriggered: {
            if (root.isActive && !root.isPicking) {
                root.requestFreshCapture(32);
            }
        }
    }

    Timer {
        id: captureDelayTimer
        interval: 40
        repeat: false
        onTriggered: {
            if (!root.isActive || !pickerDaemon.running) return;
            let monName = (root.screen && root.screen.name) ? root.screen.name : "eDP-1";
            pickerDaemon.write("capture " + monName + "\n");
        }
    }

    Timer {
        id: pickTriggerTimer
        interval: 40
        repeat: false
        property int gx: 0
        property int gy: 0
        property int lx: 0
        property int ly: 0
        onTriggered: {
            if (!root.isActive || !pickerDaemon.running) return;
            pickerDaemon.write("pick " + gx + " " + gy + " " + lx + " " + ly + "\n");
        }
    }

    // Microserviço nativo em C (~/.local/bin/qs-colorpick): ativo apenas durante a extração de cor
    Process {
        id: pickerDaemon
        command: [Theme.binDir + "/qs-colorpick"]
        stdinEnabled: true
        running: false

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: line => {
                let trimmed = line.trim();
                if (trimmed.length === 0) return;
                try {
                    let msg = JSON.parse(trimmed);
                    if (msg.type === "ready") {
                        root.isCapturingSnapshot = false;
                        root.hasFrame = Boolean(msg.ok);
                        if (root.hasFrame) {
                            root.lastSampleMs = 0;
                            root.requestSample(root.cursorX, root.cursorY);
                        }
                    } else if (msg.type === "sample" && msg.ok) {
                        if (msg.hex) {
                            root.sampledHex = msg.hex;
                            root.sampledColor = Qt.color(msg.hex);
                        }
                        if (Array.isArray(msg.grid)) {
                            root.loupeGrid = msg.grid;
                            loupeCanvas.requestPaint();
                        }
                    } else if (msg.type === "picked") {
                        if (msg.ok && msg.hex) {
                            StickyNotesStore.finishColorPicker(msg.hex);
                        } else {
                            StickyNotesStore.cancelColorPicker();
                        }
                    }
                } catch (e) {}
            }
        }
    }

    Item {
        id: emptyMask
        width: 0
        height: 0
    }

    // Palco transparente em tela cheia: absorve 100% dos cliques (impede interagir com janelas),
    // enquanto atalhos globais do compositor (Super+1/2/3/4) continuam trocando de workspace!
    Item {
        id: pickerStage
        anchors.fill: parent
        focus: root.isActive

        Keys.onPressed: event => {
            event.accepted = true;
            if (event.key === Qt.Key_Escape) {
                root.cancelPicker();
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                root.commitPick(root.cursorX, root.cursorY);
            } else if (event.key === Qt.Key_R) {
                root.requestFreshCapture(32);
            }
        }

        MouseArea {
            id: pickerMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.BlankCursor
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton

            onPositionChanged: mouse => {
                root.cursorX = mouse.x;
                root.cursorY = mouse.y;
                root.requestSample(mouse.x, mouse.y);
            }

            onPressed: mouse => {
                if (mouse.button === Qt.LeftButton) {
                    root.commitPick(mouse.x, mouse.y);
                } else if (mouse.button === Qt.RightButton) {
                    root.cancelPicker();
                }
            }

            // Rolar o scroll com Super ou diretamente no modo conta-gotas troca de workspace suavemente se desejado
            onWheel: event => {
                event.accepted = true;
            }
        }

        // Cursor Conta-Gotas + Lupa 9x9 ao vivo + Pílula HEX (oculto 1 frame durante captura/pick para não contaminar o pixel)
        Item {
            id: eyedropperCursor
            visible: root.isActive && !root.isCapturingSnapshot && !root.isPicking
            x: root.cursorX
            y: root.cursorY
            z: 20

            readonly property bool flipLeft: (root.cursorX + 128) > root.width
            readonly property bool flipUp: (root.cursorY + 128) > root.height

            // Mira de precisão no pixel exato (centro 100% transparente)
            Rectangle {
                x: -5
                y: -5
                width: 10
                height: 10
                radius: 5
                color: "transparent"
                border.width: 1.5
                border.color: "#ffffff"

                Rectangle {
                    anchors.fill: parent
                    anchors.margins: 1
                    radius: 4
                    color: "transparent"
                    border.width: 1
                    border.color: "#11111b"
                }
            }

            // Ícone Conta-Gotas ancorado na ponta superior direita da mira
            Item {
                x: 4
                y: -25
                width: 24
                height: 24

                Text {
                    anchors.centerIn: parent
                    text: "󰈊"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 20
                    color: "#11111b"
                    x: 1
                    y: 1
                }

                Text {
                    anchors.centerIn: parent
                    text: "󰈊"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 20
                    color: "#ffffff"
                }
            }

            // Lupa ampliada 9x9 + Badge HEX ao vivo
            Column {
                x: eyedropperCursor.flipLeft ? -96 : 22
                y: eyedropperCursor.flipUp ? -108 : 18
                spacing: 6

                Rectangle {
                    width: 74
                    height: 74
                    radius: 37
                    color: Theme.bg
                    border.width: 3
                    border.color: root.sampledColor
                    clip: true

                    Canvas {
                        id: loupeCanvas
                        anchors.fill: parent
                        anchors.margins: 3
                        renderTarget: Canvas.Image

                        onPaint: {
                            let ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            let grid = root.loupeGrid;
                            if (!grid || grid.length < 81) return;

                            ctx.save();
                            ctx.beginPath();
                            ctx.arc(width / 2, height / 2, width / 2, 0, Math.PI * 2);
                            ctx.clip();

                            let cell = width / 9.0;
                            for (let row = 0; row < 9; row++) {
                                for (let col = 0; col < 9; col++) {
                                    ctx.fillStyle = grid[row * 9 + col];
                                    ctx.fillRect(col * cell, row * cell, Math.ceil(cell), Math.ceil(cell));
                                }
                            }

                            // Destaque nítido no pixel central (4, 4)
                            let cx = 4 * cell;
                            let cy = 4 * cell;
                            ctx.strokeStyle = "#ffffff";
                            ctx.lineWidth = 1.6;
                            ctx.strokeRect(cx + 0.5, cy + 0.5, cell - 1, cell - 1);
                            ctx.strokeStyle = "#11111b";
                            ctx.lineWidth = 0.8;
                            ctx.strokeRect(cx - 0.5, cy - 0.5, cell + 1, cell + 1);
                            ctx.restore();
                        }
                    }
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    height: 22
                    width: hexRow.implicitWidth + 14
                    radius: 11
                    color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.92)
                    border.width: 1
                    border.color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.22)

                    Row {
                        id: hexRow
                        anchors.centerIn: parent
                        spacing: 5

                        Rectangle {
                            width: 10
                            height: 10
                            radius: 5
                            color: root.sampledColor
                            border.width: 1
                            border.color: Qt.rgba(0, 0, 0, 0.35)
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Text {
                            text: root.sampledHex.toUpperCase()
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 10
                            color: Theme.fg
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }
                }
            }
        }

        // Barra discreta de instrução na parte inferior da tela
        Rectangle {
            visible: root.isActive && !root.isCapturingSnapshot && !root.isPicking
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 28
            height: 30
            width: hintRow.implicitWidth + 24
            radius: 15
            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.90)
            border.width: 1
            border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)

            Row {
                id: hintRow
                anchors.centerIn: parent
                spacing: 8

                Text {
                    text: "󰈊"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: Theme.accent
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: I18n.t("colorPickerHint")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 11
                    color: Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }
}
