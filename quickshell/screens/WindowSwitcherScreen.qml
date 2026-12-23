import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Widgets
import ".."
import "../i18n"

// Seletor Horizontal de Janelas (Alt + Tab) estilo WallpaperMenuScreen
// Exibe todas as janelas abertas de qualquer espaço de trabalho com ícone, título e classe do Hyprland
Item {
    id: root

    property var windowsList: []
    property int selectedIndex: 0
    property bool isLoading: false
    property int queuedSteps: 0
    property bool hasPendingCommit: false
    property real wheelAccumulated: 0

    readonly property int cardWidth: 224
    readonly property int cardHeight: 156
    readonly property int cardSpacing: 12
    readonly property int outerPadding: 12
    readonly property int maxVisibleSlots: 4
    readonly property int visibleSlots: Math.max(1, Math.min(maxVisibleSlots, windowsList.length))

    signal closeRequested()
    signal jumpRequested(var cmdArgs)

    implicitWidth: Math.max(268, visibleSlots * cardWidth + (visibleSlots - 1) * cardSpacing + (outerPadding * 2))
    implicitHeight: cardHeight + (outerPadding * 2)
    width: implicitWidth
    height: implicitHeight
    focus: true

    function openWithStep(initialStep, shouldAutoCommit): void {
        root.isLoading = true;
        root.queuedSteps = (initialStep !== undefined) ? initialStep : 1;
        root.hasPendingCommit = Boolean(shouldAutoCommit);
        root.wheelAccumulated = 0;
        listProc.running = false;
        listProc.running = true;
        root.forceActiveFocus();
    }

    function stepSelection(delta): void {
        let step = (delta < 0) ? -1 : 1;
        if (root.isLoading || root.windowsList.length === 0) {
            root.queuedSteps += step;
            return;
        }

        let len = root.windowsList.length;
        root.selectedIndex = ((root.selectedIndex + step) % len + len) % len;
        syncCarouselPosition();
    }

    function commitSelection(): void {
        if (root.isLoading) {
            root.hasPendingCommit = true;
            return;
        }

        if (root.windowsList.length === 0) {
            root.closeRequested();
            return;
        }

        let target = root.windowsList[root.selectedIndex];
        if (!target || !target.address) {
            root.closeRequested();
            return;
        }

        root.jumpRequested([Theme.binDir + "/qs-windows", "focus", target.address]);
        root.closeRequested();
    }

    function cancelSelection(): void {
        root.hasPendingCommit = false;
        root.queuedSteps = 0;
        root.closeRequested();
    }

    function syncCarouselPosition(): void {
        if (root.windowsList.length === 0) return;
        windowsView.currentIndex = root.selectedIndex;
        windowsView.positionViewAtIndex(root.selectedIndex, ListView.Center);
    }

    function applyLoadedWindows(items): void {
        root.windowsList = items || [];
        root.isLoading = false;

        let len = root.windowsList.length;
        if (len === 0) {
            root.selectedIndex = 0;
            root.queuedSteps = 0;
            if (root.hasPendingCommit) {
                root.hasPendingCommit = false;
                root.closeRequested();
            }
            return;
        }

        // Lista fixa ordenada por abertura (mais antiga -> mais recente).
        // Parte da janela atualmente ativa e aplica o deslocamento acumulado (+1 / -1).
        let activeIdx = 0;
        for (let i = 0; i < len; i++) {
            if (root.windowsList[i] && root.windowsList[i].active === true) {
                activeIdx = i;
                break;
            }
        }

        let rawSteps = root.queuedSteps;
        root.queuedSteps = 0;
        root.selectedIndex = ((activeIdx + rawSteps) % len + len) % len;
        syncCarouselPosition();

        if (root.hasPendingCommit) {
            root.hasPendingCommit = false;
            root.commitSelection();
        }
    }

    function handleWheelDelta(dy, dx): void {
        let delta = (Math.abs(dx) > Math.abs(dy)) ? dx : -dy;
        root.wheelAccumulated += delta;
        let threshold = 50;
        if (root.wheelAccumulated >= threshold) {
            root.stepSelection(1);
            root.wheelAccumulated = 0;
        } else if (root.wheelAccumulated <= -threshold) {
            root.stepSelection(-1);
            root.wheelAccumulated = 0;
        }
    }

    function resolvedWindowIcon(winData): string {
        if (!winData) return "";
        if (winData.icon && winData.icon.length > 0) {
            return "file://" + winData.icon;
        }
        return resolveDesktopIcon(winData.class, winData.initialClass);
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

    function formatHyprClassLabel(winData): string {
        if (!winData) return "";
        let cls = winData.class || "";
        let initCls = winData.initialClass || "";
        if (initCls.length > 0 && cls.length > 0 && initCls.toLowerCase() !== cls.toLowerCase()) {
            return cls + " · " + initCls;
        }
        return cls.length > 0 ? cls : initCls;
    }

    function formatWorkspaceLabel(winData): string {
        if (!winData) return "";
        if (winData.isMinimized === true) {
            return I18n.t("minimizedWindow");
        }
        if (winData.isMagic === true) {
            return I18n.t("magicWorkspace");
        }
        return winData.workspaceLabel || winData.workspace || "";
    }

    Keys.onEscapePressed: event => {
        event.accepted = true;
        root.cancelSelection();
    }

    Keys.onReturnPressed: event => {
        event.accepted = true;
        root.commitSelection();
    }

    Keys.onEnterPressed: event => {
        event.accepted = true;
        root.commitSelection();
    }

    Keys.onLeftPressed: event => {
        event.accepted = true;
        root.stepSelection(-1);
    }

    Keys.onRightPressed: event => {
        event.accepted = true;
        root.stepSelection(1);
    }

    Keys.onTabPressed: event => {
        event.accepted = true;
        root.stepSelection(1);
    }

    Keys.onBacktabPressed: event => {
        event.accepted = true;
        root.stepSelection(-1);
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace || event.key === Qt.Key_Q) {
            if (root.windowsList.length > 0 && root.selectedIndex >= 0 && root.selectedIndex < root.windowsList.length) {
                let target = root.windowsList[root.selectedIndex];
                if (target && target.address) {
                    root.closeWindow(target.address);
                    event.accepted = true;
                }
            }
        }
    }

    function refreshLive(): void {
        if (listProc.running) return;
        liveListProc.running = false;
        liveListProc.running = true;
    }

    function closeWindow(addr): void {
        if (!addr || addr.length === 0) return;
        let currentTarget = (root.windowsList.length > root.selectedIndex && root.selectedIndex >= 0)
            ? root.windowsList[root.selectedIndex]
            : null;
        let keepAddr = (currentTarget && currentTarget.address !== addr) ? currentTarget.address : "";

        let filtered = [];
        for (let i = 0; i < root.windowsList.length; i++) {
            if (root.windowsList[i] && root.windowsList[i].address !== addr) {
                filtered.push(root.windowsList[i]);
            }
        }
        root.windowsList = filtered;

        if (filtered.length > 0) {
            if (keepAddr.length > 0) {
                for (let j = 0; j < filtered.length; j++) {
                    if (filtered[j].address === keepAddr) {
                        root.selectedIndex = j;
                        break;
                    }
                }
            } else if (root.selectedIndex >= filtered.length) {
                root.selectedIndex = filtered.length - 1;
            }
            root.syncCarouselPosition();
        }

        closeWinProc.running = false;
        closeWinProc.command = [Theme.binDir + "/qs-windows", "close", addr];
        closeWinProc.running = true;
    }

    Process {
        id: closeWinProc
        onExited: liveRefreshTimer.restart()
    }

    Process {
        id: liveListProc
        command: [Theme.binDir + "/qs-windows", "list"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    let items = parsed.windows || [];
                    let prevAddr = (root.windowsList.length > root.selectedIndex && root.selectedIndex >= 0 && root.windowsList[root.selectedIndex])
                        ? root.windowsList[root.selectedIndex].address
                        : "";
                    root.windowsList = items;
                    if (items.length === 0) {
                        root.selectedIndex = 0;
                        return;
                    }
                    let foundIdx = -1;
                    for (let i = 0; i < items.length; i++) {
                        if (items[i] && items[i].address === prevAddr) {
                            foundIdx = i;
                            break;
                        }
                    }
                    if (foundIdx >= 0) {
                        root.selectedIndex = foundIdx;
                    } else if (root.selectedIndex >= items.length) {
                        root.selectedIndex = items.length - 1;
                    }
                    root.syncCarouselPosition();
                } catch (e) {}
            }
        }
    }

    Timer {
        id: liveRefreshTimer
        interval: 45
        repeat: false
        onTriggered: root.refreshLive()
    }

    Connections {
        target: Hyprland
        enabled: root.visible
        function onRawEvent(event) {
            if (!event) return;
            let n = event.name || "";
            if (n === "closewindow" || n === "openwindow" || n === "movewindow" || n === "movewindowv2"
                || n === "windowtitle" || n === "windowtitlev2" || n === "activewindow"
                || n === "changefloatingmode" || n === "fullscreen" || n === "pin") {
                liveRefreshTimer.restart();
            }
        }
    }

    // Backend nativo em C (~/.local/bin/qs-windows list) em ordem MRU global do Hyprland
    Process {
        id: listProc
        command: [Theme.binDir + "/qs-windows", "list"]

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.applyLoadedWindows(parsed.windows || []);
                } catch (e) {
                    console.warn("WindowSwitcherScreen: Falha ao interpretar lista de janelas:", e);
                    root.applyLoadedWindows([]);
                }
            }
        }

        onExited: exitCode => {
            if (exitCode !== 0 && root.isLoading) {
                root.applyLoadedWindows([]);
            }
        }
    }

    // Área principal do carrossel horizontal (estética WallpaperMenuScreen)
    Item {
        id: carouselArea
        anchors.fill: parent
        anchors.margins: root.outerPadding

        Text {
            anchors.centerIn: parent
            visible: !root.isLoading && root.windowsList.length === 0
            text: "󰖲  " + I18n.t("noOpenWindows")
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 11
            color: Theme.muted
        }

        ListView {
            id: windowsView
            anchors.fill: parent
            orientation: ListView.Horizontal
            spacing: root.cardSpacing
            clip: true
            interactive: false
            model: root.windowsList
            currentIndex: root.selectedIndex
            preferredHighlightBegin: (width - root.cardWidth) / 2
            preferredHighlightEnd: (width + root.cardWidth) / 2
            highlightRangeMode: root.windowsList.length > root.maxVisibleSlots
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
                readonly property bool isActiveWin: (modelData.active === true)
                readonly property string iconSource: root.resolvedWindowIcon(modelData)

                width: root.cardWidth
                height: windowsView.height

                opacity: isCurrentCard ? 1.0 : (cardHover.hovered ? 0.78 : 0.42)
                scale: isCurrentCard ? 1.0 : 0.95

                Behavior on opacity {
                    NumberAnimation { duration: 170; easing.type: Easing.OutCubic }
                }
                Behavior on scale {
                    NumberAnimation { duration: 210; easing.type: Easing.OutBack; easing.overshoot: 1.08 }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    clip: true
                    color: cardItem.isCurrentCard
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.isDark ? 0.14 : 0.12)
                        : Theme.surface
                    border.width: cardItem.isCurrentCard ? 1.5 : 1
                    border.color: cardItem.isCurrentCard
                        ? Theme.accent
                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)

                    Behavior on color { ColorAnimation { duration: 160 } }
                    Behavior on border.color { ColorAnimation { duration: 160 } }

                    // Cabeçalho superior do card: Espaço de trabalho + flags Hyprland
                    RowLayout {
                        id: topBadgeRow
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.topMargin: 8
                        anchors.leftMargin: 8
                        anchors.rightMargin: 8
                        spacing: 4

                        // Pílula do espaço de trabalho (1, 2, 3, Magic, etc.)
                        Rectangle {
                            height: 19
                            width: wsRow.implicitWidth + 10
                            radius: 6
                            color: cardItem.isCurrentCard
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.24)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                            border.width: 1
                            border.color: cardItem.isCurrentCard
                                ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.45)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)

                            Row {
                                id: wsRow
                                anchors.centerIn: parent
                                spacing: 4

                                Text {
                                    text: cardItem.modelData.isMinimized
                                        ? "󰖰"
                                        : (cardItem.modelData.isMagic ? "󰆾" : "󰍹")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: cardItem.isCurrentCard ? Theme.accent : Theme.muted
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    text: root.formatWorkspaceLabel(cardItem.modelData)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    color: cardItem.isCurrentCard ? Theme.accent : Theme.fg
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                        }

                        Item { Layout.fillWidth: true }

                        // Indicadores sutis de regras/estados do Hyprland (flutuante, fixada, tela cheia, ativa)
                        Row {
                            spacing: 4
                            Layout.alignment: Qt.AlignVCenter

                            Text {
                                visible: cardItem.modelData.floating === true
                                text: "󰖲"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: cardItem.isCurrentCard ? Theme.accent : Theme.muted
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                visible: cardItem.modelData.pinned === true
                                text: "󰐃"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: Theme.accent
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                visible: (cardItem.modelData.fullscreen || 0) > 0
                                text: "󰊓"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: cardItem.isCurrentCard ? Theme.accent : Theme.muted
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Rectangle {
                                visible: cardItem.isActiveWin
                                width: 6
                                height: 6
                                radius: 3
                                color: Theme.accent
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }

                    // Ícone central da janela (pedestal em vidro fosco)
                    Rectangle {
                        id: iconBadge
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: topBadgeRow.bottom
                        anchors.topMargin: 8
                        width: 58
                        height: 58
                        radius: 14
                        color: cardItem.isCurrentCard
                            ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.52)
                            : Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.34)
                        border.width: 1
                        border.color: cardItem.isCurrentCard
                            ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.35)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                        Image {
                            id: appIconImg
                            anchors.centerIn: parent
                            width: 40
                            height: 40
                            source: cardItem.iconSource
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            mipmap: true
                            asynchronous: true
                            visible: status === Image.Ready
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: !appIconImg.visible
                            text: root.getFallbackGlyph(cardItem.modelData.class)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 28
                            color: cardItem.isCurrentCard ? Theme.accent : Theme.fg
                        }
                    }

                    // Barra inferior Liquid-Glass (modelo WallpaperMenuScreen) com Título e Classe
                    Rectangle {
                        id: glassInfoBar
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 6
                        height: 44
                        radius: 9
                        color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.88)
                        border.width: 1
                        border.color: cardItem.isCurrentCard
                            ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.42)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)

                        Behavior on border.color { ColorAnimation { duration: 150 } }

                        Column {
                            anchors.fill: parent
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            anchors.topMargin: 6
                            anchors.bottomMargin: 5
                            spacing: 2

                            // Título da janela
                            Text {
                                width: parent.width
                                text: cardItem.modelData.title || cardItem.modelData.class || ""
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                font.bold: true
                                color: Theme.fg
                                elide: Text.ElideRight
                                horizontalAlignment: Text.AlignHCenter
                            }

                            // Classe Hyprland (e initialClass se diferir) para diferenciação precisa
                            Text {
                                width: parent.width
                                text: root.formatHyprClassLabel(cardItem.modelData)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: cardItem.isCurrentCard ? Theme.accent : Theme.muted
                                elide: Text.ElideRight
                                horizontalAlignment: Text.AlignHCenter

                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                        }
                    }
                }

                HoverHandler {
                    id: cardHover
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
                    onWheel: event => {
                        root.handleWheelDelta(event.angleDelta.y, event.angleDelta.x);
                    }
                    onClicked: mouse => {
                        if (mouse.button === Qt.MiddleButton || mouse.button === Qt.RightButton) {
                            if (cardItem.modelData && cardItem.modelData.address) {
                                root.closeWindow(cardItem.modelData.address);
                            }
                            return;
                        }
                        root.selectedIndex = index;
                        root.commitSelection();
                    }
                }
            }
        }
    }
}
