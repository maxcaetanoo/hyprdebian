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
    implicitHeight: Math.max(320, contentCol.implicitHeight + 24)

    focus: true

    Keys.onEscapePressed: event => {
        event.accepted = true;
        if (searchField && searchField.text.length > 0) {
            searchField.text = "";
            root.forceActiveFocus();
            return;
        }
        root.backRequested();
    }

    Keys.onPressed: event => {
        if (!searchField || searchField.activeFocus) return;

        if (event.key === Qt.Key_Backspace) {
            event.accepted = true;
            if (searchField.text.length > 0) {
                searchField.text = searchField.text.slice(0, -1);
            }
            searchField.cursorPosition = searchField.text.length;
            searchField.forceActiveFocus();
            return;
        }

        // Inicia digitação direta no campo de pesquisa ao pressionar qualquer caractere imprimível (padrão WallpaperMenuScreen)
        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Space && event.key !== Qt.Key_Escape) {
            event.accepted = true;
            searchField.text = searchField.text + event.text;
            searchField.cursorPosition = searchField.text.length;
            searchField.forceActiveFocus();
        }
    }

    // Estados do Tema, Ícones e Cursor
    property string currentMode: Theme.isDark ? "dark" : "light"
    property string activeThemeName: "catppuccin-mocha"
    property string activeIconFamily: Theme.iconFamily
    property string activeCursorFamily: Theme.cursorFamily
    property var themesList: []
    property var iconThemesList: []
    property var cursorThemesList: []
    property string filterText: ""
    readonly property bool isInputFocused: searchField.activeFocus

    readonly property var filteredThemes: {
        if (!themesList || themesList.length === 0) return [];
        if (!filterText || filterText.length === 0) return themesList;
        let res = [];
        let ft = filterText.toLowerCase();
        let wpLocalized = I18n.t("wallpaperTheme").toLowerCase();
        for (let i = 0; i < themesList.length; i++) {
            let item = themesList[i];
            let name = item.name.toLowerCase();
            if (name.includes(ft) || (item.name === "wallpaper" && wpLocalized.includes(ft))) {
                res.push(item);
            }
        }
        return res;
    }

    function toggleMode() {
        actionProc.command = ["qs-theme", "toggle"];
        actionProc.running = true;
    }

    function selectTheme(name) {
        root.activeThemeName = name;
        actionProc.running = false;
        actionProc.command = ["qs-theme", "set", name];
        actionProc.running = true;
    }

    function selectIconFamily(famId) {
        if (!famId || famId.length === 0) return;
        root.activeIconFamily = famId;
        actionProc.running = false;
        actionProc.command = ["qs-theme", "set-icon", famId];
        actionProc.running = true;
    }

    function selectCursorFamily(famId) {
        if (!famId || famId.length === 0) return;
        root.activeCursorFamily = famId;
        actionProc.running = false;
        actionProc.command = ["qs-theme", "set-cursor", famId];
        actionProc.running = true;
    }

    // Backend nativo em C (~/.local/bin/qs-theme status)
    Process {
        id: themeProc
        command: ["qs-theme", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.mode !== undefined) {
                            root.currentMode = parsed.mode;
                        }
                        if (parsed.active_theme !== undefined) {
                            root.activeThemeName = parsed.active_theme;
                        }
                        if (parsed.accent_key !== undefined && parsed.accent_key.length > 0) {
                            Theme.setAccentKey(parsed.accent_key);
                        }
                        if (parsed.icon_family !== undefined && parsed.icon_family.length > 0) {
                            root.activeIconFamily = parsed.icon_family;
                            Theme.setIconState(parsed.icon_family, parsed.active_icon_theme || "");
                        }
                        if (parsed.cursor_family !== undefined && parsed.cursor_family.length > 0) {
                            root.activeCursorFamily = parsed.cursor_family;
                            Theme.setCursorState(parsed.cursor_family, parsed.active_cursor_theme || "");
                        }
                        if (parsed.icon_themes !== undefined && Array.isArray(parsed.icon_themes)) {
                            root.iconThemesList = parsed.icon_themes;
                        }
                        if (parsed.cursor_themes !== undefined && Array.isArray(parsed.cursor_themes)) {
                            root.cursorThemesList = parsed.cursor_themes;
                        }
                        if (parsed.themes !== undefined && Array.isArray(parsed.themes)) {
                            root.themesList = parsed.themes;
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Processo de despacho de ações assíncronas
    Process {
        id: actionProc
        onExited: {
            pollTimer.restart();
        }
    }

    Timer {
        id: pollTimer
        interval: 350
        repeat: false
        onTriggered: {
            if (!themeProc.running) {
                themeProc.running = true;
            }
        }
    }

    // Hot Reload reativo quando Theme.bg mudar
    Connections {
        target: Theme
        function onBgChanged() {
            pollTimer.restart();
        }
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        themeProc.running = true;
    }

    // ==============================================================
    // LAYOUT PRINCIPAL DO MENU DE TEMAS (MacBook Aesthetic)
    // ==============================================================
    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Botão Voltar + Título + Switch Claro/Escuro)
        // ----------------------------------------------------------
        Row {
            width: parent.width
            height: 32
            spacing: 8

            // Botão Voltar (nf-fa-caret_left: ) - Apenas o ícone acendendo, sem contorno (Regra 8)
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
                id: titleText
                text: I18n.t("theme")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }

            // Espaçador expansível simétrico
            Item {
                width: Math.max(0, parent.width - backBtn.width - 8 - titleText.implicitWidth - 8 - 44)
                height: 1
            }

            // Switch Modo Claro / Modo Escuro (Zero Bordas)
            Rectangle {
                id: switchTrack
                width: 44
                height: 24
                radius: 12
                color: Theme.isDark ? Theme.accent : Theme.surfaceHover
                border.width: 0
                border.color: "transparent"
                anchors.verticalCenter: parent.verticalCenter

                Behavior on color { ColorAnimation { duration: 180 } }

                // Thumb circular deslizante com ícone indicativo
                Rectangle {
                    id: switchThumb
                    width: 18
                    height: 18
                    radius: 9
                    color: Theme.isDark ? Theme.bg : Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                    x: Theme.isDark ? (parent.width - width - 3) : 3

                    Behavior on x {
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }
                    Behavior on color { ColorAnimation { duration: 180 } }

                    Text {
                        anchors.centerIn: parent
                        text: Theme.isDark ? "󰖔" : "󰖙"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.isDark ? Theme.accent : Theme.bg
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleMode()
                }
            }
        }

        // ----------------------------------------------------------
        // 2. COR DE DESTAQUE (ACCENT COLOR - CORES DO PYWAL)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6

            Text {
                text: I18n.t("accentColor").toUpperCase()
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                height: 48
                radius: 12
                color: Theme.surface
                border.width: 0

                Row {
                    anchors.centerIn: parent
                    spacing: 10

                    Repeater {
                        model: [
                            { key: "color4" },
                            { key: "color6" },
                            { key: "color2" },
                            { key: "color3" },
                            { key: "color1" },
                            { key: "color5" },
                            { key: "color7" }
                        ]

                        delegate: Item {
                            id: swatchItem
                            required property var modelData
                            required property int index

                            readonly property color swatchColor: Theme[modelData.key] !== undefined ? Theme[modelData.key] : "#89b4fa"
                            readonly property bool isSelected: Theme.accentKey === modelData.key

                            width: 32
                            height: 32

                            // Halo / Anel externo com suave gap quando selecionado (estilo macOS)
                            Rectangle {
                                anchors.fill: parent
                                radius: 16
                                color: "transparent"
                                border.width: swatchItem.isSelected ? 2 : 0
                                border.color: swatchItem.swatchColor
                                opacity: swatchItem.isSelected ? 1.0 : 0.0

                                Behavior on opacity { NumberAnimation { duration: 150 } }
                                Behavior on border.color { ColorAnimation { duration: 150 } }
                            }

                            // Círculo de cor principal
                            Rectangle {
                                id: circle
                                anchors.centerIn: parent
                                width: swatchItem.isSelected ? 22 : (swatchMouse.containsMouse ? 26 : 24)
                                height: width
                                radius: width / 2
                                color: swatchItem.swatchColor

                                Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                                Behavior on color { ColorAnimation { duration: 150 } }

                                border.width: 1
                                border.color: Qt.rgba(0, 0, 0, 0.20)

                                // Ícone de checkmark quando selecionado
                                Text {
                                    anchors.centerIn: parent
                                    visible: swatchItem.isSelected
                                    text: "󰄬"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: {
                                        let lum = circle.color.r * 0.299 + circle.color.g * 0.587 + circle.color.b * 0.114;
                                        return lum > 0.55 ? "#11111b" : "#ffffff";
                                    }
                                }
                            }

                            MouseArea {
                                id: swatchMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    Theme.setAccentKey(modelData.key);
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 3. BARRA DE BUSCA DE TEMAS
        // ----------------------------------------------------------
        Rectangle {
            width: parent.width
            height: 34
            radius: 10
            color: Theme.surface
            border.width: 0
            border.color: "transparent"

            Row {
                anchors.fill: parent
                anchors.leftMargin: 10
                anchors.rightMargin: 10
                spacing: 8
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "󰍉" // Search icon
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: searchField.activeFocus ? Theme.accent : Theme.muted

                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                TextInput {
                    id: searchField
                    width: parent.width - 24
                    height: parent.height
                    verticalAlignment: TextInput.AlignVCenter
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.fg
                    selectByMouse: true
                    selectionColor: Theme.accent
                    selectedTextColor: Theme.bg
                    clip: true

                    onTextChanged: {
                        root.filterText = text.trim().toLowerCase();
                    }

                    Keys.onEscapePressed: event => {
                        event.accepted = true;
                        if (searchField.text.length > 0) {
                            searchField.text = "";
                            root.forceActiveFocus();
                        } else {
                            root.backRequested();
                        }
                    }

                    Keys.onReturnPressed: event => {
                        event.accepted = true;
                        if (root.filteredThemes.length > 0) {
                            root.selectTheme(root.filteredThemes[0].name);
                        }
                        root.forceActiveFocus();
                    }

                    Keys.onEnterPressed: event => {
                        event.accepted = true;
                        if (root.filteredThemes.length > 0) {
                            root.selectTheme(root.filteredThemes[0].name);
                        }
                        root.forceActiveFocus();
                    }

                    Text {
                        anchors.fill: parent
                        verticalAlignment: Text.AlignVCenter
                        visible: !searchField.text && !searchField.activeFocus
                        text: I18n.t("searchTheme")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Theme.muted
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 4. LISTA DE TEMAS (NOMES E CORES - SEM TAGS CLARO/ESCURO)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6

            Text {
                text: I18n.t("themes").toUpperCase()
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                height: Math.min(200, Math.max(52, themeCol.implicitHeight + 12))
                radius: 12
                color: Theme.surface
                border.width: 0
                border.color: "transparent"
                clip: true

                Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 6
                    contentWidth: width
                    contentHeight: themeCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Column {
                        id: themeCol
                        width: parent.width
                        spacing: 4

                        Repeater {
                            model: root.filteredThemes

                            delegate: Rectangle {
                                id: themeItem
                                width: parent.width
                                height: 38
                                radius: 8

                                readonly property bool isCurrent: modelData.name === root.activeThemeName

                                color: isCurrent
                                    ? (itemMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16))
                                    : (itemMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                border.width: 0
                                border.color: "transparent"

                                Behavior on color { ColorAnimation { duration: 120 } }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    // Indicador visual de ativo (Checkmark)
                                    Text {
                                        text: isCurrent ? "󰄬" : " "
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 12
                                        color: Theme.accent
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    // Nome do Tema (APENAS o nome, sem textos de claro ou escuro; com ícone dedicado para o wallpaper)
                                    RowLayout {
                                        spacing: 6
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignVCenter

                                        Text {
                                            visible: modelData.name === "wallpaper"
                                            text: "󰸉"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            color: isCurrent ? Theme.accent : Theme.muted
                                            Layout.alignment: Qt.AlignVCenter
                                        }

                                        Text {
                                            text: modelData.name === "wallpaper" ? I18n.t("wallpaperTheme") : modelData.name
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: isCurrent
                                            font.pixelSize: 12
                                            color: isCurrent ? Theme.accent : Theme.fg
                                            elide: Text.ElideRight
                                            Layout.fillWidth: true
                                            Layout.alignment: Qt.AlignVCenter
                                        }
                                    }

                                    // Paleta de Cores do Tema (Círculos swatches estilo wal-theme)
                                    Row {
                                        spacing: 3
                                        Layout.alignment: Qt.AlignVCenter

                                        Repeater {
                                            model: modelData.colors

                                            delegate: Rectangle {
                                                width: 10
                                                height: 10
                                                radius: 5
                                                color: modelData
                                                border.width: 1
                                                border.color: Qt.rgba(0, 0, 0, 0.25)
                                            }
                                        }
                                    }
                                }

                                // Clique: Ativa o tema selecionado
                                MouseArea {
                                    id: itemMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.selectTheme(modelData.name);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 5. SELETOR DE TEMA DE ÍCONES (Tempo Real + Claro/Escuro)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6
            visible: root.iconThemesList.length > 0

            Text {
                text: I18n.t("iconTheme").toUpperCase()
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: Theme.muted
                anchors.left: parent.left
                anchors.leftMargin: 2
            }

            Rectangle {
                width: parent.width
                height: 52
                radius: 12
                color: Theme.surface
                border.width: 0

                Row {
                    anchors.fill: parent
                    anchors.margins: 6
                    spacing: 6

                    Repeater {
                        model: root.iconThemesList

                        delegate: Rectangle {
                            id: iconPill
                            required property var modelData
                            required property int index

                            readonly property bool isSelected: modelData.id === root.activeIconFamily
                            readonly property int itemCount: Math.max(1, root.iconThemesList.length)

                            width: (parent.width - (itemCount - 1) * 6) / itemCount
                            height: parent.height
                            radius: 8
                            color: isSelected
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.18)
                                : (iconPillMouse.containsMouse ? Theme.surfaceHover : "transparent")
                            border.width: isSelected ? 1 : 0
                            border.color: isSelected ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55) : "transparent"

                            Behavior on color { ColorAnimation { duration: 140 } }

                            Row {
                                anchors.centerIn: parent
                                spacing: 6

                                Image {
                                    id: iconPreviewImg
                                    width: 18
                                    height: 18
                                    anchors.verticalCenter: parent.verticalCenter
                                    source: modelData.preview && modelData.preview.length > 0 ? ("file://" + modelData.preview) : ""
                                    fillMode: Image.PreserveAspectFit
                                    asynchronous: true
                                    smooth: true
                                    mipmap: true
                                    visible: status === Image.Ready
                                }

                                Text {
                                    visible: !iconPreviewImg.visible
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "󰀻"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 14
                                    color: iconPill.isSelected ? Theme.accent : Theme.fg
                                }

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.label || modelData.id
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: iconPill.isSelected
                                    font.pixelSize: 11
                                    color: iconPill.isSelected ? Theme.accent : Theme.fg
                                    elide: Text.ElideRight
                                }
                            }

                            MouseArea {
                                id: iconPillMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.selectIconFamily(modelData.id)
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 6. SELETOR DE CURSOR DO MOUSE (Tempo Real + Pares Claro/Escuro)
        // ----------------------------------------------------------
        Column {
            width: parent.width
            spacing: 6
            visible: root.cursorThemesList.length > 0

            Row {
                width: parent.width
                spacing: 6

                Text {
                    id: cursorHeaderTitle
                    text: I18n.t("cursorTheme").toUpperCase()
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item {
                    width: Math.max(0, parent.width - cursorHeaderTitle.implicitWidth - cursorAutoTag.implicitWidth - 14)
                    height: 1
                }

                Text {
                    id: cursorAutoTag
                    text: I18n.t("autoLightDark")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Rectangle {
                width: parent.width
                height: 52
                radius: 12
                color: Theme.surface
                border.width: 0

                Row {
                    anchors.fill: parent
                    anchors.margins: 6
                    spacing: 6

                    Repeater {
                        model: root.cursorThemesList

                        delegate: Rectangle {
                            id: cursorPill
                            required property var modelData
                            required property int index

                            readonly property bool isSelected: modelData.id === root.activeCursorFamily
                            readonly property int itemCount: Math.max(1, root.cursorThemesList.length)

                            width: (parent.width - (itemCount - 1) * 6) / itemCount
                            height: parent.height
                            radius: 8
                            color: isSelected
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.18)
                                : (cursorPillMouse.containsMouse ? Theme.surfaceHover : "transparent")
                            border.width: isSelected ? 1 : 0
                            border.color: isSelected ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55) : "transparent"

                            Behavior on color { ColorAnimation { duration: 140 } }

                            Column {
                                anchors.centerIn: parent
                                spacing: 2

                                Row {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    spacing: 4

                                    Text {
                                        text: "󰇀"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: cursorPill.isSelected ? Theme.accent : Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    // Indicador de par Claro/Escuro garantido
                                    Row {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 2

                                        Rectangle {
                                            width: 6
                                            height: 6
                                            radius: 3
                                            color: "#ffffff"
                                            border.width: 1
                                            border.color: Qt.rgba(0, 0, 0, 0.35)
                                        }

                                        Rectangle {
                                            width: 6
                                            height: 6
                                            radius: 3
                                            color: "#181825"
                                            border.width: 1
                                            border.color: Qt.rgba(1, 1, 1, 0.35)
                                        }
                                    }
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    width: cursorPill.width - 8
                                    horizontalAlignment: Text.AlignHCenter
                                    text: modelData.label || modelData.id
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: cursorPill.isSelected
                                    font.pixelSize: 10
                                    color: cursorPill.isSelected ? Theme.accent : Theme.fg
                                    elide: Text.ElideRight
                                }
                            }

                            MouseArea {
                                id: cursorPillMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.selectCursorFamily(modelData.id)
                            }
                        }
                    }
                }
            }
        }
    }
}
