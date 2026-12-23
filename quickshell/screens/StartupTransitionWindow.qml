import QtQuick
import Quickshell
import Quickshell.Wayland
import ".."

// Cortina visual de transição suave do SDDM para a área de trabalho:
// Mantém continuidade óptica com o tema do SDDM até WallpaperWindow, DynamicBar e Overview carregarem por completo.
Scope {
    id: scopeRoot

    property bool isFadingOut: false

    readonly property bool isDesktopReady: WidgetManager.isReady
        && WidgetManager.isWallpaperReady
        && WidgetManager.isShellOverviewReady

    function beginFadeOut(): void {
        if (scopeRoot.isFadingOut) return;
        scopeRoot.isFadingOut = true;
        fallbackSafetyTimer.stop();
        unloadTimer.restart();
    }

    onIsDesktopReadyChanged: {
        if (scopeRoot.isDesktopReady) {
            revealSettleTimer.restart();
        }
    }

    Component.onCompleted: {
        if (scopeRoot.isDesktopReady) {
            revealSettleTimer.restart();
        }
    }

    Timer {
        id: revealSettleTimer
        interval: 80
        repeat: false
        onTriggered: {
            if (scopeRoot.isDesktopReady) {
                scopeRoot.beginFadeOut();
            }
        }
    }

    // Resiliência: impede retenção eterna da cortina caso algum módulo secundário falhe
    Timer {
        id: fallbackSafetyTimer
        interval: 3200
        running: WidgetManager.isBootTransitionPending && !scopeRoot.isFadingOut
        repeat: false
        onTriggered: scopeRoot.beginFadeOut()
    }

    Timer {
        id: unloadTimer
        interval: 600
        repeat: false
        onTriggered: {
            WidgetManager.isBootTransitionPending = false;
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: curtainWin
            required property var modelData

            screen: modelData
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-startup-transition"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            visible: WidgetManager.isBootTransitionPending && curtainContainer.opacity > 0.005

            mask: Region {
                item: scopeRoot.isFadingOut ? emptyMaskItem : fullMaskItem
            }

            Item {
                id: emptyMaskItem
                width: 0
                height: 0
            }

            Item {
                id: fullMaskItem
                anchors.fill: parent
            }

            Item {
                id: curtainContainer
                anchors.fill: parent
                opacity: scopeRoot.isFadingOut ? 0.0 : 1.0

                Behavior on opacity {
                    NumberAnimation {
                        duration: 550
                        easing.type: Easing.InOutCubic
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    color: "#0a0a0f"
                }

                Image {
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    source: (WidgetManager.activeWallpaperPath && WidgetManager.activeWallpaperPath.length > 0)
                        ? ("file://" + WidgetManager.activeWallpaperPath)
                        : ""
                    sourceSize.width: Math.max(1, Math.round(parent.width))
                    sourceSize.height: Math.max(1, Math.round(parent.height))
                    asynchronous: true
                    cache: false
                    smooth: true
                }

                // Escurecimento idêntico ao bgLayer do SDDM (35% preto) que dissolve suavemente ao revelar o desktop
                Rectangle {
                    anchors.fill: parent
                    color: "#000000"
                    opacity: 0.35
                }
            }
        }
    }
}
