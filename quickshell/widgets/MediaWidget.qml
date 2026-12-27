import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Widgets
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

    readonly property string widgetId: "media"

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
    readonly property bool showLyrics: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.isMediaLyricsEnabled();
    }

    onIsWidgetVisibleChanged: {
        if (!isWidgetVisible) {
            isEditMode = false;
            isDragging = false;
            isResizing = false;
            if (typeof holdEditTimer !== "undefined") holdEditTimer.stop();
            if (typeof editInactivityTimer !== "undefined") editInactivityTimer.stop();
        } else if (root.showLyrics) {
            step1_fetchLyrics(false);
        }
    }

    onShowLyricsChanged: {
        if (root.showLyrics && root.isWidgetVisible) {
            step1_fetchLyrics(false);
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

    property bool mediaAvailable: false
    property string mediaStatus: "Stopped"
    property string mediaTitle: ""
    property string mediaArtist: ""
    property string mediaArtUrl: ""
    property int mediaLengthMs: 0
    property int mediaPosMs: 0
    property bool mediaShuffle: false
    property string mediaLoopStatus: "None"
    readonly property bool isMediaPlaying: mediaStatus === "Playing"

    property string loadedLyricsTrackKey: ""
    property var lyricsLines: []
    property bool hasSyncedLyrics: false
    property bool hasLyrics: false
    property bool lyricsLoading: false
    property bool lyricsNotFound: false

    readonly property int currentLyricIndex: {
        if (!lyricsLines || lyricsLines.length === 0) return -1;
        let cur = -1;
        for (let i = 0; i < lyricsLines.length; i++) {
            if (lyricsLines[i].ms <= mediaPosMs) {
                cur = i;
            } else {
                break;
            }
        }
        return cur;
    }

    onMediaPosMsChanged: {
        if (root.showLyrics && root.hasLyrics && !root.lyricsLoading) {
            root.step3_checkAndSyncPosition(false);
        }
    }

    Connections {
        target: WidgetManager
        function onLastMediaJsonChanged() {
            if (root.isWidgetVisible && WidgetManager.lastMediaJson.length > 0) {
                root.applyMediaJson(WidgetManager.lastMediaJson);
            }
        }
        function onSharedLyricsJsonChanged() {
            if (WidgetManager.sharedLyricsJson.length > 0) {
                root.step2_onLyricsResult(WidgetManager.sharedLyricsJson);
            }
        }
        function onSharedLyricsLoadingChanged() {
            root.lyricsLoading = WidgetManager.sharedLyricsLoading;
        }
    }

    Component.onCompleted: {
        if (WidgetManager.lastMediaJson.length > 0) {
            root.applyMediaJson(WidgetManager.lastMediaJson);
        }
        if (WidgetManager.sharedLyricsJson.length > 0) {
            root.step2_onLyricsResult(WidgetManager.sharedLyricsJson);
        }
    }

    Process {
        id: mediaStatusRefreshProc
        command: [Theme.binDir + "/qs-media", "status"]
        stdout: SplitParser {
            onRead: line => {
                let t = (line || "").trim();
                if (t.length > 0) {
                    WidgetManager.lastMediaJson = t;
                }
            }
        }
    }

    Process {
        id: mediaActionProc
        onExited: {
            mediaStatusRefreshProc.running = false;
            mediaStatusRefreshProc.running = true;
        }
    }

    function runMediaCmd(cmd): void {
        mediaActionProc.running = false;
        let parts = cmd.split(" ");
        let args = [Theme.binDir + "/qs-media"];
        for (let i = 0; i < parts.length; i++) {
            if (parts[i].length > 0) args.push(parts[i]);
        }
        mediaActionProc.command = args;
        mediaActionProc.running = true;
    }

    function step1_fetchLyrics(force): void {
        if (!mediaAvailable || mediaTitle.length === 0 || mediaArtist.length === 0) return;
        let trackKey = mediaArtist + " - " + mediaTitle;

        if (!force && trackKey === loadedLyricsTrackKey && hasLyrics && lyricsLines && lyricsLines.length > 0) {
            step3_checkAndSyncPosition(false);
            return;
        }

        loadedLyricsTrackKey = trackKey;
        if (force) {
            lyricsLines = [];
            hasLyrics = false;
        }
        lyricsNotFound = false;

        if (!force && trackKey === WidgetManager.sharedLyricsTrackKey && WidgetManager.sharedLyricsJson.length > 0) {
            step2_onLyricsResult(WidgetManager.sharedLyricsJson);
            return;
        }

        lyricsLoading = true;
        WidgetManager.requestSharedLyrics(mediaArtist, mediaTitle, force);
    }

    function step2_onLyricsResult(rawLine): void {
        if (!rawLine || rawLine.trim().length === 0) return;
        root.lyricsLoading = false;

        try {
            let d = JSON.parse(rawLine.trim());
            if (d && d.available && Array.isArray(d.lines) && d.lines.length > 0) {
                root.lyricsLines = d.lines;
                root.hasSyncedLyrics = Boolean(d.hasSynced);
                root.hasLyrics = true;
                root.lyricsNotFound = false;
                Qt.callLater(() => root.step3_checkAndSyncPosition(true));
            } else {
                root.lyricsLines = [];
                root.hasLyrics = false;
                root.lyricsNotFound = true;
            }
        } catch (e) {
            if (!root.hasLyrics) {
                root.hasLyrics = false;
                root.lyricsNotFound = true;
            }
        }
    }

    function step3_checkAndSyncPosition(forceJump): void {
        if (!root.hasLyrics || !root.lyricsLines || root.lyricsLines.length === 0) return;
        let targetIdx = root.findLyricIndexAt(root.mediaPosMs);
        if (targetIdx < 0) targetIdx = 0;
        if (mediaBody) {
            mediaBody.syncLyricsIndex(targetIdx, forceJump);
        }
    }

    function findLyricIndexAt(posMs): int {
        if (!lyricsLines || lyricsLines.length === 0) return -1;
        let cur = -1;
        for (let i = 0; i < lyricsLines.length; i++) {
            if (lyricsLines[i].ms <= posMs) {
                cur = i;
            } else {
                break;
            }
        }
        return cur;
    }

    function applyMediaJson(raw): void {
        if (!raw || raw.length === 0) return;
        try {
            let d = JSON.parse(raw.trim());
            let nextAvail = Boolean(d.available);
            let nextStatus = String(d.status || "Stopped");
            let nextTitle = String(d.title || "");
            let nextArtist = String(d.artist || "");
            let nextArtUrl = String(d.artUrl || "");
            let nextLenMs = Number(d.lengthMs || 0);
            let nextPosMs = Number(d.positionMs !== undefined ? d.positionMs : (d.posMs || 0));
            let nextShuffle = Boolean(d.shuffle);
            let nextLoopStatus = String(d.loopStatus || "None");

            if (mediaAvailable !== nextAvail) mediaAvailable = nextAvail;
            if (mediaStatus !== nextStatus) mediaStatus = nextStatus;
            if (mediaTitle !== nextTitle) mediaTitle = nextTitle;
            if (mediaArtist !== nextArtist) mediaArtist = nextArtist;
            if (mediaArtUrl !== nextArtUrl) mediaArtUrl = nextArtUrl;
            if (mediaLengthMs !== nextLenMs) mediaLengthMs = nextLenMs;
            if (mediaPosMs !== nextPosMs) mediaPosMs = nextPosMs;
            if (mediaShuffle !== nextShuffle) mediaShuffle = nextShuffle;
            if (mediaLoopStatus !== nextLoopStatus) mediaLoopStatus = nextLoopStatus;

            if (root.showLyrics && mediaAvailable && mediaTitle.length > 0 && mediaArtist.length > 0) {
                let trackKey = mediaArtist + " - " + mediaTitle;
                if (trackKey !== loadedLyricsTrackKey) {
                    step1_fetchLyrics(false);
                }
            }
        } catch (e) {}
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

    function saveState(): void {
        WidgetManager.saveState();
    }

    Variants {
        model: root.isPrimaryInstance ? [1] : []
        delegate: Scope {
            required property var modelData
            IpcHandler {
                target: "mediaWidget"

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

                function toggleLyrics(): void {
                    WidgetManager.toggleMediaLyrics();
                }

                function setLyrics(enabled: bool): void {
                    WidgetManager.setMediaLyrics(enabled);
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

                function status(): string {
                    return JSON.stringify({
                        visible: root.isWidgetVisible,
                        globalEnabled: WidgetManager.widgetsEnabled,
                        widgetEnabled: WidgetManager.isWidgetEnabled(root.widgetId),
                        editMode: root.isEditMode,
                        w: Math.round(root.targetCardWidth),
                        h: Math.round(root.targetCardHeight),
                        maxW: WidgetManager.maxWidgetWidth,
                        maxH: WidgetManager.maxWidgetHeight,
                        showLyrics: root.showLyrics,
                        shuffle: root.mediaShuffle,
                        loopStatus: root.mediaLoopStatus,
                        track: root.mediaTitle,
                        artist: root.mediaArtist,
                        isPlaying: root.isMediaPlaying,
                        hasLyrics: root.hasLyrics,
                        lyricsLinesCount: root.lyricsLines ? root.lyricsLines.length : 0,
                        currentLyricIndex: root.currentLyricIndex,
                        lyricsLoading: root.lyricsLoading,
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
                Behavior on color { ColorAnimation { duration: 180 } }
                Behavior on borderColor { ColorAnimation { duration: 180 } }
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

            MediaWidgetBody {
                id: mediaBody
                anchors.fill: parent
                enabled: !root.isEditMode
                mediaAvailable: root.mediaAvailable
                mediaTitle: root.mediaTitle
                mediaArtist: root.mediaArtist
                mediaArtUrl: root.mediaArtUrl
                mediaLengthMs: root.mediaLengthMs
                mediaPosMs: root.mediaPosMs
                isMediaPlaying: root.isMediaPlaying
                mediaShuffle: root.mediaShuffle
                mediaLoopStatus: root.mediaLoopStatus
                showLyrics: root.showLyrics
                lyricsLines: root.lyricsLines
                hasLyrics: root.hasLyrics
                lyricsLoading: root.lyricsLoading
                lyricsNotFound: root.lyricsNotFound

                onMediaCommandRequested: cmd => root.runMediaCmd(cmd)
                onFetchLyricsRequested: force => root.step1_fetchLyrics(force)
                onToggleLyricsRequested: WidgetManager.toggleMediaLyrics()
            }

            Item {
                id: pinButton
                width: 24
                height: 24
                anchors.top: parent.top
                anchors.right: editButton.left
                anchors.topMargin: 2
                anchors.rightMargin: 2
                z: 36
                visible: WidgetManager.overlayActive

                Rectangle {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: 10
                    color: root.isPinned
                        ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16))
                        : (pinMouse.containsMouse ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)) : "transparent")
                    border.width: 0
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

            Item {
                id: editButton
                width: 24
                height: 24
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 2
                anchors.rightMargin: 4
                z: 35

                opacity: (root.isEditMode || editMouse.containsMouse) ? 1.0 : (cardContainer.isPointerOverWidget ? 0.35 : 0.0)
                Behavior on opacity { NumberAnimation { duration: 150 } }

                Rectangle {
                    anchors.centerIn: parent
                    width: 20
                    height: 20
                    radius: 10
                    color: root.isEditMode
                        ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16))
                        : (editMouse.containsMouse ? (Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)) : "transparent")
                    border.width: 0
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
