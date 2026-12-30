import QtQuick
import ".."
import "../i18n"

// Conteúdo responsivo compartilhado do Monitor de Sistema:
// adapta grade (4x1, 1x4, 2x2) e layout interno de cada tile mantendo todos os elementos visíveis em qualquer tamanho.
Item {
    id: bodyRoot

    required property string widgetId
    required property var dragStage
    required property var cardContainer
    required property bool isWidgetVisible
    required property bool isEditMode
    required property bool isDragging
    required property var flippedMap
    required property int flippedVersion

    required property real cpuPct
    required property real cpuFreqGhz
    required property real cpuTempC
    required property int cpuCores
    required property string cpuModel

    required property real gpuPct
    required property int gpuFreqMhz
    required property int gpuMaxFreqMhz
    required property string gpuName
    property bool gpuMissingTools: false
    property string gpuInstallPackages: ""

    required property real ramPct
    required property real ramUsedGb
    required property real ramTotalGb
    required property real swapUsedGb
    required property real swapTotalGb

    required property string diskType
    required property bool diskIsNvme
    required property bool diskRotational
    required property real diskPct
    required property real diskUsedGb
    required property real diskTotalGb
    required property real diskTempC
    required property real diskReadMbps
    required property real diskWriteMbps

    required property var cpuHistory
    required property var gpuHistory
    required property var ramHistory
    required property var diskIoHistory
    required property int historyTick

    signal editActivityRequested()
    signal tileFlipRequested(string metricKey)
    signal gpuInstallRequested()
    signal dragStateChanged(bool dragging)
    signal dragFinished()

    readonly property var metricKeys: ["cpu", "gpu", "ram", "disk"]

    readonly property color inkPrimary: Theme.fg
    readonly property color inkSecondary: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
    readonly property color glassTileBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.075)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.055)
    readonly property color glassTileHover: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.115)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.095)
    readonly property color trackBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)

    readonly property int outerPad: (width < 310 || height < 190) ? 8 : 12
    readonly property int topPad: (width < 310 || height < 190) ? 10 : 12
    readonly property int gridGap: (width < 310 || height < 190) ? 6 : 8

    readonly property int gridCols: {
        if (width >= 440 && height < 200) return 4;
        if (width / Math.max(1, height) >= 2.45 && width >= 400) return 4;
        if (width < 320 && height >= 280) return 1;
        if (height / Math.max(1, width) >= 1.25 && height >= 260) return 1;
        return 2;
    }
    readonly property int gridRows: Math.ceil(4 / gridCols)

    readonly property real innerW: Math.max(100, Math.round(width - outerPad * 2))
    readonly property real innerH: Math.max(80, Math.round(height - topPad - outerPad))
    readonly property real tileW: Math.floor((innerW - (gridCols - 1) * gridGap) / gridCols)
    readonly property real tileH: Math.floor((innerH - (gridRows - 1) * gridGap) / gridRows)

    function isTileFlipped(key): bool {
        let _v = bodyRoot.flippedVersion;
        return Boolean(bodyRoot.flippedMap && bodyRoot.flippedMap[key]);
    }

    function formatMetricPct(pct): string {
        let v = Math.max(0, Math.min(100, Number(pct || 0)));
        if (v >= 0.05 && v < 1.0) return v.toFixed(1) + "%";
        return Math.round(v) + "%";
    }

    function usageStatusColor(pct): color {
        if (pct >= 85) return Theme.dangerRed;
        if (pct >= 60) return Theme.isDark ? "#facc15" : "#ca8a04";
        return Theme.isDark ? "#30d158" : "#16a34a";
    }

    function paintSparkline(canvas, samples, strokeCol, compactMode): void {
        let pxScale = 2.0;
        let w = canvas.width / pxScale;
        let h = canvas.height / pxScale;
        if (w <= 4 || h <= 4) return;

        let ctx = canvas.getContext("2d");
        ctx.clearRect(0, 0, canvas.width, canvas.height);
        ctx.save();
        ctx.scale(pxScale, pxScale);

        if (!compactMode) {
            ctx.strokeStyle = Qt.rgba(bodyRoot.inkPrimary.r, bodyRoot.inkPrimary.g, bodyRoot.inkPrimary.b, 0.10);
            ctx.lineWidth = 1;
            ctx.beginPath();
            ctx.moveTo(0, h * 0.5);
            ctx.lineTo(w, h * 0.5);
            ctx.stroke();
        }

        if (!samples || samples.length === 0) {
            ctx.restore();
            return;
        }

        let pts = samples.length === 1 ? [samples[0], samples[0]] : samples;
        let padY = 2.5;
        let usableH = Math.max(2.0, h - padY * 2);
        let stepX = w / Math.max(1, pts.length - 1);

        function yFor(v) {
            let clamped = Math.max(0, Math.min(100, Number(v || 0)));
            return h - padY - (clamped / 100.0) * usableH;
        }

        ctx.fillStyle = Qt.rgba(strokeCol.r, strokeCol.g, strokeCol.b, 0.14);
        ctx.beginPath();
        ctx.moveTo(0, h);
        for (let i = 0; i < pts.length; i++) {
            ctx.lineTo(i * stepX, yFor(pts[i]));
        }
        ctx.lineTo((pts.length - 1) * stepX, h);
        ctx.closePath();
        ctx.fill();

        ctx.strokeStyle = Qt.rgba(strokeCol.r, strokeCol.g, strokeCol.b, 0.95);
        ctx.lineWidth = compactMode ? 1.4 : 1.75;
        ctx.lineJoin = "round";
        ctx.lineCap = "round";
        ctx.beginPath();
        for (let i = 0; i < pts.length; i++) {
            let px = i * stepX;
            let py = yFor(pts[i]);
            if (i === 0) ctx.moveTo(px, py);
            else ctx.lineTo(px, py);
        }
        ctx.stroke();

        let lastX = (pts.length - 1) * stepX;
        let lastY = yFor(pts[pts.length - 1]);
        ctx.fillStyle = strokeCol;
        ctx.beginPath();
        ctx.arc(Math.min(w - 2.5, lastX), lastY, compactMode ? 1.6 : 2.2, 0, Math.PI * 2);
        ctx.fill();
        ctx.restore();
    }

    Item {
        id: tilesContainer
        anchors.fill: parent
        anchors.leftMargin: bodyRoot.outerPad
        anchors.rightMargin: bodyRoot.outerPad
        anchors.bottomMargin: bodyRoot.outerPad
        anchors.topMargin: bodyRoot.topPad

        Repeater {
            model: bodyRoot.metricKeys

            delegate: Item {
                id: tileRect
                required property string modelData
                required property int index

                readonly property string metricKey: modelData
                readonly property bool isFlipped: bodyRoot.isTileFlipped(metricKey)

                readonly property int colIndex: index % bodyRoot.gridCols
                readonly property int rowIndex: Math.floor(index / bodyRoot.gridCols)

                readonly property bool isWideShort: width >= 176 && height < 86
                readonly property bool isShort: height < 76
                readonly property bool isNarrow: width < 142
                readonly property int tilePad: isShort ? 7 : 10
                readonly property real radius: tileRect.isShort ? 12 : 14
                readonly property color statusColor: bodyRoot.usageStatusColor(itemData.pct)

                readonly property var itemData: {
                    if (metricKey === "cpu") {
                        return {
                            key: "cpu",
                            icon: "󰍛",
                            label: I18n.t("sysmonCpu"),
                            shortLabel: "CPU",
                            pct: bodyRoot.cpuPct,
                            barRatio: bodyRoot.cpuPct / 100.0,
                            subText: bodyRoot.cpuFreqGhz.toFixed(1) + " GHz · " + Math.round(bodyRoot.cpuTempC) + "°C",
                            extraText: bodyRoot.cpuCores + " " + I18n.t("sysmonCores"),
                            detailTitle: bodyRoot.cpuModel,
                            color: bodyRoot.inkPrimary,
                            history: bodyRoot.cpuHistory
                        };
                    }
                    if (metricKey === "gpu") {
                        return {
                            key: "gpu",
                            icon: "󰢮",
                            label: I18n.t("sysmonGpu"),
                            shortLabel: "GPU",
                            pct: bodyRoot.gpuPct,
                            barRatio: bodyRoot.gpuPct / 100.0,
                            subText: bodyRoot.gpuMissingTools
                                ? I18n.t("sysmonGpuMissingHint")
                                : (bodyRoot.gpuFreqMhz + " MHz"),
                            extraText: bodyRoot.gpuMissingTools
                                ? bodyRoot.gpuInstallPackages
                                : (bodyRoot.gpuName + " · " + bodyRoot.gpuMaxFreqMhz + "MHz"),
                            detailTitle: bodyRoot.gpuName,
                            color: bodyRoot.inkPrimary,
                            history: bodyRoot.gpuHistory
                        };
                    }
                    if (metricKey === "ram") {
                        return {
                            key: "ram",
                            icon: "󰘚",
                            label: I18n.t("sysmonRam"),
                            shortLabel: "RAM",
                            pct: bodyRoot.ramPct,
                            barRatio: bodyRoot.ramPct / 100.0,
                            subText: bodyRoot.ramUsedGb.toFixed(1) + " / " + bodyRoot.ramTotalGb.toFixed(1) + " GiB",
                            extraText: I18n.t("sysmonSwap") + " " + bodyRoot.swapUsedGb.toFixed(1) + " / " + bodyRoot.swapTotalGb.toFixed(1) + " GiB",
                            detailTitle: I18n.t("sysmonRam") + " & " + I18n.t("sysmonSwap"),
                            color: bodyRoot.inkPrimary,
                            history: bodyRoot.ramHistory
                        };
                    }
                    return {
                        key: "disk",
                        icon: bodyRoot.diskRotational ? "󰋊" : "󰗮",
                        label: bodyRoot.diskRotational ? I18n.t("sysmonHd") : (bodyRoot.diskIsNvme ? "NVMe " + I18n.t("sysmonSsd") : I18n.t("sysmonSsd")),
                        shortLabel: bodyRoot.diskRotational ? I18n.t("sysmonHd") : I18n.t("sysmonSsd"),
                        pct: bodyRoot.diskPct,
                        barRatio: bodyRoot.diskPct / 100.0,
                        subText: bodyRoot.diskUsedGb.toFixed(0) + " / " + bodyRoot.diskTotalGb.toFixed(0) + " GiB" + (bodyRoot.diskTempC > 0 ? " · " + Math.round(bodyRoot.diskTempC) + "°C" : ""),
                        extraText: I18n.t("sysmonIo") + " R " + bodyRoot.diskReadMbps.toFixed(1) + " · W " + bodyRoot.diskWriteMbps.toFixed(1) + " MB/s",
                        detailTitle: bodyRoot.diskIsNvme ? "NVMe SSD" : bodyRoot.diskType,
                        color: bodyRoot.inkPrimary,
                        history: bodyRoot.diskIoHistory
                    };
                }

                x: Math.round(colIndex * (bodyRoot.tileW + bodyRoot.gridGap))
                y: Math.round(rowIndex * (bodyRoot.tileH + bodyRoot.gridGap))
                width: bodyRoot.tileW
                height: bodyRoot.tileH

                SmoothRect {
                    anchors.fill: parent
                    radius: tileRect.radius
                    color: tileMouse.containsMouse ? bodyRoot.glassTileHover : bodyRoot.glassTileBg
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Behavior on x {
                    enabled: !WidgetManager.isResizing
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on y {
                    enabled: !WidgetManager.isResizing
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on width {
                    enabled: !WidgetManager.isResizing
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on height {
                    enabled: !WidgetManager.isResizing
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }

                transform: Rotation {
                    id: tileRotation
                    origin.x: tileRect.width / 2
                    origin.y: tileRect.height / 2
                    axis { x: 0; y: 1; z: 0 }
                    angle: tileRect.isFlipped ? 180 : 0
                    Behavior on angle {
                        NumberAnimation { duration: 380; easing.type: Easing.InOutBack; easing.overshoot: 1.15 }
                    }
                }

                // FACE FRONTAL: Ícone + Rótulo + % + Subtexto + Sparkline + Barra (sempre todos presentes)
                Item {
                    id: frontFace
                    anchors.fill: parent
                    anchors.margins: tileRect.tilePad
                    visible: tileRotation.angle < 90

                    Item {
                        id: mTopRow
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: tileRect.isWideShort ? mWideSparkBox.left : parent.right
                        anchors.rightMargin: tileRect.isWideShort ? 8 : 0
                        height: tileRect.isShort ? 20 : 24

                        Row {
                            anchors.left: parent.left
                            anchors.right: mPctText.left
                            anchors.rightMargin: 4
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: tileRect.isShort ? 5 : 6

                            Item {
                                anchors.verticalCenter: parent.verticalCenter
                                width: mIconText.implicitWidth
                                height: mIconText.implicitHeight

                                Text {
                                    anchors.centerIn: parent
                                    anchors.verticalCenterOffset: 0.8
                                    text: tileRect.itemData.icon
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: mIconText.font.pixelSize
                                    color: Qt.rgba(0.0, 0.0, 0.0, 0.28)
                                }

                                Text {
                                    id: mIconText
                                    anchors.centerIn: parent
                                    text: tileRect.itemData.icon
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: tileRect.isShort ? 17 : 19
                                    color: Theme.accent
                                }
                            }

                            Text {
                                text: tileRect.isNarrow ? tileRect.itemData.shortLabel : tileRect.itemData.label
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: tileRect.isShort ? 11 : 13
                                color: bodyRoot.inkPrimary
                                elide: Text.ElideRight
                                width: Math.max(20, parent.width - mIconText.implicitWidth - (tileRect.isShort ? 5 : 6))
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        Text {
                            id: mPctText
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: bodyRoot.formatMetricPct(tileRect.itemData.pct)
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: tileRect.isShort ? 12 : 15
                            color: bodyRoot.inkPrimary
                        }
                    }

                    Text {
                        id: mSubText
                        anchors.top: mTopRow.bottom
                        anchors.topMargin: tileRect.isShort ? 1 : 2
                        anchors.left: parent.left
                        anchors.right: tileRect.isWideShort ? mWideSparkBox.left : parent.right
                        anchors.rightMargin: tileRect.isWideShort ? 8 : 0
                        text: tileRect.itemData.subText
                        font.family: "JetBrainsMono Nerd Font"
                        font.weight: Font.Medium
                        font.pixelSize: tileRect.isShort ? 9 : 10
                        color: bodyRoot.inkSecondary
                        elide: Text.ElideRight
                    }

                    Item {
                        id: mBarTrack
                        anchors.left: parent.left
                        anchors.right: tileRect.isWideShort ? mWideSparkBox.left : parent.right
                        anchors.rightMargin: tileRect.isWideShort ? 8 : 0
                        anchors.bottom: parent.bottom
                        height: tileRect.isShort ? 3 : 4
                        readonly property real trackRadius: height / 2

                        SmoothRect {
                            anchors.fill: parent
                            radius: mBarTrack.trackRadius
                            color: bodyRoot.trackBg
                        }

                        SmoothRect {
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            radius: mBarTrack.trackRadius
                            width: Math.max(parent.height, Math.round(parent.width * Math.max(0.0, Math.min(1.0, tileRect.itemData.barRatio))))
                            color: tileRect.statusColor
                            Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                            Behavior on color { ColorAnimation { duration: 220 } }
                        }
                    }

                    // Sparkline na lateral direita para tiles largos e baixos (1x4 curto)
                    Item {
                        id: mWideSparkBox
                        visible: tileRect.isWideShort
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        anchors.right: parent.right
                        width: Math.max(54, Math.round(parent.width * 0.42))

                        Canvas {
                            id: mWideSparkCanvas
                            x: 2
                            y: 2
                            width: Math.max(0, Math.round(parent.width - 4)) * 2
                            height: Math.max(0, Math.round(parent.height - 4)) * 2
                            scale: 0.5
                            transformOrigin: Item.TopLeft
                            renderTarget: Canvas.Image
                            antialiasing: true
                            smooth: true

                            property int repaintStamp: bodyRoot.historyTick
                            property color lineCol: tileRect.statusColor
                            property color themeRefCol: bodyRoot.inkPrimary
                            onRepaintStampChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onLineColChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onThemeRefColChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onWidthChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onHeightChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onVisibleChanged: if (visible && bodyRoot.cardContainer.visible) requestPaint()

                            onPaint: bodyRoot.paintSparkline(mWideSparkCanvas, tileRect.itemData.history, tileRect.statusColor, true)
                        }
                    }

                    // Sparkline empilhado flutuando limpo sobre o vidro entre o subtexto e a barra de progresso
                    Item {
                        visible: !tileRect.isWideShort
                        anchors.top: mSubText.bottom
                        anchors.topMargin: tileRect.isShort ? 2 : 5
                        anchors.bottom: mBarTrack.top
                        anchors.bottomMargin: tileRect.isShort ? 2 : 5
                        anchors.left: parent.left
                        anchors.right: parent.right

                        Canvas {
                            id: mSparkCanvas
                            x: tileRect.isShort ? 1 : 2
                            y: tileRect.isShort ? 1 : 2
                            width: Math.max(0, Math.round(parent.width - (tileRect.isShort ? 2 : 4))) * 2
                            height: Math.max(0, Math.round(parent.height - (tileRect.isShort ? 2 : 4))) * 2
                            scale: 0.5
                            transformOrigin: Item.TopLeft
                            renderTarget: Canvas.Image
                            antialiasing: true
                            smooth: true

                            property int repaintStamp: bodyRoot.historyTick
                            property color lineCol: tileRect.statusColor
                            property color themeRefCol: bodyRoot.inkPrimary
                            onRepaintStampChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onLineColChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onThemeRefColChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onWidthChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onHeightChanged: if (visible && bodyRoot.cardContainer.visible && bodyRoot.isWidgetVisible) requestPaint()
                            onVisibleChanged: if (visible && bodyRoot.cardContainer.visible) requestPaint()

                            onPaint: bodyRoot.paintSparkline(mSparkCanvas, tileRect.itemData.history, tileRect.statusColor, tileRect.isShort)
                        }
                    }
                }

                // FACE TRASEIRA: Detalhes do Hardware (Giro de Moeda, sempre disponível)
                Item {
                    id: backFace
                    anchors.fill: parent
                    anchors.margins: tileRect.tilePad
                    visible: tileRotation.angle >= 90
                    transform: Rotation {
                        origin.x: backFace.width / 2
                        origin.y: backFace.height / 2
                        axis { x: 0; y: 1; z: 0 }
                        angle: 180
                    }

                    Item {
                        anchors.fill: parent

                        Item {
                            id: bTopRow
                            width: parent.width
                            height: tileRect.isShort ? 20 : 24
                            anchors.top: parent.top

                            Row {
                                anchors.left: parent.left
                                anchors.right: bFlipHint.left
                                anchors.rightMargin: 4
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 6

                                Item {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: bIconText.implicitWidth
                                    height: bIconText.implicitHeight

                                    Text {
                                        anchors.centerIn: parent
                                        anchors.verticalCenterOffset: 0.8
                                        text: tileRect.itemData.icon
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: bIconText.font.pixelSize
                                        color: Qt.rgba(0.0, 0.0, 0.0, 0.28)
                                    }

                                    Text {
                                        id: bIconText
                                        anchors.centerIn: parent
                                        text: tileRect.itemData.icon
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: tileRect.isShort ? 17 : 19
                                        color: Theme.accent
                                    }
                                }

                                Text {
                                    text: tileRect.isNarrow ? tileRect.itemData.shortLabel : tileRect.itemData.label
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: tileRect.isShort ? 11 : 13
                                    color: bodyRoot.inkPrimary
                                    elide: Text.ElideRight
                                    width: Math.max(20, parent.width - bIconText.implicitWidth - 6)
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            Text {
                                id: bFlipHint
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: "󰑐"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: bodyRoot.inkSecondary
                            }
                        }

                        Column {
                            anchors.top: bTopRow.bottom
                            anchors.topMargin: tileRect.isShort ? 3 : 5
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            anchors.right: parent.right
                            spacing: tileRect.isShort ? 2 : 3

                            Text {
                                width: parent.width
                                text: tileRect.itemData.detailTitle
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: tileRect.isShort ? 9.5 : 10.5
                                color: bodyRoot.inkPrimary
                                elide: Text.ElideRight
                            }

                            Text {
                                width: parent.width
                                text: tileRect.itemData.subText
                                font.family: "JetBrainsMono Nerd Font"
                                font.weight: Font.Medium
                                font.pixelSize: tileRect.isShort ? 9 : 10
                                color: bodyRoot.inkSecondary
                                elide: Text.ElideRight
                            }

                            Text {
                                width: parent.width
                                text: tileRect.itemData.extraText
                                font.family: "JetBrainsMono Nerd Font"
                                font.weight: Font.Medium
                                font.pixelSize: tileRect.isShort ? 9 : 10
                                color: bodyRoot.inkPrimary
                                opacity: 0.90
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton
                    cursorShape: bodyRoot.isDragging ? Qt.ClosedHandCursor : (bodyRoot.isEditMode ? Qt.OpenHandCursor : Qt.PointingHandCursor)

                    property real pressStageX: 0
                    property real pressStageY: 0
                    property real lastStageX: 0
                    property real lastStageY: 0
                    property real startCardX: 0
                    property real startCardY: 0
                    property bool dragEngaged: false
                    property bool holdTriggered: false

                    Timer {
                        id: tileHoldTimer
                        interval: 400
                        repeat: false
                        onTriggered: {
                            if (tileMouse.pressed && !bodyRoot.isEditMode) {
                                tileMouse.holdTriggered = true;
                                tileMouse.dragEngaged = true;
                                tileMouse.pressStageX = tileMouse.lastStageX;
                                tileMouse.pressStageY = tileMouse.lastStageY;
                                tileMouse.startCardX = bodyRoot.cardContainer.x;
                                tileMouse.startCardY = bodyRoot.cardContainer.y;
                                bodyRoot.dragStateChanged(true);
                            }
                        }
                    }

                    onPressed: mouse => {
                        bodyRoot.editActivityRequested();
                        let pt = mapToItem(bodyRoot.dragStage, mouse.x, mouse.y);
                        pressStageX = pt.x;
                        pressStageY = pt.y;
                        lastStageX = pt.x;
                        lastStageY = pt.y;
                        startCardX = bodyRoot.cardContainer.x;
                        startCardY = bodyRoot.cardContainer.y;
                        dragEngaged = false;
                        holdTriggered = false;

                        if (bodyRoot.isEditMode) {
                            dragEngaged = true;
                            bodyRoot.dragStateChanged(true);
                        } else {
                            bodyRoot.dragStateChanged(false);
                            tileHoldTimer.restart();
                        }
                    }

                    onPositionChanged: mouse => {
                        if (!pressed) return;
                        bodyRoot.editActivityRequested();
                        let pt = mapToItem(bodyRoot.dragStage, mouse.x, mouse.y);
                        lastStageX = pt.x;
                        lastStageY = pt.y;

                        if (!bodyRoot.isEditMode && !dragEngaged) {
                            if (!tileHoldTimer.running) return;
                            let dist = Math.hypot(pt.x - pressStageX, pt.y - pressStageY);
                            if (dist > 8) {
                                tileHoldTimer.stop();
                                holdTriggered = true;
                                dragEngaged = true;
                                bodyRoot.dragStateChanged(true);
                            } else {
                                return;
                            }
                        }

                        if (!bodyRoot.isDragging) return;
                        let rawX = startCardX + (pt.x - pressStageX);
                        let rawY = startCardY + (pt.y - pressStageY);
                        WidgetManager.setWidgetPosition(bodyRoot.widgetId, rawX, rawY, false);
                    }

                    onReleased: {
                        bodyRoot.editActivityRequested();
                        tileHoldTimer.stop();

                        if (dragEngaged || holdTriggered || bodyRoot.isDragging) {
                            dragEngaged = false;
                            holdTriggered = false;
                            bodyRoot.dragFinished();
                            return;
                        }

                        if (tileRect.metricKey === "gpu" && bodyRoot.gpuMissingTools) {
                            bodyRoot.gpuInstallRequested();
                            return;
                        }
                        bodyRoot.tileFlipRequested(tileRect.metricKey);
                    }

                    onCanceled: {
                        bodyRoot.editActivityRequested();
                        tileHoldTimer.stop();
                        dragEngaged = false;
                        holdTriggered = false;
                        bodyRoot.dragFinished();
                    }
                }
            }
        }
    }
}
