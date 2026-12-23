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
    property int totalWindows: 0
    property string hoveredAddress: ""
    property string hoveredTrayLabel: ""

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

    implicitWidth: 20 + (gridColumns * cardWidth) + ((gridColumns - 1) * cardSpacing)
    implicitHeight: Math.min(610, cardBg.implicitHeight)

    focus: true

    function refresh(): void {
        root.hoveredAddress = "";
        root.hoveredTrayLabel = "";
        root.moveMenuWin = null;
        root.activeMenuHandle = null;
        root.draggingWin = null;
        root.isDragging = false;
        root.dropTargetWs = "";
        statusProc.running = false;
        statusProc.running = true;
        root.forceActiveFocus();
    }

    function refreshLive(): void {
        if (root.isDragging) return;
        statusProc.running = false;
        statusProc.running = true;
    }

    function removeWindowOptimistically(addr): void {
        if (!addr || addr.length === 0) return;
        let updatedWs = [];
        let total = 0;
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
            total += filtered.length;
            updatedWs.push(ws);
        }
        root.workspacesList = updatedWs;
        root.totalWindows = total;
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

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace || event.key === Qt.Key_Q) {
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
                        root.totalWindows = parsed.totalWindows || 0;
                    } catch (e) {}
                }
            }
        }
    }

    Process {
        id: moveProc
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
            // 1. CABEÇALHO (Visão Geral de Workspaces e Janelas)
            // ----------------------------------------------------------
            RowLayout {
                width: parent.width
                height: 28
                spacing: 8

                Rectangle {
                    Layout.preferredWidth: 28
                    Layout.preferredHeight: 28
                    radius: 8
                    color: Theme.accentSurface

                    Text {
                        anchors.centerIn: parent
                        text: "󱂬"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        color: Theme.accent
                    }
                }

                Text {
                    text: I18n.t("windowOverview")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 12
                    color: Theme.fg
                    Layout.alignment: Qt.AlignVCenter
                }

                Rectangle {
                    Layout.preferredHeight: 20
                    Layout.preferredWidth: Math.max(22, totalCountText.implicitWidth + 12)
                    radius: 6
                    color: Theme.surfaceHover
                    Layout.alignment: Qt.AlignVCenter

                    Text {
                        id: totalCountText
                        anchors.centerIn: parent
                        text: String(root.totalWindows)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: root.totalWindows > 0 ? Theme.accent : Theme.muted
                    }
                }

                Item { Layout.fillWidth: true }
            }

            // ----------------------------------------------------------
            // 2. FAIXA INTEGRADA DA BANDEJA DO SISTEMA (Abaixo do título)
            // ----------------------------------------------------------
            Rectangle {
                id: trayStrip
                width: parent.width
                implicitHeight: Math.max(40, trayStripLayout.implicitHeight + 12)
                radius: 10
                color: Theme.isBarTranslucent ? Theme.barGlassCard : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)
                border.width: 1
                border.color: Theme.surfaceBorder

                RowLayout {
                    id: trayStripLayout
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 10

                    // Identificação compacta da Bandeja do Sistema
                    Row {
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 6

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "󰀻"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: Theme.accent
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: I18n.t("systemTray")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.bold: true
                            color: Theme.muted
                        }

                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(18, trayCountText.implicitWidth + 8)
                            height: 17
                            radius: 5
                            color: Theme.surfaceHover

                            Text {
                                id: trayCountText
                                anchors.centerIn: parent
                                text: String(root.trayCount)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                font.bold: true
                                color: root.trayCount > 0 ? Theme.accent : Theme.muted
                            }
                        }
                    }

                    // Separador vertical sutil entre rótulo e ícones
                    Rectangle {
                        Layout.preferredWidth: 1
                        Layout.preferredHeight: 18
                        Layout.alignment: Qt.AlignVCenter
                        color: Theme.surfaceBorder
                    }

                    // Estado vazio ou fluxo de ícones ativos da bandeja
                    Item {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        implicitHeight: root.trayCount === 0 ? 28 : Math.max(30, trayFlow.implicitHeight)

                        Text {
                            visible: root.trayCount === 0
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            text: I18n.t("noTrayItems")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.muted
                        }

                        Flow {
                            id: trayFlow
                            visible: root.trayCount > 0
                            width: parent.width
                            spacing: 6

                            Repeater {
                                model: SystemTray.items

                                delegate: Rectangle {
                                    id: trayTile
                                    required property var modelData
                                    required property int index

                                    readonly property bool isHovered: tileMouse.containsMouse
                                    readonly property bool isMenuOpen: modelData && modelData.menu && root.activeMenuHandle === modelData.menu

                                    width: 30
                                    height: 30
                                    radius: 8
                                    color: (isHovered || isMenuOpen) ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.03)
                                    border.width: (isHovered || isMenuOpen) ? 1.5 : 1
                                    border.color: (isHovered || isMenuOpen) ? Theme.accent : Theme.surfaceBorder

                                    Behavior on color { ColorAnimation { duration: 140 } }
                                    Behavior on border.color { ColorAnimation { duration: 140 } }

                                    IconImage {
                                        id: trayIconImg
                                        anchors.centerIn: parent
                                        source: (trayTile.modelData && trayTile.modelData.icon) ? trayTile.modelData.icon : ""
                                        implicitSize: 18
                                        visible: status === Image.Ready
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        visible: !trayIconImg.visible
                                        text: "󰅪"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 14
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

                                        onEntered: root.hoveredTrayLabel = root.resolveTrayLabel(trayTile.modelData)
                                        onExited: {
                                            if (root.hoveredTrayLabel === root.resolveTrayLabel(trayTile.modelData)) {
                                                root.hoveredTrayLabel = "";
                                            }
                                        }

                                        onPressed: mouse => {
                                            if (mouse.button === Qt.RightButton) {
                                                mouse.accepted = true;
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

                    // Rótulo discreto do ícone da bandeja sob hover
                    Text {
                        visible: root.hoveredTrayLabel.length > 0
                        Layout.maximumWidth: 160
                        Layout.alignment: Qt.AlignVCenter
                        text: root.hoveredTrayLabel
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        elide: Text.ElideRight
                        color: Theme.accent
                    }
                }
            }

            // Divisória sutil antes dos workspaces
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.surfaceBorder
            }

            // ----------------------------------------------------------
            // 3. GRADE DE MINIATURAS DOS ESPAÇOS DE TRABALHO (1..3, Magic e extras não vazios)
            // ----------------------------------------------------------
            Flickable {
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
                            readonly property var wsWindows: modelData.windows || []
                            readonly property bool isDropTarget: root.isDragging && root.dropTargetWs === modelData.name && root.dragSourceWs !== modelData.name

                            width: root.cardWidth
                            implicitHeight: wsCol.implicitHeight + 14
                            height: implicitHeight
                            radius: 11
                            color: isDropTarget
                                ? Theme.accentSurface
                                : (wsActive
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.isBarTranslucent ? 0.14 : 0.08)
                                    : (Theme.isBarTranslucent ? Theme.barGlassCard : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.03)))
                            border.width: (wsActive || isDropTarget) ? 1.5 : 1
                            border.color: (wsActive || isDropTarget) ? Theme.accent : (wsCanvasMouse.containsMouse ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55) : Theme.surfaceBorder)

                            Behavior on border.color { ColorAnimation { duration: 140 } }

                            Column {
                                id: wsCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: 8
                                spacing: 6

                                // Cabeçalho do espaço de trabalho
                                RowLayout {
                                    width: parent.width
                                    height: 18
                                    spacing: 5

                                    Text {
                                        text: wsCard.modelData.isMagic ? "󰆾" : "󰍹"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: wsCard.wsActive ? Theme.accent : Theme.muted
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    Text {
                                        text: wsCard.modelData.isMagic ? I18n.t("magicWorkspace") : wsCard.modelData.label
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        font.bold: true
                                        color: wsCard.wsActive ? Theme.accent : Theme.fg
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    Item { Layout.fillWidth: true }

                                    Text {
                                        visible: wsCard.wsWindows.length > 0
                                        text: String(wsCard.wsWindows.length)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: wsCard.wsActive ? Theme.accent : Theme.muted
                                        Layout.alignment: Qt.AlignVCenter
                                    }
                                }

                                // Área simulada do workspace com miniaturas posicionais e ícones centralizados
                                Rectangle {
                                    id: previewCanvas
                                    width: root.previewWidth
                                    height: root.previewHeight
                                    radius: 7
                                    clip: true
                                    color: Theme.isDark ? Qt.rgba(0, 0, 0, 0.30) : Qt.rgba(0, 0, 0, 0.06)
                                    border.width: 1
                                    border.color: Theme.surfaceBorder

                                    // Clique na área do workspace foca o próprio espaço de trabalho
                                    MouseArea {
                                        id: wsCanvasMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.focusWorkspace(wsCard.modelData.name)
                                    }

                                    // Marca discreta quando o workspace estiver vazio
                                    Text {
                                        visible: wsCard.wsWindows.length === 0
                                        anchors.centerIn: parent
                                        text: wsCard.modelData.isMagic ? "󰆾" : wsCard.modelData.label
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 18
                                        font.bold: true
                                        color: Theme.muted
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
                                            radius: 5
                                            clip: true
                                            z: isMiniHovered ? 50 : (modelData.active ? 20 : index + 1)

                                            color: isMiniHovered
                                                ? Theme.accentSurface
                                                : (modelData.active
                                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.18)
                                                    : (Theme.isBarTranslucent ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.44 : 0.56) : Theme.surface))
                                            opacity: (root.isDragging && root.draggingWin && root.draggingWin.address === modelData.address) ? 0.35 : 1.0
                                            border.width: (isMiniHovered || modelData.active) ? 1.5 : 1
                                            border.color: (isMiniHovered || modelData.active) ? Theme.accent : Theme.surfaceBorder

                                            Behavior on color { ColorAnimation { duration: 120 } }
                                            Behavior on border.color { ColorAnimation { duration: 120 } }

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
                                                font.pixelSize: 8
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
                                                onEntered: root.hoveredAddress = winMini.modelData.address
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
                                                    onEntered: root.hoveredAddress = winMini.modelData.address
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

        radius: 10
        color: Theme.surfaceSolid
        border.width: 1
        border.color: Theme.accent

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
                    font.pixelSize: 9
                    font.bold: true
                    color: Theme.muted
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    width: 120
                    elide: Text.ElideRight
                    text: root.moveMenuWin ? root.moveMenuWin.title : ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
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
                        radius: 6
                        color: isCurrentWs ? Theme.accentSurface : (destMouse.containsMouse ? Theme.surfaceHover : Theme.surface)
                        border.width: 1
                        border.color: (isCurrentWs || destMouse.containsMouse) ? Theme.accent : Theme.surfaceBorder
                        opacity: isCurrentWs ? 0.55 : 1.0

                        Text {
                            id: wsDestTxt
                            anchors.centerIn: parent
                            text: modelData.isMagic ? I18n.t("magicWorkspace") : modelData.label
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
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
                    radius: 6
                    color: nextWsMouse.containsMouse ? Theme.accentSurface : Theme.surfaceHover
                    border.width: 1
                    border.color: nextWsMouse.containsMouse ? Theme.accent : Theme.surfaceBorder

                    Text {
                        id: nextWsTxt
                        anchors.centerIn: parent
                        text: "+" + parent.nextWs
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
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

            // Divisória sutil antes da ação de fechar janela
            Rectangle {
                width: parent.width
                height: 1
                color: Theme.surfaceBorder
            }

            // Opção de fechar a janela selecionada (sem ícone "X" conforme Regra 7)
            Rectangle {
                width: parent.width
                height: 26
                radius: 6
                color: closeWinMouse.containsMouse
                    ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18)
                    : Theme.surfaceHover
                border.width: 1
                border.color: closeWinMouse.containsMouse ? Theme.dangerRed : Theme.surfaceBorder

                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on border.color { ColorAnimation { duration: 120 } }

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
        radius: 8
        color: Theme.surfaceSolid
        border.width: 1.5
        border.color: Theme.accent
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
