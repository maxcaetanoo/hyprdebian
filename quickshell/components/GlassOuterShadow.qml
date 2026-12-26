import QtQuick
import ".."

// Sombra externa gaussiana contínua de luz topo-frontal (1:1 exato, 0 clip: true, 0% CPU em repouso, 60 FPS em animações)
// - Em repouso: 1 único Canvas 1:1 cacheado em GPU (zero degraus horizontais, zero anéis visíveis, alinhamento exato)
// - Durante animações rápidas de tamanho: ZERO repaints de Canvas na thread principal (repinta 1x ao assentar em 70ms)
// - Interior recortado via destination-out (alpha = 0.0 atrás do vidro translúcido; alfa externo < 0.30 para ignore_alpha = 0.40)
Item {
    id: root

    property bool active: true
    property real radius: 18
    property real intensity: 1.0

    readonly property bool isTranslucent: Theme.isBarTranslucent
    readonly property bool isDark: Theme.isDark
    readonly property real padX: 26
    readonly property real padTop: 6
    readonly property real padBot: 30

    readonly property int snappedW: Math.max(0, Math.round(root.width))
    readonly property int snappedH: Math.max(0, Math.round(root.height))
    readonly property int snappedR: Math.max(0, Math.round(root.radius))

    enabled: false
    visible: root.active

    Loader {
        x: -root.padX
        y: -root.padTop
        width: root.snappedW + (root.padX * 2)
        height: root.snappedH + root.padTop + root.padBot
        active: root.active && root.visible && root.opacity > 0.05 && root.snappedW > 4 && root.snappedH > 4
        enabled: false

        sourceComponent: Item {
            id: shadowHost

            anchors.fill: parent
            enabled: false

            property bool hasPaintedOnce: false
            property bool isMorphing: false

            readonly property int cW: root.snappedW
            readonly property int cH: root.snappedH
            readonly property int cR: root.snappedR
            readonly property bool cTrans: root.isTranslucent
            readonly property bool cDark: root.isDark
            readonly property real cInt: root.intensity

            function scheduleMorphRepaint() {
                if (!hasPaintedOnce) {
                    settleTimer.stop();
                    shadowCanvas.requestPaint();
                    return;
                }
                isMorphing = true;
                settleTimer.restart();
            }

            onCWChanged: scheduleMorphRepaint()
            onCHChanged: scheduleMorphRepaint()
            onCRChanged: scheduleMorphRepaint()
            onCTransChanged: if (hasPaintedOnce) shadowCanvas.requestPaint()
            onCDarkChanged: if (hasPaintedOnce) shadowCanvas.requestPaint()
            onCIntChanged: if (hasPaintedOnce) shadowCanvas.requestPaint()

            // Aguarda 70ms após o término da animação de tamanho para pintar o Canvas 1 única vez (0 repaints durante 60fps!)
            Timer {
                id: settleTimer
                interval: 70
                repeat: false
                onTriggered: {
                    shadowHost.isMorphing = false;
                    shadowCanvas.requestPaint();
                }
            }

            // Fallback leve apenas no modo Sólido durante animação (no modo Translucent evita qualquer sombra atrás do vidro)
            Rectangle {
                readonly property real startY: root.padTop + Math.round(shadowHost.cH * 0.35)
                x: root.padX - 5
                y: startY
                width: shadowHost.cW + 10
                height: Math.max(0, (root.padTop + shadowHost.cH + 10) - startY)
                radius: shadowHost.cR + 5
                color: Qt.rgba(0, 0, 0, (shadowHost.cDark ? 0.24 : 0.18) * shadowHost.cInt)
                opacity: (!shadowHost.cTrans && shadowHost.isMorphing) ? 1.0 : 0.0
                visible: opacity > 0.01
                enabled: false

                Behavior on opacity { NumberAnimation { duration: 80; easing.type: Easing.OutCubic } }
            }

            // Canvas em escala 1:1 exata com o componente pai (alinhamento perfeito em DynamicBar, Notificações, OSD e Widgets)
            Canvas {
                id: shadowCanvas

                anchors.fill: parent
                renderTarget: Canvas.Image
                antialiasing: true
                enabled: false
                opacity: shadowHost.isMorphing ? 0.0 : 1.0

                Behavior on opacity { NumberAnimation { duration: 90; easing.type: Easing.OutCubic } }

                Component.onCompleted: requestPaint()

                function drawRoundedRect(ctx, rx, ry, rw, rh, rr) {
                    let rad = Math.max(0, Math.min(rr, rw * 0.5, rh * 0.5));
                    ctx.beginPath();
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
                    let w = shadowHost.cW;
                    let h = shadowHost.cH;
                    let r = shadowHost.cR;
                    if (cw <= 0 || ch <= 0 || w <= 4 || h <= 4) return;

                    ctx.clearRect(0, 0, cw, ch);

                    let peak = (shadowHost.cTrans
                        ? (shadowHost.cDark ? 0.055 : 0.045)
                        : (shadowHost.cDark ? 0.52 : 0.42)) * shadowHost.cInt;
                    if (peak <= 0.005) {
                        shadowHost.hasPaintedOnce = true;
                        return;
                    }

                    // 1. Sombra gaussiana contínua em 14 micro-camadas deslocadas para baixo (luz topo-frontal, 0 degraus)
                    ctx.globalCompositeOperation = "source-over";
                    let steps = 14;
                    let totalWeight = 0;
                    let weights = [];
                    for (let i = 0; i < steps; i++) {
                        let t = i / (steps - 1);
                        let wgt = Math.pow(1.0 - t, 1.75);
                        weights.push(wgt);
                        totalWeight += wgt;
                    }

                    for (let i = steps - 1; i >= 0; i--) {
                        let t = i / (steps - 1);
                        let exp = 1.0 + t * 23.0;
                        let dropY = 1.0 + t * 8.5;
                        let layerAlpha = Math.min(0.18, (peak * 1.15) * (weights[i] / totalWeight));
                        if (layerAlpha <= 0.001) continue;

                        ctx.fillStyle = "rgba(0, 0, 0, " + layerAlpha.toFixed(4) + ")";
                        drawRoundedRect(
                            ctx,
                            root.padX - exp,
                            root.padTop - exp * 0.45 + dropY,
                            w + exp * 2.0,
                            h + exp * 1.45,
                            r + exp
                        );
                        ctx.fill();
                    }

                    // 2. Máscara vertical contínua topo-frontal (0% no topo -> afunilamento triangular -> 100% na base)
                    ctx.globalCompositeOperation = "destination-in";
                    let grad = ctx.createLinearGradient(0, root.padTop, 0, root.padTop + h + 10);
                    grad.addColorStop(0.00, "rgba(0, 0, 0, 0.00)");
                    grad.addColorStop(0.16, "rgba(0, 0, 0, 0.10)");
                    grad.addColorStop(0.45, "rgba(0, 0, 0, 0.42)");
                    grad.addColorStop(0.76, "rgba(0, 0, 0, 0.84)");
                    grad.addColorStop(1.00, "rgba(0, 0, 0, 1.00)");
                    ctx.fillStyle = grad;
                    ctx.fillRect(0, 0, cw, ch);

                    // 3. Recorte exato do interior (alpha = 0.0 atrás do vidro translúcido)
                    ctx.globalCompositeOperation = "destination-out";
                    ctx.fillStyle = "#000000";
                    drawRoundedRect(ctx, root.padX, root.padTop, w, h, r);
                    ctx.fill();

                    ctx.globalCompositeOperation = "source-over";
                    shadowHost.hasPaintedOnce = true;
                }
            }
        }
    }
}
