import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.SystemTray
import Quickshell.Widgets
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    // Referência à janela principal Quickshell (PanelWindow) para ancoragem do TrayContextMenu
    property var parentWindow: null

    property var workspacesList: []
    property string hoveredAddress: ""
    property string hoveredTrayLabel: ""
    property string focusSection: "workspaces"
    property int selectedWorkspaceIndex: 0
    property int selectedTrayIndex: 0
    property bool hasInitialStatusCompleted: false
    property bool isInitialLoadComplete: false

    readonly property string effectiveTrayLabel: {
        if (root.hoveredTrayLabel.length > 0) return root.hoveredTrayLabel;
        if (root.focusSection === "tray" && root.selectedTrayIndex >= 0 && root.selectedTrayIndex < root.trayCount) {
            return root.resolveTrayLabel(root.trayItems[root.selectedTrayIndex]);
        }
        return "";
    }

    // Estado de arrastar-e-soltar e menu de movimentação entre workspaces
    property var draggingWin: null
    property string dragSourceWs: ""
    property bool isDragging: false
    property real pressStartX: 0
    property real pressStartY: 0
    property real dragGhostX: 0
    property real dragGhostY: 0
    property string dropTargetWs: ""

    property var moveMenuWin: null
    property string moveMenuSourceWs: ""
    property real moveMenuX: 0
    property real moveMenuY: 0

    // Estado do menu de contexto flutuante da bandeja (aberto em janela Overlay própria)
    property var activeMenuHandle: null
    property real activeMenuX: 0
    property real activeMenuY: 0

    readonly property var trayItems: (SystemTray.items && SystemTray.items.values) ? SystemTray.items.values : []
    readonly property int trayCount: trayItems.length

    // Dimensões intrínsecas calculadas dinamicamente pelo conteúdo (Regra 2 do GEMINI.md)
    readonly property int cardWidth: 184
    readonly property int cardSpacing: 10
    readonly property int previewWidth: cardWidth - 16
    readonly property int previewHeight: 108
    readonly property int gridColumns: Math.max(1, Math.min(4, root.workspacesList.length > 0 ? root.workspacesList.length : 4))

    signal closeRequested()
    signal jumpRequested(var cmdArgs)
    signal initialLoadCompleted()

    implicitWidth: 20 + (gridColumns * cardWidth) + ((gridColumns - 1) * cardSpacing)
    implicitHeight: Math.min(610, cardBg.implicitHeight)

    focus: true
    Keys.priority: Keys.BeforeItem

    function toggleFocusSection(): void {
        if (root.trayCount <= 0) return;
        root.focusSection = (root.focusSection === "workspaces") ? "tray" : "workspaces";
        if (root.focusSection === "tray") {
            root.selectedTrayIndex = Math.max(0, Math.min(root.trayCount - 1, root.selectedTrayIndex));
        } else {
            root.selectedWorkspaceIndex = Math.max(0, Math.min(Math.max(0, root.workspacesList.length - 1), root.selectedWorkspaceIndex));
        }
    }

    function syncWorkspaceSelectionToActive(): void {
        if (!root.workspacesList || root.workspacesList.length === 0) {
            root.selectedWorkspaceIndex = 0;
            return;
        }
        for (let i = 0; i < root.workspacesList.length; i++) {
            if (root.workspacesList[i] && root.workspacesList[i].isActive === true) {
                root.selectedWorkspaceIndex = i;
                return;
            }
        }
        if (root.selectedWorkspaceIndex >= root.workspacesList.length) {
            root.selectedWorkspaceIndex = 0;
        }
    }

    function ensureWorkspaceVisible(idx): void {
        if (!wsScroll || idx < 0 || idx >= wsRepeater.count) return;
        let card = wsRepeater.itemAt(idx);
        if (!card) return;
        let topY = card.y;
        let bottomY = card.y + card.height;
        if (topY < wsScroll.contentY) {
            wsScroll.contentY = Math.max(0, topY);
        } else if (bottomY > wsScroll.contentY + wsScroll.height) {
            wsScroll.contentY = Math.max(0, bottomY - wsScroll.height);
        }
    }

    function refresh(): void {
        root.hoveredAddress = "";
        root.hoveredTrayLabel = "";
        root.focusSection = "workspaces";
        root.moveMenuWin = null;
        root.activeMenuHandle = null;
        root.draggingWin = null;
        root.isDragging = false;
        root.dropTargetWs = "";
        root.syncWorkspaceSelectionToActive();
        if (root.trayCount === 0) {
            root.selectedTrayIndex = 0;
        } else if (root.selectedTrayIndex >= root.trayCount) {
            root.selectedTrayIndex = root.trayCount - 1;
        }
        statusProc.running = false;
        statusProc.running = true;
        if (root.visible) {
            root.forceActiveFocus();
        }
    }

    function refreshLive(): void {
        if (root.isDragging) return;
        statusProc.running = false;
        statusProc.running = true;
    }

    function removeWindowOptimistically(addr): void {
        if (!addr || addr.length === 0) return;
        let updatedWs = [];
        for (let i = 0; i < root.workspacesList.length; i++) {
            let ws = Object.assign({}, root.workspacesList[i]);
            let wins = Array.isArray(ws.windows) ? ws.windows : [];
            let filtered = [];
            for (let j = 0; j < wins.length; j++) {
                if (wins[j] && wins[j].address !== addr) {
                    filtered.push(wins[j]);
                }
            }
            ws.windows = filtered;
            updatedWs.push(ws);
        }
        root.workspacesList = updatedWs;
        if (root.hoveredAddress === addr) root.hoveredAddress = "";
        if (root.moveMenuWin && root.moveMenuWin.address === addr) root.moveMenuWin = null;
    }

    function closeWindow(addr): void {
        if (!addr || addr.length === 0) return;
        root.removeWindowOptimistically(addr);
        moveProc.running = false;
        moveProc.command = [Theme.binDir + "/qs-windows", "close", addr];
        moveProc.running = true;
    }

    function closeWorkspaceWindows(wsIdx): void {
        if (!root.workspacesList || wsIdx < 0 || wsIdx >= root.workspacesList.length) return;
        let ws = root.workspacesList[wsIdx];
        if (!ws || !Array.isArray(ws.windows) || ws.windows.length === 0) return;

        let addrs = [];
        for (let i = 0; i < ws.windows.length; i++) {
            let w = ws.windows[i];
            if (w && w.address && w.address.length > 0) {
                addrs.push(w.address);
            }
        }
        if (addrs.length === 0) return;

        for (let j = 0; j < addrs.length; j++) {
            root.removeWindowOptimistically(addrs[j]);
        }

        closeWsProc.running = false;
        closeWsProc.command = [
            "sh",
            "-c",
            "bin=\"$1\"; shift; for a in \"$@\"; do \"$bin/qs-windows\" close \"$a\"; done",
            "_",
            Theme.binDir
        ].concat(addrs);
        closeWsProc.running = true;
    }

    function moveWindow(addr, targetWs): void {
        if (!addr || !targetWs || addr.length === 0 || targetWs.length === 0) return;
        root.moveMenuWin = null;
        moveProc.running = false;
        moveProc.command = [Theme.binDir + "/qs-windows", "move", addr, targetWs];
        moveProc.running = true;
    }

    function findWorkspaceAt(gx, gy): string {
        for (let i = 0; i < wsRepeater.count; i++) {
            let card = wsRepeater.itemAt(i);
            if (!card) continue;
            let pt = card.mapFromItem(root, gx, gy);
            if (pt.x >= 0 && pt.x <= card.width && pt.y >= 0 && pt.y <= card.height) {
                return card.modelData ? card.modelData.name : "";
            }
        }
        return "";
    }

    function getNextWorkspaceName(): string {
        let n = 4;
        while (n < 20) {
            let exists = false;
            for (let i = 0; i < root.workspacesList.length; i++) {
                if (root.workspacesList[i].name === String(n)) {
                    exists = true;
                    break;
                }
            }
            if (!exists) return String(n);
            n++;
        }
        return "4";
    }

    function openMoveMenu(sourceItem, winData, sourceWsName, mx, my): void {
        if (!winData || !sourceItem) return;
        root.activeMenuHandle = null;
        let pt = root.mapFromItem(sourceItem, mx, my);
        root.moveMenuX = pt.x;
        root.moveMenuY = pt.y + 8;
        root.moveMenuSourceWs = sourceWsName || "";
        root.moveMenuWin = winData;
    }

    function openTrayContextMenu(tileItem, itemData): void {
        if (!itemData || !tileItem) return;
        root.moveMenuWin = null;
        if (itemData.hasMenu && itemData.menu) {
            if (root.activeMenuHandle === itemData.menu) {
                root.activeMenuHandle = null;
                return;
            }
            let win = root.parentWindow ? root.parentWindow : (tileItem.QsWindow ? tileItem.QsWindow.window : null);
            if (win && win.contentItem) {
                let pos = win.contentItem.mapFromItem(tileItem, 0, tileItem.height + 6);
                let topMargin = win.margins ? win.margins.top : 0;
                root.activeMenuX = Math.round(pos.x);
                root.activeMenuY = Math.round(pos.y + topMargin);
            } else {
                root.activeMenuX = 0;
                root.activeMenuY = 96;
            }
            root.activeMenuHandle = itemData.menu;
        } else {
            itemData.secondaryActivate();
        }
    }

    function handleWindowPress(mouse, sourceItem, winData, sourceWsName): void {
        root.activeMenuHandle = null;
        if (mouse.button === Qt.MiddleButton) {
            mouse.accepted = true;
            if (winData && winData.address) {
                root.closeWindow(winData.address);
            }
            return;
        }
        if (mouse.button === Qt.RightButton) {
            mouse.accepted = true;
            root.openMoveMenu(sourceItem, winData, sourceWsName, mouse.x, mouse.y);
            return;
        }
        if (mouse.button === Qt.LeftButton) {
            root.moveMenuWin = null;
            let pt = root.mapFromItem(sourceItem, mouse.x, mouse.y);
            root.pressStartX = pt.x;
            root.pressStartY = pt.y;
            root.dragGhostX = pt.x;
            root.dragGhostY = pt.y;
            root.dragSourceWs = sourceWsName || "";
            root.draggingWin = winData;
            root.isDragging = false;
            root.dropTargetWs = "";
        }
    }

    function handleWindowMove(mouse, sourceItem): void {
        if (!root.draggingWin) return;
        let pt = root.mapFromItem(sourceItem, mouse.x, mouse.y);
        if (!root.isDragging) {
            if (Math.hypot(pt.x - root.pressStartX, pt.y - root.pressStartY) >= 7) {
                root.isDragging = true;
            } else {
                return;
            }
        }
        root.dragGhostX = pt.x;
        root.dragGhostY = pt.y;
        root.dropTargetWs = root.findWorkspaceAt(pt.x, pt.y);
    }

    function handleWindowRelease(mouse, winData): void {
        if (mouse.button !== Qt.LeftButton) return;
        let wasDragging = root.isDragging;
        let targetWs = root.dropTargetWs;
        let srcWs = root.dragSourceWs;
        let dragAddr = root.draggingWin ? root.draggingWin.address : (winData ? winData.address : "");

        root.draggingWin = null;
        root.isDragging = false;
        root.dropTargetWs = "";
        root.dragSourceWs = "";

        if (wasDragging) {
            if (targetWs.length > 0 && targetWs !== srcWs && dragAddr.length > 0) {
                root.moveWindow(dragAddr, targetWs);
            }
        } else if (winData) {
            root.focusWindow(winData.address);
        }
    }

    function resolvedWinIcon(winData): string {
        if (!winData) return "";
        if (winData.icon && winData.icon.length > 0) return "file://" + winData.icon;
        return root.resolveDesktopIcon(winData.class, winData.initialClass);
    }

    function focusWindow(addr): void {
        if (!addr || addr.length === 0) return;
        root.activeMenuHandle = null;
        root.jumpRequested([Theme.binDir + "/qs-windows", "focus", addr]);
        root.closeRequested();
    }

    function focusWorkspace(wsName): void {
        if (!wsName || wsName.length === 0) return;
        root.activeMenuHandle = null;
        root.jumpRequested([Theme.binDir + "/qs-windows", "focus-ws", wsName]);
        root.closeRequested();
    }

    function resolveDesktopIcon(cls, initialCls): string {
        let c1 = cls || "";
        let c2 = initialCls || "";
        let entry = (c1.length > 0 ? DesktopEntries.heuristicLookup(c1) : null)
                 || (c2.length > 0 ? DesktopEntries.heuristicLookup(c2) : null);
        if (entry && entry.icon && entry.icon.length > 0) {
            let p = Quickshell.iconPath(entry.icon, true);
            if (p && p.length > 0) return p;
        }
        if (c1.length > 0) {
            let p1 = Quickshell.iconPath(c1, true) || Quickshell.iconPath(c1.toLowerCase(), true);
            if (p1 && p1.length > 0) return p1;
        }
        if (c2.length > 0) {
            let p2 = Quickshell.iconPath(c2, true) || Quickshell.iconPath(c2.toLowerCase(), true);
            if (p2 && p2.length > 0) return p2;
        }
        return "";
    }

    function getFallbackGlyph(cls): string {
        let lower = (cls || "").toLowerCase();
        if (lower.indexOf("chrome") !== -1 || lower.indexOf("firefox") !== -1 || lower.indexOf("brave") !== -1) return "󰈹";
        if (lower.indexOf("kitty") !== -1 || lower.indexOf("alacritty") !== -1 || lower.indexOf("foot") !== -1 || lower.indexOf("term") !== -1) return "󰆍";
        if (lower.indexOf("spotify") !== -1) return "󰓇";
        if (lower.indexOf("code") !== -1 || lower.indexOf("nvim") !== -1) return "󰨞";
        if (lower.indexOf("dolphin") !== -1 || lower.indexOf("thunar") !== -1 || lower.indexOf("files") !== -1) return "󰉋";
        return "󰖲";
    }

    function resolveTrayLabel(itemData): string {
        if (!itemData) return "";
        if (itemData.tooltipTitle && itemData.tooltipTitle.length > 0) return itemData.tooltipTitle;
        if (itemData.title && itemData.title.length > 0) return itemData.title;
        if (itemData.id && itemData.id.length > 0) return itemData.id;
        return "";
    }

    Keys.onEscapePressed: {
        if (root.activeMenuHandle !== null) {
            root.activeMenuHandle = null;
        } else if (root.moveMenuWin !== null) {
            root.moveMenuWin = null;
        } else {
            root.closeRequested();
        }
    }

    Keys.onTabPressed: event => {
        if (root.moveMenuWin !== null) return;
        root.toggleFocusSection();
        event.accepted = true;
    }

    Keys.onBacktabPressed: event => {
        if (root.moveMenuWin !== null) return;
        root.toggleFocusSection();
        event.accepted = true;
    }

    Keys.onPressed: event => {
        if (root.moveMenuWin !== null) {
            return;
        }

        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            root.toggleFocusSection();
            event.accepted = true;
            return;
        }

        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.focusSection === "tray") {
                if (root.trayCount > 0 && root.selectedTrayIndex >= 0 && root.selectedTrayIndex < root.trayCount) {
                    let tileItem = trayRepeater.itemAt(root.selectedTrayIndex);
                    let itemData = root.trayItems[root.selectedTrayIndex];
                    if (tileItem && itemData) {
                        root.openTrayContextMenu(tileItem, itemData);
                    }
                }
            } else if (root.workspacesList && root.workspacesList.length > 0) {
                let wsIdx = Math.max(0, Math.min(root.workspacesList.length - 1, root.selectedWorkspaceIndex));
                let targetWs = root.workspacesList[wsIdx];
                if (targetWs && targetWs.name) {
                    root.focusWorkspace(targetWs.name);
                }
            }
            event.accepted = true;
            return;
        }

        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right || event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
            if (root.focusSection === "tray") {
                if (root.trayCount > 0) {
                    let step = (event.key === Qt.Key_Left || event.key === Qt.Key_Up) ? -1 : 1;
                    root.selectedTrayIndex = (root.selectedTrayIndex + step + root.trayCount) % root.trayCount;
                }
            } else if (root.workspacesList && root.workspacesList.length > 0) {
                let len = root.workspacesList.length;
                let cols = Math.max(1, root.gridColumns);
                let nextIdx = root.selectedWorkspaceIndex;
                if (event.key === Qt.Key_Left) {
                    nextIdx = (nextIdx - 1 + len) % len;
                } else if (event.key === Qt.Key_Right) {
                    nextIdx = (nextIdx + 1) % len;
                } else if (event.key === Qt.Key_Up) {
                    nextIdx = (nextIdx - cols >= 0) ? (nextIdx - cols) : nextIdx;
                } else if (event.key === Qt.Key_Down) {
                    nextIdx = (nextIdx + cols < len) ? (nextIdx + cols) : nextIdx;
                }
                root.selectedWorkspaceIndex = nextIdx;
                root.ensureWorkspaceVisible(nextIdx);
            }
            event.accepted = true;
            return;
        }

        if (event.key === Qt.Key_Delete) {
            if (root.moveMenuWin && root.moveMenuWin.address) {
                root.closeWindow(root.moveMenuWin.address);
                event.accepted = true;
                return;
            }
            if (root.focusSection === "workspaces" && root.workspacesList && root.workspacesList.length > 0) {
                let wsIdx = Math.max(0, Math.min(root.workspacesList.length - 1, root.selectedWorkspaceIndex));
                root.closeWorkspaceWindows(wsIdx);
                event.accepted = true;
                return;
            }
        }

        if (event.key === Qt.Key_Backspace || event.key === Qt.Key_Q) {
            let targetAddr = (root.moveMenuWin && root.moveMenuWin.address)
                ? root.moveMenuWin.address
                : root.hoveredAddress;
            if (targetAddr && targetAddr.length > 0) {
                root.closeWindow(targetAddr);
                event.accepted = true;
                return;
            }
        }
        if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
            let numStr = String(event.key - Qt.Key_0);
            for (let i = 0; i < root.workspacesList.length; i++) {
                if (root.workspacesList[i].label === numStr || root.workspacesList[i].name === numStr) {
                    root.focusWorkspace(root.workspacesList[i].name);
                    event.accepted = true;
                    return;
                }
            }
        } else if (event.key === Qt.Key_M) {
            root.focusWorkspace("special:magic");
            event.accepted = true;
        }
    }

    Component.onCompleted: root.refresh()

    onVisibleChanged: {
        if (visible) {
            root.refresh();
        } else {
            root.activeMenuHandle = null;
            root.moveMenuWin = null;
        }
    }

    Connections {
        target: root.parentWindow
        ignoreUnknownSignals: true
        function onIsOverviewWorkspacesActiveChanged() {
            if (root.parentWindow && !root.parentWindow.isOverviewWorkspacesActive) {
                root.activeMenuHandle = null;
            }
        }
    }

    // Processo backend para abrir e fechar o Spotify nativamente via bandeja
    Process {
        id: spotifyToggleProc
        command: ["qs-tray", "toggle"]
    }

    Process {
        id: statusProc
        command: [Theme.binDir + "/qs-windows", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.workspacesList = parsed.workspaces || [];
                        root.syncWorkspaceSelectionToActive();
                    } catch (e) {}
                }
            }
        }

        onExited: (exitCode, exitStatus) => {
            if (!root.hasInitialStatusCompleted) {
                root.hasInitialStatusCompleted = true;
                Qt.callLater(() => {
                    if (!root.isInitialLoadComplete) {
                        root.isInitialLoadComplete = true;
                        root.initialLoadCompleted();
                    }
                });
            }
        }
    }

    Process {
        id: moveProc
        onExited: (exitCode, exitStatus) => {
            moveRefreshTimer.restart();
        }
    }

    Process {
        id: closeWsProc
        onExited: (exitCode, exitStatus) => {
            moveRefreshTimer.restart();
        }
    }

    Timer {
        id: moveRefreshTimer
        interval: 45
        repeat: false
        onTriggered: root.refreshLive()
    }

    // Sincronização imediata em tempo real com eventos de janela do Hyprland
    Connections {
        target: Hyprland
        enabled: root.visible
        function onRawEvent(event) {
            if (!event) return;
            let n = event.name || "";
            if (n === "closewindow" || n === "openwindow" || n === "movewindow" || n === "movewindowv2"
                || n === "windowtitle" || n === "windowtitlev2" || n === "activewindow"
                || n === "workspace" || n === "workspacev2" || n === "changefloatingmode"
                || n === "fullscreen" || n === "pin") {
                moveRefreshTimer.restart();
            }
        }
    }

    // Menu de contexto flutuante dos ícones da bandeja (carregado sob demanda em Overlay)
    ShellModuleBoundary {
        id: contextMenuLoader
        moduleName: "TrayContextMenu.qml"
        sourceFile: Qt.resolvedUrl("TrayContextMenu.qml")
        active: root.activeMenuHandle !== null
        errorIndex: 0
        onErrorCloseRequested: root.activeMenuHandle = null
    }

    Binding {
        target: contextMenuLoader.item
        property: "menuHandle"
        value: root.activeMenuHandle
        when: contextMenuLoader.item !== null
    }

    Binding {
        target: contextMenuLoader.item
        property: "targetScreen"
        value: (root.parentWindow && root.parentWindow.screen) ? root.parentWindow.screen : (Quickshell.screens.length > 0 ? Quickshell.screens[0] : null)
        when: contextMenuLoader.item !== null
    }

    Binding {
        target: contextMenuLoader.item
        property: "anchorX"
        value: root.activeMenuX
        when: contextMenuLoader.item !== null
    }

    Binding {
        target: contextMenuLoader.item
        property: "anchorY"
        value: root.activeMenuY
        when: contextMenuLoader.item !== null
    }

    Connections {
        target: contextMenuLoader.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            root.activeMenuHandle = null;
            root.forceActiveFocus();
        }
    }

    Rectangle {
        id: cardBg
        width: parent.width
        implicitHeight: mainCol.implicitHeight + 20
        radius: 14
        color: "transparent"
        border.width: 0
        border.color: "transparent"

        Behavior on implicitHeight {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }

        Column {
            id: mainCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 8

            // ----------------------------------------------------------
            // 1. SEÇÃO DA BANDEJA (Título fora da área da tray, sem ícone, apenas texto em negrito)
            // ----------------------------------------------------------
            RowLayout {
                width: parent.width
                height: 16
                spacing: 6

                Item { Layout.preferredWidth: 2 }

                Text {
                    text: I18n.t("systemTray")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    color: Theme.fg
                    Layout.alignment: Qt.AlignVCenter
                }

                Item { Layout.fillWidth: true }

                // Rótulo discreto do ícone da bandeja em foco/hover
                Text {
                    visible: root.effectiveTrayLabel.length > 0
                    Layout.maximumWidth: 160
                    Layout.alignment: Qt.AlignVCenter
                    text: root.effectiveTrayLabel
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    elide: Text.ElideRight
                    color: Theme.accent
                }
            }

            Rectangle {
                id: trayStrip
                width: parent.width
                implicitHeight: trayItemsWrapper.implicitHeight + 14
                radius: 14
                color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                border.width: 0

                Behavior on color { ColorAnimation { duration: 140 } }

                // Estado vazio ou fluxo de ícones ativos da bandeja
                Item {
                    id: trayItemsWrapper
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    implicitHeight: root.trayCount === 0 ? 22 : Math.max(28, trayFlow.implicitHeight)

                    Text {
                        visible: root.trayCount === 0
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 2
                        text: I18n.t("noTrayItems")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: Theme.muted
                    }

                    Flow {
                        id: trayFlow
                        visible: root.trayCount > 0
                        width: parent.width
                        spacing: 5

                        Repeater {
                            id: trayRepeater
                            model: SystemTray.items

                            delegate: Rectangle {
                                id: trayTile
                                required property var modelData
                                required property int index

                                readonly property bool isHovered: tileMouse.containsMouse
                                readonly property bool isKeyboardFocused: root.focusSection === "tray" && root.selectedTrayIndex === index
                                readonly property bool isMenuOpen: modelData && modelData.menu && root.activeMenuHandle === modelData.menu

                                width: 28
                                height: 28
                                radius: 9
                                color: (isKeyboardFocused || isMenuOpen)
                                    ? Theme.accentSurface
                                    : (isHovered ? Theme.surfaceHover : "transparent")
                                border.width: 0

                                Behavior on color { ColorAnimation { duration: 140 } }

                                IconImage {
                                    id: trayIconImg
                                    anchors.centerIn: parent
                                    source: (trayTile.modelData && trayTile.modelData.icon) ? trayTile.modelData.icon : ""
                                    implicitSize: 17
                                    visible: status === Image.Ready
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: !trayIconImg.visible
                                    text: "󰅪"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: Theme.accent
                                }

                                // Ponto indicador de atenção (NeedsAttention)
                                Rectangle {
                                    visible: trayTile.modelData && trayTile.modelData.status === Status.NeedsAttention
                                    width: 6
                                    height: 6
                                    radius: 3
                                    color: Theme.accent
                                    anchors.top: parent.top
                                    anchors.right: parent.right
                                    anchors.margins: 3
                                }

                                MouseArea {
                                    id: tileMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                    cursorShape: Qt.PointingHandCursor

                                    onEntered: {
                                        root.hoveredTrayLabel = root.resolveTrayLabel(trayTile.modelData);
                                        root.selectedTrayIndex = trayTile.index;
                                    }
                                    onExited: {
                                        if (root.hoveredTrayLabel === root.resolveTrayLabel(trayTile.modelData)) {
                                            root.hoveredTrayLabel = "";
                                        }
                                    }

                                    onPressed: mouse => {
                                        if (mouse.button === Qt.RightButton) {
                                            mouse.accepted = true;
                                            root.focusSection = "tray";
                                            root.selectedTrayIndex = trayTile.index;
                                            root.openTrayContextMenu(trayTile, trayTile.modelData);
                                        }
                                    }

                                    onClicked: mouse => {
                                        if (!trayTile.modelData) return;
                                        if (mouse.button === Qt.LeftButton) {
                                            root.activeMenuHandle = null;
                                            let itemId = trayTile.modelData.id || "";
                                            if (itemId.indexOf("spotify") !== -1) {
                                                spotifyToggleProc.running = true;
                                            } else if (trayTile.modelData.onlyMenu && trayTile.modelData.hasMenu && trayTile.modelData.menu) {
                                                root.openTrayContextMenu(trayTile, trayTile.modelData);
                                            } else {
                                                trayTile.modelData.activate();
                                            }
                                        } else if (mouse.button === Qt.MiddleButton) {
                                            root.activeMenuHandle = null;
                                            trayTile.modelData.secondaryActivate();
                                        }
                                    }

                                    onWheel: wheel => {
                                        if (trayTile.modelData) {
                                            trayTile.modelData.scroll(wheel.angleDelta.y > 0 ? 1 : -1, false);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ----------------------------------------------------------
            // 2. SEÇÃO DE ESPAÇOS DE TRABALHO (Sem ícone, apenas texto em negrito, mesma cor do Tray)
            // ----------------------------------------------------------
            RowLayout {
                width: parent.width
                height: 16
                spacing: 6

                Item { Layout.preferredWidth: 2 }

                Text {
                    text: I18n.t("windowOverview")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    color: Theme.fg
                    Layout.alignment: Qt.AlignVCenter
                }

                Item { Layout.fillWidth: true }
            }

            // ----------------------------------------------------------
            // 3. GRADE DE MINIATURAS DOS ESPAÇOS DE TRABALHO (1..3, Magic e extras não vazios)
            // ----------------------------------------------------------
            Flickable {
                id: wsScroll
                width: parent.width
                height: Math.min(460, wsGrid.implicitHeight)
                contentWidth: width
                contentHeight: wsGrid.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Grid {
                    id: wsGrid
                    width: parent.width
                    columns: root.gridColumns
                    columnSpacing: root.cardSpacing
                    rowSpacing: root.cardSpacing

                    Repeater {
                        id: wsRepeater
                        model: root.workspacesList

                        delegate: Rectangle {
                            id: wsCard
                            required property var modelData
                            required property int index

                            readonly property bool wsActive: modelData.isActive === true
                            readonly property bool isHovered: wsCardHover.hovered || wsCanvasMouse.containsMouse
                            readonly property bool isKeyboardSelected: root.focusSection === "workspaces" && root.selectedWorkspaceIndex === index
                            readonly property bool isSelectedVisual: isKeyboardSelected || isHovered
                            readonly property var wsWindows: modelData.windows || []
                            readonly property bool isDropTarget: root.isDragging && root.dropTargetWs === modelData.name && root.dragSourceWs !== modelData.name
                            readonly property string wsBadgeLabel: modelData.isMagic ? "" : String(modelData.label || "")

                            width: root.cardWidth
                            implicitHeight: root.previewHeight + 12
                            height: implicitHeight
                            radius: 14
                            color: (isDropTarget || isSelectedVisual)
                                ? Theme.accentSurface
                                : (wsActive
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.isBarTranslucent ? 0.14 : 0.08)
                                    : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface))
                            border.width: 0

                            Behavior on color { ColorAnimation { duration: 140 } }

                            HoverHandler {
                                id: wsCardHover
                                onHoveredChanged: {
                                    if (hovered) {
                                        root.focusSection = "workspaces";
                                        root.selectedWorkspaceIndex = wsCard.index;
                                    }
                                }
                            }

                            // Área simulada do workspace preenchendo o card sem barra superior de título
                            Rectangle {
                                id: previewCanvas
                                anchors.fill: parent
                                anchors.margins: 6
                                radius: 10
                                clip: true
                                color: Theme.isDark ? Qt.rgba(0, 0, 0, 0.24) : Qt.rgba(0, 0, 0, 0.05)
                                border.width: 0

                                // Clique na área do workspace foca o próprio espaço de trabalho
                                MouseArea {
                                    id: wsCanvasMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: {
                                        root.focusSection = "workspaces";
                                        root.selectedWorkspaceIndex = wsCard.index;
                                    }
                                    onClicked: root.focusWorkspace(wsCard.modelData.name)
                                }

                                // Miniaturas das janelas abertas neste espaço
                                Repeater {
                                    model: wsCard.wsWindows

                                    delegate: Rectangle {
                                        id: winMini
                                        required property var modelData
                                        required property int index

                                        readonly property bool isMiniHovered: (root.hoveredAddress === modelData.address) || miniMouse.containsMouse || miniCloseMouse.containsMouse
                                        readonly property real boxW: Math.max(44, Math.min(previewCanvas.width - 4, modelData.rw * previewCanvas.width - 4))
                                        readonly property real boxH: Math.max(34, Math.min(previewCanvas.height - 4, modelData.rh * previewCanvas.height - 4))
                                        readonly property real boxX: Math.min(previewCanvas.width - boxW - 2, Math.max(2, modelData.rx * previewCanvas.width + 2))
                                        readonly property real boxY: Math.min(previewCanvas.height - boxH - 2, Math.max(2, modelData.ry * previewCanvas.height + 2))
                                        readonly property string resolvedIconPath: (modelData.icon && modelData.icon.length > 0) ? ("file://" + modelData.icon) : root.resolveDesktopIcon(modelData.class, modelData.initialClass)
                                        readonly property real iconDim: Math.max(13, Math.min(20, Math.min(boxW - 10, boxH - 18)))

                                        x: Math.round(boxX)
                                        y: Math.round(boxY)
                                        width: Math.round(boxW)
                                        height: Math.round(boxH)
                                        radius: 6
                                        clip: true
                                        z: isMiniHovered ? 50 : (modelData.active ? 20 : index + 1)

                                        color: isMiniHovered
                                            ? Theme.accentSurface
                                            : (modelData.active
                                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
                                                : (Theme.isBarTranslucent ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.44 : 0.56) : Theme.surface))
                                        opacity: (root.isDragging && root.draggingWin && root.draggingWin.address === modelData.address) ? 0.35 : 1.0
                                        border.width: 0

                                        Behavior on color { ColorAnimation { duration: 120 } }

                                        // Texto do programa sempre exibido no topo da simulação da janela
                                        Text {
                                            id: miniTitleText
                                            anchors.top: parent.top
                                            anchors.left: parent.left
                                            anchors.right: miniCloseBtn.left
                                            anchors.topMargin: 3
                                            anchors.leftMargin: 5
                                            anchors.rightMargin: 3
                                            text: winMini.modelData.title || winMini.modelData.class || ""
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 7
                                            font.bold: true
                                            elide: Text.ElideRight
                                            color: winMini.isMiniHovered ? Theme.accent : Theme.fg
                                        }

                                        // Ícone centralizado da janela abaixo do texto superior
                                        Item {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            anchors.verticalCenter: parent.verticalCenter
                                            anchors.verticalCenterOffset: 5
                                            width: winMini.iconDim
                                            height: winMini.iconDim

                                            Image {
                                                id: miniIconImg
                                                anchors.fill: parent
                                                source: winMini.resolvedIconPath
                                                fillMode: Image.PreserveAspectFit
                                                smooth: true
                                                asynchronous: true
                                                visible: status === Image.Ready
                                            }

                                            Text {
                                                anchors.centerIn: parent
                                                visible: !miniIconImg.visible
                                                text: root.getFallbackGlyph(winMini.modelData.class)
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: Math.round(winMini.iconDim * 0.82)
                                                color: winMini.isMiniHovered ? Theme.accent : Theme.fg
                                            }
                                        }

                                        MouseArea {
                                            id: miniMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            preventStealing: true
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                                            cursorShape: root.isDragging ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                                            onEntered: {
                                                root.hoveredAddress = winMini.modelData.address;
                                                root.focusSection = "workspaces";
                                                root.selectedWorkspaceIndex = wsCard.index;
                                            }
                                            onExited: {
                                                if (root.hoveredAddress === winMini.modelData.address) {
                                                    root.hoveredAddress = "";
                                                }
                                            }
                                            onPressed: mouse => root.handleWindowPress(mouse, miniMouse, winMini.modelData, wsCard.modelData.name)
                                            onPositionChanged: mouse => root.handleWindowMove(mouse, miniMouse)
                                            onReleased: mouse => root.handleWindowRelease(mouse, winMini.modelData)
                                        }

                                        // Pequeno círculo de fechar idêntico ao botão da hyprbars no tema atual; exibe o ícone no hover (Exceção Regra 7.3)
                                        Rectangle {
                                            id: miniCloseBtn
                                            anchors.top: parent.top
                                            anchors.right: parent.right
                                            anchors.topMargin: 2
                                            anchors.rightMargin: 2
                                            width: 12
                                            height: 12
                                            radius: 6
                                            z: 80
                                            color: Theme.dangerRed
                                            scale: miniCloseMouse.containsMouse ? 1.12 : 1.0

                                            Behavior on color { ColorAnimation { duration: 150 } }
                                            Behavior on scale { NumberAnimation { duration: 120 } }

                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰅖"
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 8
                                                font.bold: true
                                                color: Theme.dangerRedInk
                                                opacity: miniCloseMouse.containsMouse ? 1.0 : 0.0

                                                Behavior on opacity { NumberAnimation { duration: 120 } }
                                            }

                                            MouseArea {
                                                id: miniCloseMouse
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onEntered: {
                                                    root.hoveredAddress = winMini.modelData.address;
                                                    root.focusSection = "workspaces";
                                                    root.selectedWorkspaceIndex = wsCard.index;
                                                }
                                                onExited: {
                                                    if (root.hoveredAddress === winMini.modelData.address && !miniMouse.containsMouse) {
                                                        root.hoveredAddress = "";
                                                    }
                                                }
                                                onClicked: mouse => {
                                                    mouse.accepted = true;
                                                    root.closeWindow(winMini.modelData.address);
                                                }
                                            }
                                        }
                                    }
                                }

                                // Indicativo numérico semi-transparente no canto inferior direito (acende no hover/teclado)
                                Rectangle {
                                    id: wsNumberBadge
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.rightMargin: 6
                                    anchors.bottomMargin: 6
                                    z: 90
                                    width: Math.max(18, wsNumText.implicitWidth + 10)
                                    height: 18
                                    radius: 6
                                    border.width: 0
                                    color: (wsCard.isSelectedVisual || wsCard.isDropTarget)
                                        ? Theme.accent
                                        : Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.50 : 0.62)
                                    opacity: (wsCard.isSelectedVisual || wsCard.isDropTarget)
                                        ? 1.0
                                        : (wsCard.wsActive ? 0.85 : 0.48)

                                    Behavior on color { ColorAnimation { duration: 140 } }
                                    Behavior on opacity { NumberAnimation { duration: 140 } }

                                    Text {
                                        id: wsNumText
                                        anchors.centerIn: parent
                                        text: wsCard.wsBadgeLabel
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: (wsCard.isSelectedVisual || wsCard.isDropTarget)
                                            ? Theme.bg
                                            : (wsCard.wsActive ? Theme.accent : Theme.fg)

                                        Behavior on color { ColorAnimation { duration: 140 } }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Popover de movimentação rápida por clique direito (independente dos cards de workspace)
    MouseArea {
        visible: root.moveMenuWin !== null
        anchors.fill: parent
        z: 900
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        onPressed: root.moveMenuWin = null
    }

    Rectangle {
        id: moveContextCard
        visible: root.moveMenuWin !== null
        z: 950

        width: Math.min(root.width - 16, Math.max(196, moveMenuCol.implicitWidth + 16))
        height: moveMenuCol.implicitHeight + 16
        x: Math.round(Math.max(8, Math.min(root.width - width - 8, root.moveMenuX - width / 2)))
        y: Math.round(Math.max(8, Math.min(root.height - height - 8, root.moveMenuY)))

        radius: 14
        color: Theme.surfaceSolid
        border.width: 0

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressed: mouse => mouse.accepted = true
        }

        Column {
            id: moveMenuCol
            anchors.fill: parent
            anchors.margins: 8
            spacing: 6

            Row {
                spacing: 6
                Text {
                    text: I18n.t("moveToWorkspace") + ":"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 8
                    font.bold: true
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    width: 120
                    elide: Text.ElideRight
                    text: root.moveMenuWin ? root.moveMenuWin.title : ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 8
                    color: Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            Row {
                spacing: 4

                Repeater {
                    model: root.workspacesList

                    delegate: Rectangle {
                        required property var modelData
                        readonly property bool isCurrentWs: modelData.name === root.moveMenuSourceWs

                        width: wsDestTxt.implicitWidth + 14
                        height: 24
                        radius: 8
                        color: isCurrentWs ? Theme.accentSurface : (destMouse.containsMouse ? Theme.surfaceHover : Theme.surface)
                        border.width: 0
                        opacity: isCurrentWs ? 0.55 : 1.0

                        Text {
                            id: wsDestTxt
                            anchors.centerIn: parent
                            text: modelData.isMagic ? I18n.t("magicWorkspace") : modelData.label
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 8
                            font.bold: true
                            color: (isCurrentWs || destMouse.containsMouse) ? Theme.accent : Theme.fg
                        }

                        MouseArea {
                            id: destMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: !isCurrentWs
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                if (root.moveMenuWin) {
                                    root.moveWindow(root.moveMenuWin.address, modelData.name);
                                }
                            }
                        }
                    }
                }

                // Botão para enviar a janela para um próximo workspace numérico (ex.: 4, 5...)
                Rectangle {
                    readonly property string nextWs: root.getNextWorkspaceName()
                    width: nextWsTxt.implicitWidth + 14
                    height: 24
                    radius: 8
                    color: nextWsMouse.containsMouse ? Theme.accentSurface : Theme.surfaceHover
                    border.width: 0

                    Text {
                        id: nextWsTxt
                        anchors.centerIn: parent
                        text: "+" + parent.nextWs
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 8
                        font.bold: true
                        color: nextWsMouse.containsMouse ? Theme.accent : Theme.fg
                    }

                    MouseArea {
                        id: nextWsMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.moveMenuWin) {
                                root.moveWindow(root.moveMenuWin.address, parent.nextWs);
                            }
                        }
                    }
                }
            }

            // Opção de fechar a janela selecionada (sem ícone "X" conforme Regra 7)
            Rectangle {
                width: parent.width
                height: 26
                radius: 8
                color: closeWinMouse.containsMouse
                    ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18)
                    : Theme.surfaceHover
                border.width: 0

                Behavior on color { ColorAnimation { duration: 120 } }

                Row {
                    anchors.centerIn: parent
                    spacing: 6

                    Text {
                        text: "󰩺"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: closeWinMouse.containsMouse ? Theme.dangerRed : Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: I18n.t("closeWindow")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: closeWinMouse.containsMouse ? Theme.dangerRed : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                MouseArea {
                    id: closeWinMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.moveMenuWin && root.moveMenuWin.address) {
                            root.closeWindow(root.moveMenuWin.address);
                        }
                    }
                }
            }
        }
    }

    // Fantasma visual ao arrastar uma janela entre workspaces (sem recorte por clip)
    Rectangle {
        id: dragGhost
        visible: root.isDragging && root.draggingWin !== null
        z: 999
        width: Math.min(180, dragGhostRow.implicitWidth + 14)
        height: 26
        x: Math.round(root.dragGhostX - width / 2)
        y: Math.round(root.dragGhostY - height / 2)
        radius: 10
        color: Theme.surfaceSolid
        border.width: 0
        opacity: 0.92

        Row {
            id: dragGhostRow
            anchors.centerIn: parent
            spacing: 6

            Item {
                width: 14
                height: 14
                anchors.verticalCenter: parent.verticalCenter

                Image {
                    id: ghostIconImg
                    anchors.fill: parent
                    source: root.resolvedWinIcon(root.draggingWin)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    asynchronous: true
                    visible: status === Image.Ready
                }

                Text {
                    anchors.centerIn: parent
                    visible: !ghostIconImg.visible
                    text: root.draggingWin ? root.getFallbackGlyph(root.draggingWin.class) : ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.accent
                }
            }

            Text {
                width: 130
                elide: Text.ElideRight
                text: root.draggingWin ? root.draggingWin.title : ""
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 9
                font.bold: true
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }
}
