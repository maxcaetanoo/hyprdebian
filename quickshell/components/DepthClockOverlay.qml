import QtQuick
import Qt5Compat.GraphicalEffects
import ".."
import "../i18n"

// Camada de Relógio + Calendário com Profundidade estilo iPhone (widget arrastável no desktop + tela de bloqueio)
Item {
    id: root

    property string wallpaperPath: ""
    property bool showClock: true
    property bool isWallpaperReady: true
    property bool interactive: false
    property real maskOpacity: 1.0
    property bool isDragging: false
    property bool hasEnteredFrame: false

    readonly property bool isPlacementReady: root.showClock
        && DepthClockService.isLoaded
        && (root.wallpaperPath.length === 0 || DepthClockService.activeProfilePath === root.wallpaperPath)
        && root.isWallpaperReady
        && root.width >= 320
        && root.height >= 240
        && layoutFlow.implicitWidth > 0
        && layoutFlow.implicitHeight > 0

    readonly property alias clockHitItem: clockHitBox

    readonly property bool isMaskReadyForWallpaper: (
        DepthClockService.depthEffectEnabled
        && root.wallpaperPath.length > 0
        && DepthClockService.maskForPath === root.wallpaperPath
        && DepthClockService.hasSubject
        && DepthClockService.activeMaskSource.length > 0
    )

    readonly property string timeText: Qt.formatTime(DepthClockService.sharedNow, "HH:mm")
    readonly property string hourText: Qt.formatTime(DepthClockService.sharedNow, "HH")
    readonly property string minuteText: Qt.formatTime(DepthClockService.sharedNow, "mm")

    readonly property string activeDateText: {
        let now = DepthClockService.sharedNow;
        let text = "";
        if (DepthClockService.dateFormat === "short") {
            text = I18n.formatShortDate(now);
        } else if (DepthClockService.dateFormat === "numeric") {
            text = (I18n.locale === "pt-BR") ? Qt.formatDate(now, "dd/MM/yyyy") : Qt.formatDate(now, "MM/dd/yyyy");
        } else {
            text = I18n.formatDate(now);
        }
        return (DepthClockService.clockModel === "editorial") ? text.toUpperCase() : text;
    }

    readonly property real baseClockFactor: {
        let m = DepthClockService.clockModel;
        if (m === "stacked" || m === "minimal") return 0.122;
        if (m === "editorial") return 0.150;
        return 0.146;
    }

    readonly property int clockFontSize: Math.max(48, Math.round(height * baseClockFactor * DepthClockService.clockScale))
    readonly property int dateFontSize: Math.max(12, Math.round(height * 0.020 * Math.sqrt(DepthClockService.clockScale)))

    readonly property string activeFontFamily: DepthClockService.clockFont || "Quicksand"

    readonly property color clockBaseTint: {
        let _k = DepthClockService.clockColorKey;
        let _a = Theme.accent;
        let _f = Theme.fg;
        let _c1 = Theme.color1;
        let _c2 = Theme.color2;
        let _c3 = Theme.color3;
        let _c5 = Theme.color5;
        let _c6 = Theme.color6;
        return DepthClockService.resolveBaseTintColor(DepthClockService.clockColorKey);
    }

    readonly property color dateTextColor: {
        let _k = DepthClockService.clockColorKey;
        let _dk = DepthClockService.dateColorKey;
        let _t = DepthClockService.clockTranslucent;
        let _go = DepthClockService.clockGlassOpacity;
        let _so = DepthClockService.clockSolidOpacity;
        let _a = Theme.accent;
        let _f = Theme.fg;
        let _c1 = Theme.color1;
        let _c2 = Theme.color2;
        let _c3 = Theme.color3;
        let _c5 = Theme.color5;
        let _c6 = Theme.color6;
        return DepthClockService.resolveDateColor();
    }

    readonly property color dateShadowColor: Qt.rgba(0, 0, 0, 0.32 * dateTextColor.a)

    property bool showVertSnapGuide: false
    property bool showHorizSnapGuide: false

    // Buffer duplo de recorte para trocar níveis de profundidade sem piscar
    property string cutoutSourceA: ""
    property string cutoutSourceB: ""
    property bool cutoutShowingA: true

    function syncCutoutBuffer(): void {
        if (!root.isMaskReadyForWallpaper) {
            root.cutoutSourceA = "";
            root.cutoutSourceB = "";
            root.cutoutShowingA = true;
            return;
        }
        let nextSrc = DepthClockService.activeMaskSource;
        if (root.cutoutShowingA) {
            if (root.cutoutSourceA === nextSrc) return;
            if (root.cutoutSourceA.length === 0) {
                root.cutoutSourceA = nextSrc;
            } else {
                root.cutoutSourceB = nextSrc;
                if (cutoutImgB.status === Image.Ready) {
                    root.cutoutShowingA = false;
                }
            }
        } else {
            if (root.cutoutSourceB === nextSrc) return;
            if (root.cutoutSourceB.length === 0) {
                root.cutoutSourceB = nextSrc;
            } else {
                root.cutoutSourceA = nextSrc;
                if (cutoutImgA.status === Image.Ready) {
                    root.cutoutShowingA = true;
                }
            }
        }
    }

    Timer {
        id: revealFallbackTimer
        interval: 90
        repeat: false
        onTriggered: {
            if (root.isPlacementReady) {
                root.hasEnteredFrame = true;
            }
        }
    }

    onIsPlacementReadyChanged: {
        if (root.isPlacementReady) {
            root.hasEnteredFrame = false;
            revealFallbackTimer.restart();
        } else {
            revealFallbackTimer.stop();
            root.hasEnteredFrame = false;
        }
    }

    Connections {
        target: root.Window.window
        ignoreUnknownSignals: true
        function onFrameSwapped() {
            if (root.isPlacementReady && !root.hasEnteredFrame) {
                revealFallbackTimer.stop();
                root.hasEnteredFrame = true;
            }
        }
    }

    onIsMaskReadyForWallpaperChanged: root.syncCutoutBuffer()
    onWallpaperPathChanged: {
        root.syncCutoutBuffer();
        if (root.isPlacementReady) {
            root.hasEnteredFrame = false;
            revealFallbackTimer.restart();
        }
    }
    Connections {
        target: DepthClockService
        function onActiveMaskSourceChanged() { root.syncCutoutBuffer(); }
        function onMaskForPathChanged() { root.syncCutoutBuffer(); }
        function onHasSubjectChanged() { root.syncCutoutBuffer(); }
        function onDepthEffectEnabledChanged() { root.syncCutoutBuffer(); }
    }

    Component.onCompleted: {
        root.syncCutoutBuffer();
        if (root.isPlacementReady) {
            revealFallbackTimer.restart();
        }
    }

    anchors.fill: parent
    visible: root.showClock && DepthClockService.isLoaded && root.isWallpaperReady

    // Clique fora fecha o modo de edição no desktop
    MouseArea {
        anchors.fill: parent
        enabled: root.interactive && DepthClockService.isEditMode && !root.isDragging
        z: 1
        onClicked: DepthClockService.exitDesktopEditMode()
    }

    // Linhas guias magnéticas ao centralizar o widget
    Rectangle {
        visible: root.interactive && root.isDragging && root.showVertSnapGuide
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        width: 1
        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.75)
        z: 20
    }

    Rectangle {
        visible: root.interactive && root.isDragging && root.showHorizSnapGuide
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        height: 1
        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.75)
        z: 20
    }

    // 1. CAMADA INTERMEDIÁRIA: Relógio + Calendário Unificados (atrás do recorte do primeiro plano)
    Item {
        id: clockContainer

        readonly property bool isHorizontalDate: DepthClockService.datePosition === "left" || DepthClockService.datePosition === "right"
        readonly property bool showDate: DepthClockService.datePosition !== "hidden"
        readonly property real targetX: Math.max(20, Math.min(root.width - width - 20,
            Math.round(root.width * DepthClockService.clockXRatio - width / 2)))
        readonly property real targetY: Math.max(20, Math.min(root.height - height - 20,
            Math.round(root.height * DepthClockService.clockYRatio - height / 2)))

        x: targetX
        y: targetY
        width: Math.max(120, layoutFlow.implicitWidth)
        height: Math.max(56, layoutFlow.implicitHeight)
        z: 2
        opacity: (root.isPlacementReady && root.hasEnteredFrame) ? 1.0 : 0.0

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }

        Behavior on x {
            enabled: !root.isDragging && root.hasEnteredFrame
            NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
        }
        Behavior on y {
            enabled: !root.isDragging && root.hasEnteredFrame
            NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
        }

        // Container acolchoado (12px em volta de layoutFlow) para que sombras, bordas e descendentes jamais sejam cortados pelo ShaderEffectSource
        Item {
            id: layoutCaptureBox
            anchors.centerIn: parent
            width: layoutFlow.width + 24
            height: layoutFlow.height + 24

            Grid {
                id: layoutFlow
                anchors.centerIn: parent
                columns: clockContainer.isHorizontalDate ? 3 : 1
                spacing: clockContainer.isHorizontalDate ? 10 : 5
                horizontalItemAlignment: Grid.AlignHCenter
                verticalItemAlignment: Grid.AlignVCenter

                Loader {
                    id: topOrLeftDate
                    visible: clockContainer.showDate && (DepthClockService.datePosition === "above" || DepthClockService.datePosition === "left")
                    active: visible
                    sourceComponent: dateBlockComponent
                }

                Loader {
                    id: timeBlockLoader
                    sourceComponent: (DepthClockService.clockModel === "stacked") ? stackedTimeComp : inlineTimeComp
                }

                Loader {
                    id: bottomOrRightDate
                    visible: clockContainer.showDate && (DepthClockService.datePosition === "below" || DepthClockService.datePosition === "right")
                    active: visible
                    sourceComponent: dateBlockComponent
                }
            }
        }

        // Degradê local em todas as regiões onde o relógio toca áreas de ocultamento
        Loader {
            id: localOcclusionFadeLoader
            anchors.fill: layoutCaptureBox
            active: root.isMaskReadyForWallpaper
                && root.isPlacementReady
                && root.hasEnteredFrame
                && layoutFlow.width > 4
                && layoutFlow.height > 4
                && (cutoutImgA.status === Image.Ready || cutoutImgB.status === Image.Ready)

            sourceComponent: Item {
                anchors.fill: parent

                ShaderEffectSource {
                    id: layoutSrc
                    anchors.fill: parent
                    sourceItem: layoutCaptureBox
                    live: true
                    hideSource: true
                    smooth: true
                }

                Item {
                    id: paddedBlurHost
                    x: -24
                    y: -24
                    width: layoutCaptureBox.width + 48
                    height: layoutCaptureBox.height + 48
                    visible: false

                    ShaderEffectSource {
                        id: cutoutCropSrc
                        anchors.fill: parent
                        visible: false
                        sourceItem: cutoutLayer
                        sourceRect: Qt.rect(
                            clockContainer.x + layoutCaptureBox.x - 24,
                            clockContainer.y + layoutCaptureBox.y - 24,
                            layoutCaptureBox.width + 48,
                            layoutCaptureBox.height + 48
                        )
                        textureSize: Qt.size(
                            Math.max(48, Math.round((layoutCaptureBox.width + 48) * 0.5)),
                            Math.max(24, Math.round((layoutCaptureBox.height + 48) * 0.5))
                        )
                        live: true
                        hideSource: false
                        smooth: true
                    }

                    FastBlur {
                        anchors.fill: parent
                        source: cutoutCropSrc
                        radius: 44
                        transparentBorder: false
                    }
                }

                Item {
                    id: scaledProxMask
                    anchors.fill: parent
                    visible: false

                    ShaderEffectSource {
                        anchors.fill: parent
                        sourceItem: paddedBlurHost
                        sourceRect: Qt.rect(24, 24, layoutCaptureBox.width, layoutCaptureBox.height)
                        live: true
                        smooth: true
                        opacity: 0.76
                    }
                }

                Rectangle {
                    id: whiteFullRect
                    anchors.fill: parent
                    visible: false
                    color: "#ffffff"
                }

                OpacityMask {
                    id: inverseOcclusionMask
                    anchors.fill: parent
                    visible: false
                    source: whiteFullRect
                    maskSource: scaledProxMask
                    invert: true
                    smooth: true
                }

                OpacityMask {
                    anchors.fill: parent
                    source: layoutSrc
                    maskSource: inverseOcclusionMask
                    smooth: true
                }
            }
        }
    }

    // 2. CAMADA SUPERIOR: Recorte RGBA do Primeiro Plano (alinhado 1:1 ao wallpaper, buffer duplo sem piscar)
    Item {
        id: cutoutLayer
        anchors.fill: parent
        z: 5
        visible: root.isMaskReadyForWallpaper && root.isPlacementReady && root.hasEnteredFrame

        Image {
            id: cutoutImgA
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: false
            smooth: true
            mipmap: false
            sourceSize.width: Math.max(1, Math.round(parent.width))
            sourceSize.height: Math.max(1, Math.round(parent.height))
            source: root.cutoutSourceA
            visible: root.isMaskReadyForWallpaper && root.cutoutSourceA.length > 0
            opacity: (root.isMaskReadyForWallpaper && root.cutoutShowingA && status === Image.Ready)
                ? root.maskOpacity
                : 0.0

            onStatusChanged: {
                if (status === Image.Ready && !root.cutoutShowingA && root.cutoutSourceA === DepthClockService.activeMaskSource) {
                    root.cutoutShowingA = true;
                }
            }

            Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        }

        Image {
            id: cutoutImgB
            anchors.fill: parent
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: false
            smooth: true
            mipmap: false
            sourceSize.width: Math.max(1, Math.round(parent.width))
            sourceSize.height: Math.max(1, Math.round(parent.height))
            source: root.cutoutSourceB
            visible: root.isMaskReadyForWallpaper && root.cutoutSourceB.length > 0
            opacity: (root.isMaskReadyForWallpaper && !root.cutoutShowingA && status === Image.Ready)
                ? root.maskOpacity
                : 0.0

            onStatusChanged: {
                if (status === Image.Ready && root.cutoutShowingA && root.cutoutSourceB === DepthClockService.activeMaskSource) {
                    root.cutoutShowingA = false;
                }
            }

            Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        }
    }

    // 3. HITBOX & CONTROLE DE ARRASTE DO WIDGET NO DESKTOP (acima do recorte para arrastar mesmo atrás de objetos)
    Rectangle {
        id: clockHitBox
        x: clockContainer.x - 14
        y: clockContainer.y - 10
        width: clockContainer.width + 28
        height: clockContainer.height + 20
        z: 10
        radius: 20
        visible: root.interactive && root.isPlacementReady && root.hasEnteredFrame
        color: (DepthClockService.isEditMode || root.isDragging)
            ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.14)
            : "transparent"
        border.width: (DepthClockService.isEditMode || root.isDragging || clockHover.hovered) ? 1.5 : 0
        border.color: (DepthClockService.isEditMode || root.isDragging)
            ? Theme.accent
            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.30)

        Behavior on color { ColorAnimation { duration: 150 } }

        HoverHandler {
            id: clockHover
            enabled: root.interactive
        }

        MouseArea {
            id: dragArea
            anchors.fill: parent
            enabled: root.interactive
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: root.isDragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor

            property real startMouseX: 0
            property real startMouseY: 0
            property real startCenterX: 0
            property real startCenterY: 0
            property bool moved: false

            onPressed: mouse => {
                if (mouse.button === Qt.RightButton) {
                    DepthClockService.setClockScale(1.0, true);
                    return;
                }
                let globalPt = mapToItem(root, mouse.x, mouse.y);
                startMouseX = globalPt.x;
                startMouseY = globalPt.y;
                startCenterX = clockContainer.x + clockContainer.width / 2;
                startCenterY = clockContainer.y + clockContainer.height / 2;
                moved = false;
                root.isDragging = true;
            }

            onPositionChanged: mouse => {
                if (!pressed || !(mouse.buttons & Qt.LeftButton)) return;
                let globalPt = mapToItem(root, mouse.x, mouse.y);
                let dx = globalPt.x - startMouseX;
                let dy = globalPt.y - startMouseY;
                if (!moved && (Math.abs(dx) > 3 || Math.abs(dy) > 3)) {
                    moved = true;
                }
                if (!moved) return;

                let rawCenterX = startCenterX + dx;
                let rawCenterY = startCenterY + dy;
                let xRatio = rawCenterX / Math.max(1, root.width);
                let yRatio = rawCenterY / Math.max(1, root.height);

                if (Math.abs(xRatio - 0.50) < 0.015) {
                    xRatio = 0.50;
                    root.showVertSnapGuide = true;
                } else {
                    root.showVertSnapGuide = false;
                }

                if (Math.abs(yRatio - 0.50) < 0.015) {
                    yRatio = 0.50;
                    root.showHorizSnapGuide = true;
                } else {
                    root.showHorizSnapGuide = false;
                }

                DepthClockService.setClockPosition(xRatio, yRatio, false);
            }

            onReleased: mouse => {
                if (mouse.button === Qt.RightButton) return;
                root.isDragging = false;
                root.showVertSnapGuide = false;
                root.showHorizSnapGuide = false;
                if (moved) {
                    DepthClockService.setClockPosition(DepthClockService.clockXRatio, DepthClockService.clockYRatio, true);
                } else if (!DepthClockService.isEditMode) {
                    DepthClockService.enterDesktopEditMode();
                }
            }

            onCanceled: {
                root.isDragging = false;
                root.showVertSnapGuide = false;
                root.showHorizSnapGuide = false;
            }

            onWheel: wheel => {
                let deltaPx = (wheel.angleDelta.y > 0) ? 5 : (wheel.angleDelta.y < 0 ? -5 : 0);
                if (deltaPx !== 0) {
                    let basePx = Math.max(48, root.height * root.baseClockFactor);
                    let nextPx = Math.max(48, root.clockFontSize + deltaPx);
                    let nextScale = Math.max(0.45, Math.min(2.20, nextPx / Math.max(1, basePx)));
                    DepthClockService.setClockScale(nextScale, false);
                }
                wheel.accepted = true;
            }
        }
    }

    // 4.1. CORES COLADAS À ESQUERDA DA CAIXA DO WIDGET (Círculos + botão Vidro/Sólido sem texto)
    Rectangle {
        id: leftColorBar
        readonly property bool canPlaceLeft: (clockHitBox.x - width - 32 - 8) >= 10

        visible: root.interactive && DepthClockService.isEditMode && !root.isDragging
        z: 15
        width: 28
        height: leftColorCol.implicitHeight + 12
        radius: 14
        x: canPlaceLeft
            ? (clockHitBox.x - width - 8)
            : Math.min(root.width - width - 10, clockHitBox.x + clockHitBox.width + 8)
        y: Math.max(10, Math.min(root.height - height - 10,
            Math.round(clockHitBox.y + clockHitBox.height / 2 - height / 2)))
        color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surface
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.12)

        MouseArea {
            anchors.fill: parent
        }

        Column {
            id: leftColorCol
            anchors.centerIn: parent
            spacing: 2

            // Ícone geométrico Vidro <-> Sólido (sem texto, área de clique ampla)
            Item {
                id: glassSolidBtn
                width: 26
                height: 22
                anchors.horizontalCenter: parent.horizontalCenter

                Canvas {
                    id: glassSolidCanvas
                    width: 18
                    height: 18
                    anchors.centerIn: parent
                    antialiasing: true
                    scale: glassSolidMouse.containsMouse ? 1.12 : 1.0
                    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                    readonly property bool isGlassMode: DepthClockService.clockTranslucent
                    readonly property color fgClr: Theme.fg
                    readonly property color accClr: Theme.accent

                    onIsGlassModeChanged: requestPaint()
                    onFgClrChanged: requestPaint()
                    onAccClrChanged: requestPaint()
                    Component.onCompleted: requestPaint()

                    onPaint: {
                        let ctx = getContext("2d");
                        let cx = width / 2;
                        let cy = height / 2;
                        let r = 6.8;
                        ctx.clearRect(0, 0, width, height);

                        ctx.save();
                        ctx.beginPath();
                        ctx.arc(cx, cy, r, 0, Math.PI * 2);

                        if (isGlassMode) {
                            ctx.clip();
                            let grad = ctx.createLinearGradient(cx - r, cy - r, cx + r, cy + r);
                            grad.addColorStop(0.0, Qt.rgba(fgClr.r, fgClr.g, fgClr.b, 0.28).toString());
                            grad.addColorStop(1.0, Qt.rgba(fgClr.r, fgClr.g, fgClr.b, 0.05).toString());
                            ctx.fillStyle = grad;
                            ctx.fillRect(0, 0, width, height);

                            // Brilho diagonal característico de vidro
                            ctx.strokeStyle = Qt.rgba(1.0, 1.0, 1.0, 0.78).toString();
                            ctx.lineWidth = 1.6;
                            ctx.beginPath();
                            ctx.moveTo(cx - r + 2, cy + 1);
                            ctx.lineTo(cx + 1, cy - r + 2);
                            ctx.stroke();

                            ctx.strokeStyle = Qt.rgba(1.0, 1.0, 1.0, 0.42).toString();
                            ctx.lineWidth = 1.0;
                            ctx.beginPath();
                            ctx.moveTo(cx - r + 4.5, cy + 4.5);
                            ctx.lineTo(cx + 4.5, cy - r + 4.5);
                            ctx.stroke();
                            ctx.restore();

                            ctx.beginPath();
                            ctx.arc(cx, cy, r, 0, Math.PI * 2);
                            ctx.strokeStyle = accClr.toString();
                            ctx.lineWidth = 1.5;
                            ctx.stroke();
                        } else {
                            ctx.fillStyle = fgClr.toString();
                            ctx.fill();
                            ctx.restore();

                            ctx.beginPath();
                            ctx.arc(cx, cy, r, 0, Math.PI * 2);
                            ctx.strokeStyle = Qt.rgba(accClr.r, accClr.g, accClr.b, 0.85).toString();
                            ctx.lineWidth = 1.4;
                            ctx.stroke();
                        }
                    }
                }

                MouseArea {
                    id: glassSolidMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: DepthClockService.setClockTranslucent(!DepthClockService.clockTranslucent)
                }
            }

            Rectangle {
                width: 14
                height: 1
                anchors.horizontalCenter: parent.horizontalCenter
                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.18)
            }

            Repeater {
                model: [
                    { key: "white", clr: "#ffffff" },
                    { key: "black", clr: "#111118" },
                    { key: "accent", clr: Theme.accent },
                    { key: "fg", clr: Theme.fg },
                    { key: "color1", clr: Theme.color1 },
                    { key: "color2", clr: Theme.color2 },
                    { key: "color3", clr: Theme.color3 },
                    { key: "color5", clr: Theme.color5 },
                    { key: "color6", clr: Theme.color6 }
                ]

                delegate: Item {
                    required property var modelData
                    readonly property bool selected: (DepthClockService.clockColorKey === modelData.key)
                        || (modelData.key === "white" && DepthClockService.clockColorKey === "glass")
                    width: 26
                    height: 18
                    anchors.horizontalCenter: parent.horizontalCenter

                    Rectangle {
                        anchors.centerIn: parent
                        width: 14
                        height: 14
                        radius: 7
                        scale: parent.selected ? 1.18 : (swatchMouse.containsMouse ? 1.10 : 1.0)
                        color: parent.modelData.clr
                        border.width: parent.selected ? 2 : 1
                        border.color: parent.selected
                            ? (parent.modelData.key === "accent" ? Theme.fg : Theme.accent)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.30)
                        Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                    }

                    MouseArea {
                        id: swatchMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: DepthClockService.setClockColorKey(modelData.key)
                    }
                }
            }
        }
    }

    // 4.1.1. BARRA DE TRANSPARÊNCIA À ESQUERDA DAS CORES (Vidro ou Sólido, sem texto)
    Rectangle {
        id: glassOpacityBar
        readonly property bool isGlass: DepthClockService.clockTranslucent
        readonly property real minOp: isGlass ? 0.05 : 0.15
        readonly property real maxOp: isGlass ? 0.90 : 1.00
        readonly property real currentOp: isGlass ? DepthClockService.clockGlassOpacity : DepthClockService.clockSolidOpacity
        readonly property real visualRatio: Math.max(0.0, Math.min(1.0, (currentOp - minOp) / (maxOp - minOp)))

        visible: root.interactive && DepthClockService.isEditMode && !root.isDragging
        z: 15
        width: 26
        height: leftColorBar.height
        radius: 13
        x: leftColorBar.canPlaceLeft
            ? (leftColorBar.x - width - 6)
            : Math.min(root.width - width - 10, leftColorBar.x + leftColorBar.width + 6)
        y: leftColorBar.y
        color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surface
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.12)

        Item {
            anchors.fill: parent
            anchors.topMargin: 12
            anchors.bottomMargin: 12

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 5
                radius: 2.5
                gradient: Gradient {
                    GradientStop {
                        position: 0.0
                        color: glassOpacityBar.isGlass
                            ? Qt.rgba(1.0, 1.0, 1.0, 0.65)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.45)
                    }
                    GradientStop {
                        position: 1.0
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                    }
                }

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: Math.max(5, Math.round(parent.height * glassOpacityBar.visualRatio))
                    radius: 2.5
                    color: glassOpacityBar.isGlass
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.45)
                        : Theme.accent
                }
            }

            Rectangle {
                width: 12
                height: 12
                radius: 6
                anchors.horizontalCenter: parent.horizontalCenter
                y: Math.max(0, Math.min(parent.height - height,
                    Math.round((1.0 - glassOpacityBar.visualRatio) * parent.height - height / 2)))
                color: glassOpacityBar.isGlass
                    ? Qt.rgba(1.0, 1.0, 1.0, 0.35 + 0.55 * glassOpacityBar.visualRatio)
                    : Theme.fg
                border.width: 1.8
                border.color: Theme.accent
            }
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            preventStealing: true
            cursorShape: Qt.PointingHandCursor

            function applyOpacitySlider(my) {
                let trackH = Math.max(1, height - 24);
                let ratio = 1.0 - Math.max(0.0, Math.min(1.0, (my - 12) / trackH));
                let val = glassOpacityBar.minOp + ratio * (glassOpacityBar.maxOp - glassOpacityBar.minOp);
                if (glassOpacityBar.isGlass) {
                    DepthClockService.setClockGlassOpacity(val, false);
                } else {
                    DepthClockService.setClockSolidOpacity(val, false);
                }
            }

            onPressed: mouse => {
                if (mouse.button === Qt.RightButton) {
                    if (glassOpacityBar.isGlass) {
                        DepthClockService.setClockGlassOpacity(0.36, true);
                    } else {
                        DepthClockService.setClockSolidOpacity(0.65, true);
                    }
                } else {
                    applyOpacitySlider(mouse.y);
                }
            }

            onPositionChanged: mouse => {
                if (pressed && (mouse.buttons & Qt.LeftButton)) {
                    applyOpacitySlider(mouse.y);
                }
            }

            onReleased: mouse => {
                if (mouse.button === Qt.LeftButton) {
                    if (glassOpacityBar.isGlass) {
                        DepthClockService.setClockGlassOpacity(DepthClockService.clockGlassOpacity, true);
                    } else {
                        DepthClockService.setClockSolidOpacity(DepthClockService.clockSolidOpacity, true);
                    }
                }
            }

            onWheel: wheel => {
                let step = (wheel.angleDelta.y > 0) ? 0.04 : (wheel.angleDelta.y < 0 ? -0.04 : 0.0);
                if (step !== 0.0) {
                    if (glassOpacityBar.isGlass) {
                        DepthClockService.setClockGlassOpacity(DepthClockService.clockGlassOpacity + step, false);
                    } else {
                        DepthClockService.setClockSolidOpacity(DepthClockService.clockSolidOpacity + step, false);
                    }
                }
                wheel.accepted = true;
            }
        }
    }

    // 4.2. BARRA VERTICAL DE PROFUNDIDADE COLADA À DIREITA DO WIDGET (Sem textos: esquerdo/scroll ajusta, direito = Auto)
    Rectangle {
        id: rightDepthBar
        readonly property bool canPlaceRight: (clockHitBox.x + clockHitBox.width + width + 8) <= (root.width - 10)
        readonly property bool isAuto: DepthClockService.depthLevel < 0
        readonly property real visualRatio: isAuto ? 0.50 : (DepthClockService.depthLevel / 100.0)

        visible: root.interactive && DepthClockService.isEditMode && !root.isDragging && DepthClockService.depthEffectEnabled
        z: 15
        width: 28
        height: Math.max(150, Math.min(220, Math.round(clockHitBox.height)))
        radius: 14
        x: canPlaceRight
            ? (leftColorBar.canPlaceLeft
                ? (clockHitBox.x + clockHitBox.width + 8)
                : (clockHitBox.x + clockHitBox.width + leftColorBar.width + 14))
            : Math.max(10, leftColorBar.x - width - 6)
        y: Math.max(10, Math.min(root.height - height - 10,
            Math.round(clockHitBox.y + clockHitBox.height / 2 - height / 2)))
        color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surface
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.12)

        Item {
            id: depthTrackArea
            anchors.fill: parent
            anchors.topMargin: 12
            anchors.bottomMargin: 12

            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 5
                radius: 2.5
                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16)

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: rightDepthBar.isAuto
                        ? parent.height
                        : Math.max(5, Math.round(parent.height * rightDepthBar.visualRatio))
                    radius: 2.5
                    color: rightDepthBar.isAuto
                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.28)
                        : Theme.accent
                }
            }

            Rectangle {
                width: 13
                height: 13
                radius: 6.5
                anchors.horizontalCenter: parent.horizontalCenter
                y: Math.max(0, Math.min(parent.height - height,
                    Math.round((1.0 - rightDepthBar.visualRatio) * parent.height - height / 2)))
                color: rightDepthBar.isAuto ? Theme.bg : Theme.fg
                border.width: rightDepthBar.isAuto ? 3 : 2
                border.color: Theme.accent
            }
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            preventStealing: true
            cursorShape: Qt.PointingHandCursor

            function applyVertical(my) {
                let trackH = Math.max(1, height - 24);
                let ratio = 1.0 - Math.max(0.0, Math.min(1.0, (my - 12) / trackH));
                DepthClockService.setDepthLevel(Math.round(ratio * 100));
            }

            onPressed: mouse => {
                if (mouse.button === Qt.RightButton) {
                    DepthClockService.setDepthLevel(-1);
                } else {
                    applyVertical(mouse.y);
                }
            }

            onPositionChanged: mouse => {
                if (pressed && (mouse.buttons & Qt.LeftButton)) {
                    applyVertical(mouse.y);
                }
            }

            onWheel: wheel => {
                let step = (wheel.angleDelta.y > 0) ? 4 : (wheel.angleDelta.y < 0 ? -4 : 0);
                if (step !== 0) {
                    let base = (DepthClockService.depthLevel < 0) ? 50 : DepthClockService.depthLevel;
                    DepthClockService.setDepthLevel(Math.max(0, Math.min(100, base + step)));
                }
                wheel.accepted = true;
            }
        }
    }

    // 4.3. FONTES COLADAS NA BASE DO WIDGET EM UMA LINHA EXIBINDO HH:mm EM CADA FONTE
    Rectangle {
        id: bottomFontBar
        readonly property real lowestEdge: Math.max(
            clockHitBox.y + clockHitBox.height,
            Math.max(leftColorBar.y + leftColorBar.height,
                rightDepthBar.visible ? (rightDepthBar.y + rightDepthBar.height) : 0)
        )
        readonly property bool canPlaceBelow: (lowestEdge + 8 + height) <= (root.height - 10)

        visible: root.interactive && DepthClockService.isEditMode && !root.isDragging
        z: 15
        width: Math.min(root.width - 24, bottomFontRow.implicitWidth + 14)
        height: bottomFontRow.implicitHeight + 10
        radius: 14
        x: Math.max(12, Math.min(root.width - width - 12, Math.round(clockHitBox.x + clockHitBox.width / 2 - width / 2)))
        y: canPlaceBelow
            ? (lowestEdge + 8)
            : Math.max(10, topWidgetDateBar.highestEdge - height - 46)
        color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surface
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.12)

        MouseArea {
            anchors.fill: parent
        }

        Row {
            id: bottomFontRow
            anchors.centerIn: parent
            spacing: 5

            Repeater {
                model: DepthClockService.availableFonts

                delegate: Rectangle {
                    required property var modelData
                    readonly property bool selected: DepthClockService.clockFont === modelData.id
                    height: 30
                    width: fontSampleTxt.implicitWidth + 18
                    radius: 9
                    color: selected
                        ? Theme.accentSurface
                        : (fontBarMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: 1
                    border.color: selected ? Theme.accent : Theme.surfaceBorder
                    Behavior on color { ColorAnimation { duration: 130 } }

                    Text {
                        id: fontSampleTxt
                        anchors.centerIn: parent
                        text: root.timeText
                        font.family: modelData.id
                        font.pixelSize: 15
                        font.weight: (DepthClockService.clockModel === "minimal") ? Font.Light : Font.Bold
                        color: selected ? Theme.accent : Theme.fg
                    }

                    MouseArea {
                        id: fontBarMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: DepthClockService.setClockFont(modelData.id)
                    }
                }
            }
        }
    }

    // 4.4. POSIÇÃO DA DATA COLADA NO TOPO DA CAIXA DO WIDGET (Apenas 1 palavra por opção)
    Rectangle {
        id: topWidgetDateBar
        readonly property real highestEdge: Math.min(
            clockHitBox.y,
            Math.min(leftColorBar.y, rightDepthBar.visible ? rightDepthBar.y : clockHitBox.y)
        )
        readonly property bool canPlaceAbove: (highestEdge - height - 8) >= 10

        visible: root.interactive && DepthClockService.isEditMode && !root.isDragging
        z: 15
        width: Math.min(root.width - 24, topDateRow.implicitWidth + 14)
        height: topDateRow.implicitHeight + 10
        radius: 13
        x: Math.max(12, Math.min(root.width - width - 12, Math.round(clockHitBox.x + clockHitBox.width / 2 - width / 2)))
        y: canPlaceAbove
            ? (highestEdge - height - 8)
            : Math.min(root.height - height - 10, bottomFontBar.lowestEdge + 8)
        color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.surface
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(0, 0, 0, 0.12)

        MouseArea {
            anchors.fill: parent
        }

        Row {
            id: topDateRow
            anchors.centerIn: parent
            spacing: 5

            Repeater {
                model: [
                    { id: "above", label: I18n.t("depthClockDateAbove") },
                    { id: "below", label: I18n.t("depthClockDateBelow") },
                    { id: "left", label: I18n.t("depthClockDateLeft") },
                    { id: "right", label: I18n.t("depthClockDateRight") },
                    { id: "hidden", label: I18n.t("depthClockDateHidden") }
                ]

                delegate: Rectangle {
                    required property var modelData
                    readonly property bool selected: DepthClockService.datePosition === modelData.id
                    height: 24
                    width: topDateOptTxt.implicitWidth + 14
                    radius: 8
                    color: selected
                        ? Theme.accentSurface
                        : (topDateOptMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    border.width: 1
                    border.color: selected ? Theme.accent : Theme.surfaceBorder
                    Behavior on color { ColorAnimation { duration: 130 } }

                    Text {
                        id: topDateOptTxt
                        anchors.centerIn: parent
                        text: modelData.label
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: selected
                        font.pixelSize: 9
                        color: selected ? Theme.accent : Theme.fg
                    }

                    MouseArea {
                        id: topDateOptMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: DepthClockService.setDatePosition(modelData.id)
                    }
                }
            }
        }
    }

    // ==============================================================
    // SUBCOMPONENTES DE DATA E HORA (COMPOSIÇÃO UNIFORME)
    // ==============================================================
    Component {
        id: dateBlockComponent

        Item {
            id: dateWrapper

            readonly property real topInkOffset: (dateMetrics.tightBoundingRect.height > 0 && dateMainLbl.baselineOffset > 0)
                ? (dateMainLbl.baselineOffset + dateMetrics.tightBoundingRect.y)
                : 0
            readonly property real tightH: (dateMetrics.tightBoundingRect.height > 0)
                ? Math.ceil(dateMetrics.tightBoundingRect.height)
                : dateRow.implicitHeight

            width: dateRow.implicitWidth
            height: Math.max(12, tightH + 1)

            TextMetrics {
                id: dateMetrics
                font: dateMainLbl.font
                text: dateMainLbl.text
            }

            Row {
                y: -Math.round(dateWrapper.topInkOffset) + 1.5
                spacing: 6

                Text {
                    visible: DepthClockService.clockModel === "minimal"
                    text: "󰃭"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: root.dateFontSize
                    color: root.dateShadowColor
                }

                Text {
                    text: root.activeDateText
                    font.family: root.activeFontFamily
                    font.pixelSize: root.dateFontSize
                    font.weight: (DepthClockService.clockModel === "minimal") ? Font.Medium : Font.DemiBold
                    font.letterSpacing: (DepthClockService.clockModel === "editorial") ? 2.0 : 0.2
                    renderType: Text.CurveRendering
                    color: root.dateShadowColor
                }
            }

            Row {
                id: dateRow
                y: -Math.round(dateWrapper.topInkOffset)
                spacing: 6

                Text {
                    visible: DepthClockService.clockModel === "minimal"
                    text: "󰃭"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: root.dateFontSize
                    color: root.dateTextColor
                    Behavior on color { ColorAnimation { duration: 180 } }
                }

                Text {
                    id: dateMainLbl
                    text: root.activeDateText
                    font.family: root.activeFontFamily
                    font.pixelSize: root.dateFontSize
                    font.weight: (DepthClockService.clockModel === "minimal") ? Font.Medium : Font.DemiBold
                    font.letterSpacing: (DepthClockService.clockModel === "editorial") ? 2.0 : 0.2
                    renderType: Text.CurveRendering
                    color: root.dateTextColor
                    Behavior on color { ColorAnimation { duration: 180 } }
                }
            }
        }
    }

    Component {
        id: inlineTimeComp

        GlassTimeGlyph {
            text: root.timeText
            fontFamily: root.activeFontFamily
            fontSize: root.clockFontSize
            fontWeight: (DepthClockService.clockModel === "minimal") ? Font.Light : Font.Bold
            letterSpacing: (DepthClockService.clockModel === "minimal")
                ? -2
                : ((DepthClockService.clockModel === "editorial")
                    ? -Math.round(root.clockFontSize * 0.02)
                    : -Math.round(root.clockFontSize * 0.03))
            tintColor: root.clockBaseTint
            glassOpacity: DepthClockService.clockGlassOpacity
            solidOpacity: DepthClockService.clockSolidOpacity
            isGlassMode: DepthClockService.clockTranslucent
        }
    }

    Component {
        id: stackedTimeComp

        Column {
            spacing: 5

            GlassTimeGlyph {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.hourText
                fontFamily: root.activeFontFamily
                fontSize: root.clockFontSize
                fontWeight: Font.Bold
                tintColor: root.clockBaseTint
                glassOpacity: DepthClockService.clockGlassOpacity
                solidOpacity: DepthClockService.clockSolidOpacity
                isGlassMode: DepthClockService.clockTranslucent
            }

            GlassTimeGlyph {
                anchors.horizontalCenter: parent.horizontalCenter
                text: root.minuteText
                fontFamily: root.activeFontFamily
                fontSize: root.clockFontSize
                fontWeight: Font.Bold
                tintColor: root.clockBaseTint
                glassOpacity: DepthClockService.clockGlassOpacity
                solidOpacity: DepthClockService.clockSolidOpacity
                isGlassMode: DepthClockService.clockTranslucent
                extraBottomAlpha: 0.12
            }
        }
    }
}
