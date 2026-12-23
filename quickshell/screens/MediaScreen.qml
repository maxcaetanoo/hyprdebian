import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

// Controlador de Mídia exclusivo do Spotify com estética iPhone Dynamic Island (Super + Space)
Item {
    id: root

    signal closeRequested()

    property bool embeddedMode: false
    property real embeddedWidth: 336

    // Estado exclusivo do player org.mpris.MediaPlayer2.spotify (ignora qualquer outro aplicativo)
    property bool available: false
    property string playbackStatus: "Stopped"
    property string title: ""
    property string artist: ""
    property string artUrl: ""
    property string trackId: ""
    property real lengthMs: 0
    property real displayPosMs: 0
    property bool canNext: true
    property bool canPrevious: true
    property bool canSeek: false

    readonly property bool isPlaying: root.available && root.playbackStatus === "Playing"

    // Feedback visual sutil ao acionar pelo teclado
    property bool prevFlash: false
    property bool nextFlash: false
    property bool playFlash: false
    property bool isDraggingSeek: false

    // Dimensões intrínsecas calculadas dinamicamente pelo conteúdo (Regra 2)
    implicitWidth: embeddedMode ? embeddedWidth : 410
    implicitHeight: mainCol.implicitHeight + (embeddedMode ? 28 : 32)

    focus: !embeddedMode

    function syncStatus(): void {
        if (!statusSyncProc.running) {
            statusSyncProc.running = true;
        }
    }

    function resetAndFocus(): void {
        if (!embeddedMode) {
            root.forceActiveFocus();
        }
        root.syncStatus();
    }

    Component.onCompleted: {
        if (embeddedMode) {
            root.syncStatus();
        }
    }

    function formatTime(ms): string {
        if (!ms || ms < 0 || !isFinite(ms)) return "0:00";
        let totalSec = Math.floor(ms / 1000);
        let mins = Math.floor(totalSec / 60);
        let secs = totalSec % 60;
        return mins + ":" + (secs < 10 ? "0" + secs : String(secs));
    }

    function applyStateJson(raw): void {
        let trimmed = (raw || "").trim();
        if (trimmed.length === 0) return;
        try {
            let obj = JSON.parse(trimmed);
            root.available = (obj.available === true);
            root.playbackStatus = obj.status ? String(obj.status) : "Stopped";
            root.title = obj.title ? String(obj.title) : "";
            root.artist = obj.artist ? String(obj.artist) : "";
            root.artUrl = obj.artUrl ? String(obj.artUrl) : "";
            root.trackId = obj.trackId ? String(obj.trackId) : "";
            root.lengthMs = (typeof obj.lengthMs === "number" && obj.lengthMs > 0) ? obj.lengthMs : 0;
            if (!root.isDraggingSeek) {
                root.displayPosMs = (typeof obj.positionMs === "number" && obj.positionMs > 0) ? obj.positionMs : 0;
            }
            root.canNext = (obj.canNext !== false);
            root.canPrevious = (obj.canPrevious !== false);
            root.canSeek = (obj.canSeek === true);
        } catch (e) {}
    }

    function runMediaAction(args): void {
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-media"].concat(args);
        actionProc.running = true;
    }

    function togglePlayPause(): void {
        if (!root.available) return;
        root.playFlash = true;
        flashResetTimer.restart();
        root.runMediaAction(["play-pause"]);
    }

    function nextTrack(): void {
        if (!root.available) return;
        root.nextFlash = true;
        flashResetTimer.restart();
        root.runMediaAction(["next"]);
    }

    function previousTrack(): void {
        if (!root.available) return;
        root.prevFlash = true;
        flashResetTimer.restart();
        root.runMediaAction(["prev"]);
    }

    function seekToMs(ms): void {
        if (!root.available || !root.canSeek || root.lengthMs <= 0) return;
        let clamped = Math.max(0, Math.min(root.lengthMs, Math.round(ms)));
        root.displayPosMs = clamped;
        root.runMediaAction(["set-pos", String(clamped)]);
    }

    function openSpotifyApp(): void {
        root.runMediaAction(["open-app"]);
        root.closeRequested();
    }

    function handleKeyEvent(event): void {
        if (!event) return;
        if (event.key === Qt.Key_Escape) {
            event.accepted = true;
            root.closeRequested();
            return;
        }
        if (event.isAutoRepeat) {
            if (event.key === Qt.Key_Space || event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
                event.accepted = true;
            }
            return;
        }
        if (event.key === Qt.Key_Space) {
            event.accepted = true;
            root.togglePlayPause();
        } else if (event.key === Qt.Key_Left) {
            event.accepted = true;
            root.previousTrack();
        } else if (event.key === Qt.Key_Right) {
            event.accepted = true;
            root.nextTrack();
        } else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !root.available) {
            event.accepted = true;
            root.openSpotifyApp();
        }
    }

    Keys.onPressed: event => root.handleKeyEvent(event)

    // Monitoramento orientado a eventos DBus (inicia apenas com a tela visível)
    Process {
        id: watchProc
        command: [Theme.binDir + "/qs-media", "watch"]
        running: root.visible
        stdout: SplitParser {
            onRead: data => {
                root.applyStateJson(data);
            }
        }
    }

    Process {
        id: statusSyncProc
        command: [Theme.binDir + "/qs-media", "status"]
        stdout: SplitParser {
            onRead: data => {
                root.applyStateJson(data);
            }
        }
    }

    Process {
        id: actionProc
    }

    // Atualiza o progresso localmente apenas enquanto visível e tocando (economia Intel UHD 620)
    Timer {
        id: progressTimer
        interval: 1000
        repeat: true
        running: root.visible && root.isPlaying && !root.isDraggingSeek && root.lengthMs > 0
        onTriggered: {
            root.displayPosMs = Math.min(root.lengthMs, root.displayPosMs + 1000);
        }
    }

    Timer {
        id: driftSyncTimer
        interval: 8000
        repeat: true
        running: root.visible && root.isPlaying && !root.isDraggingSeek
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

    ColumnLayout {
        id: mainCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: root.embeddedMode ? 14 : 20
        anchors.rightMargin: root.embeddedMode ? 14 : 20
        anchors.topMargin: root.embeddedMode ? 14 : 16
        spacing: 10

        // 1. ESTÉTICA IPHONE DYNAMIC ISLAND: Capa grande arredondada + Nome da música e Artista
        RowLayout {
            visible: root.available
            Layout.fillWidth: true
            spacing: 14

            // Capa arredondada via RoundedImage nativo em CPU (100% compatível com software e OpenGL)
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
                    source: (root.available && root.artUrl.length > 0) ? root.artUrl : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    sourceSize: Qt.size(240, 240)
                }

                Text {
                    anchors.centerIn: parent
                    visible: albumArtImg.status !== Image.Ready
                    text: "󰓇"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 32
                    color: Theme.fg
                    opacity: 0.38
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openSpotifyApp()
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 4

                Text {
                    Layout.fillWidth: true
                    text: root.title.length > 0 ? root.title : I18n.t("spotifyMedia")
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
                    visible: root.artist.length > 0
                    text: root.artist
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 12
                    color: Theme.muted
                    elide: Text.ElideRight
                }
            }

            // Indicador discreto do Spotify no canto superior direito (estilo Dynamic Island)
            Item {
                Layout.preferredWidth: 26
                Layout.preferredHeight: 26
                Layout.alignment: Qt.AlignTop

                Text {
                    anchors.centerIn: parent
                    text: "󰓇"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    color: (spotifyCornerMouse.containsMouse || root.isPlaying) ? Theme.accent : Theme.fg
                    opacity: root.isPlaying ? 1.0 : 0.38

                    Behavior on opacity { NumberAnimation { duration: 150 } }
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: spotifyCornerMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openSpotifyApp()
                }
            }
        }

        // 2. BARRA DE PROGRESSO + CONTROLES CENTRAIS COMPACTOS ESTILO iPHONE
        ColumnLayout {
            visible: root.available
            Layout.fillWidth: true
            spacing: 4

            ColumnLayout {
                visible: root.lengthMs > 0
                Layout.fillWidth: true
                spacing: 2

                Item {
                    id: seekArea
                    Layout.fillWidth: true
                    Layout.preferredHeight: 14

                    readonly property real progressRatio: root.lengthMs > 0
                        ? Math.max(0.0, Math.min(1.0, root.displayPosMs / root.lengthMs))
                        : 0.0

                    Rectangle {
                        id: seekTrack
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        height: (seekMouse.containsMouse || root.isDraggingSeek) ? 6 : 4
                        radius: height / 2
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16)

                        Behavior on height { NumberAnimation { duration: 120 } }

                        Rectangle {
                            width: parent.width * seekArea.progressRatio
                            height: parent.height
                            radius: parent.radius
                            color: Theme.accent
                        }
                    }

                    Rectangle {
                        width: 10
                        height: 10
                        radius: 5
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                        x: Math.max(0, Math.min(seekArea.width - width, seekTrack.width * seekArea.progressRatio - width / 2))
                        visible: root.canSeek && (seekMouse.containsMouse || root.isDraggingSeek)
                    }

                    MouseArea {
                        id: seekMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: root.canSeek ? Qt.PointingHandCursor : Qt.ArrowCursor

                        function jumpToX(mx): void {
                            if (!root.canSeek || width <= 0 || root.lengthMs <= 0) return;
                            let ratio = Math.max(0.0, Math.min(1.0, mx / width));
                            root.displayPosMs = ratio * root.lengthMs;
                        }

                        onPressed: mouse => {
                            if (!root.canSeek) return;
                            root.isDraggingSeek = true;
                            jumpToX(mouse.x);
                        }
                        onPositionChanged: mouse => {
                            if (pressed && root.isDraggingSeek) {
                                jumpToX(mouse.x);
                            }
                        }
                        onReleased: mouse => {
                            if (root.isDraggingSeek) {
                                jumpToX(mouse.x);
                                root.isDraggingSeek = false;
                                root.seekToMs(root.displayPosMs);
                            }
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

            // Controles centrais limpos bem próximos à barra (Anterior [←], Play/Pause [Espaço], Próxima [→])
            RowLayout {
                Layout.fillWidth: true
                spacing: 22

                Item { Layout.fillWidth: true }

                // Faixa Anterior (Seta Esquerda)
                Rectangle {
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
                        opacity: root.canPrevious ? 1.0 : 0.35

                        Behavior on opacity { NumberAnimation { duration: 150 } }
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

                // Play / Pause (Espaço)
                Rectangle {
                    Layout.preferredWidth: 46
                    Layout.preferredHeight: 36
                    radius: 18
                    color: (root.playFlash || playMouse.containsMouse) ? Theme.surfaceHover : "transparent"

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: root.isPlaying ? "󰏤" : "󰐊"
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

                // Próxima Faixa (Seta Direita)
                Rectangle {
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
                        opacity: root.canNext ? 1.0 : 0.35

                        Behavior on opacity { NumberAnimation { duration: 150 } }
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

        // 4. ESTADO INATIVO (Apenas quando o Spotify não estiver ativo)
        RowLayout {
            visible: !root.available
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
                    text: "󰓇"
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
                    text: I18n.t("spotifyNotRunning")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 13
                    color: Theme.fg
                    elide: Text.ElideRight
                }

                Text {
                    Layout.fillWidth: true
                    text: I18n.t("spotifyMedia")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.muted
                    elide: Text.ElideRight
                }
            }

            Rectangle {
                Layout.preferredWidth: Math.max(92, openBtnText.implicitWidth + 20)
                Layout.preferredHeight: 30
                radius: 15
                color: openSpotifyMouse.containsMouse ? Qt.lighter(Theme.accent, 1.12) : Theme.accent

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    id: openBtnText
                    anchors.centerIn: parent
                    text: I18n.t("openSpotify")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                    color: Theme.bg
                }

                MouseArea {
                    id: openSpotifyMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openSpotifyApp()
                }
            }
        }
    }
}
