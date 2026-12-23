import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import ".."

Scope {
    id: gameBarScope

    readonly property string focusScreenName: {
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
            return Hyprland.focusedMonitor.name;
        }
        let screens = Quickshell.screens;
        if (!screens || screens.length === 0) return "";
        if (WidgetManager.preferredMonitorName.length > 0) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i].name === WidgetManager.preferredMonitorName) return screens[i].name;
            }
        }
        return screens[0].name;
    }

    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: root
            required property var modelData
            screen: modelData

            readonly property bool isPrimaryFocusHost: !gameBarScope.focusScreenName
                || !modelData
                || modelData.name === gameBarScope.focusScreenName
            property bool hasEnteredFrame: false

            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            color: "transparent"

            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-gamebar-backdrop"
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.keyboardFocus: (WidgetManager.overlayActive && root.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping)
                ? WlrKeyboardFocus.Exclusive
                : WlrKeyboardFocus.None

            visible: WidgetManager.overlayActive || backdrop.opacity > 0.01

            mask: Region {
                item: WidgetManager.overlayActive ? backdrop : emptyMask
            }

            Item {
                id: emptyMask
                width: 0
                height: 0
            }

            Timer {
                id: revealFallbackTimer
                interval: 120
                repeat: false
                onTriggered: {
                    if (WidgetManager.overlayActive) root.hasEnteredFrame = true;
                }
            }

            Connections {
                target: WidgetManager
                function onOverlayActiveChanged() {
                    if (WidgetManager.overlayActive) {
                        root.hasEnteredFrame = false;
                        revealFallbackTimer.restart();
                        if (root.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping) {
                            keyScope.forceActiveFocus();
                        }
                    } else {
                        revealFallbackTimer.stop();
                        root.hasEnteredFrame = false;
                        StickyNotesStore.clearOverlayEditorTyping();
                    }
                }
            }

            Component.onCompleted: {
                if (WidgetManager.overlayActive) {
                    revealFallbackTimer.restart();
                    if (isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping) {
                        keyScope.forceActiveFocus();
                    }
                }
            }

            Connections {
                target: StickyNotesStore
                function onIsOverlayTypingChanged() {
                    if (WidgetManager.overlayActive && root.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping) {
                        Qt.callLater(() => keyScope.forceActiveFocus());
                    }
                }
            }

            // Escopo de teclado para controle e saída (Esc / Super+D)
            Item {
                id: keyScope
                anchors.fill: parent
                focus: root.isPrimaryFocusHost

                Connections {
                    target: keyScope.Window.window
                    ignoreUnknownSignals: true
                    function onFrameSwapped() {
                        if (WidgetManager.overlayActive && !root.hasEnteredFrame) {
                            revealFallbackTimer.stop();
                            root.hasEnteredFrame = true;
                        }
                    }
                    function onActiveChanged() {
                        if (keyScope.Window.window && keyScope.Window.window.active
                            && WidgetManager.overlayActive && root.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping) {
                            keyScope.forceActiveFocus();
                        }
                    }
                }

                Keys.onEscapePressed: event => {
                    WidgetManager.closeOverlay();
                    event.accepted = true;
                }

                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape) {
                        WidgetManager.closeOverlay();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_D && (event.modifiers & Qt.MetaModifier)) {
                        WidgetManager.closeOverlay();
                        event.accepted = true;
                    }
                }

                // Fundo escuro translúcido estilo Game Bar sobre todas as janelas em todas as telas
                Rectangle {
                    id: backdrop
                    anchors.fill: parent
                    visible: WidgetManager.overlayActive || backdrop.opacity > 0.01
                    color: Qt.rgba(0, 0, 0, 0.65)
                    opacity: (WidgetManager.overlayActive && root.hasEnteredFrame) ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                    // Captura todos os cliques fora dos botões e widgets em qualquer monitor, fechando o modo
                    MouseArea {
                        anchors.fill: parent
                        enabled: WidgetManager.overlayActive
                        hoverEnabled: true
                        cursorShape: Qt.ArrowCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onClicked: WidgetManager.closeOverlay()
                    }
                }
            }
        }
    }
}
