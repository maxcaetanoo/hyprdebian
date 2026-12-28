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
    readonly property color inkPrimary: Theme.fg
    readonly property color inkSecondary: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
    readonly property color pillBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
    readonly property color pillHoverBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.28)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.18)
    readonly property color pillSoftBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.12)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
    readonly property color pillSoftHoverBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.24)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16)
    readonly property color trackBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)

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

        HoverHandler { id: fallbackHover }

        Column {
            anchors.centerIn: parent
            spacing: 8

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: I18n.t("spotifyNotRunning")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                color: bodyRoot.inkSecondary
            }

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 6

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: openSpText.implicitWidth + 16
                        height: 26
                        radius: 13
                        color: openSpMouse.containsMouse ? bodyRoot.pillSoftHoverBg : bodyRoot.pillSoftBg
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            id: openSpText
                            anchors.centerIn: parent
                            text: I18n.t("openSpotify")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.bold: true
                            color: bodyRoot.inkPrimary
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
                        color: offMicMouse.containsMouse ? bodyRoot.pillHoverBg : "transparent"
                        border.width: 0
                        opacity: (fallbackHover.hovered || offMicMouse.containsMouse || bodyRoot.showLyrics) ? 1.0 : 0.0
                        Behavior on color { ColorAnimation { duration: 150 } }
                        Behavior on opacity { NumberAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰍬"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            color: bodyRoot.inkPrimary
                            opacity: (bodyRoot.showLyrics || offMicMouse.containsMouse) ? 1.0 : 0.90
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
    // VISÃO 1: PLAYER PADRÃO (Capa grande à esquerda + título, progresso e controles à direita)
    // =========================================================================
    Item {
        id: standardPlayerView
        anchors.fill: parent
        anchors.margins: bodyRoot.pad
        visible: bodyRoot.mediaAvailable && !bodyRoot.showLyrics

        readonly property int colGap: bodyRoot.isCompactPlayer ? 10 : 14
        readonly property int artSize: Math.max(64, Math.min(Math.floor(height), Math.floor(width * 0.44)))
        readonly property int topRightReserve: WidgetManager.overlayActive ? 48 : 24
        readonly property bool isLyricsBtnVisible: controlsAreaHover.hovered || micMouse.containsMouse || bodyRoot.showLyrics

        RowLayout {
            anchors.fill: parent
            spacing: standardPlayerView.colGap

            // Capa grande preenchendo toda a altura útil à esquerda (clique abre o player)
            Item {
                id: artCard
                readonly property real radius: bodyRoot.isCompactPlayer ? 12 : 16
                Layout.preferredWidth: standardPlayerView.artSize
                Layout.preferredHeight: standardPlayerView.artSize
                Layout.alignment: Qt.AlignVCenter

                SmoothRect {
                    anchors.fill: parent
                    radius: artCard.radius
                    color: bodyRoot.pillSoftBg
                    visible: artImg.status !== Image.Ready
                }

                RoundedImage {
                    id: artImg
                    anchors.fill: parent
                    radius: artCard.radius
                    source: (bodyRoot.mediaAvailable && bodyRoot.mediaArtUrl.length > 0) ? bodyRoot.mediaArtUrl : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    sourceSize: Qt.size(360, 360)
                }

                Text {
                    anchors.centerIn: parent
                    text: "󰓇"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: Math.max(22, Math.round(standardPlayerView.artSize * 0.34))
                    color: bodyRoot.inkPrimary
                    opacity: 0.90
                    visible: artImg.status !== Image.Ready
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: bodyRoot.mediaCommandRequested("open-app")
                }
            }

            // Coluna direita: Metadados + Barra de progresso + Apenas Anterior / Play-Pause / Próxima (+ Lyrics sob hover)
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: bodyRoot.isCompactPlayer ? 3 : 6

                // Metadados (com reserva superior direita para Pin/Edit sem colisão)
                Column {
                    Layout.fillWidth: true
                    Layout.rightMargin: standardPlayerView.topRightReserve
                    Layout.topMargin: bodyRoot.isCompactPlayer ? 0 : 2
                    spacing: bodyRoot.isCompactPlayer ? 1 : 2

                    Text {
                        width: parent.width
                        text: bodyRoot.mediaTitle.length > 0 ? bodyRoot.mediaTitle : "Spotify"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: bodyRoot.isCompactPlayer ? 11.5 : 13
                        font.bold: true
                        color: bodyRoot.inkPrimary
                        elide: Text.ElideRight
                    }

                    Text {
                        width: parent.width
                        text: bodyRoot.mediaArtist.length > 0 ? bodyRoot.mediaArtist : I18n.t("spotifyMedia")
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: Font.Medium
                        font.pixelSize: bodyRoot.isCompactPlayer ? 9.5 : 11
                        color: bodyRoot.inkSecondary
                        elide: Text.ElideRight
                    }
                }

                Item {
                    Layout.fillHeight: true
                }

                // Scrubber Interativo + Tempos
                Column {
                    Layout.fillWidth: true
                    spacing: 2

                    Item {
                        id: scrubberTrack
                        width: parent.width
                        height: bodyRoot.isCompactPlayer ? 3 : 4
                        readonly property real trackRadius: height / 2

                        SmoothRect {
                            anchors.fill: parent
                            radius: scrubberTrack.trackRadius
                            color: bodyRoot.trackBg
                        }

                        SmoothRect {
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            radius: scrubberTrack.trackRadius
                            width: (bodyRoot.mediaLengthMs > 0 && bodyRoot.mediaPosMs > 0)
                                ? Math.min(parent.width, Math.max(parent.height, Math.round(parent.width * (bodyRoot.mediaPosMs / bodyRoot.mediaLengthMs))))
                                : 0
                            visible: width > 0
                            color: Theme.accent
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
                        height: bodyRoot.isCompactPlayer ? 14 : 16

                        Text {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: bodyRoot.formatTimeMs(bodyRoot.mediaPosMs)
                            font.family: "JetBrainsMono Nerd Font"
                            font.weight: Font.Medium
                            font.pixelSize: bodyRoot.isCompactPlayer ? 10.5 : 12
                            color: bodyRoot.inkSecondary
                        }

                        Text {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: bodyRoot.mediaLengthMs > 0
                                ? "-" + bodyRoot.formatTimeMs(Math.max(0, bodyRoot.mediaLengthMs - bodyRoot.mediaPosMs))
                                : "0:00"
                            font.family: "JetBrainsMono Nerd Font"
                            font.weight: Font.Medium
                            font.pixelSize: bodyRoot.isCompactPlayer ? 10.5 : 12
                            color: bodyRoot.inkSecondary
                        }
                    }
                }

                // Controles essenciais em branco sólido sem gradientes: Anterior, Play/Pause, Próxima + Lyrics sob proximidade do mouse
                Item {
                    id: controlsZone
                    Layout.fillWidth: true
                    Layout.preferredHeight: bodyRoot.isCompactPlayer ? 28 : 34

                    HoverHandler {
                        id: controlsAreaHover
                    }

                    Row {
                        anchors.centerIn: parent
                        spacing: bodyRoot.isCompactPlayer ? 8 : 14

                        // Anterior
                        Item {
                            width: bodyRoot.isCompactPlayer ? 26 : 30
                            height: width
                            anchors.verticalCenter: parent.verticalCenter

                            SmoothRect {
                                anchors.fill: parent
                                radius: width / 2
                                color: prevMouse.containsMouse ? bodyRoot.pillBg : "transparent"
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰒮"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: bodyRoot.isCompactPlayer ? 15 : 18
                                color: bodyRoot.inkPrimary
                                opacity: prevMouse.containsMouse ? 1.0 : 0.90
                                Behavior on opacity { NumberAnimation { duration: 140 } }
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
                            width: bodyRoot.isCompactPlayer ? 30 : 36
                            height: width
                            anchors.verticalCenter: parent.verticalCenter

                            SmoothRect {
                                anchors.fill: parent
                                radius: width / 2
                                color: playMouse.containsMouse ? bodyRoot.pillHoverBg : bodyRoot.pillBg
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: bodyRoot.isMediaPlaying ? "󰏤" : "󰐊"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: bodyRoot.isCompactPlayer ? 14 : 17
                                color: bodyRoot.inkPrimary
                                opacity: bodyRoot.isMediaPlaying ? 1.0 : (playMouse.containsMouse ? 0.92 : 0.55)
                                Behavior on opacity { NumberAnimation { duration: 150 } }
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
                            width: bodyRoot.isCompactPlayer ? 26 : 30
                            height: width
                            anchors.verticalCenter: parent.verticalCenter

                            SmoothRect {
                                anchors.fill: parent
                                radius: width / 2
                                color: nextMouse.containsMouse ? bodyRoot.pillBg : "transparent"
                                Behavior on color { ColorAnimation { duration: 140 } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰒭"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: bodyRoot.isCompactPlayer ? 15 : 18
                                color: bodyRoot.inkPrimary
                                opacity: nextMouse.containsMouse ? 1.0 : 0.90
                                Behavior on opacity { NumberAnimation { duration: 140 } }
                            }

                            MouseArea {
                                id: nextMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: bodyRoot.mediaCommandRequested("next")
                            }
                        }
                    }

                    // Botão Lyrics no canto direito dos controles: invisível até o mouse se aproximar
                    Item {
                        width: bodyRoot.isCompactPlayer ? 24 : 28
                        height: width
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        opacity: standardPlayerView.isLyricsBtnVisible ? 1.0 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 160 } }

                        SmoothRect {
                            anchors.fill: parent
                            radius: width / 2
                            color: micMouse.containsMouse ? bodyRoot.pillHoverBg : "transparent"
                            Behavior on color { ColorAnimation { duration: 140 } }
                        }

                        Text {
                            anchors.centerIn: parent
                            text: "󰍬"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: bodyRoot.isCompactPlayer ? 12 : 13
                            color: bodyRoot.inkPrimary
                            opacity: micMouse.containsMouse ? 1.0 : 0.90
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

                Item {
                    readonly property real artRadius: lyricsFocusView.isTightHeight ? 5 : 7
                    width: shrunkHeader.artPx
                    height: shrunkHeader.artPx
                    anchors.verticalCenter: parent.verticalCenter

                    SmoothRect {
                        anchors.fill: parent
                        radius: parent.artRadius
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                        visible: miniArtImg.status !== Image.Ready
                    }

                    RoundedImage {
                        id: miniArtImg
                        anchors.fill: parent
                        radius: parent.artRadius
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
                        color: bodyRoot.inkPrimary
                        opacity: 0.90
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
                        color: bodyRoot.inkPrimary
                        elide: Text.ElideRight
                    }

                    Text {
                        width: parent.width
                        text: bodyRoot.mediaArtist.length > 0 ? bodyRoot.mediaArtist : I18n.t("spotifyMedia")
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: Font.Medium
                        font.pixelSize: 9
                        color: bodyRoot.inkSecondary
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
                    color: bodyRoot.inkPrimary
                    elide: Text.ElideRight
                }
            }

            // Barra de progresso fina na base do cabeçalho encolhido (interativa)
            Item {
                id: miniScrubberTrack
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 2
                visible: bodyRoot.mediaLengthMs > 0

                SmoothRect {
                    anchors.fill: parent
                    radius: 1
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                }

                SmoothRect {
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    radius: 1
                    width: (bodyRoot.mediaLengthMs > 0 && bodyRoot.mediaPosMs > 0)
                        ? Math.min(parent.width, Math.max(parent.height, Math.round(parent.width * (bodyRoot.mediaPosMs / bodyRoot.mediaLengthMs))))
                        : 0
                    visible: width > 0
                    color: Theme.accent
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
                    color: bodyRoot.inkSecondary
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
                    color: bodyRoot.inkSecondary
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
                    color: bodyRoot.inkSecondary
                    width: Math.min(implicitWidth, Math.max(80, lyricsStage.width - 76))
                    elide: Text.ElideRight
                }

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: compactRetryText.implicitWidth + 12
                    height: 20
                    radius: 10
                    color: compactRetryMouse.containsMouse ? bodyRoot.pillSoftHoverBg : bodyRoot.pillSoftBg
                    border.width: 0

                    Text {
                        id: compactRetryText
                        anchors.centerIn: parent
                        text: I18n.t("retry")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: bodyRoot.inkPrimary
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
                    color: bodyRoot.inkSecondary
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: I18n.t("noLyrics")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: bodyRoot.inkSecondary
                    width: Math.max(80, lyricsStage.width - 16)
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: retryText.implicitWidth + 14
                    height: 22
                    radius: 11
                    color: retryMouse.containsMouse ? bodyRoot.pillSoftHoverBg : bodyRoot.pillSoftBg
                    border.width: 0

                    Text {
                        id: retryText
                        anchors.centerIn: parent
                        text: I18n.t("retry")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: bodyRoot.inkPrimary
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
                        color: lyItem.isCurrent ? Theme.accent : (lyHover.hovered ? bodyRoot.inkPrimary : bodyRoot.inkSecondary)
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

            // Barra flutuante auto-ocultável na base sobre as letras (Anterior, Play/Pause, Próxima e Sair do Lyrics em branco sólido sem gradientes)
            Rectangle {
                id: lyricsFloatingBar
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: bodyRoot.isLyricsControlsShown ? (lyricsStage.isSingleLineMode ? 2 : 4) : -6
                z: 24

                width: lyricsBarRow.implicitWidth + 14
                height: lyricsStage.isSingleLineMode ? 26 : 30
                radius: height / 2
                color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.78 : 0.90)
                border.width: 0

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

                    // Anterior sobre as letras
                    Rectangle {
                        width: lyricsStage.isSingleLineMode ? 22 : 24
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: lyPrevMouse.containsMouse ? bodyRoot.pillBg : "transparent"
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰒮"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: lyricsStage.isSingleLineMode ? 12 : 13
                            color: bodyRoot.inkPrimary
                            opacity: lyPrevMouse.containsMouse ? 1.0 : 0.90
                        }

                        MouseArea {
                            id: lyPrevMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("prev")
                        }
                    }

                    // Play / Pause sobre as letras
                    Rectangle {
                        width: lyricsStage.isSingleLineMode ? 22 : 24
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: lyPlayMouse.containsMouse ? bodyRoot.pillHoverBg : bodyRoot.pillBg
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: bodyRoot.isMediaPlaying ? "󰏤" : "󰐊"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: lyricsStage.isSingleLineMode ? 12 : 13
                            color: bodyRoot.inkPrimary
                            opacity: bodyRoot.isMediaPlaying ? 1.0 : 0.55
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

                    // Próxima sobre as letras
                    Rectangle {
                        width: lyricsStage.isSingleLineMode ? 22 : 24
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: lyNextMouse.containsMouse ? bodyRoot.pillBg : "transparent"
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰒭"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: lyricsStage.isSingleLineMode ? 12 : 13
                            color: bodyRoot.inkPrimary
                            opacity: lyNextMouse.containsMouse ? 1.0 : 0.90
                        }

                        MouseArea {
                            id: lyNextMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: bodyRoot.mediaCommandRequested("next")
                        }
                    }

                    // Sair do modo Lyrics
                    Rectangle {
                        width: lyricsStage.isSingleLineMode ? 22 : 24
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: lyExitMouse.containsMouse ? bodyRoot.pillHoverBg : bodyRoot.pillSoftBg
                        border.width: 0
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰍬"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: lyricsStage.isSingleLineMode ? 11 : 12
                            color: bodyRoot.inkPrimary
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
