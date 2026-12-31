import QtQuick
import Qt5Compat.GraphicalEffects

// Renderizador modular unificado de glifos (um único Text real em modo Sólido ou Liquid Glass contínuo)
Item {
    id: root

    property string text: ""
    property string fontFamily: "Quicksand"
    property int fontSize: 120
    property int fontWeight: Font.Bold
    property real letterSpacing: 0
    property color tintColor: "#ffffff"
    property real glassOpacity: 0.36
    property real solidOpacity: 0.65
    property bool isGlassMode: true
    property real extraBottomAlpha: 0.0

    readonly property int pad: 6
    readonly property real topInkOffset: (metrics.tightBoundingRect.height > 0 && solidLbl.baselineOffset > 0)
        ? (solidLbl.baselineOffset + metrics.tightBoundingRect.y)
        : 0
    readonly property real tightH: (metrics.tightBoundingRect.height > 0)
        ? Math.ceil(metrics.tightBoundingRect.height)
        : solidLbl.implicitHeight
    readonly property real glyphY: -Math.round(root.topInkOffset)
    readonly property real solidEffAlpha: Math.max(0.12, root.solidOpacity - root.extraBottomAlpha)

    width: solidLbl.implicitWidth
    height: Math.max(20, root.tightH + 1)

    TextMetrics {
        id: metrics
        font: solidLbl.font
        text: root.text
    }

    // Sombra suave de profundidade para ancorar os glifos sobre o papel de parede
    Text {
        y: root.glyphY + 3
        text: root.text
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.weight: root.fontWeight
        font.letterSpacing: root.letterSpacing
        renderType: Text.QtRendering
        color: Qt.rgba(0, 0, 0, root.isGlassMode
            ? (0.14 + 0.16 * root.glassOpacity)
            : (0.28 * root.solidEffAlpha))
    }

    // Texto real único no modo Sólido (ou medidor invisível no modo Vidro)
    Text {
        id: solidLbl
        y: root.glyphY
        text: root.text
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.weight: root.fontWeight
        font.letterSpacing: root.letterSpacing
        renderType: Text.QtRendering
        opacity: root.isGlassMode ? 0.0 : 1.0
        color: Qt.rgba(
            root.tintColor.r,
            root.tintColor.g,
            root.tintColor.b,
            root.solidEffAlpha
        )
        Behavior on color { ColorAnimation { duration: 160 } }
    }

    // Camada óptica Liquid Glass unificada em um único glifo real contínuo (sem camadas deslocadas ou bordas desconectadas)
    Loader {
        id: glassLoader
        x: solidLbl.x - root.pad
        y: solidLbl.y - root.pad
        width: solidLbl.width + root.pad * 2
        height: solidLbl.height + root.pad * 2
        active: root.isGlassMode && root.width > 4 && root.height > 4

        sourceComponent: Item {
            id: glassHost
            anchors.fill: parent

            readonly property real alphaBase: Math.max(0.05, Math.min(0.90, root.glassOpacity))
            readonly property color specTopTint: Qt.rgba(
                Math.min(1.0, root.tintColor.r * 0.45 + 0.55),
                Math.min(1.0, root.tintColor.g * 0.45 + 0.55),
                Math.min(1.0, root.tintColor.b * 0.45 + 0.55),
                1.0
            )

            Text {
                id: glyphMask
                x: root.pad
                y: root.pad
                width: solidLbl.width
                height: solidLbl.height
                visible: false
                text: root.text
                font.family: root.fontFamily
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                font.letterSpacing: root.letterSpacing
                renderType: Text.QtRendering
                color: "#ffffff"
            }

            Rectangle {
                id: glassBodySource
                anchors.fill: parent
                visible: false
                gradient: Gradient {
                    GradientStop {
                        position: 0.00
                        color: Qt.rgba(glassHost.specTopTint.r, glassHost.specTopTint.g, glassHost.specTopTint.b,
                            Math.min(0.94, glassHost.alphaBase * 1.15 + 0.16))
                    }
                    GradientStop {
                        position: 0.28
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b,
                            Math.min(0.88, glassHost.alphaBase * 0.72 + 0.05))
                    }
                    GradientStop {
                        position: 0.68
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b,
                            Math.max(0.14, glassHost.alphaBase * 0.45))
                    }
                    GradientStop {
                        position: 1.00
                        color: Qt.rgba(glassHost.specTopTint.r, glassHost.specTopTint.g, glassHost.specTopTint.b,
                            Math.min(0.90, glassHost.alphaBase * 0.92 + 0.10))
                    }
                }
            }

            OpacityMask {
                anchors.fill: parent
                source: glassBodySource
                maskSource: glyphMask
                smooth: true
            }
        }
    }
}
