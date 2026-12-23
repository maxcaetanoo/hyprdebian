import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Widgets
import ".."
import "../i18n"
import "../components"

// Menu de contexto flutuante em janela própria Overlay (completamente independente dos limites da bandeja)
PanelWindow {
    id: overlayWin

    property var menuHandle: null
    property var targetScreen: null
    property real anchorX: 0
    property real anchorY: 0

    signal closeRequested()

    screen: overlayWin.targetScreen || (Quickshell.screens.length > 0 ? Quickshell.screens[0] : null)

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    color: "transparent"
    exclusiveZone: -1
    WlrLayershell.namespace: "qs-tray-menu"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    property bool isClosing: false

    function closeImmediately(): void {
        if (overlayWin.isClosing) return;
        overlayWin.isClosing = true;
        menuCard.visible = false;
        overlayWin.visible = false;
        Qt.callLater(() => overlayWin.closeRequested());
    }

    // Pilha de navegação de submenus (Regra 8 do GEMINI.md)
    property var menuStack: []
    property int selectedIndex: -1
    readonly property var currentMenu: (menuStack.length > 0) ? menuStack[menuStack.length - 1] : overlayWin.menuHandle

    onMenuHandleChanged: {
        menuStack = [];
        selectedIndex = -1;
        Qt.callLater(overlayWin.selectFirstEnabled);
    }

    onCurrentMenuChanged: {
        selectedIndex = -1;
        Qt.callLater(overlayWin.selectFirstEnabled);
    }

    QsMenuOpener {
        id: menuOpener
        menu: overlayWin.currentMenu
        onChildrenChanged: {
            Qt.callLater(overlayWin.selectFirstEnabled);
        }
    }

    function getMenuEntries(): var {
        if (!menuOpener.children) return [];
        return menuOpener.children.values ? menuOpener.children.values : menuOpener.children;
    }

    function isSelectableEntry(entry): bool {
        return Boolean(entry && !entry.isSeparator && entry.enabled);
    }

    function selectFirstEnabled(): void {
        let entries = overlayWin.getMenuEntries();
        if (!entries || entries.length === 0) {
            overlayWin.selectedIndex = -1;
            return;
        }
        if (overlayWin.selectedIndex >= 0 && overlayWin.selectedIndex < entries.length && overlayWin.isSelectableEntry(entries[overlayWin.selectedIndex])) {
            return;
        }
        for (let i = 0; i < entries.length; i++) {
            if (overlayWin.isSelectableEntry(entries[i])) {
                overlayWin.selectedIndex = i;
                overlayWin.ensureEntryVisible(i);
                return;
            }
        }
        overlayWin.selectedIndex = -1;
    }

    function stepSelection(delta): void {
        let entries = overlayWin.getMenuEntries();
        if (!entries || entries.length === 0) return;
        let len = entries.length;
        let start = (overlayWin.selectedIndex >= 0 && overlayWin.selectedIndex < len)
            ? overlayWin.selectedIndex
            : (delta > 0 ? -1 : 0);
        for (let offset = 1; offset <= len; offset++) {
            let idx = (start + (delta * offset) + len * 2) % len;
            if (overlayWin.isSelectableEntry(entries[idx])) {
                overlayWin.selectedIndex = idx;
                overlayWin.ensureEntryVisible(idx);
                return;
            }
        }
    }

    function ensureEntryVisible(idx): void {
        if (!menuScroll || idx < 0 || idx >= menuRepeater.count) return;
        let item = menuRepeater.itemAt(idx);
        if (!item) return;
        let topY = item.y;
        let bottomY = item.y + item.height;
        if (topY < menuScroll.contentY) {
            menuScroll.contentY = Math.max(0, topY);
        } else if (bottomY > menuScroll.contentY + menuScroll.height) {
            menuScroll.contentY = Math.max(0, bottomY - menuScroll.height);
        }
    }

    function activateEntry(entry): void {
        if (!entry || !entry.enabled) return;
        if (entry.hasChildren) {
            entry.opened();
            let next = overlayWin.menuStack.slice();
            next.push(entry);
            overlayWin.menuStack = next;
        } else {
            entry.triggered();
            overlayWin.closeImmediately();
        }
    }

    // Tratamento de teclado completo: setas, Enter/Space, Right para submenu, Left/Backspace/Esc para voltar ou fechar
    Item {
        id: keyScope
        anchors.fill: parent
        focus: true
        Keys.priority: Keys.BeforeItem

        Keys.onEscapePressed: {
            if (overlayWin.menuStack.length > 0) {
                overlayWin.menuStack = overlayWin.menuStack.slice(0, -1);
            } else {
                overlayWin.closeImmediately();
            }
        }

        Keys.onPressed: event => {
            if (event.key === Qt.Key_Down) {
                overlayWin.stepSelection(1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Up) {
                overlayWin.stepSelection(-1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                let entries = overlayWin.getMenuEntries();
                if (overlayWin.selectedIndex >= 0 && overlayWin.selectedIndex < entries.length) {
                    overlayWin.activateEntry(entries[overlayWin.selectedIndex]);
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_Right) {
                let entries = overlayWin.getMenuEntries();
                if (overlayWin.selectedIndex >= 0 && overlayWin.selectedIndex < entries.length) {
                    let e = entries[overlayWin.selectedIndex];
                    if (e && e.enabled && e.hasChildren) {
                        overlayWin.activateEntry(e);
                    }
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backspace) {
                if (overlayWin.menuStack.length > 0) {
                    overlayWin.menuStack = overlayWin.menuStack.slice(0, -1);
                }
                event.accepted = true;
            }
        }
    }

    Component.onCompleted: keyScope.forceActiveFocus()

    // Área externa transparente: clicar fora do menu fecha apenas o menu de contexto
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
        onPressed: overlayWin.closeImmediately()
    }

    readonly property real maxAvailableWidth: Math.max(220, overlayWin.width - 24)
    readonly property real maxAvailableHeight: Math.max(140, overlayWin.height - 24)
    readonly property real headerImplicitWidth: overlayWin.menuStack.length > 0 ? (backLabel.implicitWidth + 38) : 0
    readonly property real contentImplicitWidth: Math.max(188, Math.max(menuItemsCol.implicitWidth, headerImplicitWidth))
    readonly property real headerHeight: overlayWin.menuStack.length > 0 ? 32 : 0
    readonly property real contentImplicitHeight: headerHeight + Math.max(28, menuItemsCol.implicitHeight)

    // Sombra de destaque sem shaders GPU (100% compatível com QT_QUICK_BACKEND=software e OpenGL)
    GlassOuterShadow {
        anchors.fill: menuCard
        visible: !overlayWin.isClosing && menuCard.visible
        active: !overlayWin.isClosing && menuCard.visible && menuCard.opacity > 0.05
        radius: menuCard.radius
        opacity: overlayWin.isClosing ? 0.0 : menuCard.opacity
        scale: menuCard.scale
        z: 0
    }

    // Card do menu de contexto dimensionado dinamicamente pelo conteúdo e livre dos limites da tray
    Rectangle {
        id: menuCard
        z: 1
        visible: !overlayWin.isClosing

        width: Math.min(overlayWin.contentImplicitWidth + 12, overlayWin.maxAvailableWidth)
        height: Math.min(overlayWin.contentImplicitHeight + 12, overlayWin.maxAvailableHeight)

        x: Math.round(Math.max(12, Math.min(overlayWin.anchorX, overlayWin.width - width - 12)))
        y: Math.round(Math.max(12, Math.min(overlayWin.anchorY, overlayWin.height - height - 12)))

        radius: 14
        color: Theme.surface
        border.width: 0

        opacity: 0.0
        scale: 0.94
        transformOrigin: Item.TopLeft

        Component.onCompleted: {
            opacity = 1.0;
            scale = 1.0;
        }

        Behavior on opacity {
            NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
        }
        Behavior on scale {
            NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
        }

        // Impede que cliques dentro do menu fechem pela área de fundo
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            onPressed: mouse => mouse.accepted = true
        }

        Column {
            anchors.fill: parent
            anchors.margins: 6
            spacing: 2

            // Cabeçalho de retorno de submenu com Caret Left sem contorno (Regra 8 do GEMINI.md)
            Item {
                id: backHeader
                visible: overlayWin.menuStack.length > 0
                width: parent.width
                height: visible ? 28 : 0

                readonly property bool isHovered: backMouse.containsMouse

                Row {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.leftMargin: 6
                    spacing: 8

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "" // nf-fa-caret_left sem contorno
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: backHeader.isHovered ? Theme.accent : Theme.muted

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    Text {
                        id: backLabel
                        anchors.verticalCenter: parent.verticalCenter
                        text: I18n.t("back")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        font.bold: true
                        color: backHeader.isHovered ? Theme.accent : Theme.fg

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }

                Rectangle {
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: 1
                    color: Theme.surfaceBorder
                }

                MouseArea {
                    id: backMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        overlayWin.menuStack = overlayWin.menuStack.slice(0, -1);
                    }
                }
            }

            Flickable {
                id: menuScroll
                width: parent.width
                height: Math.max(0, parent.height - backHeader.height - (backHeader.visible ? 2 : 0))
                contentWidth: width
                contentHeight: menuItemsCol.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: menuItemsCol
                    width: menuScroll.width
                    spacing: 2

                    Repeater {
                        id: menuRepeater
                        model: menuOpener.children

                        delegate: Item {
                            id: entryDelegate
                            required property var modelData
                            required property int index

                            readonly property bool isSep: modelData ? modelData.isSeparator : false
                            readonly property bool isEnabled: modelData ? modelData.enabled : false
                            readonly property bool isHighlighted: (entryMouse.containsMouse || overlayWin.selectedIndex === index) && isEnabled
                            readonly property bool hasSub: modelData ? modelData.hasChildren : false
                            readonly property bool hasCheckOrRadio: modelData && (modelData.buttonType === QsMenuButtonType.CheckBox || modelData.buttonType === QsMenuButtonType.RadioButton)
                            readonly property bool hasIcon: modelData && modelData.icon && modelData.icon.length > 0 && entryIcon.status === Image.Ready
                            readonly property bool showLeftSlot: hasCheckOrRadio || hasIcon

                            readonly property real naturalWidth: isSep
                                ? 120
                                : (18 + (showLeftSlot ? 20 : 0) + entryText.implicitWidth + (hasSub ? 20 : 4))

                            implicitWidth: naturalWidth
                            implicitHeight: isSep ? 9 : 28
                            width: menuItemsCol.width
                            height: implicitHeight

                            // Separador fino
                            Rectangle {
                                visible: entryDelegate.isSep
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 6
                                anchors.rightMargin: 6
                                height: 1
                                color: Theme.surfaceBorder
                            }

                            // Item clicável
                            Rectangle {
                                visible: !entryDelegate.isSep
                                anchors.fill: parent
                                radius: 8
                                color: entryDelegate.isHighlighted
                                    ? Theme.accentSurface
                                    : "transparent"

                                Behavior on color { ColorAnimation { duration: 110 } }

                                Row {
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 9
                                    anchors.rightMargin: 9
                                    spacing: 8

                                    // Indicador Checkbox / Radio ou Ícone
                                    Item {
                                        visible: entryDelegate.showLeftSlot
                                        width: visible ? 14 : 0
                                        height: 14
                                        anchors.verticalCenter: parent.verticalCenter

                                        Text {
                                            visible: entryDelegate.hasCheckOrRadio
                                            anchors.centerIn: parent
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: (entryDelegate.modelData && entryDelegate.modelData.checkState === Qt.Checked) ? Theme.accent : Theme.muted
                                            text: {
                                                if (!entryDelegate.modelData) return "";
                                                let checked = entryDelegate.modelData.checkState === Qt.Checked;
                                                if (entryDelegate.modelData.buttonType === QsMenuButtonType.RadioButton) {
                                                    return checked ? "󰝥" : "󰝦";
                                                }
                                                return checked ? "󰄲" : "󰄱";
                                            }
                                        }

                                        IconImage {
                                            id: entryIcon
                                            visible: !entryDelegate.hasCheckOrRadio && entryDelegate.modelData && entryDelegate.modelData.icon && entryDelegate.modelData.icon.length > 0 && status === Image.Ready
                                            anchors.centerIn: parent
                                            implicitSize: 14
                                            source: (entryDelegate.modelData && entryDelegate.modelData.icon) ? entryDelegate.modelData.icon : ""
                                        }
                                    }

                                    Text {
                                        id: entryText
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: Math.max(0, parent.width - (entryDelegate.showLeftSlot ? 22 : 0) - (entryDelegate.hasSub ? 18 : 0))
                                        text: (entryDelegate.modelData && entryDelegate.modelData.text) ? entryDelegate.modelData.text : ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        elide: Text.ElideRight
                                        color: entryDelegate.isEnabled
                                            ? (entryDelegate.isHighlighted ? Theme.accent : Theme.fg)
                                            : Theme.muted
                                        opacity: entryDelegate.isEnabled ? 1.0 : 0.45

                                        Behavior on color { ColorAnimation { duration: 110 } }
                                    }

                                    // Caret Right para submenus sem contorno (Regra 8 do GEMINI.md)
                                    Text {
                                        visible: entryDelegate.hasSub
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "" // nf-fa-caret_right
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: entryDelegate.isHighlighted ? Theme.accent : Theme.muted

                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                }

                                MouseArea {
                                    id: entryMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !entryDelegate.isSep && entryDelegate.isEnabled
                                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor

                                    onEntered: overlayWin.selectedIndex = entryDelegate.index
                                    onClicked: overlayWin.activateEntry(entryDelegate.modelData)
                                }
                            }
                        }
                    }

                    // Placeholder discreto enquanto o DBusMenu carrega assincronamente
                    Text {
                        visible: !menuOpener.children || menuOpener.children.values.length === 0
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "..."
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: Theme.muted
                        padding: 6
                    }
                }
            }
        }
    }
}
