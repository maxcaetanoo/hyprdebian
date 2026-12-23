import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    signal closeRequested()
    readonly property bool isInputFocused: searchInput.activeFocus

    Keys.onPressed: event => {
        if (root.isOpenerView || !searchInput || searchInput.activeFocus) return;

        if (event.key === Qt.Key_Backspace) {
            event.accepted = true;
            if (searchInput.text.length > 0) {
                searchInput.text = searchInput.text.slice(0, -1);
            }
            searchInput.cursorPosition = searchInput.text.length;
            searchInput.forceActiveFocus();
            return;
        }

        let isTypingModifier = !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
        if (isTypingModifier && event.text && event.text.length > 0
            && event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
            && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter
            && event.key !== Qt.Key_Space && event.key !== Qt.Key_Escape) {
            event.accepted = true;
            searchInput.text = searchInput.text + event.text;
            searchInput.cursorPosition = searchInput.text.length;
            searchInput.forceActiveFocus();
        }
    }

    implicitWidth: 460
    implicitHeight: computedHeight
    width: implicitWidth
    height: implicitHeight

    // Rolagem via roda do mouse sem conflito de layout com Column
    WheelHandler {
        onWheel: event => {
            if (event.angleDelta.y < 0) {
                root.moveSelection(1);
            } else if (event.angleDelta.y > 0) {
                root.moveSelection(-1);
            }
        }
    }

    // Estados e dados da busca
    property var appsList: []
    property var filesList: []
    property var combinedList: []
    property var visibleApps: []
    property var visibleFiles: []
    property int selectedIndex: 0
    property int windowStart: 0
    readonly property int maxVisibleCount: 10
    readonly property var rotationAnglesPool: [-60, -40, -20, 20, 40, 60]
    property real activeIconRotation: 20
    readonly property real activeIconScale: 1.25
    readonly property int iconAnimDuration: 170
    readonly property real iconAnimOvershoot: 1.25

    function rollRandomIconRotation(): void {
        let pool = root.rotationAnglesPool;
        if (!pool || pool.length === 0) return;
        let nextAngle = pool[Math.floor(Math.random() * pool.length)];
        if (pool.length > 1 && nextAngle === root.activeIconRotation) {
            let currentIdx = Math.max(0, pool.indexOf(root.activeIconRotation));
            let offset = 1 + Math.floor(Math.random() * (pool.length - 1));
            nextAngle = pool[(currentIdx + offset) % pool.length];
        }
        root.activeIconRotation = nextAngle;
    }

    onSelectedIndexChanged: root.rollRandomIconRotation()
    onOpenerIndexChanged: root.rollRandomIconRotation()
    onCombinedListChanged: root.updateVisibleItems()
    onWindowStartChanged: root.updateVisibleItems()

    function updateVisibleItems() {
        if (!combinedList || combinedList.length === 0) {
            visibleApps = [];
            visibleFiles = [];
            return;
        }

        let maxStart = Math.max(0, combinedList.length - maxVisibleCount);
        let start = Math.max(0, Math.min(windowStart, maxStart));
        let slice = combinedList.slice(start, start + maxVisibleCount);

        let apps = [];
        let files = [];
        for (let i = 0; i < slice.length; i++) {
            let entry = slice[i];
            let itemCopy = Object.assign({}, entry.item);
            itemCopy.globalIdx = entry.globalIdx;
            itemCopy.sector = entry.sector;
            if (entry.sector === "apps") {
                apps.push(itemCopy);
            } else if (entry.sector === "files") {
                files.push(itemCopy);
            }
        }
        visibleApps = apps;
        visibleFiles = files;
    }

    // Modo "Abrir com..." para arquivos
    property bool isOpenerView: false
    property var selectedFile: null
    property var openersList: []
    property int openerIndex: 0

    // Altura intrínseca calculada dinamicamente com limite máximo de 10 itens (Regra 2 do GEMINI.md)
    readonly property real computedHeight: {
        if (isOpenerView) {
            return 44 + 32 + (openersList.length * 38) + 16;
        }
        if (combinedList.length === 0) {
            return 44 + 50 + 16;
        }
        let h = 44 + 6; // Caixa de busca + margem
        if (visibleApps.length > 0) {
            h += 22 + (visibleApps.length * 36);
        }
        if (visibleFiles.length > 0) {
            h += 22 + (visibleFiles.length * 36);
        }
        return h + 12;
    }

    // Backend em C (~/.local/bin/qs-search)
    Process {
        id: queryProc
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.updateResults(parsed.apps || [], parsed.files || []);
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    function runQuery(text) {
        queryProc.running = false;
        queryProc.command = [Theme.binDir + "/qs-search", "query", text];
        queryProc.running = true;
    }

    Process {
        id: openersProc
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.openers && parsed.openers.length > 0) {
                            root.openersList = parsed.openers;
                            root.openerIndex = 0; // Neovim estritamente no topo
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    Process {
        id: launchProc
    }

    // Temporizador de debounce para digitação suave
    Timer {
        id: searchDebounce
        interval: 35
        repeat: false
        onTriggered: root.runQuery(searchInput.text)
    }

    function updateResults(apps, files) {
        root.appsList = apps;
        root.filesList = files;

        let combined = [];
        for (let i = 0; i < apps.length; i++) {
            combined.push({ sector: "apps", item: apps[i], originalIndex: i, globalIdx: i });
        }
        for (let j = 0; j < files.length; j++) {
            combined.push({ sector: "files", item: files[j], originalIndex: j, globalIdx: apps.length + j });
        }
        root.combinedList = combined;

        if (root.selectedIndex >= combined.length) {
            root.selectedIndex = 0;
            root.windowStart = 0;
        }
        root.updateVisibleItems();
    }

    function resetAndFocus() {
        root.isOpenerView = false;
        root.selectedFile = null;
        root.openersList = [];
        root.openerIndex = 0;
        root.selectedIndex = 0;
        root.windowStart = 0;
        root.rollRandomIconRotation();
        searchInput.text = "";
        searchInput.forceActiveFocus();
        root.runQuery("");
    }

    Component.onCompleted: {
        resetAndFocus();
    }

    // Atualização da janela deslizante: ao atingir o penúltimo item visível, avança um abaixo e oculta o de cima
    function updateWindowForSelection(targetIdx, movingDown) {
        if (combinedList.length <= maxVisibleCount) {
            windowStart = 0;
            return;
        }

        let maxStart = combinedList.length - maxVisibleCount;
        let localPos = targetIdx - windowStart;

        if (movingDown) {
            // Ao descer, se atingir ou passar do penúltimo (posição 8 em janela 0..9), avança a janela
            if (localPos >= maxVisibleCount - 2) {
                windowStart = Math.min(maxStart, targetIdx - (maxVisibleCount - 3));
            } else if (localPos < 0) {
                windowStart = 0;
            }
        } else {
            // Ao subir, se atingir ou passar do segundo do topo (posição 1 em janela 0..9), recua a janela
            if (localPos <= 1) {
                windowStart = Math.max(0, targetIdx - 2);
            } else if (localPos >= maxVisibleCount) {
                windowStart = maxStart;
            }
        }

        windowStart = Math.max(0, Math.min(maxStart, windowStart));
    }

    // Navegação unificada por teclado
    function moveSelection(delta) {
        if (isOpenerView) {
            if (openersList.length === 0) return;
            openerIndex = (openerIndex + delta + openersList.length) % openersList.length;
        } else {
            if (combinedList.length === 0) return;
            let movingDown = delta > 0;
            let nextIdx = (selectedIndex + delta + combinedList.length) % combinedList.length;
            selectedIndex = nextIdx;
            updateWindowForSelection(selectedIndex, movingDown);
        }
    }

    // Alterna diretamente entre os setores de programas e arquivos via tecla Tab
    function switchSector() {
        if (isOpenerView || combinedList.length === 0) return;
        if (selectedIndex < 0 || selectedIndex >= combinedList.length) {
            selectedIndex = 0;
        }

        let currentEntry = combinedList[selectedIndex];
        let currentSector = currentEntry ? currentEntry.sector : "apps";

        let targetIdx = -1;
        if (currentSector === "apps") {
            // Se estamos no setor de programas, salta direto para o primeiro item de arquivos
            targetIdx = combinedList.findIndex(e => e.sector === "files");
            if (targetIdx === -1) {
                targetIdx = 0;
            }
        } else {
            // Se estamos no setor de arquivos, salta direto para o primeiro item de programas
            targetIdx = combinedList.findIndex(e => e.sector === "apps");
            if (targetIdx === -1) {
                targetIdx = 0;
            }
        }

        if (targetIdx !== -1) {
            selectedIndex = targetIdx;
            if (combinedList.length > maxVisibleCount) {
                let maxStart = combinedList.length - maxVisibleCount;
                // Posiciona o primeiro item do setor visível no topo da janela
                windowStart = Math.max(0, Math.min(maxStart, targetIdx));
            } else {
                windowStart = 0;
            }
        }
    }

    function activateCurrent() {
        if (isOpenerView) {
            if (openersList.length > 0 && openerIndex >= 0 && openerIndex < openersList.length) {
                executeOpener(openersList[openerIndex]);
            }
        } else {
            if (combinedList.length === 0) return;
            if (selectedIndex < 0 || selectedIndex >= combinedList.length) return;

            let entry = combinedList[selectedIndex];
            if (entry.sector === "apps") {
                executeApp(entry.item);
            } else if (entry.sector === "files") {
                openFileWithPrompt(entry.item);
            }
        }
    }

    function handleEscape() {
        if (isOpenerView) {
            isOpenerView = false;
            searchInput.forceActiveFocus();
        } else {
            root.closeRequested();
        }
    }

    function executeApp(app) {
        if (!app || !app.exec) return;
        let cmd = app.terminal ? ("kitty -e " + app.exec) : app.exec;
        launchProc.command = [Theme.binDir + "/qs-search", "launch", cmd];
        launchProc.running = true;
        root.closeRequested();
    }

    function executeOpener(opener) {
        if (!opener || !opener.cmd) return;
        launchProc.command = [Theme.binDir + "/qs-search", "launch", opener.cmd];
        launchProc.running = true;
        root.closeRequested();
    }

    function openFileWithPrompt(file) {
        if (!file || !file.path) return;
        root.selectedFile = file;
        root.isOpenerView = true;
        root.openerIndex = 0;

        // Pré-carrega as opções (Neovim prioritário no topo)
        root.openersList = [
            {
                name: "Neovim",
                cmd: `kitty -e nvim "${file.path}"`,
                icon: "nvim"
            },
            {
                name: "Padrão do Sistema",
                cmd: `xdg-open "${file.path}"`,
                icon: "system"
            },
            {
                name: "Gerenciador Dolphin",
                cmd: `dolphin --select "${file.path}"`,
                icon: "org.kde.dolphin"
            }
        ];

        openersProc.command = [Theme.binDir + "/qs-search", "openers", file.path];
        openersProc.running = true;
    }

    function getAppGlyph(name, icon) {
        let n = (name + " " + icon).toLowerCase();
        if (n.includes("nvim") || n.includes("neovim")) return "";
        if (n.includes("vim")) return "";
        if (n.includes("kitty") || n.includes("terminal") || n.includes("console")) return "󰆍";
        if (n.includes("firefox")) return "󰈹";
        if (n.includes("chrome") || n.includes("chromium") || n.includes("browser")) return "󰊯";
        if (n.includes("dolphin") || n.includes("files")) return "󰉋";
        if (n.includes("settings") || n.includes("config") || n.includes("prefer")) return "󰒓";
        if (n.includes("code") || n.includes("vsc")) return "󰨞";
        return "󰣆";
    }

    function getFileGlyph(name, ext) {
        let n = (name || "").toLowerCase();
        let e = (ext || "").toLowerCase();
        if (n.startsWith(".")) {
            if (n.includes("bash") || n.includes("zsh") || n.includes("profile")) return "󰒓";
            if (n.includes("git")) return "󰊢";
            if (n.includes("config")) return "󰒓";
            return "󱁤";
        }
        if (e === "lua") return "󰢱";
        if (e === "qml") return "󰙳";
        if (e === "c" || e === "h" || e === "cpp") return "󰙲";
        if (e === "md" || e === "markdown") return "󰍔";
        if (e === "sh" || e === "bash") return "󰒓";
        if (e === "json") return "󰘦";
        if (e === "conf" || e === "ini" || e === "toml" || e === "yaml" || e === "yml") return "󱁤";
        if (e === "py") return "󰌠";
        if (e === "js" || e === "ts") return "󰌞";
        return "󰈙";
    }

    function getOpenerGlyph(icon) {
        let i = (icon || "").toLowerCase();
        if (i.includes("nvim")) return "";
        if (i.includes("dolphin")) return "󰉋";
        if (i.includes("system")) return "󰒓";
        return "󰅍";
    }

    // ==============================================================
    // LAYOUT PRINCIPAL EM COLUNA
    // ==============================================================
    Column {
        id: mainCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: 12
        anchors.rightMargin: 12
        anchors.topMargin: 6
        spacing: 6

        // 1. BARRA SUPERIOR DE ENTRADA DE TEXTO (Sem badges de tecla)
        Item {
            id: searchHeader
            width: parent.width
            height: 38

            RowLayout {
                anchors.fill: parent
                spacing: 8

                // Ícone de Lupa
                Text {
                    text: ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: searchInput.text.length > 0 ? Theme.accent : Theme.muted
                    Layout.alignment: Qt.AlignVCenter
                }

                // Campo de Entrada com Foco Imediato
                TextInput {
                    id: searchInput
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    verticalAlignment: TextInput.AlignVCenter
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: Theme.fg
                    selectionColor: Theme.accent
                    selectByMouse: true
                    focus: true
                    clip: true

                    // Placeholder localizado quando vazio
                    Text {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        visible: searchInput.text.length === 0
                        text: I18n.t("searchPlaceholder")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: Theme.muted
                    }

                    onTextChanged: {
                        root.selectedIndex = 0;
                        root.windowStart = 0;
                        searchDebounce.restart();
                    }

                    // Captura e roteamento de atalhos de navegação
                    Keys.onUpPressed: event => {
                        event.accepted = true;
                        root.moveSelection(-1);
                    }
                    Keys.onDownPressed: event => {
                        event.accepted = true;
                        root.moveSelection(1);
                    }
                    Keys.onTabPressed: event => {
                        event.accepted = true;
                        root.switchSector();
                    }
                    Keys.onBacktabPressed: event => {
                        event.accepted = true;
                        root.switchSector();
                    }
                    Keys.onReturnPressed: event => {
                        event.accepted = true;
                        root.activateCurrent();
                    }
                    Keys.onEnterPressed: event => {
                        event.accepted = true;
                        root.activateCurrent();
                    }
                    Keys.onEscapePressed: event => {
                        event.accepted = true;
                        root.handleEscape();
                    }
                    Keys.onPressed: event => {
                        if (root.isOpenerView) {
                            if (event.key === Qt.Key_1 && root.openersList.length > 0) {
                                root.executeOpener(root.openersList[0]);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_2 && root.openersList.length > 1) {
                                root.executeOpener(root.openersList[1]);
                                event.accepted = true;
                            } else if (event.key === Qt.Key_3 && root.openersList.length > 2) {
                                root.executeOpener(root.openersList[2]);
                                event.accepted = true;
                            }
                        }
                    }
                }
            }
        }

        // Divisória sutil
        Rectangle {
            width: parent.width
            height: 1
            color: Theme.surfaceBorder
        }

        // ==============================================================
        // 2. VISTA A: RESULTADOS DA BUSCA (APENAS ÍCONE E NOME)
        // ==============================================================
        Column {
            id: searchResultsCol
            width: parent.width
            spacing: 6
            visible: !root.isOpenerView

            // ESTADO VAZIO: Nenhum resultado encontrado
            Item {
                width: parent.width
                height: 48
                visible: root.combinedList.length === 0

                Row {
                    anchors.centerIn: parent
                    spacing: 8
                    Text {
                        text: "󰍉"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 15
                        color: Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: I18n.t("noResults")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            // ----------------------------------------------------------
            // SETOR 1: PROGRAMAS (APLICAÇÕES)
            // ----------------------------------------------------------
            Column {
                width: parent.width
                spacing: 2
                visible: root.visibleApps.length > 0

                // Título do Setor
                Item {
                    width: parent.width
                    height: 20

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        text: I18n.t("programs").toUpperCase()
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: Theme.accent
                    }
                }

                // Lista de Programas (apenas Ícone e Nome)
                Repeater {
                    model: root.visibleApps

                    Rectangle {
                        id: appRow
                        width: parent.width
                        height: 34
                        radius: 8

                        readonly property int globalIdx: modelData.globalIdx
                        readonly property bool isSelected: root.selectedIndex === globalIdx

                        color: isSelected ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : "transparent"

                        Behavior on color {
                            ColorAnimation { duration: 120 }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 10

                            // Ícone do Tema (Slot-Dark-Icons) com fallback para Nerd Font
                            Item {
                                width: 20
                                height: 20
                                Layout.alignment: Qt.AlignVCenter
                                transformOrigin: Item.Center
                                rotation: appRow.isSelected ? root.activeIconRotation : 0
                                scale: appRow.isSelected ? root.activeIconScale : 1.0

                                Behavior on rotation {
                                    NumberAnimation {
                                        duration: root.iconAnimDuration
                                        easing.type: Easing.OutBack
                                        easing.overshoot: root.iconAnimOvershoot
                                    }
                                }
                                Behavior on scale {
                                    NumberAnimation {
                                        duration: root.iconAnimDuration
                                        easing.type: Easing.OutBack
                                        easing.overshoot: root.iconAnimOvershoot
                                    }
                                }

                                Image {
                                    id: appThemeIcon
                                    anchors.fill: parent
                                    source: (modelData.icon && modelData.icon.startsWith("/")) ? ("file://" + modelData.icon) : ""
                                    visible: status === Image.Ready
                                    fillMode: Image.PreserveAspectFit
                                    sourceSize.width: 28
                                    sourceSize.height: 28
                                    smooth: true
                                    mipmap: false
                                    asynchronous: true
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: !appThemeIcon.visible
                                    text: root.getAppGlyph(modelData.name, modelData.icon)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: appRow.isSelected ? Theme.accent : Theme.fg

                                    Behavior on color {
                                        ColorAnimation { duration: 140 }
                                    }
                                }
                            }

                            // Nome do Programa (apenas o nome, sem textos adicionais)
                            Text {
                                text: modelData.name
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                font.bold: appRow.isSelected
                                color: Theme.fg
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                Layout.alignment: Qt.AlignVCenter
                            }
                        }

                        HoverHandler {
                            id: appHover
                            onHoveredChanged: {
                                if (hovered && appRow.globalIdx >= 0) root.selectedIndex = appRow.globalIdx;
                            }
                        }

                        TapHandler {
                            onTapped: root.executeApp(modelData)
                        }
                    }
                }
            }

            // ----------------------------------------------------------
            // SETOR 2: ARQUIVOS
            // ----------------------------------------------------------
            Column {
                width: parent.width
                spacing: 2
                visible: root.visibleFiles.length > 0

                // Título do Setor
                Item {
                    width: parent.width
                    height: 20

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        text: I18n.t("files").toUpperCase()
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: Theme.accent
                    }
                }

                // Lista de Arquivos (apenas Ícone e Nome)
                Repeater {
                    model: root.visibleFiles

                    Rectangle {
                        id: fileRow
                        width: parent.width
                        height: 34
                        radius: 8

                        readonly property int globalIdx: modelData.globalIdx
                        readonly property bool isSelected: root.selectedIndex === globalIdx

                        color: isSelected ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : "transparent"

                        Behavior on color {
                            ColorAnimation { duration: 120 }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            spacing: 10

                            // Ícone do Arquivo
                            Item {
                                width: 20
                                height: 20
                                Layout.alignment: Qt.AlignVCenter
                                transformOrigin: Item.Center
                                rotation: fileRow.isSelected ? root.activeIconRotation : 0
                                scale: fileRow.isSelected ? root.activeIconScale : 1.0

                                Behavior on rotation {
                                    NumberAnimation {
                                        duration: root.iconAnimDuration
                                        easing.type: Easing.OutBack
                                        easing.overshoot: root.iconAnimOvershoot
                                    }
                                }
                                Behavior on scale {
                                    NumberAnimation {
                                        duration: root.iconAnimDuration
                                        easing.type: Easing.OutBack
                                        easing.overshoot: root.iconAnimOvershoot
                                    }
                                }

                                Text {
                                    anchors.centerIn: parent
                                    text: root.getFileGlyph(modelData.name, modelData.ext)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: fileRow.isSelected ? Theme.accent : Theme.muted

                                    Behavior on color {
                                        ColorAnimation { duration: 140 }
                                    }
                                }
                            }

                            // Nome do Arquivo (apenas o nome, sem caminho ou badges)
                            Text {
                                text: modelData.name
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                font.bold: fileRow.isSelected
                                color: Theme.fg
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                Layout.alignment: Qt.AlignVCenter
                            }
                        }

                        HoverHandler {
                            id: fileHover
                            onHoveredChanged: {
                                if (hovered && fileRow.globalIdx >= 0) root.selectedIndex = fileRow.globalIdx;
                            }
                        }

                        TapHandler {
                            onTapped: root.openFileWithPrompt(modelData)
                        }
                    }
                }
            }
        }

        // ==============================================================
        // 3. VISTA B: OPÇÕES "ABRIR COM..." (APENAS ÍCONE E NOME)
        // ==============================================================
        Column {
            id: openerCol
            width: parent.width
            spacing: 4
            visible: root.isOpenerView

            // Cabeçalho simples do seletor
            Item {
                width: parent.width
                height: 28

                RowLayout {
                    anchors.fill: parent
                    spacing: 8

                    // Botão Voltar (nf-fa-caret_left: ) - Apenas o ícone acendendo, sem contorno (Regra 8)
                    Item {
                        width: 20
                        height: 24
                        Layout.alignment: Qt.AlignVCenter

                        Text {
                            anchors.centerIn: parent
                            text: "" // nf-fa-caret_left (U+F0D9)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 15
                            color: backHover.hovered ? Theme.accent : Theme.muted

                            Behavior on color { ColorAnimation { duration: 150 } }
                        }

                        HoverHandler { id: backHover }
                        TapHandler {
                            cursorShape: Qt.PointingHandCursor
                            onTapped: {
                                root.isOpenerView = false;
                                searchInput.forceActiveFocus();
                            }
                        }
                    }

                    // Título Simples
                    Text {
                        text: I18n.t("openWith")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: true
                        color: Theme.accent
                        Layout.alignment: Qt.AlignVCenter
                    }
                }
            }

            // Lista de Opções de Abertura (apenas Ícone e Nome)
            Repeater {
                model: root.openersList

                Rectangle {
                    id: openerCard
                    width: parent.width
                    height: 36
                    radius: 8

                    readonly property bool isSelected: root.openerIndex === index || openerHover.hovered

                    color: isSelected ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12) : "transparent"

                    Behavior on color {
                        ColorAnimation { duration: 120 }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 10

                        // Ícone do Programa
                        Item {
                            width: 20
                            height: 20
                            Layout.alignment: Qt.AlignVCenter
                            transformOrigin: Item.Center
                            rotation: openerCard.isSelected ? root.activeIconRotation : 0
                            scale: openerCard.isSelected ? root.activeIconScale : 1.0

                            Behavior on rotation {
                                NumberAnimation {
                                    duration: root.iconAnimDuration
                                    easing.type: Easing.OutBack
                                    easing.overshoot: root.iconAnimOvershoot
                                }
                            }
                            Behavior on scale {
                                NumberAnimation {
                                    duration: root.iconAnimDuration
                                    easing.type: Easing.OutBack
                                    easing.overshoot: root.iconAnimOvershoot
                                }
                            }

                            Image {
                                id: openerThemeIcon
                                anchors.fill: parent
                                source: (modelData.icon && modelData.icon.startsWith("/")) ? ("file://" + modelData.icon) : ""
                                visible: status === Image.Ready
                                fillMode: Image.PreserveAspectFit
                                sourceSize.width: 28
                                sourceSize.height: 28
                                smooth: true
                                mipmap: false
                                asynchronous: true
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: !openerThemeIcon.visible
                                text: root.getOpenerGlyph(modelData.icon)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 16
                                color: openerCard.isSelected ? Theme.accent : Theme.fg

                                Behavior on color {
                                    ColorAnimation { duration: 140 }
                                }
                            }
                        }

                        // Nome do Programa
                        Text {
                            text: modelData.name
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            font.bold: openerCard.isSelected
                            color: Theme.fg
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            Layout.alignment: Qt.AlignVCenter
                        }
                    }

                    HoverHandler {
                        id: openerHover
                        onHoveredChanged: {
                            if (hovered) root.openerIndex = index;
                        }
                    }

                    TapHandler {
                        onTapped: root.executeOpener(modelData)
                    }
                }
            }
        }
    }
}
