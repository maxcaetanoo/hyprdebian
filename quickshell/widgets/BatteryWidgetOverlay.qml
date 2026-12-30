import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import ".."
import "../i18n"
import "../components"

PanelWindow {
    id: root

    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    color: "transparent"

    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "qs-gamebar"
    WlrLayershell.layer: WidgetManager.overlayActive ? WlrLayer.Overlay : WlrLayer.Top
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

    onWidthChanged: if (root.isMetricsHost && root.shouldShowContent && width >= 640 && height >= 480) WidgetManager.updateScreenMetrics(width, height)
    onHeightChanged: if (root.isMetricsHost && root.shouldShowContent && width >= 640 && height >= 480) WidgetManager.updateScreenMetrics(width, height)

    readonly property bool shouldShowContent: root.isWidgetVisible
        && (root.isPinned || WidgetManager.overlayActive)
        && (WidgetManager.overlayActive || (WidgetManager.pinnedRevealed && (WidgetManager.activeChosenWidgetId === "" || WidgetManager.activeChosenWidgetId === root.widgetId)))
    property bool hasEnteredFrame: false

    Timer {
        id: revealFallbackTimer
        interval: 120
        repeat: false
        onTriggered: {
            if (root.shouldShowContent) root.hasEnteredFrame = true;
        }
    }

    onShouldShowContentChanged: {
        if (shouldShowContent) {
            hasEnteredFrame = false;
            if (WidgetManager.lastBatteryJson.length > 0) {
                root.applyBatteryJson(WidgetManager.lastBatteryJson);
            }
            WidgetManager.refreshSharedBattery();
            revealFallbackTimer.restart();
        } else {
            revealFallbackTimer.stop();
            hasEnteredFrame = false;
        }
    }

    Component.onCompleted: {
        if (WidgetManager.lastBatteryJson.length > 0) {
            root.applyBatteryJson(WidgetManager.lastBatteryJson);
        }
        if (root.shouldShowContent) {
            revealFallbackTimer.restart();
        }
    }

    visible: root.shouldShowContent || cardContainer.opacity > 0.01

    mask: Region {
        item: (!root.shouldShowContent)
            ? emptyMaskItem
            : ((root.isDragging || root.isResizing) ? dragStage : widgetMaskRect)
    }

    readonly property string widgetId: "battery"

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
        return WidgetManager.isReady && WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled(widgetId);
    }

    onIsWidgetVisibleChanged: {
        if (!isWidgetVisible) {
            isEditMode = false;
            isDragging = false;
            isResizing = false;
            if (typeof holdEditTimer !== "undefined") holdEditTimer.stop();
            if (typeof editInactivityTimer !== "undefined") editInactivityTimer.stop();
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

    property var systemData: ({ hasBattery: true, percent: 100, charging: false, full: false, ac: false, status: "Unknown", cells: [] })
    property var deviceList: []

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

    function applyBatteryJson(line): void {
        let trimmed = line ? line.trim() : "";
        if (trimmed.length === 0) return;
        try {
            let parsed = JSON.parse(trimmed);
            if (parsed.system) {
                root.systemData = parsed.system;
            }
            if (Array.isArray(parsed.devices)) {
                root.deviceList = parsed.devices;
            }
        } catch (e) {
            // ignore incomplete payload
        }
    }

    function saveState(): void {
        WidgetManager.saveState();
    }

    Connections {
        target: WidgetManager
        function onLastBatteryJsonChanged() {
            if (root.shouldShowContent && WidgetManager.lastBatteryJson.length > 0) {
                root.applyBatteryJson(WidgetManager.lastBatteryJson);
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
                if (!WidgetManager.overlayActive) {
                    WidgetManager.setHoveredPinnedWidget(root.widgetId, isPointerOverWidget);
                }
            }

            opacity: (root.shouldShowContent && root.hasEnteredFrame) ? 1.0 : 0.0
            scale: (root.shouldShowContent && root.hasEnteredFrame) ? 1.0 : 0.92
            transformOrigin: Item.Center

            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on scale {
                NumberAnimation {
                    duration: (root.shouldShowContent && root.hasEnteredFrame) ? 240 : 160
                    easing.type: (root.shouldShowContent && root.hasEnteredFrame) ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.12
                }
            }
            Behavior on width {
                enabled: root.visible && cardContainer.opacity > 0.05 && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on height {
                enabled: root.visible && cardContainer.opacity > 0.05 && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on x {
                enabled: root.visible && cardContainer.opacity > 0.05 && !root.isDragging && !WidgetManager.isDragging && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on y {
                enabled: root.visible && cardContainer.opacity > 0.05 && !root.isDragging && !WidgetManager.isDragging && !root.isResizing && !WidgetManager.isResizing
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

            BatteryWidgetBody {
                anchors.fill: parent
                widgetId: root.widgetId
                dragStage: dragStage
                cardContainer: cardContainer
                isWidgetVisible: root.shouldShowContent
                isEditMode: root.isEditMode
                isDragging: root.isDragging
                systemData: root.systemData
                deviceList: root.deviceList
                onEditActivityRequested: root.registerEditActivity()
                onRefreshRequested: WidgetManager.refreshSharedBattery()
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
                    text: root.isPinned ? "\udb81\udc03" : "\udb82\udd31"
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
                    text: root.isEditMode ? "\udb80\udd2c" : "\udb80\udfeb"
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

            // 4 Cantos Expansíveis Contínuos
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
