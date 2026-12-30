import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import ".."
import "../i18n"
import "../components"

PanelWindow {
    id: root

    // Janela transparente ocupando a área do monitor apenas visualmente no desktop;
    // a máscara de entrada restringe interações exclusivamente ao card ativo (ou área total durante arraste/redimensionamento).
    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    color: "transparent"

    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "qs-widget"
    WlrLayershell.layer: WlrLayer.Bottom
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    property var targetScreen: null
    readonly property bool isPrimaryInstance: {
        if (!targetScreen) return true;
        let screens = Quickshell.screens;
        return screens && screens.length > 0 && targetScreen.name === screens[0].name;
    }
    readonly property bool isMetricsHost: {
        if (!targetScreen) return true;
        if (WidgetManager.preferredMonitorName.length > 0) {
            return targetScreen.name === WidgetManager.preferredMonitorName;
        }
        return isPrimaryInstance;
    }

    readonly property bool isPinned: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.isWidgetPinned(root.widgetId);
    }

    screen: {
        if (root.targetScreen) return root.targetScreen;
        let screens = Quickshell.screens;
        if (!screens || screens.length === 0) return null;
        if (WidgetManager.preferredMonitorName.length > 0) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i].name === WidgetManager.preferredMonitorName) return screens[i];
            }
        }
        for (let i = 0; i < screens.length; i++) {
            if (screens[i].name === "eDP-1") return screens[i];
        }
        return screens[0];
    }

    onWidthChanged: if (root.isMetricsHost && visible && width >= 640 && height >= 480) WidgetManager.updateScreenMetrics(width, height)
    onHeightChanged: if (root.isMetricsHost && visible && width >= 640 && height >= 480) WidgetManager.updateScreenMetrics(width, height)

    visible: isWidgetVisible || cardContainer.opacity > 0.005

    mask: Region {
        item: (!root.isWidgetVisible)
            ? emptyMaskItem
            : ((root.isDragging || root.isResizing) ? dragStage : widgetMaskRect)
    }

    readonly property string widgetId: "sysmon"

    readonly property var widgetState: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.getWidgetState(widgetId);
    }
    readonly property var widgetSize: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.getWidgetSize(widgetId);
    }
    readonly property bool isWidgetVisible: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.isReady && WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled(widgetId) && !WidgetManager.gameModeEnabled;
    }

    onIsWidgetVisibleChanged: {
        if (!isWidgetVisible) {
            isEditMode = false;
            isDragging = false;
            isResizing = false;
            unflipAllTiles();
            if (typeof holdEditTimer !== "undefined") holdEditTimer.stop();
            if (typeof editInactivityTimer !== "undefined") editInactivityTimer.stop();
            if (typeof tileUnflipTimer !== "undefined") tileUnflipTimer.stop();
        }
    }

    property bool isEditMode: false
    property bool isDragging: false
    property bool isResizing: false

    onIsDraggingChanged: {
        WidgetManager.isDragging = isDragging;
        if (!isDragging) {
            WidgetManager.clearGuideLines();
        }
    }
    onIsResizingChanged: {
        WidgetManager.isResizing = isResizing;
        if (!isResizing) {
            WidgetManager.clearGuideLines();
        }
    }

    property bool hasTelemetry: false
    property int historyTick: 0
    readonly property int maxHistory: 28

    onIsEditModeChanged: {
        if (isEditMode) {
            if (cardContainer && cardContainer.isPointerOverWidget) {
                editInactivityTimer.stop();
            } else {
                editInactivityTimer.restart();
            }
        } else {
            editInactivityTimer.stop();
            isDragging = false;
            isResizing = false;
        }
    }

    function registerEditActivity(): void {
        if (!root.isEditMode) return;
        if (cardContainer && cardContainer.isPointerOverWidget) {
            editInactivityTimer.stop();
        } else {
            editInactivityTimer.restart();
        }
    }

    Timer {
        id: editInactivityTimer
        interval: 5000
        repeat: false
        onTriggered: {
            if (root.isDragging || root.isResizing || dragArea.pressed
                || (cardContainer && cardContainer.isPointerOverWidget)) {
                editInactivityTimer.stop();
                return;
            }
            root.isEditMode = false;
            root.isDragging = false;
            root.isResizing = false;
            root.saveState();
        }
    }

    readonly property var flippedMap: WidgetManager.sysmonFlippedMap
    readonly property int flippedVersion: WidgetManager.sysmonFlippedVersion

    function toggleTileFlip(key): void {
        if (!key) return;
        let isNowFlipped = WidgetManager.toggleSysmonTileFlip(key);
        if (isNowFlipped) {
            if (cardContainer && cardContainer.isPointerOverWidget) {
                tileUnflipTimer.stop();
            } else {
                tileUnflipTimer.restart();
            }
        } else if (!hasAnyFlippedTile()) {
            tileUnflipTimer.stop();
        }
    }

    function hasAnyFlippedTile(): bool {
        return WidgetManager.hasAnySysmonFlippedTile();
    }

    function unflipAllTiles(): void {
        WidgetManager.unflipAllSysmonTiles();
        tileUnflipTimer.stop();
    }

    Timer {
        id: tileUnflipTimer
        interval: 10000
        repeat: false
        onTriggered: {
            if (cardContainer && cardContainer.isPointerOverWidget) {
                tileUnflipTimer.stop();
                return;
            }
            root.unflipAllTiles();
        }
    }

    property real cpuPct: 0.0
    property real cpuFreqGhz: 0.0
    property real cpuTempC: 0.0
    property int cpuCores: 8
    property string cpuModel: "CPU"

    property real gpuPct: 0.0
    property int gpuFreqMhz: 0
    property int gpuMaxFreqMhz: 1100
    property string gpuName: "GPU"
    property bool gpuMissingTools: false
    property string gpuMissingReason: ""
    property string gpuInstallPackages: ""

    onIsWidgetVisibleChanged: {
        if (root.isPrimaryInstance && root.isWidgetVisible && root.gpuMissingTools) {
            WidgetManager.maybeAutoInstallGpuTools(false);
        }
    }

    onGpuMissingToolsChanged: {
        if (root.isPrimaryInstance && root.isWidgetVisible && root.gpuMissingTools) {
            WidgetManager.maybeAutoInstallGpuTools(false);
        }
    }

    property real ramPct: 0.0
    property real ramUsedGb: 0.0
    property real ramTotalGb: 0.0
    property real swapUsedGb: 0.0
    property real swapTotalGb: 0.0

    property string diskType: "SSD"
    property bool diskIsNvme: false
    property bool diskRotational: false
    property real diskPct: 0.0
    property real diskUsedGb: 0.0
    property real diskTotalGb: 0.0
    property real diskTempC: 0.0
    property real diskReadMbps: 0.0
    property real diskWriteMbps: 0.0
    property real peakDiskIoMbps: 10.0

    property var cpuHistory: []
    property var gpuHistory: []
    property var ramHistory: []
    property var diskIoHistory: []

    readonly property real targetCardWidth: widgetSize.w
    readonly property real targetCardHeight: widgetSize.h

    readonly property var safePos: {
        let _v = WidgetManager.stateVersion;
        let _rt = WidgetManager.reservedTop;
        let _gt = WidgetManager.gapsOutTop;
        let effW = (root.visible && root.width >= 640) ? root.width : WidgetManager.screenWidth;
        let effH = (root.visible && root.height >= 480) ? root.height : WidgetManager.screenHeight;
        return WidgetManager.computeWidgetXY(widgetId, effW, effH);
    }
    readonly property real effectiveX: safePos.x
    readonly property real effectiveY: safePos.y

    function pushHistory(arr, value): var {
        let next = arr.slice();
        next.push(Math.max(0, Math.min(100, value)));
        if (next.length > maxHistory) {
            next.shift();
        }
        return next;
    }

    function applyTelemetryJson(line): void {
        let trimmed = line ? line.trim() : "";
        if (trimmed.length === 0) return;
        try {
            let d = JSON.parse(trimmed);
            if (d.cpu) {
                cpuPct = Number(d.cpu.pct || 0);
                cpuFreqGhz = Number(d.cpu.freqGhz || 0);
                cpuTempC = Number(d.cpu.tempC || 0);
                cpuCores = Number(d.cpu.cores || 8);
                if (d.cpu.model) cpuModel = String(d.cpu.model);
                cpuHistory = pushHistory(cpuHistory, cpuPct);
            }
            if (d.gpu) {
                gpuPct = Number(d.gpu.pct || 0);
                gpuFreqMhz = Number(d.gpu.freqMhz || 0);
                gpuMaxFreqMhz = Number(d.gpu.maxFreqMhz || 1100);
                if (d.gpu.name) gpuName = String(d.gpu.name);
                gpuMissingTools = Boolean(d.gpu.missingTools);
                gpuMissingReason = String(d.gpu.missingReason || "");
                gpuInstallPackages = String(d.gpu.installPackages || "");
                gpuHistory = pushHistory(gpuHistory, gpuPct);
            }
            if (d.ram) {
                ramPct = Number(d.ram.pct || 0);
                ramUsedGb = Number(d.ram.usedGb || 0);
                ramTotalGb = Number(d.ram.totalGb || 0);
                swapUsedGb = Number(d.ram.swapUsedGb || 0);
                swapTotalGb = Number(d.ram.swapTotalGb || 0);
                ramHistory = pushHistory(ramHistory, ramPct);
            }
            if (d.disk) {
                if (d.disk.type) diskType = String(d.disk.type);
                diskIsNvme = Boolean(d.disk.isNvme);
                diskRotational = Boolean(d.disk.rotational);
                diskPct = Number(d.disk.pct || 0);
                diskUsedGb = Number(d.disk.usedGb || 0);
                diskTotalGb = Number(d.disk.totalGb || 0);
                diskTempC = Number(d.disk.tempC || 0);
                diskReadMbps = Number(d.disk.readMbps || 0);
                diskWriteMbps = Number(d.disk.writeMbps || 0);

                let totalIo = diskReadMbps + diskWriteMbps;
                if (totalIo > peakDiskIoMbps) {
                    peakDiskIoMbps = totalIo;
                } else {
                    peakDiskIoMbps = Math.max(8.0, peakDiskIoMbps * 0.97 + totalIo * 0.03);
                }
                let scaledIo = (peakDiskIoMbps > 0) ? Math.min(100, (totalIo / peakDiskIoMbps) * 100.0) : 0;
                diskIoHistory = pushHistory(diskIoHistory, scaledIo);
            }
            hasTelemetry = true;
            historyTick += 1;
        } catch (e) {
            console.warn("SystemMonitorWidget: JSON parse error:", e);
        }
    }

    function saveState(): void {
        WidgetManager.saveState();
    }

    Connections {
        target: WidgetManager
        function onLastSysmonJsonChanged() {
            if (root.isWidgetVisible && WidgetManager.lastSysmonJson.length > 0) {
                root.applyTelemetryJson(WidgetManager.lastSysmonJson);
            }
        }
    }

    Component.onCompleted: {
        if (WidgetManager.lastSysmonJson.length > 0) {
            root.applyTelemetryJson(WidgetManager.lastSysmonJson);
        }
    }

    Variants {
        model: root.isPrimaryInstance ? [1] : []
        delegate: Scope {
            required property var modelData
            IpcHandler {
                target: "sysmon"

                function toggle(): void {
                    if (root.isWidgetVisible) {
                        WidgetManager.removeWidget(root.widgetId);
                    } else {
                        if (!WidgetManager.widgetsEnabled) {
                            WidgetManager.setWidgetsEnabled(true);
                        }
                        WidgetManager.insertWidget(root.widgetId);
                    }
                }

                function open(): void {
                    if (!WidgetManager.widgetsEnabled) {
                        WidgetManager.setWidgetsEnabled(true);
                    }
                    WidgetManager.insertWidget(root.widgetId);
                }

                function close(): void {
                    WidgetManager.removeWidget(root.widgetId);
                }

                function setSize(w: int, h: int): bool {
                    return WidgetManager.setWidgetSize(root.widgetId, w, h, true);
                }

                function setLayout(mode: string): void {
                    WidgetManager.setWidgetLayout(root.widgetId, mode, true);
                }

                function resetPosition(): void {
                    WidgetManager.resetWidgetPosition(root.widgetId);
                }

                function setEditMode(enable: bool): void {
                    root.isEditMode = enable;
                }

                function toggleEditMode(): void {
                    root.isEditMode = !root.isEditMode;
                }

                function activity(): void {
                    root.registerEditActivity();
                }

                function flip(key: string): void {
                    root.toggleTileFlip(key);
                }

                function unflipAll(): void {
                    root.unflipAllTiles();
                }

                function status(): string {
                    return JSON.stringify({
                        visible: root.isWidgetVisible,
                        globalEnabled: WidgetManager.widgetsEnabled,
                        widgetEnabled: WidgetManager.isWidgetEnabled(root.widgetId),
                        editMode: root.isEditMode,
                        dragging: root.isDragging,
                        resizing: root.isResizing,
                        pointerOver: Boolean(cardContainer && cardContainer.isPointerOverWidget),
                        timerRunning: editInactivityTimer.running,
                        unflipTimerRunning: tileUnflipTimer.running,
                        flippedMap: root.flippedMap,
                        w: Math.round(root.targetCardWidth),
                        h: Math.round(root.targetCardHeight),
                        maxW: WidgetManager.maxWidgetWidth,
                        maxH: WidgetManager.maxWidgetHeight,
                        x: Math.round(root.effectiveX),
                        y: Math.round(root.effectiveY)
                    });
                }
            }
        }
    }

    Item {
        id: emptyMaskItem
        width: 0
        height: 0
    }

    Item {
        id: widgetMaskRect
        x: cardContainer.x
        y: cardContainer.y
        width: cardContainer.width
        height: cardContainer.height
    }

    Item {
        id: dragStage
        anchors.fill: parent

        AlignmentGuides {}

        GlassOuterShadow {
            anchors.fill: cardContainer
            active: cardContainer.opacity > 0.05
            radius: cardContainer.radius
            opacity: cardContainer.opacity
            scale: cardContainer.scale
            z: -1
        }

        Item {
            id: cardContainer

            x: Math.round(root.effectiveX)
            y: Math.round(root.effectiveY)
            width: Math.round(root.targetCardWidth)
            height: Math.round(root.targetCardHeight)

            readonly property real radius: 18
            readonly property bool isPointerOverWidget: cardHover.hovered
                || dragArea.containsMouse
                || editMouse.containsMouse
                || root.isDragging
                || root.isResizing

            onIsPointerOverWidgetChanged: {
                if (root.isEditMode) {
                    if (isPointerOverWidget) {
                        editInactivityTimer.stop();
                    } else {
                        editInactivityTimer.restart();
                    }
                }
                if (isPointerOverWidget) {
                    tileUnflipTimer.stop();
                } else if (root.hasAnyFlippedTile()) {
                    tileUnflipTimer.restart();
                }
            }

            opacity: (!root.isWidgetVisible) ? 0.0 : 1.0
            visible: opacity > 0.01
            scale: root.isWidgetVisible ? 1.0 : 0.95
            transformOrigin: Item.Center

            Behavior on opacity { NumberAnimation { duration: 250; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
            Behavior on width {
                enabled: root.isWidgetVisible && cardContainer.opacity > 0.05 && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on height {
                enabled: root.isWidgetVisible && cardContainer.opacity > 0.05 && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on x {
                enabled: root.isWidgetVisible && cardContainer.opacity > 0.05 && !root.isDragging && !WidgetManager.isDragging && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on y {
                enabled: root.isWidgetVisible && cardContainer.opacity > 0.05 && !root.isDragging && !WidgetManager.isDragging && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }

            SmoothRect {
                anchors.fill: parent
                radius: cardContainer.radius
                color: Theme.isBarTranslucent ? "transparent" : Theme.bg
                borderWidth: root.isEditMode ? 1.5 : 0
                borderColor: (root.isEditMode || root.isDragging || root.isResizing) ? Theme.accent : "transparent"
                z: -2
                Behavior on color { ColorAnimation { duration: 150 } }
                Behavior on borderColor { ColorAnimation { duration: 150 } }
            }

            LiquidGlassOverlay {
                active: Theme.isBarTranslucent
                radius: cardContainer.radius
                showRim: false
                showGradient: true
                z: -1
            }

            HoverHandler {
                id: cardHover
                onHoveredChanged: root.registerEditActivity()
            }

            MouseArea {
                id: dragArea
                anchors.fill: parent
                enabled: true
                visible: true
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton
                cursorShape: !root.isEditMode ? Qt.ArrowCursor : (root.isDragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor)

                property real startMouseX: 0
                property real startMouseY: 0
                property real lastMouseX: 0
                property real lastMouseY: 0
                property real startCardX: 0
                property real startCardY: 0

                Timer {
                    id: holdEditTimer
                    interval: 500
                    repeat: false
                    onTriggered: {
                        if (dragArea.pressed && !root.isEditMode) {
                            root.isEditMode = true;
                            dragArea.startMouseX = dragArea.lastMouseX;
                            dragArea.startMouseY = dragArea.lastMouseY;
                            dragArea.startCardX = cardContainer.x;
                            dragArea.startCardY = cardContainer.y;
                            root.isDragging = true;
                        }
                    }
                }

                onPressed: mouse => {
                    root.registerEditActivity();
                    let pt = mapToItem(dragStage, mouse.x, mouse.y);
                    startMouseX = pt.x;
                    startMouseY = pt.y;
                    lastMouseX = pt.x;
                    lastMouseY = pt.y;

                    if (root.isEditMode) {
                        startCardX = cardContainer.x;
                        startCardY = cardContainer.y;
                        root.isDragging = true;
                    } else {
                        root.isDragging = false;
                        holdEditTimer.restart();
                    }
                }

                onPositionChanged: mouse => {
                    if (!pressed) return;
                    root.registerEditActivity();
                    let pt = mapToItem(dragStage, mouse.x, mouse.y);
                    lastMouseX = pt.x;
                    lastMouseY = pt.y;

                    if (!root.isEditMode) {
                        if (holdEditTimer.running && Math.hypot(pt.x - startMouseX, pt.y - startMouseY) > 8) {
                            holdEditTimer.stop();
                        }
                        return;
                    }

                    if (!root.isDragging) return;
                    let rawX = startCardX + (pt.x - startMouseX);
                    let rawY = startCardY + (pt.y - startMouseY);
                    WidgetManager.setWidgetPosition(root.widgetId, rawX, rawY, false);
                }

                onReleased: {
                    root.registerEditActivity();
                    holdEditTimer.stop();
                    if (root.isDragging) {
                        root.isDragging = false;
                        root.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }

                onCanceled: {
                    root.registerEditActivity();
                    holdEditTimer.stop();
                    if (root.isDragging) {
                        root.isDragging = false;
                        root.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }
            }

            SystemMonitorBody {
                anchors.fill: parent
                widgetId: root.widgetId
                dragStage: dragStage
                cardContainer: cardContainer
                isWidgetVisible: root.isWidgetVisible
                isEditMode: root.isEditMode
                isDragging: root.isDragging
                flippedMap: root.flippedMap
                flippedVersion: root.flippedVersion
                cpuPct: root.cpuPct
                cpuFreqGhz: root.cpuFreqGhz
                cpuTempC: root.cpuTempC
                cpuCores: root.cpuCores
                cpuModel: root.cpuModel
                gpuPct: root.gpuPct
                gpuFreqMhz: root.gpuFreqMhz
                gpuMaxFreqMhz: root.gpuMaxFreqMhz
                gpuName: root.gpuName
                gpuMissingTools: root.gpuMissingTools
                gpuInstallPackages: root.gpuInstallPackages
                onGpuInstallRequested: WidgetManager.maybeAutoInstallGpuTools(true)
                ramPct: root.ramPct
                ramUsedGb: root.ramUsedGb
                ramTotalGb: root.ramTotalGb
                swapUsedGb: root.swapUsedGb
                swapTotalGb: root.swapTotalGb
                diskType: root.diskType
                diskIsNvme: root.diskIsNvme
                diskRotational: root.diskRotational
                diskPct: root.diskPct
                diskUsedGb: root.diskUsedGb
                diskTotalGb: root.diskTotalGb
                diskTempC: root.diskTempC
                diskReadMbps: root.diskReadMbps
                diskWriteMbps: root.diskWriteMbps
                cpuHistory: root.cpuHistory
                gpuHistory: root.gpuHistory
                ramHistory: root.ramHistory
                diskIoHistory: root.diskIoHistory
                historyTick: root.historyTick

                onEditActivityRequested: root.registerEditActivity()
                onTileFlipRequested: metricKey => root.toggleTileFlip(metricKey)
                onDragStateChanged: dragging => {
                    if (dragging && !root.isEditMode) root.isEditMode = true;
                    root.isDragging = dragging;
                }
                onDragFinished: {
                    if (root.isDragging) {
                        root.isDragging = false;
                        root.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }
            }

            // Botão de Fixação (Pin) visível EXCLUSIVAMENTE no Modo Game Bar
            Item {
                id: pinBtnItem
                width: 24
                height: 24
                anchors.top: parent.top
                anchors.right: editBtnItem.left
                anchors.topMargin: 2
                anchors.rightMargin: 2
                z: 36
                visible: WidgetManager.overlayActive

                SmoothRect {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: 10
                    color: root.isPinned
                        ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16))
                        : (pinMouse.containsMouse ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)) : "transparent")
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: root.isPinned ? "󰐃" : "󰤱"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.fg
                    opacity: root.isPinned ? 1.0 : (pinMouse.containsMouse ? 0.90 : 0.65)
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }

                MouseArea {
                    id: pinMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton
                    onClicked: WidgetManager.toggleWidgetPin(root.widgetId)
                }
            }

            // Botão discreto de Modo de Edição no canto superior direito
            Item {
                id: editBtnItem
                width: 24
                height: 24
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 2
                anchors.rightMargin: 4
                z: 35

                opacity: (root.isEditMode || editMouse.containsMouse) ? 1.0 : (cardContainer.isPointerOverWidget ? 0.35 : 0.0)
                Behavior on opacity { NumberAnimation { duration: 150 } }

                SmoothRect {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: 10
                    color: root.isEditMode
                        ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16))
                        : (editMouse.containsMouse ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)) : "transparent")
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: root.isEditMode ? "󰄬" : "󰏫"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.fg
                    opacity: (root.isEditMode || editMouse.containsMouse) ? 1.0 : 0.78
                }

                MouseArea {
                    id: editMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton
                    onClicked: {
                        holdEditTimer.stop();
                        root.isEditMode = !root.isEditMode;
                        if (!root.isEditMode) {
                            root.isDragging = false;
                            root.isResizing = false;
                            root.saveState();
                        }
                    }
                    onPositionChanged: root.registerEditActivity()
                }
            }

            // 4 Cantos Expansíveis Contínuos (máx. 728x460)
            WidgetResizeCorner {
                corner: "topLeft"
                anchors.top: parent.top
                anchors.left: parent.left
                dragStage: dragStage
                targetCard: cardContainer
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: cardContainer.isPointerOverWidget
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    root.saveState();
                }
            }

            WidgetResizeCorner {
                corner: "topRight"
                anchors.top: parent.top
                anchors.right: parent.right
                dragStage: dragStage
                targetCard: cardContainer
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: cardContainer.isPointerOverWidget
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    root.saveState();
                }
            }

            WidgetResizeCorner {
                corner: "bottomLeft"
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                dragStage: dragStage
                targetCard: cardContainer
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: cardContainer.isPointerOverWidget
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    root.saveState();
                }
            }

            WidgetResizeCorner {
                corner: "bottomRight"
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                dragStage: dragStage
                targetCard: cardContainer
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: cardContainer.isPointerOverWidget
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    root.saveState();
                }
            }
        }
    }
}
