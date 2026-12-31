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
    property bool showGradient: false

    anchors.fill: parent
    enabled: false
    visible: root.active

    Loader {
        anchors.fill: parent
        active: root.active && root.visible && root.width > 4 && root.height > 4
        enabled: false

        sourceComponent: Item {
            id: glassHost

            readonly property int msaaPad: 2
            x: -msaaPad
            y: -msaaPad
            width: root.width + msaaPad * 2
            height: root.height + msaaPad * 2
            enabled: false
            layer.enabled: true
            layer.samples: 4
            layer.smooth: true

            readonly property real safeRadius: Math.max(0, Math.min(root.radius, root.width * 0.5, root.height * 0.5))
            readonly property real rimHalf: Theme.barGlassRimWidth * 0.5
            readonly property real insetW: Math.max(0, root.width - Theme.barGlassRimWidth)
            readonly property real insetH: Math.max(0, root.height - Theme.barGlassRimWidth)
            readonly property real rimRadius: Math.max(0, Math.min(root.radius - rimHalf, insetW * 0.5, insetH * 0.5))
            readonly property real arcRadius: Math.max(1, Math.min(root.radius - rimHalf, insetW * 0.495, insetH * 0.495))
            readonly property real safeH: Math.max(1.0, root.height)
            readonly property real stopTopSheen: Math.min(0.11, 3.0 / safeH)
            readonly property real stopUpper: Math.min(0.28, Math.max(stopTopSheen + 0.04, 12.0 / safeH))
            readonly property real topEdgeAlpha: Theme.isDark ? 0.28 : 0.40
            readonly property real sheenFadeAlpha: Theme.isDark ? 0.22 : 0.28
            readonly property real upperBodyAlpha: Theme.isDark ? 0.18 : 0.18
            readonly property real midBodyAlpha: Theme.isDark ? 0.16 : 0.14
            readonly property real bottomEdgeAlpha: Theme.isDark ? 0.14 : 0.12
            readonly property color pureWhite: Qt.rgba(1.0, 1.0, 1.0, 1.0)

            function mixWithAlpha(baseCol, tintCol, weight, alphaVal) {
                let w = Math.max(0.0, Math.min(1.0, weight));
                return Qt.rgba(
                    baseCol.r + (tintCol.r - baseCol.r) * w,
                    baseCol.g + (tintCol.g - baseCol.g) * w,
                    baseCol.b + (tintCol.b - baseCol.b) * w,
                    alphaVal
                );
            }

            // 1. Véu fosco uniforme (somente quando o degradê não está ativo, evitando somar opacidade extra)
            Shape {
                x: glassHost.msaaPad
                y: glassHost.msaaPad
                width: root.width
                height: root.height
                preferredRendererType: Shape.CurveRenderer
                antialiasing: true
                enabled: false
                visible: !root.showGradient

                ShapePath {
                    strokeColor: "transparent"
                    strokeWidth: 0
                    fillColor: Theme.barGlassFrost

                    PathRectangle {
                        width: root.width
                        height: root.height
                        radius: glassHost.safeRadius
                    }
                }
            }

            // 1b. Degradê vertical translúcido estilo hyprbar: faixa esbranquiçada especular no topo suavizando para maior transparência na base
            Shape {
                x: glassHost.msaaPad
                y: glassHost.msaaPad
                width: root.width
                height: root.height
                preferredRendererType: Shape.CurveRenderer
                antialiasing: true
                enabled: false
                visible: root.showGradient && root.width > 4 && root.height > 4

                ShapePath {
                    strokeColor: "transparent"
                    strokeWidth: 0

                    fillGradient: LinearGradient {
                        x1: 0
                        y1: 0
                        x2: 0
                        y2: root.height

                        GradientStop {
                            position: 0.00
                            color: glassHost.mixWithAlpha(
                                Theme.bg,
                                glassHost.pureWhite,
                                Theme.isDark ? 0.55 : 1.0,
                                glassHost.topEdgeAlpha
                            )
                        }
                        GradientStop {
                            position: glassHost.stopTopSheen
                            color: glassHost.mixWithAlpha(
                                Theme.bg,
                                glassHost.pureWhite,
                                Theme.isDark ? 0.28 : 0.65,
                                glassHost.sheenFadeAlpha
                            )
                        }
                        GradientStop {
                            position: glassHost.stopUpper
                            color: glassHost.mixWithAlpha(
                                Theme.bg,
                                glassHost.pureWhite,
                                Theme.isDark ? 0.06 : 0.20,
                                glassHost.upperBodyAlpha
                            )
                        }
                        GradientStop {
                            position: 0.60
                            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, glassHost.midBodyAlpha)
                        }
                        GradientStop {
                            position: 1.00
                            color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, glassHost.bottomEdgeAlpha)
                        }
                    }

                    PathRectangle {
                        width: root.width
                        height: root.height
                        radius: glassHost.safeRadius
                    }
                }
            }

            // 2. Borda fina de recorte suavizado quase invisível em volta de todo objeto + realces curvos opcionais
            Shape {
                x: glassHost.msaaPad + glassHost.rimHalf
                y: glassHost.msaaPad + glassHost.rimHalf
                width: glassHost.insetW
                height: glassHost.insetH
                preferredRendererType: Shape.CurveRenderer
                antialiasing: true
                enabled: false
                visible: glassHost.insetW > 2 && glassHost.insetH > 2
                z: 1

                // Borda translúcida quase invisível que suaviza e recorta o serrilhado nas curvas arredondadas
                ShapePath {
                    strokeColor: root.showRim
                        ? Theme.barGlassRim
                        : (Theme.isDark
                            ? Qt.rgba(Theme.bg.r * 0.5, Theme.bg.g * 0.5, Theme.bg.b * 0.5, 0.10)
                            : Qt.rgba(0.0, 0.0, 0.0, 0.07))
                    strokeWidth: root.showRim ? Theme.barGlassRimWidth : 1.5
                    fillColor: "transparent"

                    PathRectangle {
                        width: glassHost.insetW
                        height: glassHost.insetH
                        radius: glassHost.rimRadius
                    }
                }

                // Realce especular curvo superior acompanhando exatamente os arcos do topo
                ShapePath {
                    strokeColor: root.showRim ? Theme.barGlassSheenLine : "transparent"
                    strokeWidth: root.showRim ? Theme.barGlassRimWidth : 0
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
                    strokeColor: root.showRim ? Theme.barGlassSpecularBottom : "transparent"
                    strokeWidth: root.showRim ? Theme.barGlassRimWidth : 0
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
