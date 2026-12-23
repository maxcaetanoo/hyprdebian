import QtQuick
import QtQuick.Shapes
import ".."

// Camadas ópticas Liquid Glass 1:1 com a hyprbars com curvas analíticas (CurveRenderer — 0 serrilhado e 0 banding)
// Carregamento sob demanda via Loader (0 nós/RAM quando desativado - Regras 1 e 3)
Item {
    id: root

    property bool active: Theme.isBarTranslucent
    property real radius: 18
    property bool showRim: true

    anchors.fill: parent
    enabled: false
    visible: root.active

    Loader {
        anchors.fill: parent
        active: root.active && root.visible && root.width > 4 && root.height > 4
        enabled: false

        sourceComponent: Item {
            id: glassHost

            anchors.fill: parent
            enabled: false

            readonly property real safeRadius: Math.max(0, Math.min(root.radius, width * 0.5, height * 0.5))
            readonly property real rimHalf: Theme.barGlassRimWidth * 0.5
            readonly property real insetW: Math.max(0, width - Theme.barGlassRimWidth)
            readonly property real insetH: Math.max(0, height - Theme.barGlassRimWidth)
            readonly property real rimRadius: Math.max(0, Math.min(root.radius - rimHalf, insetW * 0.5, insetH * 0.5))
            readonly property real arcRadius: Math.max(1, Math.min(root.radius - rimHalf, insetW * 0.495, insetH * 0.495))

            // 1. Véu fosco uniforme (0 linhas/banding e iguala a luminância especular da hyprbar)
            Shape {
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                antialiasing: true
                enabled: false

                ShapePath {
                    strokeColor: "transparent"
                    strokeWidth: 0
                    fillColor: Theme.barGlassFrost

                    PathRectangle {
                        width: glassHost.width
                        height: glassHost.height
                        radius: glassHost.safeRadius
                    }
                }
            }

            // 2. Borda fina de 1px + realces curvos superior e inferior sem scissor retangular
            Shape {
                x: glassHost.rimHalf
                y: glassHost.rimHalf
                width: glassHost.insetW
                height: glassHost.insetH
                preferredRendererType: Shape.CurveRenderer
                antialiasing: true
                enabled: false
                visible: root.showRim && glassHost.insetW > 2 && glassHost.insetH > 2
                z: 1

                // Contorno completo Liquid Glass de 1px
                ShapePath {
                    strokeColor: root.showRim ? Theme.barGlassRim : "transparent"
                    strokeWidth: Theme.barGlassRimWidth
                    fillColor: "transparent"

                    PathRectangle {
                        width: glassHost.insetW
                        height: glassHost.insetH
                        radius: glassHost.rimRadius
                    }
                }

                // Realce especular curvo superior acompanhando exatamente os arcos do topo
                ShapePath {
                    strokeColor: Theme.barGlassSheenLine
                    strokeWidth: Theme.barGlassRimWidth
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"

                    startX: 0
                    startY: glassHost.arcRadius

                    PathArc {
                        x: glassHost.arcRadius
                        y: 0
                        radiusX: glassHost.arcRadius
                        radiusY: glassHost.arcRadius
                        direction: PathArc.Clockwise
                    }

                    PathLine {
                        x: Math.max(glassHost.arcRadius, glassHost.insetW - glassHost.arcRadius)
                        y: 0
                    }

                    PathArc {
                        x: glassHost.insetW
                        y: glassHost.arcRadius
                        radiusX: glassHost.arcRadius
                        radiusY: glassHost.arcRadius
                        direction: PathArc.Clockwise
                    }
                }

                // Realce especular sutil inferior (alinhado ao bar_glass_specular_bottom da hyprbar)
                ShapePath {
                    strokeColor: Theme.barGlassSpecularBottom
                    strokeWidth: Theme.barGlassRimWidth
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"

                    startX: 0
                    startY: glassHost.insetH - glassHost.arcRadius

                    PathArc {
                        x: glassHost.arcRadius
                        y: glassHost.insetH
                        radiusX: glassHost.arcRadius
                        radiusY: glassHost.arcRadius
                        direction: PathArc.Counterclockwise
                    }

                    PathLine {
                        x: Math.max(glassHost.arcRadius, glassHost.insetW - glassHost.arcRadius)
                        y: glassHost.insetH
                    }

                    PathArc {
                        x: glassHost.insetW
                        y: glassHost.insetH - glassHost.arcRadius
                        radiusX: glassHost.arcRadius
                        radiusY: glassHost.arcRadius
                        direction: PathArc.Counterclockwise
                    }
                }
            }
        }
    }
}
