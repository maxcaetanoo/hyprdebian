import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

// Controlador de Mídias de Navegadores com estética iPhone Dynamic Island idêntica à MediaScreen (Super + Shift + Space)
Item {
    id: root

    signal closeRequested()

    property var players: []
    property int selectedIndex: 0
    property string selectedBusName: ""
    property real lengthMs: 0
    property real displayPosMs: 0
    property int lastWheelMs: 0

    // Feedback visual sutil ao acionar pelo teclado ou clique
    property bool prevFlash: false
    property bool nextFlash: false
    property bool playFlash: false

    readonly property int playerCount: root.players ? root.players.length : 0
    readonly property var currentPlayer: (root.playerCount > 0 && root.selectedIndex >= 0 && root.selectedIndex < root.playerCount)
        ? root.players[root.selectedIndex]
        : null
    readonly property bool hasPlayer: root.currentPlayer !== null
    readonly property bool currentIsPlaying: root.hasPlayer && root.currentPlayer.status === "Playing"
    readonly property string currentBrowserKey: root.hasPlayer && root.currentPlayer.browserKey
        ? String(root.currentPlayer.browserKey)
        : ""
    readonly property string currentTitle: root.hasPlayer
        ? ((root.currentPlayer.title && String(root.currentPlayer.title).length > 0)
            ? String(root.currentPlayer.title)
            : (root.currentPlayer.displaySource ? String(root.currentPlayer.displaySource) : I18n.t("browserMedia")))
        : ""
    readonly property string currentSubtitle: {
        if (!root.hasPlayer) return "";
        let parts = [];
        if (root.currentPlayer.artist && String(root.currentPlayer.artist).length > 0) {
            parts.push(String(root.currentPlayer.artist));
        } else if (root.currentPlayer.domain && String(root.currentPlayer.domain).length > 0) {
            parts.push(String(root.currentPlayer.domain));
        }
        if (root.currentPlayer.displaySource && String(root.currentPlayer.displaySource).length > 0) {
            parts.push(String(root.currentPlayer.displaySource));
        }
        return parts.join(" • ");
    }
    readonly property string currentArtUrl: (root.hasPlayer && root.currentPlayer.artUrl)
        ? String(root.currentPlayer.artUrl)
        : ""
    readonly property bool canNext: root.hasPlayer && root.currentPlayer.canNext === true
    readonly property bool canPrevious: root.hasPlayer && root.currentPlayer.canPrevious === true

    // Dimensões intrínsecas calculadas dinamicamente pelo conteúdo (Regra 2)
    implicitWidth: 410
    implicitHeight: mainCol.implicitHeight + 32

    focus: true

    function resetAndFocus(): void {
        root.forceActiveFocus();
        if (!statusSyncProc.running) {
            statusSyncProc.running = true;
        }
    }

    function formatTime(ms): string {
        if (!ms || ms < 0 || !isFinite(ms)) return "0:00";
        let totalSec = Math.floor(ms / 1000);
        let mins = Math.floor(totalSec / 60);
        let secs = totalSec % 60;
        return mins + ":" + (secs < 10 ? "0" + secs : String(secs));
    }

    function browserGlyph(key): string {
        if (key === "firefox") return "󰈹";
        if (key === "chrome" || key === "chromium") return "󰊯";
        if (key === "brave") return "󰖟";
        if (key === "edge") return "󰇩";
        if (key === "opera") return "󰀹";
        if (key === "zen") return "󰈹";
        return "󰖟";
    }

    function syncCurrentMetrics(): void {
        let p = root.currentPlayer;
        if (!p) {
            root.lengthMs = 0;
            root.displayPosMs = 0;
            return;
        }
        root.lengthMs = (typeof p.lengthMs === "number" && p.lengthMs > 0) ? p.lengthMs : 0;
        root.displayPosMs = (typeof p.positionMs === "number" && p.positionMs > 0) ? p.positionMs : 0;
    }

    function selectIndex(idx): void {
        if (root.playerCount <= 0) {
            root.selectedIndex = 0;
            root.selectedBusName = "";
            root.syncCurrentMetrics();
            return;
        }
        let clamped = Math.max(0, Math.min(root.playerCount - 1, idx));
        root.selectedIndex = clamped;
        root.selectedBusName = root.players[clamped].busName || "";
        root.syncCurrentMetrics();
    }

    function stepSelection(delta, wrap): void {
        if (root.playerCount <= 1) return;
        let next = root.selectedIndex + delta;
        if (wrap) {
            next = (next % root.playerCount + root.playerCount) % root.playerCount;
        }
        root.selectIndex(next);
    }

    function applyListJson(raw): void {
        let trimmed = (raw || "").trim();
        if (trimmed.length === 0) return;
        try {
            let obj = JSON.parse(trimmed);
            let list = Array.isArray(obj.players) ? obj.players : [];
            let prevBus = root.selectedBusName;
            root.players = list;

            if (list.length === 0) {
                root.selectedIndex = 0;
                root.selectedBusName = "";
                root.syncCurrentMetrics();
                return;
            }

            let nextIdx = 0;
            if (prevBus.length > 0) {
                for (let i = 0; i < list.length; i++) {
                    if (list[i].busName === prevBus) {
                        nextIdx = i;
                        break;
                    }
                }
            } else if (obj.recentBus) {
                for (let i = 0; i < list.length; i++) {
                    if (list[i].busName === obj.recentBus) {
                        nextIdx = i;
                        break;
                    }
                }
            }

            root.selectedIndex = nextIdx;
            root.selectedBusName = list[nextIdx].busName || "";
            root.syncCurrentMetrics();
        } catch (e) {}
    }

    function runBrowserAction(args): void {
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-media"].concat(args);
        actionProc.running = true;
    }

    function togglePlayPause(): void {
        if (!root.hasPlayer || !root.currentPlayer.busName) return;
        root.playFlash = true;
        flashResetTimer.restart();
        root.runBrowserAction(["browser-play-pause", root.currentPlayer.busName]);
    }

    function nextTrack(): void {
        if (!root.hasPlayer || !root.canNext || !root.currentPlayer.busName) return;
        root.nextFlash = true;
        flashResetTimer.restart();
        root.runBrowserAction(["browser-next", root.currentPlayer.busName]);
    }

    function previousTrack(): void {
        if (!root.hasPlayer || !root.canPrevious || !root.currentPlayer.busName) return;
        root.prevFlash = true;
        flashResetTimer.restart();
        root.runBrowserAction(["browser-prev", root.currentPlayer.busName]);
    }

    function handleWheelDelta(angleDeltaY): void {
        if (root.playerCount <= 1 || angleDeltaY === 0) return;
        let now = Date.now();
        if (now - root.lastWheelMs < 70) return;
        root.lastWheelMs = now;
        root.stepSelection(angleDeltaY > 0 ? -1 : 1, true);
    }

    function handleKeyEvent(event): void {
        if (!event) return;
        if (event.key === Qt.Key_Escape) {
            event.accepted = true;
            root.closeRequested();
            return;
        }
        if (event.key === Qt.Key_Up) {
            event.accepted = true;
            root.stepSelection(-1, true);
            return;
        }
        if (event.key === Qt.Key_Down) {
            event.accepted = true;
            root.stepSelection(1, true);
            return;
        }
        if (event.isAutoRepeat) {
            if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter ||
                event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
                event.accepted = true;
            }
            return;
        }
        if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            event.accepted = true;
            root.togglePlayPause();
        } else if (event.key === Qt.Key_Left && root.canPrevious) {
            event.accepted = true;
            root.previousTrack();
        } else if (event.key === Qt.Key_Right && root.canNext) {
            event.accepted = true;
            root.nextTrack();
        }
    }

    Keys.onPressed: event => root.handleKeyEvent(event)

    // Monitoramento D-Bus orientado a eventos (ativo apenas enquanto a tela está visível)
    Process {
        id: watchProc
        command: [Theme.binDir + "/qs-media", "browser-watch"]
        running: root.visible
        stdout: SplitParser {
            onRead: data => {
                root.applyListJson(data);
            }
        }
    }

    Process {
        id: statusSyncProc
        command: [Theme.binDir + "/qs-media", "browser-list"]
        stdout: SplitParser {
            onRead: data => {
                root.applyListJson(data);
            }
        }
    }

    Process {
        id: actionProc
    }

    Timer {
        id: progressTimer
        interval: 1000
        repeat: true
        running: root.visible && root.currentIsPlaying && root.lengthMs > 0
        onTriggered: {
            root.displayPosMs = Math.min(root.lengthMs, root.displayPosMs + 1000);
        }
    }

    Timer {
        id: driftSyncTimer
        interval: 8000
        repeat: true
        running: root.visible && root.currentIsPlaying
        onTriggered: {
            if (!statusSyncProc.running) {
                statusSyncProc.running = true;
            }
        }
    }

    Timer {
        id: flashResetTimer
        interval: 180
        repeat: false
        onTriggered: {
            root.prevFlash = false;
            root.nextFlash = false;
            root.playFlash = false;
        }
    }

    WheelHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onWheel: event => {
            root.handleWheelDelta(event.angleDelta.y);
            event.accepted = true;
        }
    }

    ColumnLayout {
        id: mainCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        anchors.topMargin: 16
        spacing: 10

        // 1. ESTÉTICA IPHONE DYNAMIC ISLAND: Capa grande arredondada + Título e Fonte/Canal
        RowLayout {
            visible: root.hasPlayer
            Layout.fillWidth: true
            spacing: 14

            Rectangle {
                id: artCard
                Layout.preferredWidth: 92
                Layout.preferredHeight: 92
                radius: 18
                color: Theme.surfaceHover
                border.width: 1
                border.color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                Layout.alignment: Qt.AlignVCenter

                RoundedImage {
                    id: albumArtImg
                    anchors.fill: parent
                    anchors.margins: 1
                    radius: 17
                    source: root.currentArtUrl
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    sourceSize: Qt.size(240, 240)
                }

                Text {
                    anchors.centerIn: parent
                    visible: albumArtImg.status !== Image.Ready
                    text: root.browserGlyph(root.currentBrowserKey)
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 32
                    color: Theme.fg
                    opacity: 0.38
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.togglePlayPause()
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 4

                Text {
                    Layout.fillWidth: true
                    text: root.currentTitle
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 15
                    color: Theme.fg
                    maximumLineCount: 2
                    wrapMode: Text.Wrap
                    elide: Text.ElideRight
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.currentSubtitle.length > 0
                    text: root.currentSubtitle
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 12
                    color: Theme.muted
                    elide: Text.ElideRight
                }
            }

            // Indicador discreto do navegador no canto superior direito (clicar alterna se houver mais de 1 player)
            Item {
                Layout.preferredWidth: 26
                Layout.preferredHeight: 26
                Layout.alignment: Qt.AlignTop

                Text {
                    anchors.centerIn: parent
                    text: root.browserGlyph(root.currentBrowserKey)
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    color: (cornerMouse.containsMouse || root.currentIsPlaying) ? Theme.accent : Theme.fg
                    opacity: root.currentIsPlaying ? 1.0 : 0.38

                    Behavior on opacity { NumberAnimation { duration: 150 } }
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: cornerMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: root.playerCount > 1 ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: {
                        if (root.playerCount > 1) {
                            root.stepSelection(1, true);
                        }
                    }
                }
            }
        }

        // 2. BARRA DE PROGRESSO + CONTROLES CENTRAIS COMPACTOS ESTILO iPHONE
        ColumnLayout {
            visible: root.hasPlayer
            Layout.fillWidth: true
            spacing: 4

            ColumnLayout {
                visible: root.lengthMs > 0
                Layout.fillWidth: true
                spacing: 2

                Item {
                    id: progressArea
                    Layout.fillWidth: true
                    Layout.preferredHeight: 14

                    readonly property real progressRatio: root.lengthMs > 0
                        ? Math.max(0.0, Math.min(1.0, root.displayPosMs / root.lengthMs))
                        : 0.0

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        height: 4
                        radius: 2
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16)

                        Rectangle {
                            width: parent.width * progressArea.progressRatio
                            height: parent.height
                            radius: parent.radius
                            color: Theme.accent
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true

                    Text {
                        text: root.formatTime(root.displayPosMs)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.muted
                    }

                    Item { Layout.fillWidth: true }

                    Text {
                        text: "-" + root.formatTime(Math.max(0, root.lengthMs - root.displayPosMs))
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.muted
                    }
                }
            }

            // Controles centrais limpos (Play/Pause sempre visível; Anterior/Próxima só quando o site suportar via MPRIS)
            RowLayout {
                Layout.fillWidth: true
                spacing: 22

                Item { Layout.fillWidth: true }

                Rectangle {
                    visible: root.canPrevious
                    Layout.preferredWidth: 42
                    Layout.preferredHeight: 34
                    radius: 17
                    color: (root.prevFlash || prevMouse.containsMouse) ? Theme.surfaceHover : "transparent"

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: "󰒮"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 22
                        renderType: Text.CurveRendering
                        color: root.prevFlash ? Theme.accent : Theme.fg

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    MouseArea {
                        id: prevMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.previousTrack()
                    }
                }

                Rectangle {
                    Layout.preferredWidth: 46
                    Layout.preferredHeight: 36
                    radius: 18
                    color: (root.playFlash || playMouse.containsMouse) ? Theme.surfaceHover : "transparent"

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: root.currentIsPlaying ? "󰏤" : "󰐊"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 28
                        renderType: Text.CurveRendering
                        color: root.playFlash ? Theme.accent : Theme.fg

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    MouseArea {
                        id: playMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.togglePlayPause()
                    }
                }

                Rectangle {
                    visible: root.canNext
                    Layout.preferredWidth: 42
                    Layout.preferredHeight: 34
                    radius: 17
                    color: (root.nextFlash || nextMouse.containsMouse) ? Theme.surfaceHover : "transparent"

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: "󰒭"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 22
                        renderType: Text.CurveRendering
                        color: root.nextFlash ? Theme.accent : Theme.fg

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    MouseArea {
                        id: nextMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.nextTrack()
                    }
                }

                Item { Layout.fillWidth: true }
            }
        }

        // 3. SELETOR DISCRETO DE MÚLTIPLOS NAVEGADORES (visível apenas quando houver 2+ players ativos)
        Row {
            visible: root.playerCount > 1
            Layout.alignment: Qt.AlignHCenter
            spacing: 6

            Repeater {
                model: root.players

                delegate: Rectangle {
                    required property var modelData
                    required property int index

                    readonly property bool isCurrent: index === root.selectedIndex
                    readonly property string chipLabel: (modelData.displaySource && String(modelData.displaySource).length > 0)
                        ? String(modelData.displaySource)
                        : ((modelData.domain && String(modelData.domain).length > 0) ? String(modelData.domain) : String(index + 1))

                    width: Math.min(110, chipRow.implicitWidth + 14)
                    height: 22
                    radius: 11
                    color: isCurrent
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
                        : (chipMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06))
                    border.width: isCurrent ? 1 : 0
                    border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)

                    Behavior on color { ColorAnimation { duration: 140 } }

                    Row {
                        id: chipRow
                        anchors.centerIn: parent
                        spacing: 5

                        Text {
                            text: root.browserGlyph(modelData.browserKey)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: isCurrent ? Theme.accent : Theme.muted
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Text {
                            text: chipLabel
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: isCurrent
                            font.pixelSize: 10
                            color: isCurrent ? Theme.fg : Theme.muted
                            maximumLineCount: 1
                            elide: Text.ElideRight
                            width: Math.min(72, implicitWidth)
                            anchors.verticalCenter: parent.verticalCenter
                        }
                    }

                    MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.selectIndex(index)
                    }
                }
            }
        }

        // 4. ESTADO INATIVO (idêntico à MediaScreen quando não há mídia ativa)
        RowLayout {
            visible: !root.hasPlayer
            Layout.fillWidth: true
            spacing: 14

            Rectangle {
                Layout.preferredWidth: 52
                Layout.preferredHeight: 52
                radius: 14
                color: Theme.surfaceHover
                border.width: 1
                border.color: Theme.surfaceBorder

                Text {
                    anchors.centerIn: parent
                    text: "󰖟"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 24
                    color: Theme.muted
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Text {
                    Layout.fillWidth: true
                    text: I18n.t("browserMediaEmpty")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 13
                    color: Theme.fg
                    elide: Text.ElideRight
                }

                Text {
                    Layout.fillWidth: true
                    text: I18n.t("browserMediaEmptyHint")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.muted
                    elide: Text.ElideRight
                }
            }
        }
    }
}
