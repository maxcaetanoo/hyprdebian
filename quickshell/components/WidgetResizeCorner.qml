import QtQuick
import ".."

// Alça de redimensionamento contínuo nos 4 cantos do widget, ancorada no canto oposto
Item {
    id: cornerRoot

    required property string corner // "topLeft" | "topRight" | "bottomLeft" | "bottomRight"
    required property var dragStage
    required property var targetCard

    property bool isShownActive: false
    property bool isPointerOverCard: false
    property color strokeColor: Theme.accent

    signal activityDetected()
    signal resizeStarted()
    signal resizeDelta(string corner, real anchorX, real anchorY, real startW, real startH, real dx, real dy)
    signal resizeEnded()

    width: 16
    height: 16
    z: 30

    readonly property var diagCursor: (corner === "topLeft" || corner === "bottomRight")
        ? Qt.SizeFDiagCursor
        : Qt.SizeBDiagCursor

    opacity: (cornerHover.hovered || cornerMouse.containsMouse || cornerRoot.isShownActive)
        ? 1.0
        : (cornerRoot.isPointerOverCard ? 0.35 : 0.0)

    Behavior on opacity { NumberAnimation { duration: 150 } }

    onStrokeColorChanged: cornerCanvas.requestPaint()

    HoverHandler {
        id: cornerHover
    }

    Canvas {
        id: cornerCanvas
        anchors.fill: parent
        renderTarget: Canvas.Image
        antialiasing: true

        onPaint: {
            let ctx = getContext("2d");
            ctx.clearRect(0, 0, width, height);
            let col = cornerRoot.strokeColor;
            ctx.strokeStyle = (cornerMouse.containsMouse || cornerHover.hovered)
                ? col
                : Qt.rgba(col.r, col.g, col.b, 0.70);
            ctx.lineWidth = 2.4;
            ctx.lineCap = "round";
            ctx.lineJoin = "round";
            ctx.beginPath();

            if (cornerRoot.corner === "topRight") {
                ctx.moveTo(width - 13, 2.5);
                ctx.arcTo(width - 2.5, 2.5, width - 2.5, 13, 8);
                ctx.lineTo(width - 2.5, 13);
            } else if (cornerRoot.corner === "topLeft") {
                ctx.moveTo(13, 2.5);
                ctx.arcTo(2.5, 2.5, 2.5, 13, 8);
                ctx.lineTo(2.5, 13);
            } else if (cornerRoot.corner === "bottomRight") {
                ctx.moveTo(width - 13, height - 2.5);
                ctx.arcTo(width - 2.5, height - 2.5, width - 2.5, height - 13, 8);
                ctx.lineTo(width - 2.5, height - 13);
            } else if (cornerRoot.corner === "bottomLeft") {
                ctx.moveTo(13, height - 2.5);
                ctx.arcTo(2.5, height - 2.5, 2.5, height - 13, 8);
                ctx.lineTo(2.5, height - 13);
            }
            ctx.stroke();
        }
    }

    MouseArea {
        id: cornerMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: cornerRoot.diagCursor

        property real pressMouseX: 0
        property real pressMouseY: 0
        property real anchorX: 0
        property real anchorY: 0
        property real startW: 0
        property real startH: 0

        onPressed: mouse => {
            cornerRoot.activityDetected();
            if (!cornerRoot.dragStage || !cornerRoot.targetCard) return;

            let pt = mapToItem(cornerRoot.dragStage, mouse.x, mouse.y);
            pressMouseX = pt.x;
            pressMouseY = pt.y;
            startW = cornerRoot.targetCard.width;
            startH = cornerRoot.targetCard.height;

            let cx = cornerRoot.targetCard.x;
            let cy = cornerRoot.targetCard.y;
            let expandRight = (cornerRoot.corner === "bottomRight" || cornerRoot.corner === "topRight");
            let expandDown = (cornerRoot.corner === "bottomRight" || cornerRoot.corner === "bottomLeft");
            anchorX = expandRight ? cx : (cx + startW);
            anchorY = expandDown ? cy : (cy + startH);

            cornerRoot.resizeStarted();
        }

        onPositionChanged: mouse => {
            cornerRoot.activityDetected();
            if (!pressed || !cornerRoot.dragStage) return;

            let pt = mapToItem(cornerRoot.dragStage, mouse.x, mouse.y);
            let dx = pt.x - pressMouseX;
            let dy = pt.y - pressMouseY;
            cornerRoot.resizeDelta(cornerRoot.corner, anchorX, anchorY, startW, startH, dx, dy);
        }

        onReleased: {
            cornerRoot.activityDetected();
            cornerRoot.resizeEnded();
        }

        onCanceled: {
            cornerRoot.activityDetected();
            cornerRoot.resizeEnded();
        }
    }
}
