import QtQuick
import Qt5Compat.GraphicalEffects
import ".."

// Superfície de vidro fosco Liquid Glass (estilo iPhone 17) com desfoque real do papel de parede subjacente
Item {
    id: root

    property Item backdropSource: null
    property real slideY: 0
    property real scrollY: 0
    property int refreshTrigger: 0
    property real radius: 15
    property color tintColor: Theme.isBarTranslucent ? Theme.notifGlassBg : Theme.bg
    property bool showLiquidRim: true

    property rect mappedRect: Qt.rect(0, 0, Math.max(1, width), Math.max(1, height))

    anchors.fill: parent
    enabled: false

    function syncBackdropRect(): void {
        if (!backdropSource || width <= 0 || height <= 0) return;
        let pt = root.mapToItem(backdropSource, 0, 0);
        let maxW = Math.max(0, backdropSource.width - width);
        let maxH = Math.max(0, backdropSource.height - height);
        let rx = Math.max(0, Math.min(maxW, pt.x));
        let ry = Math.max(0, Math.min(maxH, pt.y));
        mappedRect = Qt.rect(rx, ry, width, height);
    }

    onXChanged: Qt.callLater(syncBackdropRect)
    onYChanged: Qt.callLater(syncBackdropRect)
    onWidthChanged: Qt.callLater(syncBackdropRect)
    onHeightChanged: Qt.callLater(syncBackdropRect)
    onSlideYChanged: Qt.callLater(syncBackdropRect)
    onScrollYChanged: Qt.callLater(syncBackdropRect)
    onRefreshTriggerChanged: Qt.callLater(syncBackdropRect)
    onBackdropSourceChanged: Qt.callLater(syncBackdropRect)
    Component.onCompleted: Qt.callLater(syncBackdropRect)

    Loader {
        anchors.fill: parent
        active: Theme.isBarTranslucent
            && root.visible
            && root.backdropSource !== null
            && root.width > 4
            && root.height > 4
        sourceComponent: Item {
            anchors.fill: parent

            ShaderEffectSource {
                id: croppedBlur
                anchors.fill: parent
                visible: false
                sourceItem: root.backdropSource
                sourceRect: root.mappedRect
                live: true
                smooth: true
            }

            Rectangle {
                id: blurMask
                anchors.fill: parent
                radius: root.radius
                visible: false
            }

            OpacityMask {
                anchors.fill: parent
                source: croppedBlur
                maskSource: blurMask
            }
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: root.tintColor

        Behavior on color { ColorAnimation { duration: 150 } }
    }

    LiquidGlassOverlay {
        active: Theme.isBarTranslucent
        radius: root.radius
        showRim: root.showLiquidRim
    }
}
