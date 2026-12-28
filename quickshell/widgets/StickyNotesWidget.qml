import QtQuick
import QtQuick.Layouts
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
    WlrLayershell.layer: WlrLayer.Bottom
    property bool isReleasingFocus: false
    property bool isPromotingFocus: false
    readonly property bool needsKeyboardFocus: root.isWidgetVisible
        && !root.isReleasingFocus
        && Boolean(padBody && (padBody.isKeyboardRequested || padBody.hasPendingDelete))

    WlrLayershell.keyboardFocus: root.needsKeyboardFocus
        ? (root.isPromotingFocus ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand)
        : WlrKeyboardFocus.None

    onNeedsKeyboardFocusChanged: {
        if (root.needsKeyboardFocus) {
            root.isPromotingFocus = true;
            focusPromotePulse.restart();
            Qt.callLater(() => {
                if (padBody) padBody.ensureRequestedKeyboardFocus();
            });
        } else {
            focusPromotePulse.stop();
            root.isPromotingFocus = false;
        }
    }

    Connections {
        target: emptyMaskItem.Window.window
        ignoreUnknownSignals: true
        function onActiveChanged() {
            let win = emptyMaskItem.Window.window;
            if (win && !win.active && !root.isPromotingFocus && root.needsKeyboardFocus && padBody) {
                padBody.clearTypingFocus();
            }
        }
    }

    Timer {
        id: focusReleasePulse
        interval: 80
        repeat: false
        onTriggered: root.isReleasingFocus = false
    }

    Timer {
        id: focusPromotePulse
        interval: 60
        repeat: false
        onTriggered: root.isPromotingFocus = false
    }

    readonly property string widgetId: "notes"

    readonly property bool isPinned: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.isWidgetPinned(root.widgetId);
    }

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
        return WidgetManager.isReady && StickyNotesStore.isLoaded && WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled(widgetId) && !WidgetManager.gameModeEnabled;
    }

    readonly property var activeNote: StickyNotesStore.activePadNote
    readonly property var activePalette: StickyNotesStore.getPaperPalette(activeNote ? activeNote.paperColor : "color3")
    readonly property var tearGhostSpec: StickyNotesStore.getDetachedSize(activeNote)
    readonly property var padPages: StickyNotesStore.padPages

    property bool isEditMode: false
    property bool isDragging: false
    property bool isResizing: false
    property bool isTearingOff: false
    property real tearGhostX: 0
    property real tearGhostY: 0
    property bool isHoldPressing: false
    property real holdStartMouseX: 0
    property real holdStartMouseY: 0
    property real holdLastMouseX: 0
    property real holdLastMouseY: 0
    property real holdStartCardX: 0
    property real holdStartCardY: 0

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
            : ((root.isDragging || root.isResizing || root.isTearingOff || (padBody && padBody.hasPendingDelete)) ? dragStage : widgetMaskRect)
    }

    onIsWidgetVisibleChanged: {
        if (!isWidgetVisible) {
            isEditMode = false;
            isDragging = false;
            isResizing = false;
            isTearingOff = false;
            if (padBody) {
                padBody.clearPendingDelete();
                padBody.clearTypingFocus();
            }
            if (StickyNotesStore.isLoaded) {
                StickyNotesStore.pruneEmptyGenericPadTabs("", "", true);
            }
            holdEditTimer.stop();
            editInactivityTimer.stop();
        }
    }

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

    onIsEditModeChanged: {
        if (isEditMode) {
            if (padBody) padBody.clearTypingFocus();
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

    function beginPadHold(sourceItem, mx, my): void {
        let pt = dragStage.mapFromItem(sourceItem, mx, my);
        root.holdStartMouseX = pt.x;
        root.holdStartMouseY = pt.y;
        root.holdLastMouseX = pt.x;
        root.holdLastMouseY = pt.y;
        root.isHoldPressing = true;
        if (root.isEditMode) {
            root.holdStartCardX = cardContainer.x;
            root.holdStartCardY = cardContainer.y;
            root.isDragging = true;
        } else {
            holdEditTimer.restart();
        }
    }

    function updatePadHold(sourceItem, mx, my): void {
        if (!root.isHoldPressing) return;
        let pt = dragStage.mapFromItem(sourceItem, mx, my);
        root.holdLastMouseX = pt.x;
        root.holdLastMouseY = pt.y;

        if (!root.isEditMode) {
            if (holdEditTimer.running && Math.hypot(pt.x - root.holdStartMouseX, pt.y - root.holdStartMouseY) > 10) {
                holdEditTimer.stop();
            }
            return;
        }

        if (!root.isDragging) return;
        let rawX = root.holdStartCardX + (pt.x - root.holdStartMouseX);
        let rawY = root.holdStartCardY + (pt.y - root.holdStartMouseY);
        WidgetManager.setWidgetPosition(root.widgetId, rawX, rawY, false);
    }

    function endPadHold(): void {
        root.isHoldPressing = false;
        holdEditTimer.stop();
        if (root.isDragging) {
            root.isDragging = false;
            root.saveState();
        }
        WidgetManager.clearGuideLines();
    }

    function saveState(): void {
        WidgetManager.saveState();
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

    Variants {
        model: root.isPrimaryInstance ? [1] : []
        delegate: Scope {
            required property var modelData
            IpcHandler {
                target: "notesWidget"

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

                function addPage(colorId: string): string {
                    return StickyNotesStore.addPadPage(colorId || "");
                }

                function detachCurrent(): bool {
                    let cur = StickyNotesStore.activePadNote;
                    if (!cur) return false;
                    return StickyNotesStore.detachPage(cur.id, -1, -1);
                }

                function resetPosition(): void {
                    WidgetManager.resetWidgetPosition(root.widgetId);
                }

                function status(): string {
                    return JSON.stringify({
                        visible: root.isWidgetVisible,
                        w: Math.round(root.targetCardWidth),
                        h: Math.round(root.targetCardHeight),
                        maxW: WidgetManager.maxWidgetWidth,
                        maxH: WidgetManager.maxWidgetHeight,
                        editMode: root.isEditMode,
                        padPages: StickyNotesStore.padPages.length,
                        detachedPages: StickyNotesStore.detachedPages.length,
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
        height: cardContainer.height + (root.padPages.length > 1 ? 8 : 0)
    }

    Item {
        id: dragStage
        anchors.fill: parent

        AlignmentGuides {}

        // Captura clique fora do card para cancelar confirmação de exclusão de aba
        MouseArea {
            id: cancelOutsideDeleteMouse
            anchors.fill: parent
            z: 0
            visible: Boolean(padBody && padBody.hasPendingDelete)
            enabled: visible
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPressed: if (padBody) padBody.clearPendingDelete()
        }

        GlassOuterShadow {
            anchors.fill: stackSheet2
            active: stackSheet2.visible && stackSheet2.opacity > 0.05
            radius: stackSheet2.radius
            opacity: stackSheet2.opacity
            scale: cardContainer.scale
        }

        Item {
            id: stackSheet2
            readonly property real radius: cardContainer.radius
            visible: root.isWidgetVisible && root.padPages.length > 2
            x: cardContainer.x + 10
            y: cardContainer.y + 8
            width: cardContainer.width - 20
            height: cardContainer.height
            opacity: cardContainer.opacity * 0.34

            SmoothRect {
                anchors.fill: parent
                radius: stackSheet2.radius
                color: root.activePalette.paper
            }
        }

        GlassOuterShadow {
            anchors.fill: stackSheet1
            active: stackSheet1.visible && stackSheet1.opacity > 0.05
            radius: stackSheet1.radius
            opacity: stackSheet1.opacity
            scale: cardContainer.scale
        }

        Item {
            id: stackSheet1
            readonly property real radius: cardContainer.radius
            visible: root.isWidgetVisible && root.padPages.length > 1
            x: cardContainer.x + 5
            y: cardContainer.y + 4
            width: cardContainer.width - 10
            height: cardContainer.height
            opacity: cardContainer.opacity * 0.68

            SmoothRect {
                anchors.fill: parent
                radius: stackSheet1.radius
                color: root.activePalette.header
            }
        }

        GlassOuterShadow {
            anchors.fill: cardContainer
            active: cardContainer.opacity > 0.05
            radius: cardContainer.radius
            opacity: cardContainer.opacity
            scale: cardContainer.scale
        }

        Item {
            id: cardContainer

            x: Math.round(root.effectiveX)
            y: Math.round(root.effectiveY)
            width: Math.round(root.targetCardWidth)
            height: Math.round(root.targetCardHeight)

            readonly property real radius: 22
            readonly property color cardColor: root.activePalette.paper
            readonly property int cardBorderWidth: (root.isEditMode || StickyNotesStore.isDetachedHoveringPad) ? 2 : 0
            readonly property color cardBorderColor: (root.isEditMode || root.isDragging || root.isResizing || StickyNotesStore.isDetachedHoveringPad)
                ? Theme.accent
                : "transparent"

            readonly property bool isPointerOverWidget: cardHover.hovered
                || dragArea.containsMouse
                || editMouse.containsMouse
                || root.isDragging
                || root.isResizing
                || root.isTearingOff

            onIsPointerOverWidgetChanged: {
                if (root.isEditMode) {
                    if (isPointerOverWidget) editInactivityTimer.stop();
                    else editInactivityTimer.restart();
                }
            }

            opacity: (!root.isWidgetVisible) ? 0.0 : 1.0
            scale: !root.isWidgetVisible ? 0.95 : (StickyNotesStore.isDetachedHoveringPad ? 1.015 : 1.0)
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
                color: cardContainer.cardColor
                z: -2
                Behavior on color { ColorAnimation { duration: 180 } }
            }

            SmoothRect {
                anchors.fill: parent
                radius: cardContainer.radius
                color: "transparent"
                borderWidth: cardContainer.cardBorderWidth
                borderColor: cardContainer.cardBorderColor
                z: 25
                Behavior on borderColor { ColorAnimation { duration: 150 } }
            }

            HoverHandler {
                id: cardHover
                onHoveredChanged: root.registerEditActivity()
            }

            StickyNotesPadBody {
                id: padBody
                anchors.fill: parent
                activeNote: root.activeNote
                activePalette: root.activePalette
                padPages: root.padPages
                cardRadius: cardContainer.radius
                isEditMode: root.isEditMode
                isDragging: root.isDragging
                hostInstanceKey: "pad:" + (root.screen ? root.screen.name : "default")
                isHostPointerOver: root.isWidgetVisible && cardContainer.isPointerOverWidget

                onFocusReleaseRequested: {
                    root.isReleasingFocus = true;
                    focusReleasePulse.restart();
                }
                onPadHoldPressed: (sourceItem, mx, my) => root.beginPadHold(sourceItem, mx, my)
                onPadHoldMoved: (sourceItem, mx, my) => root.updatePadHold(sourceItem, mx, my)
                onPadHoldReleased: root.endPadHold()
                onTearOffRequested: {
                    if (root.activeNote) {
                        StickyNotesStore.detachPage(root.activeNote.id, -1, -1);
                    }
                }
                onTearDragStarted: (sourceItem, mx, my) => {
                    let pt = dragStage.mapFromItem(sourceItem, mx, my);
                    root.tearGhostX = pt.x - root.tearGhostSpec.w * 0.5;
                    root.tearGhostY = pt.y - root.tearGhostSpec.h * 0.5;
                    root.isTearingOff = true;
                }
                onTearDragMoved: (sourceItem, mx, my) => {
                    if (!root.isTearingOff) return;
                    let pt = dragStage.mapFromItem(sourceItem, mx, my);
                    root.tearGhostX = pt.x - root.tearGhostSpec.w * 0.5;
                    root.tearGhostY = pt.y - root.tearGhostSpec.h * 0.5;
                }
                onTearDragFinished: (sourceItem, mx, my, committed) => {
                    if (committed && root.isTearingOff && root.activeNote) {
                        let pt = dragStage.mapFromItem(sourceItem, mx, my);
                        StickyNotesStore.detachPage(
                            root.activeNote.id,
                            pt.x - root.tearGhostSpec.w * 0.5,
                            pt.y - root.tearGhostSpec.h * 0.5
                        );
                    }
                    root.isTearingOff = false;
                }
            }

            MouseArea {
                id: dragArea
                anchors.fill: parent
                enabled: root.isEditMode && !root.isHoldPressing
                visible: root.isEditMode && !root.isHoldPressing
                z: 25
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton
                cursorShape: root.isDragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor

                property real startMouseX: 0
                property real startMouseY: 0
                property real startCardX: 0
                property real startCardY: 0

                Timer {
                    id: holdEditTimer
                    interval: 420
                    repeat: false
                    onTriggered: {
                        if (root.isHoldPressing && !root.isEditMode) {
                            root.holdStartMouseX = root.holdLastMouseX;
                            root.holdStartMouseY = root.holdLastMouseY;
                            root.holdStartCardX = cardContainer.x;
                            root.holdStartCardY = cardContainer.y;
                            root.isEditMode = true;
                            root.isDragging = true;
                        }
                    }
                }

                onPressed: mouse => {
                    root.registerEditActivity();
                    let pt = mapToItem(dragStage, mouse.x, mouse.y);
                    startMouseX = pt.x;
                    startMouseY = pt.y;
                    startCardX = cardContainer.x;
                    startCardY = cardContainer.y;
                    root.isDragging = true;
                }

                onPositionChanged: mouse => {
                    if (!pressed || !root.isDragging) return;
                    root.registerEditActivity();
                    let pt = mapToItem(dragStage, mouse.x, mouse.y);
                    let rawX = startCardX + (pt.x - startMouseX);
                    let rawY = startCardY + (pt.y - startMouseY);
                    WidgetManager.setWidgetPosition(root.widgetId, rawX, rawY, false);
                }

                onReleased: {
                    root.registerEditActivity();
                    if (root.isDragging) {
                        root.isDragging = false;
                        root.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }

                onCanceled: {
                    root.registerEditActivity();
                    if (root.isDragging) {
                        root.isDragging = false;
                        root.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }
            }

            Item {
                id: pinBtnItem
                width: 24
                height: 24
                anchors.top: parent.top
                anchors.right: editBtnItem.left
                anchors.topMargin: 5
                anchors.rightMargin: 2
                z: 36
                visible: WidgetManager.overlayActive

                SmoothRect {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: 10
                    color: root.isPinned
                        ? Theme.accent
                        : (pinMouse.containsMouse ? Qt.rgba(root.activePalette.ink.r, root.activePalette.ink.g, root.activePalette.ink.b, 0.12) : "transparent")
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: "󰐃"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: root.isPinned ? Theme.bg : root.activePalette.ink
                    opacity: root.isPinned ? 1.0 : (pinMouse.containsMouse ? 0.90 : 0.55)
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

            Item {
                id: editBtnItem
                width: 24
                height: 24
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 5
                anchors.rightMargin: 6
                z: 35

                opacity: (root.isEditMode || editMouse.containsMouse) ? 1.0 : (cardContainer.isPointerOverWidget ? 0.55 : 0.0)
                Behavior on opacity { NumberAnimation { duration: 150 } }

                SmoothRect {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: 10
                    color: root.isEditMode
                        ? Theme.accent
                        : (editMouse.containsMouse ? Qt.rgba(root.activePalette.ink.r, root.activePalette.ink.g, root.activePalette.ink.b, 0.12) : "transparent")
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: root.isEditMode ? "󰄬" : "󰏫"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: root.isEditMode ? Theme.bg : root.activePalette.ink
                }

                MouseArea {
                    id: editMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton
                    onClicked: {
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

            WidgetResizeCorner {
                corner: "topLeft"
                anchors.top: parent.top
                anchors.left: parent.left
                dragStage: dragStage
                targetCard: cardContainer
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: cardContainer.isPointerOverWidget
                strokeColor: root.activePalette.accent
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
                strokeColor: root.activePalette.accent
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
                strokeColor: root.activePalette.accent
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
                visible: root.isEditMode
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                dragStage: dragStage
                targetCard: cardContainer
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: cardContainer.isPointerOverWidget
                strokeColor: root.activePalette.accent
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

        GlassOuterShadow {
            anchors.fill: tearGhostRect
            active: tearGhostRect.visible
            radius: tearGhostRect.radius
            opacity: tearGhostRect.opacity
            rotation: tearGhostRect.rotation
            z: tearGhostRect.z - 1
        }

        Item {
            id: tearGhostRect
            readonly property real radius: root.tearGhostSpec.radius
            visible: root.isTearingOff
            x: root.tearGhostX
            y: root.tearGhostY
            width: root.tearGhostSpec.w
            height: root.tearGhostSpec.h
            opacity: 1.0
            rotation: -2.5
            z: 60

            SmoothRect {
                anchors.fill: parent
                radius: tearGhostRect.radius
                color: root.activePalette.paper
                borderWidth: 2
                borderColor: root.activePalette.accent
            }

            Column {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 6

                Text {
                    width: parent.width
                    text: (root.activeNote && root.activeNote.title && root.activeNote.title.length > 0)
                        ? root.activeNote.title
                        : I18n.t("notesTearDropHint")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 12
                    color: root.activePalette.ink
                    elide: Text.ElideRight
                }

                Text {
                    width: parent.width
                    text: I18n.t("notesTearDropSub")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: root.activePalette.muted
                    wrapMode: Text.Wrap
                }
            }
        }
    }
}
