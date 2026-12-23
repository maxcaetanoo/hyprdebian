import QtQuick
import QtQuick.Layouts
import ".."
import "../i18n"

// Conteúdo responsivo compartilhado do Reprodutor Spotify:
// - Modo padrão: capa, metadados, progresso, todos os controles (com estado real de Shuffle e Loop) e botão microfone
// - Modo Lyrics (ativado pelo microfone): cabeçalho encolhido, destaque máximo às letras e barra flutuante auto-ocultável na base sobre as letras
Item {
    id: bodyRoot

    required property bool mediaAvailable
    required property string mediaTitle
    required property string mediaArtist
    required property string mediaArtUrl
    required property int mediaLengthMs
    required property int mediaPosMs
    required property bool isMediaPlaying
    required property bool mediaShuffle
    required property string mediaLoopStatus
    required property bool showLyrics

    required property var lyricsLines
    required property bool hasLyrics
    required property bool lyricsLoading
    required property bool lyricsNotFound

    signal mediaCommandRequested(string cmd)
    signal fetchLyricsRequested(bool force)
    signal toggleLyricsRequested()

    readonly property int pad: (width < 320 || height < 150) ? 8 : 12
    readonly property int topPad: (height < 130 || bodyRoot.showLyrics) ? 10 : 14
    readonly property real innerW: Math.max(120, width - pad * 2)
    readonly property real innerH: Math.max(70, height - topPad - pad)
    readonly property bool isCompactPlayer: innerH < 118
    readonly property bool isLoopActive: bodyRoot.mediaLoopStatus === "Playlist" || bodyRoot.mediaLoopStatus === "Track"

    // Barra flutuante auto-ocultável na base sobre as letras no modo Lyrics
    property bool isLyricsControlsShown: false
    readonly property bool isPointerOverLyricsControls: lyricsBottomSensorHover.hovered || lyricsControlsHover.hovered

    onShowLyricsChanged: {
        if (showLyrics) {
            bodyRoot.isLyricsControlsShown = true;
            lyricsControlsHideTimer.restart();
        } else {
            lyricsControlsHideTimer.stop();
            bodyRoot.isLyricsControlsShown = false;
        }
    }

    onIsPointerOverLyricsControlsChanged: {
        if (!bodyRoot.showLyrics) return;
        if (isPointerOverLyricsControls) {
            lyricsControlsHideTimer.stop();
            bodyRoot.isLyricsControlsShown = true;
        } else {
            lyricsControlsHideTimer.restart();
        }
    }

    Timer {
        id: lyricsControlsHideTimer
        interval: 1200
        repeat: false
        onTriggered: {
            if (!bodyRoot.isPointerOverLyricsControls) {
                bodyRoot.isLyricsControlsShown = false;
            }
        }
    }

    function formatTimeMs(ms): string {
        if (!ms || ms <= 0) return "0:00";
        let totalSec = Math.floor(ms / 1000);
        let min = Math.floor(totalSec / 60);
        let sec = totalSec % 60;
        return min + ":" + (sec < 10 ? "0" : "") + sec;
    }

    function syncLyricsIndex(targetIdx, forceJump): void {
        if (!lyListView || !bodyRoot.lyricsLines || bodyRoot.lyricsLines.length === 0) return;
        let clamped = Math.max(0, Math.min(bodyRoot.lyricsLines.length - 1, targetIdx));
        if (lyListView.currentIndex !== clamped || forceJump) {
            lyListView.currentIndex = clamped;
            lyListView.positionViewAtIndex(clamped, ListView.Center);
        }
    }

    // Fallback: Spotify fechado
    Item {
        anchors.fill: parent
        anchors.margins: bodyRoot.pad
        visible: !bodyRoot.mediaAvailable

        Column {
            anchors.centerIn: parent
            spacing: 8

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: I18n.t("spotifyNotRunning")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                color: Theme.muted
            }

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 6

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: openSpText.implicitWidth + 16
                    height: 26
                    radius: 13
                    color: openSpMouse.containsMouse ? Theme.accent : Theme.surfaceHover
                    border.width: 0

                    Text {
                        id: openSpText
                        anchors.centerIn: parent
                        text: I18n.t("openSpotify")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: openSpMouse.containsMouse ? Theme.bg : Theme.fg
                    }

                    MouseArea {
                        id: openSpMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: bodyRoot.mediaCommandRequested("open-app")
                    }
                }

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 26
                    height: 26
                    radius: 13
                    color: bodyRoot.showLyrics
                        ? (offMicMouse.containsMouse ? Theme.accent : Theme.accentSurface)
                        : (offMicMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: 0
                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: "󰍬"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: bodyRoot.showLyrics
                            ? (offMicMouse.containsMouse ? Theme.bg : Theme.accent)
                            : Theme.fg
                        opacity: bodyRoot.showLyrics ? 1.0 : (offMicMouse.containsMouse ? 0.75 : 0.35)
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                    }

                    MouseArea {
                        id: offMicMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: bodyRoot.toggleLyricsRequested()
                    }
                }
            }
        }
    }

    // =========================================================================
    // VISÃO 1: PLAYER PADRÃO (Modo Lyrics desativado)
    // =========================================================================
    Item {
        id: standardPlayerView
        anchors.fill: parent
        anchors.leftMargin: bodyRoot.pad
        anchors.rightMargin: bodyRoot.pad
        anchors.topMargin: bodyRoot.topPad
        anchors.bottomMargin: bodyRoot.pad
        visible: bodyRoot.mediaAvailable && !bodyRoot.showLyrics

        ColumnLayout {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            height: Math.min(parent.height, implicitHeight)
            spacing: bodyRoot.isCompactPlayer ? 3 : 6

            // Linha superior: Capa + Metadados + Badge Spotify
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: bodyRoot.isCompactPlayer
                    ? 36
                    : Math.max(46, Math.min(68, Math.round(standardPlayerView.height * 0.42)))

                readonly property int artSize: height
                readonly property int topRightReserve: WidgetManager.overlayActive ? 48 : 24

                Row {
                    anchors.fill: parent
                    anchors.rightMargin: parent.topRightReserve
                    spacing: bodyRoot.isCompactPlayer ? 8 : 10

                    Rectangle {
                        width: parent.parent.artSize
                        height: parent.parent.artSize
                        radius: bodyRoot.isCompactPlayer ? 10 : 12
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                        border.width: 0
                        anchors.verticalCenter: parent.verticalCenter

                        RoundedImage {
                            id: artImg
                            anchors.fill: parent
                            radius: parent.radius
                            source: (bodyRoot.mediaAvailable && bodyRoot.mediaArtUrl.length > 0) ? bodyRoot.mediaArtUrl : ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: true
                            sourceSize: Qt.size(240, 240)
                        }

                        Text {
                            anchors.centerIn: parent
                            text: "󰓇"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 15 : 22
                            color: Theme.accent
                            visible: artImg.status !== Image.Ready
                        }
                    }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(40, parent.width - parent.parent.artSize - (bodyRoot.isCompactPlayer ? 8 : 10))
                        spacing: bodyRoot.isCompactPlayer ? 1 : 2

                        RowLayout {
                            width: parent.width
                            spacing: 4

                            Text {
                                Layout.fillWidth: true
                                text: bodyRoot.mediaTitle.length > 0 ? bodyRoot.mediaTitle : "Spotify"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: bodyRoot.isCompactPlayer ? 11 : 12
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                            }

                            Item {
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 16
                                Layout.alignment: Qt.AlignVCenter

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰓇"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    color: spBadgeMouse.containsMouse ? Theme.accent : Theme.muted
                                }

                                MouseArea {
                                    id: spBadgeMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: bodyRoot.mediaCommandRequested("open-app")
                                }
                            }
                        }

                        Text {
                            width: parent.width
                            text: bodyRoot.mediaArtist.length > 0 ? bodyRoot.mediaArtist : I18n.t("spotifyMedia")
                            font.family: "JetBrainsMono Nerd Font"
                            font.weight: Font.Medium
                            font.pixelSize: bodyRoot.isCompactPlayer ? 10 : 11
                            color: Theme.fgMuted
                            elide: Text.ElideRight
                        }
                    }
                }
            }

            // Scrubber Interativo + Tempos
            Column {
                Layout.fillWidth: true
                spacing: 2

                Rectangle {
                    id: scrubberTrack
                    width: parent.width
                    height: bodyRoot.isCompactPlayer ? 3 : 4
                    radius: height / 2
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                    border.width: 0

                    Rectangle {
                        height: parent.height
                        radius: parent.radius
                        width: (bodyRoot.mediaLengthMs > 0)
                            ? Math.min(parent.width, Math.max(0, parent.width * (bodyRoot.mediaPosMs / bodyRoot.mediaLengthMs)))
                            : 0
                        color: Theme.accent
                        border.width: 0
                    }

                    MouseArea {
                        anchors.fill: parent
                        anchors.margins: -4
                        cursorShape: Qt.PointingHandCursor
                        onClicked: mouse => {
                            if (bodyRoot.mediaLengthMs > 0) {
                                let frac = Math.max(0.0, Math.min(1.0, (mouse.x - 4) / scrubberTrack.width));
                                let targetPos = Math.round(frac * bodyRoot.mediaLengthMs);
                                bodyRoot.mediaCommandRequested("set-pos " + targetPos);
                            }
                        }
                    }
                }

                Item {
                    width: parent.width
                    height: 12

                    Text {
                        anchors.left: parent.left
                        text: bodyRoot.formatTimeMs(bodyRoot.mediaPosMs)
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: Font.Medium
                        font.pixelSize: 9
                        color: Theme.muted
                    }

                    Text {
                        anchors.right: parent.right
                        text: bodyRoot.mediaLengthMs > 0
                            ? "-" + bodyRoot.formatTimeMs(Math.max(0, bodyRoot.mediaLengthMs - bodyRoot.mediaPosMs))
                            : "0:00"
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: Font.Medium
                        font.pixelSize: 9
                        color: Theme.muted
                    }
                }
            }

            // Controles de Reprodução + Botão Microfone (afastados dos cantos de redimensionamento)
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: bodyRoot.isCompactPlayer ? 26 : 34

                readonly property int btnSpacing: Math.max(4, Math.min(18, Math.floor((width - 28 - 144) / 5)))

                Row {
                    anchors.centerIn: parent
                    spacing: parent.btnSpacing

                    // Aleatório (Shuffle)
                    Item {
                        width: 24
                        height: 24
                        anchors.verticalCenter: parent.verticalCenter

                        Rectangle {
                            anchors.centerIn: parent
                            width: 22
                            height: 22
                            radius: 11
                            color: bodyRoot.mediaShuffle
                                ? (shuffMouse.containsMouse ? Theme.accent : Theme.accentSurface)
                                : (shuffMouse.containsMouse ? Theme.surfaceHover : "transparent")
                            border.width: 0
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: "󰒞"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 12 : 14
                            color: bodyRoot.mediaShuffle
                                ? (shuffMouse.containsMouse ? Theme.bg : Theme.accent)
                                : Theme.fg
                            opacity: bodyRoot.mediaShuffle ? 1.0 : (shuffMouse.containsMouse ? 0.75 : 0.35)
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        MouseArea {
                            id: shuffMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("toggle-shuffle")
                        }
                    }

                    // Anterior
                    Item {
                        width: 24
                        height: 24
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "󰒮"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 15 : 18
                            color: prevMouse.containsMouse ? Theme.accent : Theme.fg
                        }

                        MouseArea {
                            id: prevMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("prev")
                        }
                    }

                    // Play / Pause
                    Item {
                        width: bodyRoot.isCompactPlayer ? 26 : 34
                        height: bodyRoot.isCompactPlayer ? 26 : 34
                        anchors.verticalCenter: parent.verticalCenter

                        Rectangle {
                            anchors.centerIn: parent
                            width: parent.width - 2
                            height: parent.height - 2
                            radius: width / 2
                            color: playMouse.containsMouse ? Theme.accent : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.20)
                            border.width: 0

                            Text {
                                anchors.centerIn: parent
                                text: bodyRoot.isMediaPlaying ? "󰏤" : "󰐊"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: bodyRoot.isCompactPlayer ? 13 : 16
                                color: playMouse.containsMouse ? Theme.bg : Theme.accent
                                opacity: bodyRoot.isMediaPlaying ? 1.0 : 0.40
                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }
                        }

                        MouseArea {
                            id: playMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("play-pause")
                        }
                    }

                    // Próxima
                    Item {
                        width: 24
                        height: 24
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "󰒭"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 15 : 18
                            color: nextMouse.containsMouse ? Theme.accent : Theme.fg
                        }

                        MouseArea {
                            id: nextMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("next")
                        }
                    }

                    // Repetir (Loop: None -> Playlist -> Track)
                    Item {
                        width: 24
                        height: 24
                        anchors.verticalCenter: parent.verticalCenter

                        Rectangle {
                            anchors.centerIn: parent
                            width: 22
                            height: 22
                            radius: 11
                            color: bodyRoot.isLoopActive
                                ? (loopMouse.containsMouse ? Theme.accent : Theme.accentSurface)
                                : (loopMouse.containsMouse ? Theme.surfaceHover : "transparent")
                            border.width: 0
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: "󰑖"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 12 : 14
                            color: bodyRoot.isLoopActive
                                ? (loopMouse.containsMouse ? Theme.bg : Theme.accent)
                                : Theme.fg
                            opacity: bodyRoot.isLoopActive ? 1.0 : (loopMouse.containsMouse ? 0.75 : 0.35)
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        // Indicador discreto "1" quando repetição está em faixa única (Track)
                        Rectangle {
                            visible: bodyRoot.mediaLoopStatus === "Track"
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: 1
                            anchors.rightMargin: 1
                            width: 9
                            height: 9
                            radius: 4.5
                            color: Theme.accent

                            Text {
                                anchors.centerIn: parent
                                text: "1"
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 8
                                color: Theme.bg
                            }
                        }

                        MouseArea {
                            id: loopMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("cycle-loop")
                        }
                    }

                    // Microfone: ativa o Modo Lyrics
                    Item {
                        width: 24
                        height: 24
                        anchors.verticalCenter: parent.verticalCenter

                        Rectangle {
                            anchors.centerIn: parent
                            width: 22
                            height: 22
                            radius: 11
                            color: micMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: "󰍬"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 12 : 13
                            color: Theme.fg
                            opacity: micMouse.containsMouse ? 0.75 : 0.35
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        MouseArea {
                            id: micMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.toggleLyricsRequested()
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // VISÃO 2: MODO LYRICS (Usa exatamente o tamanho atual do widget:
    // cabeçalho encolhido + espaço disponível exibindo a linha atual ou mais versos +
    // controles Play/Pause e Sair do Lyrics auto-ocultáveis na base sobre as letras)
    // =========================================================================
    Item {
        id: lyricsFocusView
        anchors.fill: parent
        anchors.leftMargin: bodyRoot.pad
        anchors.rightMargin: bodyRoot.pad
        anchors.topMargin: bodyRoot.height < 130 ? 8 : 10
        anchors.bottomMargin: bodyRoot.height < 130 ? 6 : 8
        visible: bodyRoot.mediaAvailable && bodyRoot.showLyrics

        readonly property bool isTightHeight: bodyRoot.height < 135

        // Cabeçalho encolhido no topo (capa mini + título/artista + mini scrubber)
        Item {
            id: shrunkHeader
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: lyricsFocusView.isTightHeight ? 28 : 36

            readonly property int topRightReserve: WidgetManager.overlayActive ? 48 : 24
            readonly property int artPx: lyricsFocusView.isTightHeight ? 22 : 28

            Row {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.rightMargin: shrunkHeader.topRightReserve
                height: shrunkHeader.artPx
                spacing: 7

                Rectangle {
                    width: shrunkHeader.artPx
                    height: shrunkHeader.artPx
                    radius: lyricsFocusView.isTightHeight ? 5 : 7
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                    border.width: 0
                    anchors.verticalCenter: parent.verticalCenter

                    RoundedImage {
                        id: miniArtImg
                        anchors.fill: parent
                        radius: parent.radius
                        source: (bodyRoot.mediaAvailable && bodyRoot.mediaArtUrl.length > 0) ? bodyRoot.mediaArtUrl : ""
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: true
                        sourceSize: Qt.size(128, 128)
                    }

                    Text {
                        anchors.centerIn: parent
                        text: "󰓇"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: lyricsFocusView.isTightHeight ? 11 : 13
                        color: Theme.accent
                        visible: miniArtImg.status !== Image.Ready
                    }
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(40, parent.width - shrunkHeader.artPx - 7)
                    spacing: 0
                    visible: !lyricsFocusView.isTightHeight

                    Text {
                        width: parent.width
                        text: bodyRoot.mediaTitle.length > 0 ? bodyRoot.mediaTitle : "Spotify"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: Theme.fg
                        elide: Text.ElideRight
                    }

                    Text {
                        width: parent.width
                        text: bodyRoot.mediaArtist.length > 0 ? bodyRoot.mediaArtist : I18n.t("spotifyMedia")
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: Font.Medium
                        font.pixelSize: 9
                        color: Theme.muted
                        elide: Text.ElideRight
                    }
                }

                Text {
                    visible: lyricsFocusView.isTightHeight
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(40, parent.width - shrunkHeader.artPx - 7)
                    text: (bodyRoot.mediaTitle.length > 0 ? bodyRoot.mediaTitle : "Spotify")
                        + (bodyRoot.mediaArtist.length > 0 ? (" · " + bodyRoot.mediaArtist) : "")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    color: Theme.fg
                    elide: Text.ElideRight
                }
            }

            // Barra de progresso fina na base do cabeçalho encolhido (interativa)
            Rectangle {
                id: miniScrubberTrack
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 2
                radius: 1
                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                border.width: 0
                visible: bodyRoot.mediaLengthMs > 0

                Rectangle {
                    height: parent.height
                    radius: parent.radius
                    width: (bodyRoot.mediaLengthMs > 0)
                        ? Math.min(parent.width, Math.max(0, parent.width * (bodyRoot.mediaPosMs / bodyRoot.mediaLengthMs)))
                        : 0
                    color: Theme.accent
                    border.width: 0
                }

                MouseArea {
                    anchors.fill: parent
                    anchors.margins: -3
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mouse => {
                        if (bodyRoot.mediaLengthMs > 0) {
                            let frac = Math.max(0.0, Math.min(1.0, (mouse.x - 3) / miniScrubberTrack.width));
                            let targetPos = Math.round(frac * bodyRoot.mediaLengthMs);
                            bodyRoot.mediaCommandRequested("set-pos " + targetPos);
                        }
                    }
                }
            }
        }

        Rectangle {
            id: lyDivider
            anchors.top: shrunkHeader.bottom
            anchors.topMargin: lyricsFocusView.isTightHeight ? 3 : 5
            anchors.left: parent.left
            anchors.right: parent.right
            height: 1
            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
            border.width: 0
        }

        // Área principal das Letras (adapta-se ao espaço disponível: de 1 linha centralizada até lista completa)
        Item {
            id: lyricsStage
            anchors.top: lyDivider.bottom
            anchors.topMargin: lyricsFocusView.isTightHeight ? 2 : 5
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            clip: true

            readonly property bool isSingleLineMode: height < 64

            // Estado: Buscando letra (compacto horizontal em pouca altura; vertical quando maior)
            Row {
                anchors.centerIn: parent
                spacing: 6
                visible: bodyRoot.lyricsLoading && lyricsStage.isSingleLineMode

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "󰑮"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: Theme.accent
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: I18n.t("fetchingLyrics")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.muted
                }
            }

            Column {
                anchors.centerIn: parent
                spacing: 6
                visible: bodyRoot.lyricsLoading && !lyricsStage.isSingleLineMode

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "󰑮"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 20
                    color: Theme.accent
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: I18n.t("fetchingLyrics")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.muted
                }
            }

            // Estado: Sem letra (compacto horizontal em pouca altura; vertical quando maior)
            Row {
                anchors.centerIn: parent
                spacing: 8
                visible: !bodyRoot.lyricsLoading && bodyRoot.lyricsNotFound && lyricsStage.isSingleLineMode

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: I18n.t("noLyrics")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    color: Theme.muted
                    width: Math.min(implicitWidth, Math.max(80, lyricsStage.width - 76))
                    elide: Text.ElideRight
                }

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: compactRetryText.implicitWidth + 12
                    height: 20
                    radius: 10
                    color: compactRetryMouse.containsMouse ? Theme.accent : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)
                    border.width: 0

                    Text {
                        id: compactRetryText
                        anchors.centerIn: parent
                        text: I18n.t("retry")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: compactRetryMouse.containsMouse ? Theme.bg : Theme.accent
                    }

                    MouseArea {
                        id: compactRetryMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: bodyRoot.fetchLyricsRequested(true)
                    }
                }
            }

            Column {
                anchors.centerIn: parent
                spacing: 6
                visible: !bodyRoot.lyricsLoading && bodyRoot.lyricsNotFound && !lyricsStage.isSingleLineMode

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "󰓇"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 20
                    color: Theme.muted
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: I18n.t("noLyrics")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.muted
                    width: Math.max(80, lyricsStage.width - 16)
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: retryText.implicitWidth + 14
                    height: 22
                    radius: 11
                    color: retryMouse.containsMouse ? Theme.accent : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)
                    border.width: 0

                    Text {
                        id: retryText
                        anchors.centerIn: parent
                        text: I18n.t("retry")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: retryMouse.containsMouse ? Theme.bg : Theme.accent
                    }

                    MouseArea {
                        id: retryMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: bodyRoot.fetchLyricsRequested(true)
                    }
                }
            }

            ListView {
                id: lyListView
                anchors.fill: parent
                clip: true
                spacing: lyricsStage.isSingleLineMode ? 2 : 5
                visible: !bodyRoot.lyricsLoading && bodyRoot.hasLyrics && bodyRoot.lyricsLines && bodyRoot.lyricsLines.length > 0
                model: bodyRoot.lyricsLines

                preferredHighlightBegin: lyricsStage.isSingleLineMode
                    ? Math.max(0, Math.floor((height - 22) * 0.5))
                    : Math.floor(height * 0.36)
                preferredHighlightEnd: lyricsStage.isSingleLineMode
                    ? Math.min(height, Math.ceil((height + 22) * 0.5))
                    : Math.floor(height * 0.50)
                highlightRangeMode: lyricsStage.isSingleLineMode ? ListView.StrictlyEnforceRange : ListView.ApplyRange
                highlightMoveDuration: 240
                highlightFollowsCurrentItem: true
                highlight: null

                delegate: Item {
                    id: lyItem
                    required property var modelData
                    required property int index
                    readonly property bool isCurrent: index === lyListView.currentIndex

                    width: lyListView.width
                    height: lyText.implicitHeight + (lyricsStage.isSingleLineMode ? 2 : 5)

                    Text {
                        id: lyText
                        width: parent.width - 10
                        anchors.centerIn: parent
                        text: lyItem.modelData.text || ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: lyItem.isCurrent ? Font.Bold : Font.Medium
                        font.pixelSize: lyItem.isCurrent ? (lyricsStage.isSingleLineMode ? 12 : 13) : 11
                        color: lyItem.isCurrent ? Theme.accent : (lyHover.hovered ? Theme.fg : Theme.muted)
                        opacity: (lyricsStage.isSingleLineMode && !lyItem.isCurrent) ? 0.0 : 1.0
                        wrapMode: Text.Wrap
                        horizontalAlignment: Text.AlignHCenter
                        Behavior on color { ColorAnimation { duration: 180 } }
                        Behavior on opacity { NumberAnimation { duration: 180 } }
                        Behavior on font.pixelSize { NumberAnimation { duration: 160 } }
                    }

                    HoverHandler { id: lyHover }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (lyItem.modelData.ms !== undefined) {
                                bodyRoot.mediaCommandRequested("set-pos " + lyItem.modelData.ms);
                            }
                        }
                    }
                }
            }

            // Sensor passivo na base sobre as letras para revelar a barra flutuante sem bloquear cliques nas letras
            Item {
                id: lyricsBottomSensor
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Math.min(parent.height, 44)
                z: 18

                HoverHandler {
                    id: lyricsBottomSensorHover
                }
            }

            // Barra flutuante auto-ocultável na base sobre as letras (Play/Pause e Sair do Lyrics)
            Rectangle {
                id: lyricsFloatingBar
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: bodyRoot.isLyricsControlsShown ? (lyricsStage.isSingleLineMode ? 2 : 4) : -6
                z: 24

                width: lyricsBarRow.implicitWidth + 14
                height: lyricsStage.isSingleLineMode ? 26 : 30
                radius: height / 2
                color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surfaceSolid
                border.width: 1
                border.color: Theme.surfaceBorder

                opacity: bodyRoot.isLyricsControlsShown ? 1.0 : 0.0
                visible: opacity > 0.02
                enabled: opacity > 0.25

                Behavior on opacity { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
                Behavior on anchors.bottomMargin { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }

                HoverHandler {
                    id: lyricsControlsHover
                }

                Row {
                    id: lyricsBarRow
                    anchors.centerIn: parent
                    spacing: 6

                    // Play / Pause sobre as letras
                    Rectangle {
                        width: lyricsStage.isSingleLineMode ? 22 : 24
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: lyPlayMouse.containsMouse ? Theme.accent : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.20)
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: bodyRoot.isMediaPlaying ? "󰏤" : "󰐊"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: lyricsStage.isSingleLineMode ? 12 : 13
                            color: lyPlayMouse.containsMouse ? Theme.bg : Theme.accent
                            opacity: bodyRoot.isMediaPlaying ? 1.0 : 0.45
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        MouseArea {
                            id: lyPlayMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("play-pause")
                        }
                    }

                    // Sair do modo Lyrics (Microfone ativo -> desativa)
                    Rectangle {
                        width: lyricsStage.isSingleLineMode ? 22 : 24
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: lyExitMouse.containsMouse ? Theme.accent : Theme.accentSurface
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰍬"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: lyricsStage.isSingleLineMode ? 11 : 12
                            color: lyExitMouse.containsMouse ? Theme.bg : Theme.accent
                        }

                        MouseArea {
                            id: lyExitMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.toggleLyricsRequested()
                        }
                    }
                }
            }
        }
    }
}
