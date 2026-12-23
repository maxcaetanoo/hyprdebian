import QtQuick
import Quickshell
import Quickshell.Wayland
import ".."

// Captura de clique fora dos widgets fixados revelados pelo duplo Ctrl:
// superfície transparente em todas as telas com furos exatos sobre os widgets visíveis,
// de modo que qualquer clique fora deles oculta tudo imediatamente.
Scope {
    id: backdropScope

    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: backdropWin
            required property var modelData

            readonly property int holePadding: 8
            readonly property real effectiveScreenWidth: backdropWin.width >= 640 ? backdropWin.width : WidgetManager.screenWidth
            readonly property real effectiveScreenHeight: backdropWin.height >= 480 ? backdropWin.height : WidgetManager.screenHeight

            screen: modelData
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-widget-reveal-backdrop"
            WlrLayershell.layer: WlrLayer.Top
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            mask: Region {
                item: fullStage
                regions: holeVariants.instances
            }

            function isWidgetRevealed(widgetId) {
                if (!WidgetManager.isReady || !WidgetManager.widgetsEnabled) return false;
                if (!WidgetManager.isWidgetEnabled(widgetId) || !WidgetManager.isWidgetPinned(widgetId)) return false;
                let chosenId = WidgetManager.activeChosenWidgetId;
                return chosenId.length === 0 || chosenId === widgetId;
            }

            function calculateHoleRect(widgetId) {
                let _version = WidgetManager.stateVersion;
                if (!backdropWin.isWidgetRevealed(widgetId)) return { x: 0, y: 0, w: 0, h: 0 };
                let size = WidgetManager.getWidgetSize(widgetId);
                let pos = WidgetManager.computeWidgetXY(widgetId, backdropWin.effectiveScreenWidth, backdropWin.effectiveScreenHeight);
                return {
                    x: Math.floor(pos.x - backdropWin.holePadding),
                    y: Math.floor(pos.y - backdropWin.holePadding),
                    w: Math.ceil(size.w + backdropWin.holePadding * 2),
                    h: Math.ceil(size.h + backdropWin.holePadding * 2)
                };
            }

            Variants {
                id: holeVariants
                model: WidgetManager.catalog

                delegate: Region {
                    required property var modelData
                    readonly property var holeRect: backdropWin.calculateHoleRect(modelData.id)

                    intersection: Intersection.Subtract
                    x: holeRect.x
                    y: holeRect.y
                    width: holeRect.w
                    height: holeRect.h
                }
            }

            Item {
                id: fullStage
                anchors.fill: parent
            }

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                onPressed: WidgetManager.hidePinned()
            }
        }
    }
}
