import QtQuick

// Imagem com cantos verdadeiramente arredondados 100% compatível com QT_QUICK_BACKEND=software e OpenGL (zero shaders GPU)
// Usa hiddenImg (com sourceSize + cache: true do Qt) + loadImage/onImageLoaded do Canvas para garantir pintura imediata
Item {
    id: root

    property url source: ""
    property real radius: 12
    property int fillMode: Image.PreserveAspectCrop
    property int verticalAlignment: Image.AlignVCenter
    property size sourceSize: Qt.size(0, 0)
    property bool asynchronous: true
    property bool cache: true

    readonly property int status: hiddenImg.status
    readonly property bool isReady: hiddenImg.status === Image.Ready
    readonly property int pixelScale: 2

    Image {
        id: hiddenImg

        visible: false
        source: root.source
        asynchronous: root.asynchronous
        cache: root.cache
        smooth: true
        mipmap: true
        sourceSize.width: root.sourceSize.width > 0 ? root.sourceSize.width : Math.max(1, Math.round(root.width * 2))
        sourceSize.height: root.sourceSize.height > 0 ? root.sourceSize.height : Math.max(1, Math.round(root.height * 2))

        onStatusChanged: {
            if (status === Image.Ready) {
                roundedCanvas.ensureAndPaint();
            } else if (status === Image.Null || status === Image.Error) {
                roundedCanvas.requestPaint();
            }
        }
    }

    Canvas {
        id: roundedCanvas

        x: 0
        y: 0
        width: Math.max(0, Math.round(root.width)) * root.pixelScale
        height: Math.max(0, Math.round(root.height)) * root.pixelScale
        scale: 1.0 / root.pixelScale
        transformOrigin: Item.TopLeft
        renderTarget: Canvas.Image
        antialiasing: true
        smooth: true
        visible: root.isReady && width > 0 && height > 0

        function ensureAndPaint() {
            if (!available) return;
            let u = root.source ? root.source.toString() : "";
            if (u.length === 0) {
                requestPaint();
                return;
            }
            if (!isImageLoaded(u) && !isImageLoading(u)) {
                loadImage(u);
            }
            requestPaint();
        }

        onImageLoaded: requestPaint()
        onWidthChanged: if (available && root.isReady) ensureAndPaint()
        onHeightChanged: if (available && root.isReady) ensureAndPaint()
        onVisibleChanged: if (visible && available && root.isReady) ensureAndPaint()
        onAvailableChanged: if (available && root.isReady) ensureAndPaint()
        Component.onCompleted: if (available && root.isReady) ensureAndPaint()

        Connections {
            target: root
            function onSourceChanged() { roundedCanvas.ensureAndPaint(); }
            function onRadiusChanged() { if (roundedCanvas.available && root.isReady) roundedCanvas.requestPaint(); }
            function onFillModeChanged() { if (roundedCanvas.available && root.isReady) roundedCanvas.requestPaint(); }
            function onVerticalAlignmentChanged() { if (roundedCanvas.available && root.isReady) roundedCanvas.requestPaint(); }
        }

        function traceRoundedRect(ctx, rx, ry, rw, rh, rr) {
            let maxRad = Math.min(rw * 0.5, rh * 0.5);
            let rad = Math.max(0, Math.min(rr, maxRad));
            ctx.beginPath();
            if (Math.abs(rw - rh) < 0.5 && rad >= maxRad - 0.01) {
                ctx.arc(rx + rw * 0.5, ry + rh * 0.5, rad, 0, Math.PI * 2);
                ctx.closePath();
                return;
            }
            ctx.moveTo(rx + rad, ry);
            ctx.lineTo(rx + rw - rad, ry);
            ctx.arcTo(rx + rw, ry, rx + rw, ry + rad, rad);
            ctx.lineTo(rx + rw, ry + rh - rad);
            ctx.arcTo(rx + rw, ry + rh, rx + rw - rad, ry + rh, rad);
            ctx.lineTo(rx + rad, ry + rh);
            ctx.arcTo(rx, ry + rh, rx, ry + rh - rad, rad);
            ctx.lineTo(rx, ry + rad);
            ctx.arcTo(rx, ry, rx + rad, ry, rad);
            ctx.closePath();
        }

        onPaint: {
            let ctx = getContext("2d");
            if (!ctx) return;

            let cw = width;
            let ch = height;
            if (cw <= 0 || ch <= 0) return;

            ctx.clearRect(0, 0, cw, ch);
            if (!root.isReady) return;

            let iw = hiddenImg.implicitWidth;
            let ih = hiddenImg.implicitHeight;
            if (iw <= 0 || ih <= 0) return;

            let dx = 0;
            let dy = 0;
            let dw = cw;
            let dh = ch;

            if (root.fillMode === Image.PreserveAspectCrop) {
                let scale = Math.max(cw / iw, ch / ih);
                dw = iw * scale;
                dh = ih * scale;
                dx = (cw - dw) * 0.5;
                if (root.verticalAlignment === Image.AlignTop) {
                    dy = 0;
                } else if (root.verticalAlignment === Image.AlignBottom) {
                    dy = ch - dh;
                } else {
                    dy = (ch - dh) * 0.5;
                }
            } else if (root.fillMode === Image.PreserveAspectFit) {
                let scale = Math.min(cw / iw, ch / ih);
                dw = iw * scale;
                dh = ih * scale;
                dx = (cw - dw) * 0.5;
                dy = (ch - dh) * 0.5;
            }

            let u = root.source ? root.source.toString() : "";
            if (u.length === 0) return;
            if (!isImageLoaded(u)) {
                if (!isImageLoading(u)) {
                    loadImage(u);
                }
                return;
            }
            ctx.save();
            ctx.imageSmoothingEnabled = true;
            traceRoundedRect(ctx, 0, 0, cw, ch, root.radius * root.pixelScale);
            ctx.clip();
            ctx.drawImage(u, dx, dy, dw, dh);
            ctx.restore();
        }
    }
}
