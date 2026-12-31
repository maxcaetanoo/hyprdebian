import QtQuick
import QtQuick.Shapes

// Retângulo arredondado com antialiasing analítico por fragmento via CurveRenderer (zero serrilhado nos cantos)
Item {
    id: root

    property color color: "transparent"
    property color borderColor: "transparent"
    property real borderWidth: 0
    property real radius: 0

    readonly property real safeFillRadius: Math.max(0, Math.min(root.radius, root.width * 0.5, root.height * 0.5))
    readonly property bool hasExplicitBorder: root.borderWidth > 0 && root.borderColor.a > 0.001
    readonly property real effBorderWidth: root.hasExplicitBorder
        ? root.borderWidth
        : ((root.color.a > 0.01 && root.radius > 2) ? 1.25 : 0)
    readonly property color effBorderColor: root.hasExplicitBorder
        ? root.borderColor
        : Qt.rgba(root.color.r, root.color.g, root.color.b, Math.min(0.055, root.color.a * 0.22))
    readonly property real borderInset: (root.effBorderWidth > 0 && root.effBorderColor.a > 0.001) ? (root.effBorderWidth * 0.5) : 0
    readonly property real strokeBoxWidth: Math.max(0, root.width - root.borderInset * 2)
    readonly property real strokeBoxHeight: Math.max(0, root.height - root.borderInset * 2)
    readonly property real safeStrokeRadius: Math.max(0, Math.min(root.radius - root.borderInset, root.strokeBoxWidth * 0.5, root.strokeBoxHeight * 0.5))

    enabled: false

    Shape {
        id: fillShape

        anchors.fill: parent
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true
        enabled: false
        visible: root.color.a > 0.001 && root.width > 0 && root.height > 0

        ShapePath {
            strokeColor: "transparent"
            strokeWidth: 0
            fillColor: root.color

            PathRectangle {
                width: fillShape.width
                height: fillShape.height
                radius: root.safeFillRadius
            }
        }
    }

    Shape {
        id: strokeShape

        x: root.borderInset
        y: root.borderInset
        width: root.strokeBoxWidth
        height: root.strokeBoxHeight
        preferredRendererType: Shape.CurveRenderer
        antialiasing: true
        enabled: false
        visible: root.effBorderWidth > 0 && root.effBorderColor.a > 0.001 && strokeShape.width > 1 && strokeShape.height > 1

        ShapePath {
            strokeColor: root.effBorderColor
            strokeWidth: root.effBorderWidth
            fillColor: "transparent"

            PathRectangle {
                width: strokeShape.width
                height: strokeShape.height
                radius: root.safeStrokeRadius
            }
        }
    }
}
