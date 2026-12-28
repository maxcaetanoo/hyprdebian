import QtQuick
import Quickshell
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
    property bool isReleasingFocus: false
    property bool isPromotingFocus: false
    readonly property string editorFocusKey: "pad-overlay:" + (root.screen ? root.screen.name : "default")
    readonly property bool isOverlayEditorTyping: Boolean(root.shouldShowContent && WidgetManager.overlayActive && padBody && padBody.isKeyboardRequested)
    readonly property bool needsKeyboardFocus: root.shouldShowContent
        && !root.isReleasingFocus
        && Boolean(padBody && (padBody.isKeyboardRequested || padBody.hasPendingDelete))

    WlrLayershell.keyboardFocus: root.needsKeyboardFocus
        ? (((root.isOverlayEditorTyping && StickyNotesStore.activeOverlayEditorKey === root.editorFocusKey) || root.isPromotingFocus)
            ? WlrKeyboardFocus.Exclusive
            : WlrKeyboardFocus.OnDemand)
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
        target: emptyMask.Window.window
        ignoreUnknownSignals: true
        function onActiveChanged() {
            let win = emptyMask.Window.window;
            if (win && !win.active && !root.isPromotingFocus && !WidgetManager.overlayActive && root.needsKeyboardFocus && padBody) {
                padBody.clearTypingFocus();
            }
        }
    }

    onIsOverlayEditorTypingChanged: {
        StickyNotesStore.setOverlayEditorTyping(root.editorFocusKey, root.isOverlayEditorTyping);
        if (root.isOverlayEditorTyping) {
            Qt.callLater(() => {
                if (padBody) padBody.ensureRequestedKeyboardFocus();
            });
        }
    }

    Connections {
        target: StickyNotesStore
        function onActiveOverlayEditorKeyChanged() {
            if (root.isOverlayEditorTyping && StickyNotesStore.activeOverlayEditorKey !== root.editorFocusKey) {
                if (padBody) padBody.clearTypingFocus();
            } else if (root.isOverlayEditorTyping && StickyNotesStore.activeOverlayEditorKey === root.editorFocusKey) {
                Qt.callLater(() => {
                    if (padBody) padBody.ensureRequestedKeyboardFocus();
                });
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
        return WidgetManager.isReady && StickyNotesStore.isLoaded && WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled(widgetId);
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

    readonly property var safePos: {
        let _v = WidgetManager.stateVersion;
        let _rt = WidgetManager.reservedTop;
        let _gt = WidgetManager.gapsOutTop;
        let effW = (root.visible && root.width >= 640) ? root.width : WidgetManager.screenWidth;
        let effH = (root.visible && root.height >= 480) ? root.height : WidgetManager.screenHeight;
        return WidgetManager.computeWidgetXY(widgetId, effW, effH);
    }

    property var targetScreen: null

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

    readonly property bool shouldShowContent: root.isWidgetVisible
        && (root.isPinned || WidgetManager.overlayActive)
        && (WidgetManager.overlayActive || (WidgetManager.pinnedRevealed && (WidgetManager.activeChosenWidgetId === "" || WidgetManager.activeChosenWidgetId === root.widgetId)))
    property bool hasEnteredFrame: false

    visible: root.shouldShowContent || overlayCard.opacity > 0.01

    mask: Region {
        item: (!root.shouldShowContent)
            ? emptyMask
            : ((root.isDragging || root.isResizing || root.isTearingOff || (padBody && padBody.hasPendingDelete)) ? dragStage : overlayMask)
    }

    Timer {
        id: revealFallbackTimer
        interval: 120
        repeat: false
        onTriggered: {
            if (root.shouldShowContent) root.hasEnteredFrame = true;
        }
    }

    Component.onCompleted: {
        if (root.shouldShowContent) {
            revealFallbackTimer.restart();
        }
    }

    onShouldShowContentChanged: {
        if (shouldShowContent) {
            hasEnteredFrame = false;
            revealFallbackTimer.restart();
            return;
        }
        revealFallbackTimer.stop();
        hasEnteredFrame = false;
        isEditMode = false;
        isDragging = false;
        isResizing = false;
        isTearingOff = false;
        isHoldPressing = false;
        holdEditTimer.stop();
        editInactivityTimer.stop();
        if (padBody) {
            padBody.clearPendingDelete();
            padBody.clearTypingFocus();
        }
        if (StickyNotesStore.isLoaded) {
            StickyNotesStore.pruneEmptyGenericPadTabs("", "", true);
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
            if (overlayCard && overlayCard.isPointerOverWidget) {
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
        if (overlayCard && overlayCard.isPointerOverWidget) {
            editInactivityTimer.stop();
        } else {
            editInactivityTimer.restart();
        }
    }

    function beginPadHold(sourceItem, mx, my): void {
        let pt = dragStage.mapFromItem(sourceItem, mx, my);
        root.holdStartMouseX = pt.x;
        root.holdStartMouseY = pt.y;
        root.holdLastMouseX = pt.x;
        root.holdLastMouseY = pt.y;
        root.isHoldPressing = true;
        if (root.isEditMode) {
            root.holdStartCardX = overlayCard.x;
            root.holdStartCardY = overlayCard.y;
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
            WidgetManager.saveState();
        }
        WidgetManager.clearGuideLines();
    }

    Timer {
        id: holdEditTimer
        interval: 420
        repeat: false
        onTriggered: {
            if (root.isHoldPressing && !root.isEditMode) {
                root.holdStartMouseX = root.holdLastMouseX;
                root.holdStartMouseY = root.holdLastMouseY;
                root.holdStartCardX = overlayCard.x;
                root.holdStartCardY = overlayCard.y;
                root.isEditMode = true;
                root.isDragging = true;
            }
        }
    }

    Timer {
        id: editInactivityTimer
        interval: 5000
        repeat: false
        onTriggered: {
            if (root.isDragging || root.isResizing || dragArea.pressed
                || (overlayCard && overlayCard.isPointerOverWidget)) {
                editInactivityTimer.stop();
                return;
            }
            root.isEditMode = false;
            root.isDragging = false;
            root.isResizing = false;
            WidgetManager.saveState();
        }
    }

    Item {
        id: emptyMask
        width: 0
        height: 0
    }

    Item {
        id: overlayMask
        x: overlayCard.x
        y: overlayCard.y
        width: overlayCard.width
        height: overlayCard.height
    }

    Item {
        id: dragStage
        anchors.fill: parent
        visible: root.shouldShowContent || overlayCard.opacity > 0.01

        Connections {
            target: dragStage.Window.window
            ignoreUnknownSignals: true
            function onFrameSwapped() {
                if (root.shouldShowContent && !root.hasEnteredFrame) {
                    revealFallbackTimer.stop();
                    root.hasEnteredFrame = true;
                }
            }
        }

        AlignmentGuides {}

        GlassOuterShadow {
            anchors.fill: overlayCard
            active: overlayCard.opacity > 0.05
            radius: overlayCard.radius
            opacity: overlayCard.opacity
            scale: overlayCard.scale
            z: -1
        }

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

        Item {
            id: overlayCard
            x: Math.round(root.safePos.x)
            y: Math.round(root.safePos.y)
            width: Math.round(root.widgetSize.w)
            height: Math.round(root.widgetSize.h)
            readonly property real radius: 22
            opacity: (root.shouldShowContent && root.hasEnteredFrame) ? 1.0 : 0.0
            scale: (root.shouldShowContent && root.hasEnteredFrame) ? 1.0 : 0.92
            transformOrigin: Item.Center

            readonly property bool isPointerOverWidget: cardHover.hovered
                || dragArea.containsMouse
                || editMouse.containsMouse
                || pinMouse.containsMouse
                || root.isDragging
                || root.isResizing

            onIsPointerOverWidgetChanged: {
                if (root.isEditMode) {
                    if (isPointerOverWidget) editInactivityTimer.stop();
                    else editInactivityTimer.restart();
                }
                if (!WidgetManager.overlayActive) {
                    WidgetManager.setHoveredPinnedWidget(root.widgetId, isPointerOverWidget);
                }
            }

            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on scale {
                NumberAnimation {
                    duration: (root.shouldShowContent && root.hasEnteredFrame) ? 240 : 160
                    easing.type: (root.shouldShowContent && root.hasEnteredFrame) ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.12
                }
            }
            Behavior on width {
                enabled: root.visible && overlayCard.opacity > 0.05 && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on height {
                enabled: root.visible && overlayCard.opacity > 0.05 && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on x {
                enabled: root.visible && overlayCard.opacity > 0.05 && !root.isDragging && !WidgetManager.isDragging && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }
            Behavior on y {
                enabled: root.visible && overlayCard.opacity > 0.05 && !root.isDragging && !WidgetManager.isDragging && !root.isResizing && !WidgetManager.isResizing
                NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
            }

            SmoothRect {
                anchors.fill: parent
                radius: overlayCard.radius
                color: root.activePalette.paper
                z: -2
                Behavior on color { ColorAnimation { duration: 180 } }
            }

            SmoothRect {
                anchors.fill: parent
                radius: overlayCard.radius
                color: "transparent"
                borderWidth: root.isEditMode ? 2 : 0
                borderColor: (root.isEditMode || root.isDragging || root.isResizing) ? Theme.accent : "transparent"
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
                cardRadius: overlayCard.radius
                isEditMode: root.isEditMode
                isDragging: root.isDragging
                hostInstanceKey: "overlay:" + (root.screen ? root.screen.name : "default")
                isHostPointerOver: root.shouldShowContent && overlayCard.isPointerOverWidget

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

                onPressed: mouse => {
                    root.registerEditActivity();
                    let pt = mapToItem(dragStage, mouse.x, mouse.y);
                    startMouseX = pt.x;
                    startMouseY = pt.y;
                    startCardX = overlayCard.x;
                    startCardY = overlayCard.y;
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
                        WidgetManager.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }

                onCanceled: {
                    root.registerEditActivity();
                    if (root.isDragging) {
                        root.isDragging = false;
                        WidgetManager.saveState();
                    }
                    WidgetManager.clearGuideLines();
                }
            }

            Item {
                id: pinBtnItem
                visible: WidgetManager.overlayActive
                anchors.top: parent.top
                anchors.right: editBtnItem.left
                anchors.topMargin: 5
                anchors.rightMargin: 2
                width: 24
                height: 24
                z: 36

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

                opacity: (root.isEditMode || editMouse.containsMouse) ? 1.0 : (overlayCard.isPointerOverWidget ? 0.55 : 0.0)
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
                        holdEditTimer.stop();
                        root.isEditMode = !root.isEditMode;
                        if (!root.isEditMode) {
                            root.isDragging = false;
                            root.isResizing = false;
                            WidgetManager.saveState();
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
                targetCard: overlayCard
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: overlayCard.isPointerOverWidget
                strokeColor: root.activePalette.accent
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    WidgetManager.saveState();
                }
            }

            WidgetResizeCorner {
                corner: "topRight"
                anchors.top: parent.top
                anchors.right: parent.right
                dragStage: dragStage
                targetCard: overlayCard
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: overlayCard.isPointerOverWidget
                strokeColor: root.activePalette.accent
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    WidgetManager.saveState();
                }
            }

            WidgetResizeCorner {
                corner: "bottomLeft"
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                dragStage: dragStage
                targetCard: overlayCard
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: overlayCard.isPointerOverWidget
                strokeColor: root.activePalette.accent
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    WidgetManager.saveState();
                }
            }

            WidgetResizeCorner {
                corner: "bottomRight"
                visible: root.isEditMode
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                dragStage: dragStage
                targetCard: overlayCard
                isShownActive: root.isEditMode || root.isResizing
                isPointerOverCard: overlayCard.isPointerOverWidget
                strokeColor: root.activePalette.accent
                onActivityDetected: root.registerEditActivity()
                onResizeStarted: root.isResizing = true
                onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                    WidgetManager.resizeWidgetByCorner(root.widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                onResizeEnded: {
                    root.isResizing = false;
                    WidgetManager.saveState();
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
            rotation: -2.0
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
