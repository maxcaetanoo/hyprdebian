import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import ".."
import "../i18n"

// Tela modal de Extração de Cor do Sistema (Conta-Gotas / Eyedropper Multi-Monitor)
// - Instancia uma superfície transparente por monitor seguindo automaticamente a tela e o workspace onde está o cursor
// - Backend nativo em C (~/.local/bin/qs-colorpick) lê pixels em <0.05ms para a lupa 9x9 ao vivo
//   e captura o pixel exato em tempo real no clique via grim.
Scope {
    id: root

    readonly property bool isActive: StickyNotesStore.isColorPickerActive

    property string activeMonitorName: ""
    property bool isCapturingSnapshot: false
    property bool isPicking: false
    property bool hasFrame: false
    property real cursorX: 960
    property real cursorY: 540
    property string sampledHex: "#89b4fa"
    property color sampledColor: "#89b4fa"
    property var loupeGrid: []
    property int lastSampleMs: 0
    property string cursorProbeRaw: ""

    function findScreenByName(monName): var {
        let screens = Quickshell.screens;
        if (!screens || screens.length === 0) return null;
        if (monName && monName.length > 0) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i] && screens[i].name === monName) return screens[i];
            }
        }
        return screens[0];
    }

    function resolveFallbackMonitorName(): string {
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
            return Hyprland.focusedMonitor.name;
        }
        let screens = Quickshell.screens;
        if (screens && screens.length > 0 && screens[0]) {
            return screens[0].name;
        }
        return "eDP-1";
    }

    function ensureHyprMonitorFocus(monName): void {
        if (!monName || monName.length === 0) return;
        let focused = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) ? Hyprland.focusedMonitor.name : "";
        if (focused !== monName) {
            Hyprland.dispatch("focusmonitor " + monName);
        }
    }

    function activateOnMonitor(monName, localX, localY, delayMs): void {
        if (!root.isActive || !monName || monName.length === 0) return;
        let scr = root.findScreenByName(monName);
        root.activeMonitorName = monName;
        if (typeof localX === "number" && !isNaN(localX)) {
            root.cursorX = localX;
        } else if (scr) {
            root.cursorX = Math.round(scr.width * 0.5);
        }
        if (typeof localY === "number" && !isNaN(localY)) {
            root.cursorY = localY;
        } else if (scr) {
            root.cursorY = Math.round(scr.height * 0.5);
        }
        root.hasFrame = false;
        root.loupeGrid = [];
        root.ensureHyprMonitorFocus(monName);
        root.requestFreshCapture(delayMs || 16);
    }

    onIsActiveChanged: {
        if (isActive) {
            root.isPicking = false;
            root.hasFrame = false;
            root.loupeGrid = [];
            root.lastSampleMs = 0;
            root.activeMonitorName = root.resolveFallbackMonitorName();
            let scr = root.findScreenByName(root.activeMonitorName);
            if (scr) {
                root.cursorX = Math.round(scr.width * 0.5);
                root.cursorY = Math.round(scr.height * 0.5);
            }
            pickerDaemon.running = false;
            pickerDaemon.running = true;
            root.cursorProbeRaw = "";
            cursorProbeProc.running = false;
            cursorProbeProc.running = true;
        } else {
            captureDelayTimer.stop();
            workspaceSettleTimer.stop();
            pickTriggerTimer.stop();
            cursorProbeProc.running = false;
            root.isCapturingSnapshot = false;
            root.isPicking = false;
            root.hasFrame = false;
            root.activeMonitorName = "";
            if (pickerDaemon.running) {
                pickerDaemon.write("quit\n");
                pickerDaemon.running = false;
            }
        }
    }

    // Detecta o monitor exato sob o ponteiro do mouse ao abrir o conta-gotas
    Process {
        id: cursorProbeProc
        command: ["hyprctl", "cursorpos", "-j"]
        stdout: SplitParser {
            splitMarker: ""
            onRead: data => {
                root.cursorProbeRaw += (data || "");
            }
        }
        onExited: {
            if (!root.isActive) {
                root.cursorProbeRaw = "";
                return;
            }
            let raw = (root.cursorProbeRaw || "").trim();
            root.cursorProbeRaw = "";
            let screens = Quickshell.screens;
            let matched = null;
            let lx = root.cursorX;
            let ly = root.cursorY;

            if (raw.length > 0 && screens && screens.length > 0) {
                try {
                    let pos = JSON.parse(raw);
                    if (pos && typeof pos.x === "number" && typeof pos.y === "number") {
                        for (let i = 0; i < screens.length; i++) {
                            let s = screens[i];
                            if (!s) continue;
                            if (pos.x >= s.x && pos.x < (s.x + s.width) && pos.y >= s.y && pos.y < (s.y + s.height)) {
                                matched = s;
                                lx = pos.x - s.x;
                                ly = pos.y - s.y;
                                break;
                            }
                        }
                    }
                } catch (e) {}
            }

            let targetMon = matched ? matched.name : root.resolveFallbackMonitorName();
            root.activateOnMonitor(targetMon, lx, ly, 32);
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
                || nm === "activespecial" || nm === "activespecialv2") {
                root.scheduleWorkspaceRefresh();
            } else if (nm === "focusedmon" || nm === "focusedmonv2") {
                // Só atualiza se o monitor em foco já for o monitor onde está o cursor
                let focused = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) ? Hyprland.focusedMonitor.name : "";
                if (focused.length > 0 && focused === root.activeMonitorName) {
                    root.scheduleWorkspaceRefresh();
                }
            }
        }
    }

    function scheduleWorkspaceRefresh(): void {
        if (!root.isActive || root.isPicking) return;
        // Limpa o quadro anterior imediatamente para não exibir o papel de parede do workspace antigo durante o slide
        root.hasFrame = false;
        root.loupeGrid = [];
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

    function commitPick(mx, my, monName): void {
        if (!root.isActive || root.isPicking) return;
        root.isPicking = true;
        root.cursorX = mx;
        root.cursorY = my;

        let scr = root.findScreenByName(monName || root.activeMonitorName);
        let ox = (scr && scr.x !== undefined) ? scr.x : 0;
        let oy = (scr && scr.y !== undefined) ? scr.y : 0;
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
            let monName = (root.activeMonitorName && root.activeMonitorName.length > 0)
                ? root.activeMonitorName
                : root.resolveFallbackMonitorName();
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

    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: screenWin
            required property var modelData

            readonly property string monName: (modelData && modelData.name) ? modelData.name : ""
            readonly property bool isActiveCursorScreen: root.isActive
                && (screenWin.monName === root.activeMonitorName || Quickshell.screens.length === 1)

            screen: modelData
            anchors.top: true
            anchors.bottom: true
            anchors.left: true
            anchors.right: true
            color: "transparent"

            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-colorpicker"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: (root.isActive && screenWin.isActiveCursorScreen)
                ? WlrKeyboardFocus.Exclusive
                : WlrKeyboardFocus.None

            visible: root.isActive

            mask: Region {
                item: root.isActive ? pickerStage : emptyMask
            }

            onIsActiveCursorScreenChanged: {
                if (screenWin.isActiveCursorScreen && root.isActive) {
                    Qt.callLater(() => {
                        if (root.isActive && screenWin.isActiveCursorScreen) {
                            pickerStage.forceActiveFocus();
                        }
                    });
                }
            }

            Item {
                id: emptyMask
                width: 0
                height: 0
            }

            // Palco transparente em tela cheia: absorve cliques enquanto acompanha o monitor onde o cursor está
            Item {
                id: pickerStage
                anchors.fill: parent
                focus: root.isActive && screenWin.isActiveCursorScreen

                Keys.onPressed: event => {
                    event.accepted = true;
                    if (event.key === Qt.Key_Escape) {
                        root.cancelPicker();
                    } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        root.commitPick(root.cursorX, root.cursorY, screenWin.monName);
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

                    onEntered: {
                        if (root.isActive && !root.isPicking && screenWin.monName !== root.activeMonitorName) {
                            root.activateOnMonitor(screenWin.monName, pickerMouse.mouseX, pickerMouse.mouseY, 16);
                        }
                    }

                    onPositionChanged: mouse => {
                        if (!root.isActive || root.isPicking) return;
                        if (screenWin.monName !== root.activeMonitorName) {
                            root.activateOnMonitor(screenWin.monName, mouse.x, mouse.y, 16);
                            return;
                        }
                        root.cursorX = mouse.x;
                        root.cursorY = mouse.y;
                        root.requestSample(mouse.x, mouse.y);
                    }

                    onPressed: mouse => {
                        if (!root.isActive || root.isPicking) return;
                        if (mouse.button === Qt.LeftButton) {
                            if (screenWin.monName !== root.activeMonitorName) {
                                root.activateOnMonitor(screenWin.monName, mouse.x, mouse.y, 16);
                                return;
                            }
                            root.commitPick(mouse.x, mouse.y, screenWin.monName);
                        } else if (mouse.button === Qt.RightButton) {
                            root.cancelPicker();
                        }
                    }

                    onWheel: event => {
                        event.accepted = true;
                    }
                }

                // Cursor Conta-Gotas + Lupa 9x9 ao vivo + Pílula HEX (exibidos apenas no monitor atual do cursor)
                Item {
                    id: eyedropperCursor
                    visible: root.isActive && screenWin.isActiveCursorScreen && !root.isCapturingSnapshot && !root.isPicking
                    x: root.cursorX
                    y: root.cursorY
                    z: 20

                    readonly property bool flipLeft: (root.cursorX + 128) > screenWin.width
                    readonly property bool flipUp: (root.cursorY + 128) > screenWin.height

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
                            anchors.horizontalCenterOffset: 1
                            anchors.verticalCenterOffset: 1
                            text: "󰈊"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 20
                            color: "#11111b"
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

                                Connections {
                                    target: root
                                    function onLoupeGridChanged() {
                                        if (screenWin.isActiveCursorScreen && root.isActive) {
                                            loupeCanvas.requestPaint();
                                        }
                                    }
                                }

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

                // Barra discreta de instrução na parte inferior da tela ativa
                Rectangle {
                    visible: root.isActive && screenWin.isActiveCursorScreen && !root.isCapturingSnapshot && !root.isPicking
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
    }
}
