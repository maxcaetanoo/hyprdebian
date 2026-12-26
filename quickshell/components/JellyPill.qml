import QtQuick
import ".."

Item {
    id: root

    property real targetWidth: 190
    property real targetHeight: 44
    property bool isExpanded: false
    property bool isHovered: false
    property bool isPressed: false
    property bool isTranslucent: false
    property bool showRim: true
    property bool showGradient: false

    readonly property real snappedTargetWidth: Math.ceil(targetWidth / 2.0) * 2.0
    readonly property real snappedTargetHeight: Math.ceil(targetHeight / 2.0) * 2.0
    property real overrideRadius: -1
    property real radius: overrideRadius > 0 ? overrideRadius : (isExpanded ? 20 : (height > 50 ? 22 : height / 2))
    property color color: root.isTranslucent ? (root.showGradient ? "transparent" : Theme.barGlassBg) : Theme.bg

    width: snappedTargetWidth
    height: snappedTargetHeight

    // Sem clip no container externo para jamais truncar a curva arredondada nem a borda de 1px
    clip: false

    Behavior on color { ColorAnimation { duration: 180 } }

    SmoothRect {
        anchors.fill: parent
        color: root.color
        radius: root.radius
        z: -2
    }

    LiquidGlassOverlay {
        active: root.isTranslucent
        radius: root.radius
        showRim: root.showRim
        showGradient: root.showGradient
        z: -1
    }

    readonly property bool isShrinkingHeight: snappedTargetHeight < height
    readonly property bool isShrinkingWidth: snappedTargetWidth < width

    // Animação sincronizada com física Jelly (ágil e responsiva em 60fps: OutBack orgânico para expansão, OutCubic limpo para retração)
    Behavior on width {
        NumberAnimation {
            duration: root.isShrinkingWidth ? 180 : 230
            easing.type: root.isShrinkingWidth ? Easing.OutCubic : Easing.OutBack
            easing.overshoot: root.isHovered ? 1.15 : 1.08
        }
    }

    Behavior on height {
        NumberAnimation {
            duration: root.isShrinkingHeight ? 180 : 230
            easing.type: root.isShrinkingHeight ? Easing.OutCubic : Easing.OutBack
            easing.overshoot: root.isHovered ? 1.12 : 1.06
        }
    }

    Behavior on radius {
        NumberAnimation {
            duration: 180
            easing.type: Easing.OutCubic
        }
    }
}
