import QtQuick
import QtQuick.Shapes
import ".."

// Círculo de vidro estilo iPhone sem bordas (degradê especular vítreo <= 0.30 de opacidade) com vetor centralizado
Item {
    id: root

    property int badgeSize: 30
    property string iconSource: ""
    property string artSource: ""
    property string fallbackGlyph: ""
    property bool isWorkspaceBadge: false
    property bool isDimmed: false
    property bool animateState: true
    property real artRadius: 9

    implicitWidth: root.badgeSize
    implicitHeight: root.badgeSize
    width: root.badgeSize
    height: root.badgeSize

    readonly property bool hasArtImage: root.artSource.length > 0 && artLoader.item !== null && artLoader.item.status === Image.Ready
    readonly property bool hasVectorIcon: !root.hasArtImage && root.iconSource.length > 0 && vecImg.status === Image.Ready
    readonly property bool isVisualReady: root.hasArtImage || root.hasVectorIcon || root.iconSource.length === 0
    readonly property real glassScale: root.isDimmed ? 0.50 : 1.0
    readonly property real topAlpha: 0.30 * glassScale
    readonly property real upperAlpha: (Theme.isDark ? 0.16 : 0.18) * glassScale
    readonly property real coreAlpha: (Theme.isDark ? 0.08 : 0.10) * glassScale
    readonly property real bottomAlpha: (Theme.isDark ? 0.13 : 0.15) * glassScale

    // Lente circular Liquid Glass sem bordas (CurveRenderer analítico, 0 serrilhado)
    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true
        visible: !root.hasArtImage

        ShapePath {
            strokeColor: "transparent"
            strokeWidth: 0

            fillGradient: LinearGradient {
                x1: 0
                y1: 0
                x2: 0
                y2: root.badgeSize

                GradientStop {
                    position: 0.00
                    color: Qt.rgba(1.0, 1.0, 1.0, root.topAlpha)
                }
                GradientStop {
                    position: 0.24
                    color: Qt.rgba(1.0, 1.0, 1.0, root.upperAlpha)
                }
                GradientStop {
                    position: 0.64
                    color: Qt.rgba(1.0, 1.0, 1.0, root.coreAlpha)
                }
                GradientStop {
                    position: 1.00
                    color: Qt.rgba(1.0, 1.0, 1.0, root.bottomAlpha)
                }
            }

            PathRectangle {
                width: root.badgeSize
                height: root.badgeSize
                radius: root.badgeSize / 2
            }
        }
    }

    // Carrega o Canvas de capa de mídia sob demanda somente quando há artSource (0 overhead nos demais OSDs)
    Loader {
        id: artLoader
        anchors.fill: parent
        active: root.artSource.length > 0
        visible: root.hasArtImage

        sourceComponent: RoundedImage {
            anchors.fill: parent
            radius: root.artRadius
            source: root.artSource
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: true
            sourceSize: Qt.size(64, 64)
        }
    }

    Image {
        id: vecImg
        anchors.fill: parent
        anchors.margins: Math.max(3, Math.round(root.badgeSize * 0.12))
        visible: root.hasVectorIcon
        source: (!root.hasArtImage) ? root.iconSource : ""
        sourceSize: Qt.size(Math.max(24, root.badgeSize), Math.max(24, root.badgeSize))
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: false
        asynchronous: false
        cache: true
        opacity: root.isDimmed ? 0.40 : 1.0

        Behavior on opacity {
            enabled: root.animateState
            NumberAnimation { duration: 150 }
        }
    }

    Text {
        anchors.centerIn: parent
        visible: !root.hasArtImage && !root.hasVectorIcon
        text: root.fallbackGlyph
        font.family: "JetBrainsMono Nerd Font"
        font.bold: root.isWorkspaceBadge
        font.pixelSize: root.isWorkspaceBadge
            ? (root.fallbackGlyph.length > 1 ? Math.round(root.badgeSize * 0.42) : Math.round(root.badgeSize * 0.48))
            : Math.round(root.badgeSize * 0.48)
        color: Theme.isDark ? "#ffffff" : "#1e2433"
        opacity: root.isDimmed ? 0.40 : 0.96

        Behavior on opacity { NumberAnimation { duration: 150 } }
    }
}
