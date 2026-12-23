import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

// Menu de Abertura de Jogos (Super + G) com estética horizontal do WallpaperMenuScreen
Item {
    id: root

    property var gamesPool: []
    property var filteredGames: []
    property int selectedIndex: 0
    property bool isLoading: false
    property bool isSearchMode: false
    property string searchQuery: ""
    property real wheelAccumulated: 0

    readonly property bool isInputFocused: searchInput ? searchInput.activeFocus : false
    readonly property int cardSize: 184
    readonly property int cardSpacing: 12
    readonly property int outerPadding: 12
    readonly property int maxVisibleSlots: 4
    readonly property int visibleSlots: Math.max(1, Math.min(maxVisibleSlots, filteredGames.length))

    signal closeRequested()

    implicitWidth: Math.max(220, visibleSlots * cardSize + (visibleSlots - 1) * cardSpacing + (outerPadding * 2))
    implicitHeight: cardSize + (outerPadding * 2)
    width: implicitWidth
    height: implicitHeight
    focus: true

    function resetAndFocus(): void {
        root.isSearchMode = false;
        root.searchQuery = "";
        if (searchInput) searchInput.text = "";
        root.wheelAccumulated = 0;
        root.loadGames();
        root.forceActiveFocus();
    }

    function loadGames(): void {
        root.isLoading = true;
        listProc.running = false;
        listProc.running = true;
    }

    function applyFilter(): void {
        let q = (root.searchQuery || "").trim().toLowerCase();
        if (q.length === 0) {
            root.filteredGames = root.gamesPool.slice();
        } else {
            let res = [];
            for (let i = 0; i < root.gamesPool.length; i++) {
                let g = root.gamesPool[i];
                let nm = (g.name || "").toLowerCase();
                let id = (g.id || "").toLowerCase();
                let src = (g.source || "").toLowerCase();
                if (nm.indexOf(q) !== -1 || id.indexOf(q) !== -1 || src.indexOf(q) !== -1) {
                    res.push(g);
                }
            }
            root.filteredGames = res;
        }

        if (root.filteredGames.length === 0) {
            root.selectedIndex = 0;
        } else if (root.selectedIndex >= root.filteredGames.length) {
            root.selectedIndex = root.filteredGames.length - 1;
        }
        syncCarouselPosition();
    }

    function moveSelection(delta): void {
        let len = root.filteredGames.length;
        if (len === 0) return;
        let step = (delta < 0) ? -1 : 1;
        root.selectedIndex = ((root.selectedIndex + step) % len + len) % len;
        syncCarouselPosition();
    }

    function syncCarouselPosition(): void {
        if (root.filteredGames.length === 0) return;
        gamesView.currentIndex = root.selectedIndex;
        gamesView.positionViewAtIndex(root.selectedIndex, ListView.Center);
    }

    function handleWheelDelta(dy, dx): void {
        let delta = (Math.abs(dx) > Math.abs(dy)) ? dx : -dy;
        root.wheelAccumulated += delta;
        let threshold = 50;
        if (root.wheelAccumulated >= threshold) {
            root.moveSelection(1);
            root.wheelAccumulated = 0;
        } else if (root.wheelAccumulated <= -threshold) {
            root.moveSelection(-1);
            root.wheelAccumulated = 0;
        }
    }

    function launchGame(item): void {
        if (!item || !item.id) return;
        launchProc.running = false;
        launchProc.command = [Theme.binDir + "/qs-games", "launch", item.id, "--gamemode"];
        launchProc.startDetached();
        root.closeRequested();
    }

    function launchSelected(): void {
        if (root.filteredGames.length === 0) return;
        let item = root.filteredGames[root.selectedIndex];
        if (!item) return;
        root.launchGame(item);
    }

    Component.onCompleted: {
        root.resetAndFocus();
    }

    Keys.onLeftPressed: event => {
        if (root.isSearchMode && searchInput && searchInput.activeFocus) return;
        event.accepted = true;
        root.moveSelection(-1);
    }

    Keys.onRightPressed: event => {
        if (root.isSearchMode && searchInput && searchInput.activeFocus) return;
        event.accepted = true;
        root.moveSelection(1);
    }

    Keys.onReturnPressed: event => {
        if (root.isSearchMode && searchInput && searchInput.activeFocus) {
            event.accepted = true;
            root.isSearchMode = false;
            root.forceActiveFocus();
            return;
        }
        event.accepted = true;
        root.launchSelected();
    }

    Keys.onEnterPressed: event => {
        if (root.isSearchMode && searchInput && searchInput.activeFocus) {
            event.accepted = true;
            root.isSearchMode = false;
            root.forceActiveFocus();
            return;
        }
        event.accepted = true;
        root.launchSelected();
    }

    Keys.onEscapePressed: event => {
        event.accepted = true;
        if (root.isSearchMode) {
            if (root.searchQuery.length > 0) {
                root.searchQuery = "";
                if (searchInput) searchInput.text = "";
                root.applyFilter();
            }
            root.isSearchMode = false;
            root.forceActiveFocus();
        } else {
            root.closeRequested();
        }
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Backspace && root.isSearchMode && searchInput) {
            event.accepted = true;
            if (searchInput.text.length > 0) {
                searchInput.text = searchInput.text.slice(0, -1);
            }
            searchInput.cursorPosition = searchInput.text.length;
            searchInput.forceActiveFocus();
            return;
        }

        // Inicia digitação direta na busca ao pressionar qualquer caractere imprimível (padrão WallpaperMenuScreen)
        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Space && event.key !== Qt.Key_Escape) {
            event.accepted = true;
            root.isSearchMode = true;
            if (searchInput) {
                searchInput.text = searchInput.text + event.text;
                searchInput.cursorPosition = searchInput.text.length;
                searchInput.forceActiveFocus();
            }
        }
    }

    // Backend nativo em C (~/.local/bin/qs-games list)
    Process {
        id: listProc
        command: [Theme.binDir + "/qs-games", "list"]

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.gamesPool = parsed.games || [];
                    root.isLoading = false;
                    root.applyFilter();
                    root.requestMissingCovers();
                } catch (e) {
                    console.warn("GamesMenuScreen: Falha ao interpretar lista de jogos:", e);
                    root.gamesPool = [];
                    root.filteredGames = [];
                    root.isLoading = false;
                }
            }
        }

        onExited: exitCode => {
            if (exitCode !== 0 && root.isLoading) {
                root.isLoading = false;
            }
        }
    }

    function requestMissingCovers(): void {
        if (coverFetchProc.running) return;
        for (let i = 0; i < root.gamesPool.length; i++) {
            let g = root.gamesPool[i];
            if (g && (!g.cover || g.cover.length === 0)) {
                coverFetchProc.running = true;
                return;
            }
        }
    }

    // Coletor automático de capas em segundo plano (IGDB 2x / Steam / Wikipedia -> ~/.cache/quickshell/game_covers/)
    Process {
        id: coverFetchProc
        command: [Theme.binDir + "/qs-games", "fetch-covers"]

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.fetched && parsed.fetched > 0) {
                        root.loadGames();
                    }
                } catch (e) {}
            }
        }
    }

    // Processo destacado para lançamento imediato do jogo
    Process {
        id: launchProc
    }

    // ==========================================================
    // 1. CARROSSEL HORIZONTAL DE JOGOS (Estética WallpaperMenuScreen)
    // ==========================================================
    Item {
        id: carouselArea
        anchors.fill: parent
        anchors.margins: root.outerPadding

        Text {
            anchors.centerIn: parent
            visible: !root.isLoading && root.filteredGames.length === 0
            text: "󰊗  " + I18n.t("noGamesFound")
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 11
            color: Theme.muted
        }

        ListView {
            id: gamesView
            anchors.fill: parent
            orientation: ListView.Horizontal
            spacing: root.cardSpacing
            clip: true
            interactive: false
            model: root.filteredGames
            currentIndex: root.selectedIndex
            preferredHighlightBegin: (width - root.cardSize) / 2
            preferredHighlightEnd: (width + root.cardSize) / 2
            highlightRangeMode: root.filteredGames.length > root.maxVisibleSlots
                ? ListView.StrictlyEnforceRange
                : ListView.NoHighlightRange
            highlightMoveDuration: 180

            WheelHandler {
                target: null
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: event => {
                    root.handleWheelDelta(event.angleDelta.y, event.angleDelta.x);
                }
            }

            delegate: Item {
                id: cardItem
                required property var modelData
                required property int index

                readonly property bool isCurrentCard: (index === root.selectedIndex)
                readonly property bool hasCoverArt: Boolean(modelData.cover && modelData.cover.length > 0)
                readonly property bool hasIconArt: Boolean(modelData.icon && modelData.icon.length > 0)

                width: root.cardSize
                height: root.cardSize

                opacity: isCurrentCard ? 1.0 : (cardHover.hovered ? 0.75 : 0.42)
                scale: isCurrentCard ? 1.0 : 0.96

                Behavior on opacity {
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on scale {
                    NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.08 }
                }

                // Card quadrado com bordas arredondadas (100% compatível com software e OpenGL + capa pré-carregada em cache)
                Rectangle {
                    id: visualCard
                    anchors.fill: parent
                    radius: 18
                    color: Theme.surface
                    border.width: 0
                    border.color: "transparent"

                    // Fundo com gradiente temático suave quando não há capa de imagem
                    Rectangle {
                        anchors.fill: parent
                        radius: 18
                        gradient: Gradient {
                            GradientStop {
                                position: 0.0
                                color: cardItem.isCurrentCard
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.isDark ? 0.24 : 0.18)
                                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.06 : 0.05)
                            }
                            GradientStop {
                                position: 1.0
                                color: Theme.bg
                            }
                        }
                    }

                    // Imagem do jogo exibida em quadrado com bordas arredondadas (alinhada ao topo para preservar a logo do jogo)
                    RoundedImage {
                        id: coverImg
                        anchors.fill: parent
                        radius: 18
                        visible: cardItem.hasCoverArt && status === Image.Ready
                        source: cardItem.hasCoverArt ? ("file://" + cardItem.modelData.cover) : ""
                        fillMode: Image.PreserveAspectCrop
                        verticalAlignment: Image.AlignTop
                        sourceSize: Qt.size(220, 220)
                        asynchronous: true
                        cache: true
                    }

                    // Emblema com ícone nativo do jogo quando não houver capa
                    Rectangle {
                        visible: !coverImg.visible
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: Math.round((parent.height - glassActionBar.height - height) / 2)
                        width: 68
                        height: 68
                        radius: 18
                        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.58)
                        border.width: 0
                        border.color: "transparent"

                        Image {
                            id: iconImg
                            anchors.centerIn: parent
                            width: 48
                            height: 48
                            source: cardItem.hasIconArt ? ("file://" + cardItem.modelData.icon) : ""
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                            cache: true
                            smooth: true
                            mipmap: true
                            visible: status === Image.Ready
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: !iconImg.visible
                            text: "󰊗"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 32
                            color: cardItem.isCurrentCard ? Theme.accent : Theme.fg
                        }
                    }

                    // Caixa inferior semitransparente sem bordas, bem próxima dos cantos e da base da imagem
                    Rectangle {
                        id: glassActionBar
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.leftMargin: 3
                        anchors.rightMargin: 3
                        anchors.bottomMargin: 3
                        height: 50
                        radius: 15
                        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.78)
                        border.width: 0
                        border.color: "transparent"

                        readonly property bool isCardActive: (cardItem.isCurrentCard || cardHover.hovered)
                        visible: opacity > 0.01
                        opacity: isCardActive ? 1.0 : 0.0

                        Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                        Column {
                            anchors.fill: parent
                            anchors.leftMargin: 5
                            anchors.rightMargin: 5
                            anchors.topMargin: 4
                            anchors.bottomMargin: 4
                            spacing: 3

                            // Nome do jogo
                            Text {
                                width: parent.width
                                text: cardItem.modelData.name || ""
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                                horizontalAlignment: Text.AlignHCenter
                            }

                            // Botão principal: Jogar (sem bordas)
                            Rectangle {
                                width: parent.width
                                height: 23
                                radius: 11
                                color: btnPlayHover.hovered
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.38)
                                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)
                                border.width: 0
                                border.color: "transparent"

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: "󰐊"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: btnPlayHover.hovered ? Theme.accent : Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        text: I18n.t("playGame")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: btnPlayHover.hovered ? Theme.accent : Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                HoverHandler { id: btnPlayHover }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.selectedIndex = index;
                                        root.launchGame(cardItem.modelData);
                                    }
                                }
                            }
                        }
                    }
                }

                HoverHandler { id: cardHover }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    z: -1
                    onWheel: event => {
                        root.handleWheelDelta(event.angleDelta.y, event.angleDelta.x);
                    }
                    onClicked: {
                        root.selectedIndex = index;
                        root.syncCarouselPosition();
                        root.forceActiveFocus();
                    }
                    onDoubleClicked: {
                        root.selectedIndex = index;
                        root.launchGame(cardItem.modelData);
                    }
                }
            }
        }
    }

    // ==========================================================
    // 2. BARRA DE BUSCA FLUTUANTE (Surge ao começar a digitar)
    // ==========================================================
    Rectangle {
        id: floatingSearchBar
        anchors.top: root.top
        anchors.topMargin: 8
        anchors.horizontalCenter: root.horizontalCenter
        z: 85
        height: 32
        width: Math.min(root.width - 24, 280)
        radius: 10
        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.94)
        border.width: 1
        border.color: (searchInput && searchInput.activeFocus)
            ? Theme.accent
            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.22)

        opacity: root.isSearchMode ? 1.0 : 0.0
        visible: opacity > 0.01

        Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 10
            anchors.rightMargin: 10
            spacing: 6

            Text {
                text: "󰍉"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 12
                color: Theme.accent
                Layout.alignment: Qt.AlignVCenter
            }

            TextInput {
                id: searchInput
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                color: Theme.fg
                selectionColor: Theme.accent
                selectedTextColor: Theme.bg
                clip: true

                Text {
                    anchors.fill: parent
                    verticalAlignment: Text.AlignVCenter
                    visible: !searchInput.text
                    text: I18n.t("searchGamesPlaceholder")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.muted
                }

                onTextChanged: {
                    root.searchQuery = text;
                    root.applyFilter();
                }

                Keys.onReturnPressed: event => {
                    event.accepted = true;
                    root.isSearchMode = false;
                    root.forceActiveFocus();
                }

                Keys.onEnterPressed: event => {
                    event.accepted = true;
                    root.isSearchMode = false;
                    root.forceActiveFocus();
                }

                Keys.onEscapePressed: event => {
                    event.accepted = true;
                    root.searchQuery = "";
                    text = "";
                    root.applyFilter();
                    root.isSearchMode = false;
                    root.forceActiveFocus();
                }
            }
        }
    }
}
