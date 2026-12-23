import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    signal closeRequested()
    signal copyRequested(string itemId)

    readonly property bool isInputFocused: searchInput.activeFocus

    property var allItems: []
    property string activeTab: "all" // "all" | "image" | "text"
    property bool isTabBarVisible: false
    property string searchText: ""
    property int selectedIndex: 0
    property int hoveredIndex: -1
    property bool listNavigationActive: false
    property var expandedIds: ({})
    property int focusAttempts: 0

    function formatReadableUrls(str): string {
        if (!str || str.indexOf("%") === -1) return str || "";
        return str.replace(/\b(?:https?|ftps?|file):\/\/[^\s<>'"]+/gi, url => {
            return url.replace(/(?:%[C-Fc-f][0-9A-Fa-f](?:%[89ABab][0-9A-Fa-f]){1,3})+/g, seq => {
                try {
                    return decodeURIComponent(seq);
                } catch (e) {
                    return seq;
                }
            });
        });
    }

    function stripDiacritics(str): string {
        if (!str || str.length === 0) return "";
        return str.normalize("NFD").replace(/[\u0300-\u036f]/g, "");
    }

    function displayTextForItem(item): string {
        if (!item) return "";
        let s = (item.text && item.text.length > 0) ? item.text.slice(0, 1200) : (item.preview || "");
        let cleaned = s.replace(/\r\n/g, "\n").replace(/\r/g, "\n").replace(/^\n+/, "");
        return root.formatReadableUrls(cleaned);
    }

    function isItemExpanded(item): bool {
        if (!item || !item.id) return false;
        return root.expandedIds[item.id] === true;
    }

    function setItemExpanded(item, expanded): void {
        if (!item || !item.id) return;
        let nextMap = Object.assign({}, root.expandedIds);
        if (expanded) {
            nextMap[item.id] = true;
        } else {
            delete nextMap[item.id];
        }
        root.expandedIds = nextMap;
        if (expanded) {
            Qt.callLater(() => {
                listView.positionViewAtIndex(root.selectedIndex, ListView.Contain);
            });
        }
    }

    function toggleItemExpanded(item): void {
        root.setItemExpanded(item, !root.isItemExpanded(item));
    }

    function handlePlusMinusKey(event): bool {
        let isPlus = (event.key === Qt.Key_Plus || event.text === "+");
        let isMinus = (event.key === Qt.Key_Minus || event.text === "-");
        if (!isPlus && !isMinus) return false;

        let activeOverOption = (root.hoveredIndex >= 0 || root.listNavigationActive || searchInput.text.length === 0);
        if (!activeOverOption) return false;

        let targetIdx = (root.hoveredIndex >= 0) ? root.hoveredIndex : root.selectedIndex;
        let arr = root.filteredItems || [];
        if (targetIdx < 0 || targetIdx >= arr.length) return false;
        let item = arr[targetIdx];
        if (!item || !item.id) return false;

        if (isPlus) {
            root.toggleItemExpanded(item);
        } else {
            root.setItemExpanded(item, false);
        }
        event.accepted = true;
        return true;
    }

    function handleFavoriteKey(event): bool {
        let isCtrl = Boolean(event.modifiers & Qt.ControlModifier);
        let isF = (event.key === Qt.Key_F || event.text === "\u0006" || event.text === "f" || event.text === "F");
        if ((!isCtrl || !isF) && event.text !== "\u0006") return false;

        let targetIdx = (root.hoveredIndex >= 0) ? root.hoveredIndex : root.selectedIndex;
        let arr = root.filteredItems || [];
        if (targetIdx < 0 || targetIdx >= arr.length) return false;
        let item = arr[targetIdx];
        if (!item || !item.id) return false;

        root.toggleFavorite(item.id);
        event.accepted = true;
        return true;
    }

    function handleDeleteKey(event): bool {
        let arr = root.filteredItems || [];
        if (arr.length === 0) return false;

        let editingSearch = searchInput.activeFocus
            && root.hoveredIndex < 0
            && !root.listNavigationActive
            && searchInput.text.length > 0
            && (searchInput.cursorPosition < searchInput.text.length || searchInput.selectedText.length > 0);
        if (editingSearch) return false;

        let targetIdx = (root.hoveredIndex >= 0) ? root.hoveredIndex : root.selectedIndex;
        if (targetIdx < 0 || targetIdx >= arr.length) return false;

        root.deleteItem(arr[targetIdx].id);
        event.accepted = true;
        return true;
    }

    readonly property var tabKeys: ["all", "favorite", "text", "image"]

    readonly property var searchWords: {
        let q = (root.searchText || "").trim().toLowerCase();
        if (q.length === 0) return [];
        return q.split(/\s+/).filter(w => w.length > 0);
    }

    function formatTimeLabel(ts): string {
        if (!ts || ts <= 0) return "";
        let nowSec = Math.floor(Date.now() / 1000);
        let diff = Math.max(0, nowSec - ts);
        if (diff < 60) return I18n.t("clipboardJustNow");
        if (diff < 3600) return Math.floor(diff / 60) + " " + I18n.t("clipboardMinutesAgo");
        if (diff < 86400) return Math.floor(diff / 3600) + " " + I18n.t("clipboardHoursAgo");
        let d = new Date(ts * 1000);
        let hh = String(d.getHours()).padStart(2, '0');
        let mm = String(d.getMinutes()).padStart(2, '0');
        let dd = String(d.getDate()).padStart(2, '0');
        let mo = String(d.getMonth() + 1).padStart(2, '0');
        return dd + "/" + mo + " " + hh + ":" + mm;
    }

    function itemMatchesSearch(item): bool {
        if (!item) return false;
        let words = root.searchWords;
        if (!words || words.length === 0) return true;

        let rawCorpus = [
            root.displayTextForItem(item),
            item.text || "",
            item.preview || "",
            item.rawPreview || "",
            item.label || "",
            item.mime || "",
            item.search || "",
            root.formatTimeLabel(item.timestamp)
        ].join(" ").toLowerCase();
        let foldedCorpus = root.stripDiacritics(rawCorpus);

        for (let i = 0; i < words.length; i++) {
            let w = words[i];
            let wf = root.stripDiacritics(w);
            if (rawCorpus.indexOf(w) === -1 && foldedCorpus.indexOf(wf) === -1) return false;
        }
        return true;
    }

    readonly property var searchMatchedItems: {
        let src = root.allItems || [];
        if (root.searchWords.length === 0) return src;
        let out = [];
        for (let i = 0; i < src.length; i++) {
            if (root.itemMatchesSearch(src[i])) out.push(src[i]);
        }
        return out;
    }

    readonly property int matchedAllCount: searchMatchedItems.length
    readonly property int matchedFavoriteCount: {
        let c = 0;
        let src = root.searchMatchedItems || [];
        for (let i = 0; i < src.length; i++) {
            if (src[i].favorite === true) c++;
        }
        return c;
    }
    readonly property int matchedTextCount: {
        let c = 0;
        for (let i = 0; i < searchMatchedItems.length; i++) {
            if (searchMatchedItems[i].type === "text") c++;
        }
        return c;
    }
    readonly property int matchedImageCount: Math.max(0, matchedAllCount - matchedTextCount)

    readonly property var filteredItems: {
        let base = root.searchMatchedItems || [];
        if (root.activeTab === "all") return base;
        if (root.activeTab === "favorite") {
            let out = [];
            for (let i = 0; i < base.length; i++) {
                if (base[i].favorite === true) out.push(base[i]);
            }
            return out;
        }
        let out = [];
        for (let i = 0; i < base.length; i++) {
            if (base[i].type === root.activeTab) out.push(base[i]);
        }
        return out;
    }

    function countForTab(key): int {
        if (key === "favorite") return root.matchedFavoriteCount;
        if (key === "text") return root.matchedTextCount;
        if (key === "image") return root.matchedImageCount;
        return root.matchedAllCount;
    }

    function labelForTab(key): string {
        if (key === "favorite") return I18n.t("clipboardTabFavorite");
        if (key === "text") return I18n.t("clipboardTabText");
        if (key === "image") return I18n.t("clipboardTabImage");
        return I18n.t("clipboardTabAll");
    }

    function iconForTab(key): string {
        if (key === "favorite") return "󰓎";
        if (key === "text") return "󰦨";
        if (key === "image") return "󰋩";
        return "󰆒";
    }

    function cycleTab(step): void {
        let idx = root.tabKeys.indexOf(root.activeTab);
        if (idx < 0) idx = 0;
        let next = (idx + step + root.tabKeys.length) % root.tabKeys.length;
        root.activeTab = root.tabKeys[next];
        root.selectedIndex = 0;
        root.isTabBarVisible = true;
        tabHideTimer.restart();
    }

    function hideTabBarNow(): void {
        tabHideTimer.stop();
        root.isTabBarVisible = false;
    }

    function moveSelection(delta): void {
        if (root.isTabBarVisible) {
            root.hideTabBarNow();
        }
        root.listNavigationActive = true;
        let total = root.filteredItems.length;
        if (total <= 0) {
            root.selectedIndex = 0;
            return;
        }
        let next = root.selectedIndex + delta;
        if (next < 0) next = 0;
        if (next >= total) next = total - 1;
        root.selectedIndex = next;
        listView.positionViewAtIndex(next, ListView.Contain);
    }

    function activateItem(item): void {
        if (!item || !item.id) return;
        root.copyRequested(item.id);
        root.closeRequested();
    }

    function activateSelected(): void {
        let arr = root.filteredItems;
        if (!arr || arr.length === 0) return;
        let idx = Math.max(0, Math.min(root.selectedIndex, arr.length - 1));
        root.activateItem(arr[idx]);
    }

    function toggleFavorite(id): void {
        if (!id) return;
        favProc.running = false;
        favProc.command = [Theme.binDir + "/qs-clipboard", "fav", "toggle", id];
        favProc.running = true;
    }

    function deleteItem(id): void {
        if (!id) return;
        if (root.expandedIds[id]) {
            let nextMap = Object.assign({}, root.expandedIds);
            delete nextMap[id];
            root.expandedIds = nextMap;
        }
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-clipboard", "delete", id];
        actionProc.running = true;
    }

    function clearAllHistory(): void {
        root.expandedIds = ({});
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-clipboard", "clear", "all"];
        actionProc.running = true;
    }

    function refresh(): void {
        listProc.running = false;
        listProc.running = true;
    }

    function resetAndFocus(): void {
        root.activeTab = "all";
        root.isTabBarVisible = false;
        tabHideTimer.stop();
        root.searchText = "";
        root.selectedIndex = 0;
        root.hoveredIndex = -1;
        root.listNavigationActive = false;
        root.expandedIds = ({});
        root.focusAttempts = 0;
        root.refresh();
        Qt.callLater(() => {
            searchInput.forceActiveFocus();
            if (!searchInput.activeFocus) {
                focusWatcherTimer.restart();
            }
        });
    }

    onFilteredItemsChanged: {
        if (root.selectedIndex >= root.filteredItems.length) {
            root.selectedIndex = Math.max(0, root.filteredItems.length - 1);
        }
    }

    // Dimensões intrínsecas dinâmicas alinhadas exatamente à SearchScreen.qml (Regra 2)
    readonly property real computedListHeight: {
        let arr = root.filteredItems || [];
        if (arr.length === 0) return 0;
        let h = 0;
        for (let i = 0; i < arr.length; i++) {
            if (i > 0) h += 2;
            let exp = root.isItemExpanded(arr[i]);
            if (arr[i].type === "image") {
                h += exp ? 216 : 56;
            } else {
                h += exp ? 108 : 60;
            }
            if (h >= 392) return 392;
        }
        return Math.min(392, h);
    }

    readonly property real computedHeight: {
        let headerAndDiv = 6 + 38 + 6 + 1 + 6; // margens + header + divisória
        if (root.filteredItems.length === 0) {
            return headerAndDiv + 48 + 10;
        }
        return headerAndDiv + root.computedListHeight + 12;
    }

    implicitWidth: 460
    implicitHeight: computedHeight
    width: implicitWidth
    height: implicitHeight

    focus: true
    Keys.priority: Keys.BeforeItem

    Keys.onEscapePressed: event => {
        event.accepted = true;
        root.closeRequested();
    }
    Keys.onTabPressed: event => {
        event.accepted = true;
        root.cycleTab(1);
    }
    Keys.onBacktabPressed: event => {
        event.accepted = true;
        root.cycleTab(-1);
    }
    Keys.onUpPressed: event => {
        event.accepted = true;
        root.moveSelection(-1);
    }
    Keys.onDownPressed: event => {
        event.accepted = true;
        root.moveSelection(1);
    }
    Keys.onReturnPressed: event => {
        event.accepted = true;
        root.activateSelected();
    }
    Keys.onEnterPressed: event => {
        event.accepted = true;
        root.activateSelected();
    }
    Keys.onDeletePressed: event => {
        root.handleDeleteKey(event);
    }
    Keys.onPressed: event => {
        if (root.handlePlusMinusKey(event)) return;
        if (root.handleFavoriteKey(event)) return;
        if (!searchInput || searchInput.activeFocus) return;

        if (event.key === Qt.Key_Backspace) {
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
            searchInput.text = searchInput.text + event.text;
            searchInput.cursorPosition = searchInput.text.length;
            searchInput.forceActiveFocus();
        }
    }

    Timer {
        id: tabHideTimer
        interval: 1600
        repeat: false
        onTriggered: {
            if (!tabBarHover.hovered) {
                root.isTabBarVisible = false;
            } else {
                tabHideTimer.restart();
            }
        }
    }

    Timer {
        id: focusWatcherTimer
        interval: 40
        repeat: true
        running: false
        onTriggered: {
            if (searchInput.activeFocus) {
                stop();
                return;
            }
            root.focusAttempts++;
            searchInput.forceActiveFocus();
            if (searchInput.activeFocus || root.focusAttempts >= 10) {
                stop();
            }
        }
    }

    Component.onCompleted: root.resetAndFocus()

    onVisibleChanged: {
        if (visible) {
            root.resetAndFocus();
        } else {
            focusWatcherTimer.stop();
            tabHideTimer.stop();
        }
    }

    Process {
        id: listProc
        command: [Theme.binDir + "/qs-clipboard", "list", "all"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0 && trimmed.startsWith("{")) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.allItems = parsed.items || [];
                    } catch (e) {}
                }
            }
        }
    }

    Process {
        id: actionProc
        onExited: (exitCode, exitStatus) => {
            root.refresh();
        }
    }

    Process {
        id: favProc
        onExited: (exitCode, exitStatus) => {
            root.refresh();
        }
    }

    // Monitora alterações do cache via inotify C apenas enquanto o menu estiver visível
    Process {
        id: watchProc
        command: [Theme.binDir + "/qs-clipboard", "watch"]
        running: root.visible
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                if (data.trim().length > 0) {
                    root.refresh();
                }
            }
        }
    }

    // ==============================================================
    // LAYOUT PRINCIPAL ESTILO SearchScreen.qml (Sem Título no Topo)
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

        // 1. BARRA SUPERIOR (Busca por padrão ⇄ Abas Tudo/Imagem/Texto temporárias ao pressionar Tab)
        Item {
            id: headerArea
            width: parent.width
            height: 38

            readonly property bool canRightAction: !root.isTabBarVisible && (searchInput.text.length > 0 || root.allItems.length > 0)
            readonly property bool showRightAction: canRightAction && (searchRightHover.hovered || rightActionMouse.containsMouse)

            // Sensor passivo no canto direito da busca: revela apagar texto / limpar histórico somente ao posicionar o mouse ali
            Item {
                id: searchRightSensor
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 34
                z: 10
                visible: headerArea.canRightAction

                HoverHandler {
                    id: searchRightHover
                    enabled: headerArea.canRightAction
                }
            }

            // Modo A: Barra de Pesquisa (mantém foco ativo mesmo oculta para captar digitação imediata)
            RowLayout {
                id: searchHeaderRow
                anchors.fill: parent
                spacing: 8
                opacity: root.isTabBarVisible ? 0.0 : 1.0
                z: root.isTabBarVisible ? 0 : 2

                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                // Lupa ou ícone discreto indicando o filtro ativo (clicável para abrir abas também)
                Item {
                    Layout.preferredWidth: 20
                    Layout.preferredHeight: 28
                    Layout.alignment: Qt.AlignVCenter

                    Text {
                        anchors.centerIn: parent
                        text: root.activeTab === "all" ? "" : root.iconForTab(root.activeTab)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        color: (root.activeTab !== "all" || searchInput.text.length > 0 || modeIconMouse.containsMouse)
                            ? Theme.accent
                            : Theme.muted

                        Behavior on color { ColorAnimation { duration: 140 } }
                    }

                    MouseArea {
                        id: modeIconMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: !root.isTabBarVisible
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.isTabBarVisible = true;
                            tabHideTimer.restart();
                            searchInput.forceActiveFocus();
                        }
                    }
                }

                TextInput {
                    id: searchInput
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    verticalAlignment: TextInput.AlignVCenter
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: Theme.fg
                    selectionColor: Theme.accent
                    selectedTextColor: Theme.bg
                    selectByMouse: true
                    focus: true
                    clip: true
                    enabled: true
                    text: root.searchText

                    Text {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        visible: searchInput.text.length === 0
                        text: I18n.t("clipboardSearchPlaceholder")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: Theme.muted
                        elide: Text.ElideRight
                    }

                    onTextChanged: {
                        if (root.searchText !== text) {
                            root.listNavigationActive = false;
                            root.searchText = text;
                            root.selectedIndex = 0;
                            if (root.isTabBarVisible) {
                                root.hideTabBarNow();
                            }
                        }
                    }

                    Keys.onPressed: event => {
                        if (!root.handlePlusMinusKey(event)) {
                            root.handleFavoriteKey(event);
                        }
                    }
                    Keys.onDeletePressed: event => {
                        root.handleDeleteKey(event);
                    }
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
                        root.cycleTab(1);
                    }
                    Keys.onBacktabPressed: event => {
                        event.accepted = true;
                        root.cycleTab(-1);
                    }
                    Keys.onReturnPressed: event => {
                        event.accepted = true;
                        root.activateSelected();
                    }
                    Keys.onEnterPressed: event => {
                        event.accepted = true;
                        root.activateSelected();
                    }
                    Keys.onEscapePressed: event => {
                        event.accepted = true;
                        root.closeRequested();
                    }
                }
            }

            // Botão sobreposto no canto direito (invisível até o mouse entrar na área dele, sem deslocar o texto)
            Rectangle {
                id: rightActionBtn
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: 28
                height: 28
                radius: 7
                z: 12
                color: rightActionMouse.containsMouse ? Theme.surfaceHover : Theme.surface
                border.width: 1
                border.color: Theme.surfaceBorder
                opacity: headerArea.showRightAction ? 1.0 : 0.0
                visible: opacity > 0.01
                enabled: headerArea.showRightAction

                Behavior on opacity { NumberAnimation { duration: 130 } }
                Behavior on color { ColorAnimation { duration: 120 } }

                Text {
                    anchors.centerIn: parent
                    text: searchInput.text.length > 0 ? "󰁮" : "󰃢"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: rightActionMouse.containsMouse
                        ? (searchInput.text.length > 0 ? Theme.accent : Theme.dangerRed)
                        : Theme.muted
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                MouseArea {
                    id: rightActionMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: headerArea.showRightAction
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (searchInput.text.length > 0) {
                            searchInput.text = "";
                            searchInput.forceActiveFocus();
                        } else {
                            root.clearAllHistory();
                            searchInput.forceActiveFocus();
                        }
                    }
                }
            }

            // Modo B: Abas Tudo / Imagem / Texto (aparecem temporariamente no lugar da busca ao pressionar Tab)
            Rectangle {
                id: tabBarOverlay
                anchors.fill: parent
                anchors.topMargin: 3
                anchors.bottomMargin: 3
                radius: 9
                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)
                border.width: 1
                border.color: Theme.surfaceBorder
                opacity: root.isTabBarVisible ? 1.0 : 0.0
                visible: opacity > 0.01
                z: root.isTabBarVisible ? 5 : 0

                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                HoverHandler {
                    id: tabBarHover
                    enabled: root.isTabBarVisible
                    onHoveredChanged: {
                        if (!hovered && root.isTabBarVisible) {
                            tabHideTimer.restart();
                        }
                    }
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.margins: 3
                    spacing: 4

                    Repeater {
                        model: root.tabKeys

                        delegate: Rectangle {
                            id: tabBtn
                            readonly property bool isTabActive: root.activeTab === modelData
                            readonly property int tabCount: root.countForTab(modelData)

                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: 7
                            color: isTabActive
                                ? Theme.accent
                                : (tabMouse.containsMouse ? Theme.surfaceHover : "transparent")

                            Behavior on color { ColorAnimation { duration: 140 } }

                            Row {
                                anchors.centerIn: parent
                                spacing: 6

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: root.iconForTab(modelData)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    color: isTabActive ? Theme.bg : (tabMouse.containsMouse ? Theme.accent : Theme.muted)
                                }

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: root.labelForTab(modelData)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    font.bold: true
                                    color: isTabActive ? Theme.bg : Theme.fg
                                }

                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: Math.max(16, cntTxt.implicitWidth + 8)
                                    height: 15
                                    radius: 5
                                    color: isTabActive
                                        ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.22)
                                        : Theme.surfaceHover

                                    Text {
                                        id: cntTxt
                                        anchors.centerIn: parent
                                        text: String(tabBtn.tabCount)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: isTabActive ? Theme.bg : Theme.muted
                                    }
                                }
                            }

                            MouseArea {
                                id: tabMouse
                                anchors.fill: parent
                                enabled: root.isTabBarVisible
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.activeTab = modelData;
                                    root.selectedIndex = 0;
                                    tabHideTimer.restart();
                                    searchInput.forceActiveFocus();
                                }
                            }
                        }
                    }
                }
            }
        }

        // Divisória sutil idêntica à SearchScreen.qml
        Rectangle {
            width: parent.width
            height: 1
            color: Theme.surfaceBorder
        }

        // 2. ESTADO VAZIO (Estilo SearchScreen.qml)
        Item {
            width: parent.width
            height: 48
            visible: root.filteredItems.length === 0

            Row {
                anchors.centerIn: parent
                spacing: 8

                Text {
                    text: root.allItems.length === 0 ? "󰅌" : "󰍉"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 15
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: root.allItems.length === 0 ? I18n.t("clipboardEmpty") : I18n.t("clipboardNoResults")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }

        // 3. LISTA DE RESULTADOS (Do mais recente para o mais antigo, estética limpa SearchScreen)
        Item {
            width: parent.width
            height: root.computedListHeight
            visible: root.filteredItems.length > 0
            clip: true

            ListView {
                id: listView
                anchors.fill: parent
                spacing: 2
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: root.filteredItems
                currentIndex: root.selectedIndex

                delegate: Rectangle {
                    id: clipRow
                    readonly property bool isImage: modelData.type === "image"
                    readonly property bool isExpanded: root.isItemExpanded(modelData)
                    readonly property bool isFavorite: Boolean(modelData.favorite)
                    readonly property bool isSelected: index === root.selectedIndex
                    readonly property bool isHovered: rowMouse.containsMouse || rightZoneHover.hovered || expandMouse.containsMouse || delMouse.containsMouse || favMouse.containsMouse
                    readonly property string bodyText: isImage
                        ? (I18n.t("clipboardImage") + (modelData.width > 0 ? (" • " + modelData.width + "×" + modelData.height) : ""))
                        : root.displayTextForItem(modelData)
                    readonly property bool canExpand: isImage || previewTxt.truncated || isExpanded || bodyText.split("\n").length > 2
                    readonly property bool showRowActions: rightZoneHover.hovered || expandMouse.containsMouse || delMouse.containsMouse || favMouse.containsMouse

                    width: listView.width
                    height: isImage ? (isExpanded ? 216 : 56) : (isExpanded ? 108 : 60)
                    radius: 8
                    color: isSelected
                        ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                        : (isHovered ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06) : "transparent")

                    Behavior on height { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                    Behavior on color { ColorAnimation { duration: 120 } }

                    // Sensor passivo na área direita do card: revela botões de ação somente quando o cursor posiciona ali
                    Item {
                        id: rowRightSensor
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: (clipRow.isImage && clipRow.isExpanded) ? 46 : parent.height
                        width: clipRow.canExpand ? 78 : 54
                        z: 10

                        HoverHandler {
                            id: rightZoneHover
                        }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: {
                            root.hoveredIndex = index;
                            root.selectedIndex = index;
                        }
                        onExited: {
                            if (root.hoveredIndex === index && !rightZoneHover.hovered && !expandMouse.containsMouse && !delMouse.containsMouse && !favMouse.containsMouse) {
                                root.hoveredIndex = -1;
                            }
                        }
                        onClicked: mouse => {
                            if (mouse.button === Qt.LeftButton) {
                                root.activateItem(modelData);
                            }
                        }
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 8
                        anchors.topMargin: 6
                        anchors.bottomMargin: 6
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: !(clipRow.isImage && clipRow.isExpanded)
                            Layout.preferredHeight: (clipRow.isImage && clipRow.isExpanded) ? 34 : -1
                            spacing: 10

                            // Miniatura da Imagem (recolhida) ou Ícone (Texto / Imagem expandida)
                            Item {
                                Layout.preferredWidth: (clipRow.isImage && !clipRow.isExpanded) ? 72 : 20
                                Layout.preferredHeight: (clipRow.isImage && !clipRow.isExpanded) ? 44 : 20
                                Layout.alignment: clipRow.isImage ? Qt.AlignVCenter : Qt.AlignTop
                                Layout.topMargin: clipRow.isImage ? 0 : 2

                                Rectangle {
                                    visible: clipRow.isImage && !clipRow.isExpanded
                                    anchors.fill: parent
                                    radius: 6
                                    color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.55)
                                    border.width: 1
                                    border.color: Theme.surfaceBorder
                                    clip: true

                                    Image {
                                        anchors.fill: parent
                                        anchors.margins: 2
                                        source: (clipRow.isImage && !clipRow.isExpanded && modelData.path) ? ("file://" + modelData.path) : ""
                                        fillMode: Image.PreserveAspectFit
                                        asynchronous: true
                                        cache: true
                                        sourceSize.width: 200
                                        sourceSize.height: 120
                                        smooth: true
                                    }
                                }

                                Text {
                                    visible: !clipRow.isImage || clipRow.isExpanded
                                    anchors.centerIn: parent
                                    text: clipRow.isImage ? "󰋩" : "󰦨"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 15
                                    color: clipRow.isSelected ? Theme.accent : Theme.muted
                                }
                            }

                            // Prévia / Descrição (2 linhas por padrão / 5 linhas expandido em texto; header limpo em imagem)
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: !(clipRow.isImage && clipRow.isExpanded)
                                Layout.alignment: Qt.AlignVCenter
                                spacing: 2

                                Text {
                                    id: previewTxt
                                    Layout.fillWidth: true
                                    Layout.fillHeight: !clipRow.isImage
                                    text: clipRow.bodyText
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    font.bold: clipRow.isSelected
                                    color: Theme.fg
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: clipRow.isImage ? 15 : 16
                                    wrapMode: clipRow.isImage ? Text.NoWrap : Text.WrapAtWordBoundaryOrAnywhere
                                    maximumLineCount: clipRow.isImage ? 1 : (clipRow.isExpanded ? 5 : 2)
                                    elide: Text.ElideRight
                                    verticalAlignment: clipRow.isImage ? Text.AlignVCenter : Text.AlignTop
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 14
                                    spacing: 6

                                    Text {
                                        visible: clipRow.isFavorite
                                        text: "󰓎"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: Theme.accent
                                    }

                                    Text {
                                        text: modelData.label || ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: clipRow.isSelected ? Theme.accent : Theme.muted
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }

                                    Text {
                                        text: root.formatTimeLabel(modelData.timestamp)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: Theme.muted
                                    }
                                }
                            }
                        }

                        // Visualização ampliada da imagem ao expandir (seta ou tecla '+')
                        Rectangle {
                            id: expandedImageBox
                            visible: clipRow.isImage && clipRow.isExpanded
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: 8
                            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.55)
                            border.width: 1
                            border.color: Theme.surfaceBorder
                            clip: true

                            Image {
                                anchors.fill: parent
                                anchors.margins: 4
                                source: (clipRow.isImage && clipRow.isExpanded && modelData.path) ? ("file://" + modelData.path) : ""
                                fillMode: Image.PreserveAspectFit
                                asynchronous: true
                                cache: true
                                sourceSize.width: 680
                                sourceSize.height: 360
                                smooth: true
                            }
                        }
                    }

                    // Overlay flutuante dos botões Favorito, Expandir e Excluir (invisível até passar o mouse na área direita)
                    Rectangle {
                        id: actionsOverlay
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: (clipRow.isImage && !clipRow.isExpanded) ? 15 : 6
                        width: clipRow.canExpand ? 74 : 50
                        height: 26
                        radius: 7
                        z: 12
                        color: Theme.surface
                        border.width: 1
                        border.color: Theme.surfaceBorder
                        opacity: clipRow.showRowActions ? 1.0 : 0.0
                        visible: opacity > 0.01
                        enabled: clipRow.showRowActions

                        Behavior on opacity { NumberAnimation { duration: 130 } }

                        Row {
                            anchors.centerIn: parent
                            spacing: 2

                            // Botão de Favorito (Estrela acendendo sem contorno)
                            Rectangle {
                                id: favBtn
                                width: 22
                                height: 22
                                radius: 5
                                color: favMouse.containsMouse ? Theme.surfaceHover : "transparent"

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: clipRow.isFavorite ? "󰓎" : "󰓏"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: (clipRow.isFavorite || favMouse.containsMouse) ? Theme.accent : Theme.muted

                                    Behavior on color { ColorAnimation { duration: 120 } }
                                }

                                MouseArea {
                                    id: favMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: clipRow.showRowActions
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: {
                                        root.hoveredIndex = index;
                                        root.selectedIndex = index;
                                    }
                                    onClicked: mouse => {
                                        mouse.accepted = true;
                                        root.toggleFavorite(modelData.id);
                                        searchInput.forceActiveFocus();
                                    }
                                }
                            }

                            // Seta sem contorno para expandir/encolher - Regra 8
                            Item {
                                id: expandBtn
                                visible: clipRow.canExpand
                                width: clipRow.canExpand ? 20 : 0
                                height: 22

                                Text {
                                    anchors.centerIn: parent
                                    text: clipRow.isExpanded ? "" : ""
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 14
                                    color: expandMouse.containsMouse ? Theme.accent : Theme.muted

                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }

                                MouseArea {
                                    id: expandMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: clipRow.showRowActions && clipRow.canExpand
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: {
                                        root.hoveredIndex = index;
                                        root.selectedIndex = index;
                                    }
                                    onClicked: mouse => {
                                        mouse.accepted = true;
                                        root.toggleItemExpanded(modelData);
                                        searchInput.forceActiveFocus();
                                    }
                                }
                            }

                            // Botão de exclusão individual
                            Rectangle {
                                width: 22
                                height: 22
                                radius: 5
                                color: delMouse.containsMouse ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18) : "transparent"

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰆴"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    color: delMouse.containsMouse ? Theme.dangerRed : Theme.muted
                                }

                                MouseArea {
                                    id: delMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: clipRow.showRowActions
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: {
                                        root.hoveredIndex = index;
                                        root.selectedIndex = index;
                                    }
                                    onClicked: mouse => {
                                        mouse.accepted = true;
                                        root.deleteItem(modelData.id);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
