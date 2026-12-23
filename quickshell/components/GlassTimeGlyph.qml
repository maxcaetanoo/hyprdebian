import QtQuick
import Qt5Compat.GraphicalEffects

// Renderizador modular de glifos (Sólido ou macOS Liquid Glass)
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
        renderType: Text.CurveRendering
        color: Qt.rgba(0, 0, 0, root.isGlassMode
            ? (0.14 + 0.16 * root.glassOpacity)
            : (0.28 * root.solidEffAlpha))
    }

    // Texto plano no modo Sólido (ou medidor invisível no modo Vidro)
    Text {
        id: solidLbl
        y: root.glyphY
        text: root.text
        font.family: root.fontFamily
        font.pixelSize: root.fontSize
        font.weight: root.fontWeight
        font.letterSpacing: root.letterSpacing
        renderType: Text.CurveRendering
        opacity: root.isGlassMode ? 0.0 : 1.0
        color: Qt.rgba(
            root.tintColor.r,
            root.tintColor.g,
            root.tintColor.b,
            root.solidEffAlpha
        )
        Behavior on color { ColorAnimation { duration: 160 } }
    }

    // Camadas ópticas macOS Liquid Glass carregadas sob demanda (0 FBOs no modo Sólido)
    Loader {
        id: glassLoader
        anchors.fill: solidLbl
        active: root.isGlassMode && root.width > 4 && root.height > 4

        sourceComponent: Item {
            id: glassHost
            anchors.fill: parent

            readonly property real alphaBase: Math.max(0.05, Math.min(0.90, root.glassOpacity))
            readonly property color specHighlight: Qt.rgba(
                Math.min(1.0, root.tintColor.r * 0.45 + 0.55),
                Math.min(1.0, root.tintColor.g * 0.45 + 0.55),
                Math.min(1.0, root.tintColor.b * 0.45 + 0.55),
                1.0
            )
            readonly property color rimHue: Qt.rgba(
                Math.min(1.0, root.tintColor.r * 0.58 + 0.42),
                Math.min(1.0, root.tintColor.g * 0.58 + 0.42),
                Math.min(1.0, root.tintColor.b * 0.58 + 0.42),
                1.0
            )

            Text {
                id: glyphMask
                anchors.fill: parent
                visible: false
                text: root.text
                font.family: root.fontFamily
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                font.letterSpacing: root.letterSpacing
                renderType: Text.CurveRendering
                color: "#ffffff"
            }

            Rectangle {
                id: glassBodySource
                anchors.fill: parent
                visible: false
                gradient: Gradient {
                    GradientStop {
                        position: 0.00
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b,
                            Math.min(0.92, glassHost.alphaBase * 1.12 + 0.04))
                    }
                    GradientStop {
                        position: 0.28
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b,
                            glassHost.alphaBase * 0.42)
                    }
                    GradientStop {
                        position: 0.65
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b,
                            glassHost.alphaBase * 0.22)
                    }
                    GradientStop {
                        position: 1.00
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b,
                            Math.min(0.90, glassHost.alphaBase * 0.85 + 0.03))
                    }
                }
            }

            OpacityMask {
                anchors.fill: parent
                source: glassBodySource
                maskSource: glyphMask
                smooth: true
            }

            Item {
                id: shiftedDownMask
                anchors.fill: parent
                visible: false

                Text {
                    x: 1.2
                    y: 2.2
                    width: parent.width
                    height: parent.height
                    text: root.text
                    font.family: root.fontFamily
                    font.pixelSize: root.fontSize
                    font.weight: root.fontWeight
                    font.letterSpacing: root.letterSpacing
                    renderType: Text.CurveRendering
                    color: "#ffffff"
                }
            }

            Rectangle {
                id: topSpecularGrad
                anchors.fill: parent
                visible: false
                gradient: Gradient {
                    GradientStop {
                        position: 0.00
                        color: Qt.rgba(glassHost.specHighlight.r, glassHost.specHighlight.g, glassHost.specHighlight.b, 0.90)
                    }
                    GradientStop {
                        position: 0.45
                        color: Qt.rgba(glassHost.specHighlight.r, glassHost.specHighlight.g, glassHost.specHighlight.b, 0.55)
                    }
                    GradientStop {
                        position: 1.00
                        color: Qt.rgba(glassHost.specHighlight.r, glassHost.specHighlight.g, glassHost.specHighlight.b, 0.24)
                    }
                }
            }

            OpacityMask {
                id: topBevelBand
                anchors.fill: parent
                visible: false
                source: topSpecularGrad
                maskSource: shiftedDownMask
                invert: true
                smooth: true
            }

            OpacityMask {
                anchors.fill: parent
                source: topBevelBand
                maskSource: glyphMask
                smooth: true
            }

            Item {
                id: shiftedUpMask
                anchors.fill: parent
                visible: false

                Text {
                    x: -1.0
                    y: -1.6
                    width: parent.width
                    height: parent.height
                    text: root.text
                    font.family: root.fontFamily
                    font.pixelSize: root.fontSize
                    font.weight: root.fontWeight
                    font.letterSpacing: root.letterSpacing
                    renderType: Text.CurveRendering
                    color: "#ffffff"
                }
            }

            Rectangle {
                id: bottomSpecularGrad
                anchors.fill: parent
                visible: false
                gradient: Gradient {
                    GradientStop { position: 0.00; color: Qt.rgba(1.0, 1.0, 1.0, 0.10) }
                    GradientStop { position: 0.60; color: Qt.rgba(1.0, 1.0, 1.0, 0.26) }
                    GradientStop { position: 1.00; color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b, 0.56) }
                }
            }

            OpacityMask {
                id: bottomBevelBand
                anchors.fill: parent
                visible: false
                source: bottomSpecularGrad
                maskSource: shiftedUpMask
                invert: true
                smooth: true
            }

            OpacityMask {
                anchors.fill: parent
                source: bottomBevelBand
                maskSource: glyphMask
                smooth: true
            }

            Text {
                id: rimOutlineMask
                anchors.fill: parent
                visible: false
                text: root.text
                font.family: root.fontFamily
                font.pixelSize: root.fontSize
                font.weight: root.fontWeight
                font.letterSpacing: root.letterSpacing
                renderType: Text.CurveRendering
                color: "#00ffffff"
                style: Text.Outline
                styleColor: "#ffffff"
            }

            Rectangle {
                id: rimLightSource
                anchors.fill: parent
                visible: false
                gradient: Gradient {
                    GradientStop {
                        position: 0.00
                        color: Qt.rgba(glassHost.rimHue.r, glassHost.rimHue.g, glassHost.rimHue.b, 0.80)
                    }
                    GradientStop {
                        position: 0.42
                        color: Qt.rgba(glassHost.rimHue.r, glassHost.rimHue.g, glassHost.rimHue.b, 0.34)
                    }
                    GradientStop {
                        position: 0.80
                        color: Qt.rgba(root.tintColor.r, root.tintColor.g, root.tintColor.b, 0.28)
                    }
                    GradientStop {
                        position: 1.00
                        color: Qt.rgba(glassHost.rimHue.r, glassHost.rimHue.g, glassHost.rimHue.b, 0.54)
                    }
                }
            }

            OpacityMask {
                anchors.fill: parent
                source: rimLightSource
                maskSource: rimOutlineMask
                smooth: true
            }
        }
    }
}
