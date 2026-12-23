import QtQuick
import Quickshell
import ".."

Item {
    id: root

    anchors.fill: parent
    enabled: false

    readonly property bool hasGuides: Boolean(
        WidgetManager.isDragging
        || WidgetManager.isResizing
        || (WidgetManager.activeGuideLines && WidgetManager.activeGuideLines.length > 0)
    )

    opacity: hasGuides ? 1.0 : 0.0
    visible: opacity > 0.01

    Behavior on opacity {
        NumberAnimation {
            duration: 120
            easing.type: Easing.OutQuad
        }
    }

    onHasGuidesChanged: if (hasGuides) canvas.requestPaint()
    onWidthChanged: if (hasGuides) canvas.requestPaint()
    onHeightChanged: if (hasGuides) canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.fill: parent
        renderTarget: Canvas.FramebufferObject
        renderStrategy: Canvas.Immediate

        Connections {
            target: WidgetManager
            function onActiveGuideLinesChanged() {
                canvas.requestPaint();
            }
            function onIsDraggingChanged() {
                canvas.requestPaint();
            }
            function onIsResizingChanged() {
                canvas.requestPaint();
            }
        }

        Connections {
            target: Theme
            function onAccentChanged() {
                canvas.requestPaint();
            }
        }

        onPaint: {
            if (width <= 0 || height <= 0) return;
            let ctx = getContext("2d");
            if (!ctx) return;
            ctx.clearRect(0, 0, width, height);

            try {
                let isInteracting = Boolean(WidgetManager.isDragging || WidgetManager.isResizing);
                let lines = WidgetManager.activeGuideLines || [];
                if (!isInteracting && lines.length === 0) return;

                let baseColor = Theme.accent;
                let bounds = WidgetManager.movementBounds;
                let minX = (bounds && bounds.minX !== undefined) ? bounds.minX : 20;
                let minY = (bounds && bounds.minY !== undefined) ? bounds.minY : 69;
                let maxX = (bounds && bounds.maxX !== undefined) ? bounds.maxX : (width - 20);
                let maxY = (bounds && bounds.maxY !== undefined) ? bounds.maxY : (height - 20);

                ctx.save();

                // 1. Linhas da delimitação de movimento (perímetro útil seguro do workspace)
                let isTopSnapped = false;
                let isBottomSnapped = false;
                let isLeftSnapped = false;
                let isRightSnapped = false;

                for (let i = 0; i < lines.length; i++) {
                    let g = lines[i];
                    if (g.orientation === "horizontal" && g.type !== "span") {
                        if (Math.abs(g.pos - minY) < 2) isTopSnapped = true;
                        if (Math.abs(g.pos - maxY) < 2) isBottomSnapped = true;
                    } else if (g.orientation === "vertical" && g.type !== "span") {
                        if (Math.abs(g.pos - minX) < 2) isLeftSnapped = true;
                        if (Math.abs(g.pos - maxX) < 2) isRightSnapped = true;
                    }
                }

                // Topo útil da delimitação
                ctx.fillStyle = Qt.rgba(baseColor.r, baseColor.g, baseColor.b, isTopSnapped ? 0.75 : 0.35);
                let swTop = isTopSnapped ? 1.5 : 1.0;
                for (let x = minX; x <= maxX; x += 8) {
                    ctx.fillRect(x, minY - swTop / 2, 4, swTop);
                }

                // Base útil da delimitação
                ctx.fillStyle = Qt.rgba(baseColor.r, baseColor.g, baseColor.b, isBottomSnapped ? 0.75 : 0.35);
                let swBottom = isBottomSnapped ? 1.5 : 1.0;
                for (let x = minX; x <= maxX; x += 8) {
                    ctx.fillRect(x, maxY - swBottom / 2, 4, swBottom);
                }

                // Borda esquerda da delimitação
                ctx.fillStyle = Qt.rgba(baseColor.r, baseColor.g, baseColor.b, isLeftSnapped ? 0.75 : 0.35);
                let swLeft = isLeftSnapped ? 1.5 : 1.0;
                for (let y = minY; y <= maxY; y += 8) {
                    ctx.fillRect(minX - swLeft / 2, y, swLeft, 4);
                }

                // Borda direita da delimitação
                ctx.fillStyle = Qt.rgba(baseColor.r, baseColor.g, baseColor.b, isRightSnapped ? 0.75 : 0.35);
                let swRight = isRightSnapped ? 1.5 : 1.0;
                for (let y = minY; y <= maxY; y += 8) {
                    ctx.fillRect(maxX - swRight / 2, y, swRight, 4);
                }

                // 2. Linhas de alinhamento, centralização e igualdade de dimensões
                for (let i = 0; i < lines.length; i++) {
                    let g = lines[i];
                    let isPrimary = (g.primary !== false);
                    let alpha = isPrimary ? 0.78 : 0.38;
                    let strokeW = isPrimary ? 1.5 : 1.0;

                    ctx.fillStyle = Qt.rgba(baseColor.r, baseColor.g, baseColor.b, alpha);

                    if (g.type === "span") {
                        let s = Math.round(g.start);
                        let e = Math.round(g.end);
                        let p = Math.round(g.pos);
                        if (g.orientation === "horizontal") {
                            for (let x = s; x <= e - 4; x += 8) {
                                ctx.fillRect(x, p - 0.75, 4, 1.5);
                            }
                            ctx.fillRect(s, p - 5, 1.5, 10);
                            ctx.fillRect(e - 1.5, p - 5, 1.5, 10);
                        } else {
                            for (let y = s; y <= e - 4; y += 8) {
                                ctx.fillRect(p - 0.75, y, 1.5, 4);
                            }
                            ctx.fillRect(p - 5, s, 10, 1.5);
                            ctx.fillRect(p - 5, e - 1.5, 10, 1.5);
                        }
                        if (g.label && g.label.length > 0) {
                            ctx.font = "bold 9px \"JetBrainsMono Nerd Font\"";
                            let tw = ctx.measureText(g.label).width + 10;
                            let th = 16;
                            let cx = (g.orientation === "horizontal") ? ((s + e) * 0.5) : p;
                            let cy = (g.orientation === "horizontal") ? p : ((s + e) * 0.5);
                            let rx = Math.round(cx - tw * 0.5);
                            let ry = Math.round(cy - th * 0.5);
                            ctx.fillStyle = Theme.bg;
                            ctx.fillRect(rx, ry, tw, th);
                            ctx.strokeStyle = baseColor;
                            ctx.lineWidth = 1;
                            ctx.strokeRect(rx + 0.5, ry + 0.5, tw - 1, th - 1);
                            ctx.fillStyle = baseColor;
                            ctx.textAlign = "center";
                            ctx.textBaseline = "middle";
                            ctx.fillText(g.label, cx, cy);
                        }
                        continue;
                    }

                    if (g.orientation === "vertical") {
                        let x = Math.round(g.pos);
                        if (x < minX || x > maxX) continue;
                        if (Math.abs(x - minX) < 2 || Math.abs(x - maxX) < 2) continue;

                        let halfW = strokeW / 2;
                        for (let y = minY; y <= maxY; y += 8) {
                            ctx.fillRect(x - halfW, y, strokeW, 4);
                        }
                    } else if (g.orientation === "horizontal") {
                        let y = Math.round(g.pos);
                        if (y < minY || y > maxY) continue;
                        if (Math.abs(y - minY) < 2 || Math.abs(y - maxY) < 2) continue;

                        let halfH = strokeW / 2;
                        for (let x = minX; x <= maxX; x += 8) {
                            ctx.fillRect(x, y - halfH, 4, strokeW);
                        }
                    }
                }

                ctx.restore();
            } catch (e) {}
        }
    }
}
