import QtQuick
import ".."

// Botão circular leve sem bordas/shaders usando o mesmo background da DynamicBar
Item {
    id: root

    property real circleSize: 44
    property string iconText: ""
    property int iconSize: 17
    property color iconColor: Theme.fg
    property real iconOpacity: 1.0
    property bool isPulseActive: false
    property bool isSelected: false
    property bool isHovered: circleMouse.containsMouse
    property bool isPressed: circleMouse.pressed
    property bool dragEnabled: false
    property Item dragSpaceItem: null
    property real hoverScale: 1.06
    property real pressScale: 0.92

    default property alias customContent: contentSlot.data

    readonly property alias mouseArea: circleMouse
    readonly property real radius: circleSize / 2

    signal clicked(var mouse)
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

        SmoothRect {
            anchors.fill: parent
            radius: bodyShell.radius
            color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.bg

            Behavior on color { ColorAnimation { duration: 180 } }
        }

        SmoothRect {
            anchors.fill: parent
            radius: bodyShell.radius
            color: Theme.accent
            opacity: root.isSelected ? 0.18 : 0.0

            Behavior on opacity { NumberAnimation { duration: 140 } }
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
        acceptedButtons: Qt.LeftButton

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
