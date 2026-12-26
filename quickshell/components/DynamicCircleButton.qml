import QtQuick
import QtQuick.Shapes
import ".."

// Botão circular leve sem bordas com antialiasing analítico (CurveRenderer) e opacidade radial (mais sólido no centro)
Item {
    id: root

    property real circleSize: 44
    property string iconText: ""
    property int iconSize: 17
    property color baseColor: "#141620"
    property color selectionAccentColor: "#89b4fa"
    property color iconColor: "#f3f5fc"
    property real iconOpacity: 1.0
    property bool isPulseActive: false
    property bool isSelected: false
    property bool isHovered: circleMouse.containsMouse
    property bool isPressed: circleMouse.pressed
    property bool dragEnabled: false
    property Item dragSpaceItem: null
    property real hoverScale: 1.06
    property real pressScale: 0.92
    property real centerFillOpacity: 1.0
    property real edgeFillOpacity: 0.48

    default property alias customContent: contentSlot.data

    readonly property alias mouseArea: circleMouse
    readonly property real radius: circleSize / 2
    readonly property color solidBaseColor: Qt.rgba(baseColor.r, baseColor.g, baseColor.b, 1.0)

    signal clicked(var mouse)
    signal wheeled(real angleDeltaY)
    signal dragMoved(real totalDx, real totalDy)
    signal dragStarted()
    signal dragEnded(bool wasDragged)

    implicitWidth: circleSize
    implicitHeight: circleSize
    width: circleSize
    height: circleSize

    property real visualScale: root.isPressed ? root.pressScale : (root.isSelected ? 1.12 : (root.isHovered ? root.hoverScale : 1.0))
    Behavior on visualScale {
        NumberAnimation {
            duration: 160
            easing.type: Easing.OutBack
            easing.overshoot: 1.10
        }
    }

    Item {
        id: bodyShell

        readonly property real radius: width / 2

        anchors.fill: parent
        scale: root.visualScale

        // Fundo circular com gradiente radial: sólido no centro atrás do ícone e suave transparência nas bordas
        Shape {
            id: radialBgShape

            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            antialiasing: true
            enabled: false
            visible: width > 0 && height > 0

            ShapePath {
                strokeColor: "transparent"
                strokeWidth: 0

                fillGradient: RadialGradient {
                    centerX: radialBgShape.width * 0.5
                    centerY: radialBgShape.height * 0.5
                    centerRadius: radialBgShape.width * 0.5
                    focalX: radialBgShape.width * 0.5
                    focalY: radialBgShape.height * 0.5

                    GradientStop {
                        position: 0.00
                        color: Qt.rgba(root.solidBaseColor.r, root.solidBaseColor.g, root.solidBaseColor.b, root.centerFillOpacity)
                    }
                    GradientStop {
                        position: 0.48
                        color: Qt.rgba(root.solidBaseColor.r, root.solidBaseColor.g, root.solidBaseColor.b, root.centerFillOpacity * 0.94)
                    }
                    GradientStop {
                        position: 0.78
                        color: Qt.rgba(root.solidBaseColor.r, root.solidBaseColor.g, root.solidBaseColor.b, (root.centerFillOpacity + root.edgeFillOpacity) * 0.5)
                    }
                    GradientStop {
                        position: 1.00
                        color: Qt.rgba(root.solidBaseColor.r, root.solidBaseColor.g, root.solidBaseColor.b, root.edgeFillOpacity)
                    }
                }

                PathRectangle {
                    width: radialBgShape.width
                    height: radialBgShape.height
                    radius: bodyShell.radius
                }
            }
        }

        // Destaque radial sutil de seleção (sem bordas)
        Shape {
            id: selectionGlowShape

            anchors.fill: parent
            preferredRendererType: Shape.CurveRenderer
            antialiasing: true
            enabled: false
            opacity: root.isSelected ? 1.0 : 0.0
            visible: opacity > 0.01 && width > 0 && height > 0

            Behavior on opacity { NumberAnimation { duration: 140 } }

            ShapePath {
                strokeColor: "transparent"
                strokeWidth: 0

                fillGradient: RadialGradient {
                    centerX: selectionGlowShape.width * 0.5
                    centerY: selectionGlowShape.height * 0.5
                    centerRadius: selectionGlowShape.width * 0.5
                    focalX: selectionGlowShape.width * 0.5
                    focalY: selectionGlowShape.height * 0.5

                    GradientStop {
                        position: 0.00
                        color: Qt.rgba(root.selectionAccentColor.r, root.selectionAccentColor.g, root.selectionAccentColor.b, 0.28)
                    }
                    GradientStop {
                        position: 0.65
                        color: Qt.rgba(root.selectionAccentColor.r, root.selectionAccentColor.g, root.selectionAccentColor.b, 0.16)
                    }
                    GradientStop {
                        position: 1.00
                        color: Qt.rgba(root.selectionAccentColor.r, root.selectionAccentColor.g, root.selectionAccentColor.b, 0.04)
                    }
                }

                PathRectangle {
                    width: selectionGlowShape.width
                    height: selectionGlowShape.height
                    radius: bodyShell.radius
                }
            }
        }

        Item {
            id: contentSlot
            anchors.fill: parent
        }

        Text {
            anchors.centerIn: parent
            visible: root.iconText.length > 0
            text: root.iconText
            font.family: "JetBrainsMono Nerd Font Propo"
            font.pixelSize: root.iconSize
            renderType: Text.CurveRendering
            antialiasing: true
            color: root.iconColor
            opacity: root.isPulseActive ? pulseHelper.pulseOpacity : root.iconOpacity

            Behavior on color { ColorAnimation { duration: 140 } }
            Behavior on opacity { NumberAnimation { duration: 140 } }
        }
    }

    QtObject {
        id: pulseHelper
        property real pulseOpacity: 1.0
    }

    SequentialAnimation {
        running: root.isPulseActive && root.visible
        loops: Animation.Infinite
        onRunningChanged: if (!running) pulseHelper.pulseOpacity = 1.0
        NumberAnimation { target: pulseHelper; property: "pulseOpacity"; from: 1.0; to: 0.30; duration: 500 }
        NumberAnimation { target: pulseHelper; property: "pulseOpacity"; from: 0.30; to: 1.0; duration: 500 }
    }

    MouseArea {
        id: circleMouse

        property real pressStartX: 0
        property real pressStartY: 0
        property bool hasDragged: false

        function mappedPoint(mx, my) {
            let space = root.dragSpaceItem ? root.dragSpaceItem : root.parent;
            return space ? circleMouse.mapToItem(space, mx, my) : Qt.point(mx, my);
        }

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: hasDragged ? Qt.ClosedHandCursor : Qt.PointingHandCursor
        acceptedButtons: root.dragEnabled ? Qt.LeftButton : (Qt.LeftButton | Qt.RightButton)

        onWheel: wheel => {
            root.wheeled(wheel.angleDelta.y);
            wheel.accepted = true;
        }

        onPressed: mouse => {
            if (!root.dragEnabled) return;
            let pt = mappedPoint(mouse.x, mouse.y);
            pressStartX = pt.x;
            pressStartY = pt.y;
            hasDragged = false;
        }

        onPositionChanged: mouse => {
            if (!root.dragEnabled || !(mouse.buttons & Qt.LeftButton)) return;
            let pt = mappedPoint(mouse.x, mouse.y);
            let totalDx = pt.x - pressStartX;
            let totalDy = pt.y - pressStartY;
            if (!hasDragged && (Math.abs(totalDx) >= 6 || Math.abs(totalDy) >= 6)) {
                hasDragged = true;
                root.dragStarted();
            }
            if (hasDragged) {
                root.dragMoved(totalDx, totalDy);
            }
        }

        onReleased: mouse => {
            if (root.dragEnabled) {
                let wasDragged = hasDragged;
                hasDragged = false;
                root.dragEnded(wasDragged);
                if (!wasDragged && circleMouse.containsMouse) {
                    root.clicked(mouse);
                }
                return;
            }
            hasDragged = false;
        }

        onCanceled: {
            if (hasDragged) {
                hasDragged = false;
                root.dragEnded(true);
            }
        }

        onClicked: mouse => {
            if (!root.dragEnabled) {
                root.clicked(mouse);
            }
        }
    }
}
