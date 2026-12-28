import QtQuick
import Quickshell
import Quickshell.Wayland
import ".."
import "../components"

// Camada de páginas adesivas destacadas do bloco principal:
// - Mesmos 4 formatos em proporção próxima ao bloco principal (~96%)
// - Arraste direto (ou segurar 250ms) no topo ou base SEM Modo de Edição
// - Zero colisão com demais widgets (com AlignmentGuides)
// - Soltar sobre o StickyNotesWidget reacopla a página automaticamente ao bloco
Scope {
    id: detachedScope

    readonly property bool isLayerActive: {
        let _v = WidgetManager.stateVersion;
        return WidgetManager.isReady && StickyNotesStore.isLoaded && WidgetManager.widgetsEnabled && !WidgetManager.gameModeEnabled;
    }

    readonly property var mirroredDetachedEntries: {
        let screens = Quickshell.screens;
        let ids = StickyNotesStore.detachedIds;
        let list = [];
        if (!screens || !ids) return list;
        for (let s = 0; s < screens.length; s++) {
            for (let i = 0; i < ids.length; i++) {
                list.push({
                    noteId: ids[i],
                    targetScreen: screens[s]
                });
            }
        }
        return list;
    }

    Variants {
        model: detachedScope.mirroredDetachedEntries

        delegate: PanelWindow {
            id: noteWin
            required property var modelData
            readonly property string noteId: modelData ? modelData.noteId : ""

            readonly property var noteData: StickyNotesStore.getNoteById(noteId)
            readonly property var palette: StickyNotesStore.getPaperPalette(noteData ? noteData.paperColor : "color3")
            readonly property var sizeSpec: StickyNotesStore.getDetachedSize(noteData)
            readonly property bool isShown: detachedScope.isLayerActive && noteData !== null

            property bool isHoldPressing: false
            property bool isDragging: false
            property bool isResizing: false
            property bool isHoveringPad: false
            property real holdStartMouseX: 0
            property real holdStartMouseY: 0
            property real holdLastMouseX: 0
            property real holdLastMouseY: 0
            property real holdStartNoteX: 0
            property real holdStartNoteY: 0

            anchors.top: true
            anchors.bottom: true
            anchors.left: true
            anchors.right: true
            color: "transparent"

            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-gamebar"
            WlrLayershell.layer: WidgetManager.overlayActive ? WlrLayer.Overlay : WlrLayer.Bottom
            property bool isReleasingFocus: false
            property bool isPromotingFocus: false
            readonly property string editorFocusKey: "detached:" + noteWin.noteId + ":" + (noteWin.screen ? noteWin.screen.name : "default")
            readonly property bool isOverlayEditorTyping: Boolean(noteWin.isShown && WidgetManager.overlayActive && noteEditor && noteEditor.isKeyboardRequested)
            readonly property bool needsKeyboardFocus: noteWin.isShown
                && !noteWin.isReleasingFocus
                && Boolean(noteEditor && (noteEditor.isKeyboardRequested || noteEditor.hasPendingDelete))

            // Foco de teclado fica None ao recarregar; só pede foco quando o usuário interage para editar
            WlrLayershell.keyboardFocus: noteWin.needsKeyboardFocus
                ? (((noteWin.isOverlayEditorTyping && StickyNotesStore.activeOverlayEditorKey === noteWin.editorFocusKey) || noteWin.isPromotingFocus)
                    ? WlrKeyboardFocus.Exclusive
                    : WlrKeyboardFocus.OnDemand)
                : WlrKeyboardFocus.None

            onNeedsKeyboardFocusChanged: {
                if (noteWin.needsKeyboardFocus) {
                    noteWin.isPromotingFocus = true;
                    noteFocusPromotePulse.restart();
                    Qt.callLater(() => {
                        if (noteEditor) noteEditor.ensureRequestedKeyboardFocus();
                    });
                } else {
                    noteFocusPromotePulse.stop();
                    noteWin.isPromotingFocus = false;
                }
            }

            Connections {
                target: emptyMask.Window.window
                ignoreUnknownSignals: true
                function onActiveChanged() {
                    let win = emptyMask.Window.window;
                    if (win && !win.active && !noteWin.isPromotingFocus && !WidgetManager.overlayActive && noteWin.needsKeyboardFocus && noteEditor) {
                        noteEditor.clearTypingFocus();
                    }
                }
            }

            onIsOverlayEditorTypingChanged: {
                StickyNotesStore.setOverlayEditorTyping(noteWin.editorFocusKey, noteWin.isOverlayEditorTyping);
                if (noteWin.isOverlayEditorTyping) {
                    Qt.callLater(() => {
                        if (noteEditor) noteEditor.ensureRequestedKeyboardFocus();
                    });
                }
            }

            Connections {
                target: StickyNotesStore
                function onActiveOverlayEditorKeyChanged() {
                    if (noteWin.isOverlayEditorTyping && StickyNotesStore.activeOverlayEditorKey !== noteWin.editorFocusKey) {
                        if (noteEditor) noteEditor.clearTypingFocus();
                    } else if (noteWin.isOverlayEditorTyping && StickyNotesStore.activeOverlayEditorKey === noteWin.editorFocusKey) {
                        Qt.callLater(() => {
                            if (noteEditor) noteEditor.ensureRequestedKeyboardFocus();
                        });
                    }
                }
            }

            Timer {
                id: noteFocusReleasePulse
                interval: 80
                repeat: false
                onTriggered: noteWin.isReleasingFocus = false
            }

            Timer {
                id: noteFocusPromotePulse
                interval: 60
                repeat: false
                onTriggered: noteWin.isPromotingFocus = false
            }

            screen: (modelData && modelData.targetScreen) ? modelData.targetScreen : (Quickshell.screens.length > 0 ? Quickshell.screens[0] : null)

            visible: isShown || noteCard.opacity > 0.005

            mask: Region {
                item: (!noteWin.isShown)
                    ? emptyMask
                    : ((noteWin.isDragging || noteWin.isResizing) ? stage : noteMask)
            }

            onIsShownChanged: {
                if (!isShown) {
                    holdDragTimer.stop();
                    isHoldPressing = false;
                    isDragging = false;
                    isResizing = false;
                    isHoveringPad = false;
                    if (noteEditor) noteEditor.clearTypingFocus();
                }
            }

            onIsResizingChanged: {
                WidgetManager.isResizing = isResizing;
                if (!isResizing) {
                    WidgetManager.clearGuideLines();
                }
            }

            onIsDraggingChanged: {
                WidgetManager.isDragging = isDragging;
                if (!isDragging) {
                    WidgetManager.clearGuideLines();
                    StickyNotesStore.isDetachedHoveringPad = false;
                    isHoveringPad = false;
                }
            }

            function beginHold(sourceItem, mx, my): void {
                let pt = stage.mapFromItem(sourceItem, mx, my);
                holdStartMouseX = pt.x;
                holdStartMouseY = pt.y;
                holdLastMouseX = pt.x;
                holdLastMouseY = pt.y;
                holdStartNoteX = noteCard.x;
                holdStartNoteY = noteCard.y;
                isHoldPressing = true;
                holdDragTimer.restart();
            }

            function updateHold(sourceItem, mx, my): void {
                if (!isHoldPressing) return;
                let pt = stage.mapFromItem(sourceItem, mx, my);
                holdLastMouseX = pt.x;
                holdLastMouseY = pt.y;

                if (!isDragging) {
                    if (Math.hypot(pt.x - holdStartMouseX, pt.y - holdStartMouseY) < 6) {
                        return;
                    }
                    holdDragTimer.stop();
                    if (noteEditor) noteEditor.clearTypingFocus();
                    holdStartNoteX = noteCard.x;
                    holdStartNoteY = noteCard.y;
                    isDragging = true;
                }

                let rawX = holdStartNoteX + (pt.x - holdStartMouseX);
                let rawY = holdStartNoteY + (pt.y - holdStartMouseY);
                isHoveringPad = StickyNotesStore.setDetachedPosition(noteWin.noteId, rawX, rawY, false);
            }

            function endHold(): void {
                isHoldPressing = false;
                holdDragTimer.stop();
                if (!isDragging) return;

                let shouldDock = isHoveringPad;
                isDragging = false;
                WidgetManager.clearGuideLines();
                StickyNotesStore.isDetachedHoveringPad = false;

                if (shouldDock) {
                    StickyNotesStore.attachPageToPad(noteWin.noteId);
                } else {
                    StickyNotesStore.setDetachedPosition(noteWin.noteId, noteCard.x, noteCard.y, true);
                }
            }

            Timer {
                id: holdDragTimer
                interval: 250
                repeat: false
                onTriggered: {
                    if (noteWin.isHoldPressing && !noteWin.isDragging) {
                        if (noteEditor) noteEditor.clearTypingFocus();
                        noteWin.holdStartMouseX = noteWin.holdLastMouseX;
                        noteWin.holdStartMouseY = noteWin.holdLastMouseY;
                        noteWin.holdStartNoteX = noteCard.x;
                        noteWin.holdStartNoteY = noteCard.y;
                        noteWin.isDragging = true;
                    }
                }
            }

            Item {
                id: emptyMask
                width: 0
                height: 0
            }

            Item {
                id: noteMask
                x: noteCard.x
                y: noteCard.y
                width: noteCard.width
                height: noteCard.height
            }

            Item {
                id: stage
                anchors.fill: parent

                AlignmentGuides {}

                GlassOuterShadow {
                    anchors.fill: noteCard
                    active: noteCard.opacity > 0.05
                    radius: noteCard.radius
                    opacity: noteCard.opacity
                    scale: noteCard.scale
                    z: -1
                }

                Item {
                    id: noteCard
                    x: noteWin.noteData ? Math.round(noteWin.noteData.x) : 120
                    y: noteWin.noteData ? Math.round(noteWin.noteData.y) : 120
                    width: Math.round(noteWin.sizeSpec.w)
                    height: Math.round(noteWin.sizeSpec.h)
                    readonly property real radius: Math.max(20, noteWin.sizeSpec.radius)

                    opacity: noteWin.isShown ? (noteWin.isHoveringPad ? 0.88 : 1.0) : 0.0
                    scale: noteWin.isHoveringPad ? 0.94 : (noteWin.isDragging ? 1.02 : (noteWin.isShown ? 1.0 : 0.92))
                    transformOrigin: Item.Center

                    Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                    Behavior on width {
                        enabled: noteWin.isShown && noteCard.opacity > 0.05 && !noteWin.isResizing && !WidgetManager.isResizing
                        NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                    }
                    Behavior on height {
                        enabled: noteWin.isShown && noteCard.opacity > 0.05 && !noteWin.isResizing && !WidgetManager.isResizing
                        NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
                    }
                    Behavior on x {
                        enabled: noteWin.isShown && noteCard.opacity > 0.05 && !noteWin.isDragging && !WidgetManager.isDragging && !noteWin.isResizing && !WidgetManager.isResizing
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }
                    Behavior on y {
                        enabled: noteWin.isShown && noteCard.opacity > 0.05 && !noteWin.isDragging && !WidgetManager.isDragging && !noteWin.isResizing && !WidgetManager.isResizing
                        NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                    }

                    SmoothRect {
                        anchors.fill: parent
                        radius: noteCard.radius
                        color: noteWin.palette.paper
                        z: -2
                        Behavior on color { ColorAnimation { duration: 160 } }
                    }

                    SmoothRect {
                        anchors.fill: parent
                        radius: noteCard.radius
                        color: "transparent"
                        borderWidth: (noteWin.isDragging || noteWin.isHoveringPad || noteWin.isResizing) ? 2 : 0
                        borderColor: (noteWin.isHoveringPad || noteWin.isDragging || noteWin.isResizing)
                            ? Theme.accent
                            : "transparent"
                        z: 25
                        Behavior on borderColor { ColorAnimation { duration: 140 } }
                    }

                    HoverHandler { id: cardHover }

                    StickyNoteEditor {
                        id: noteEditor
                        anchors.fill: parent
                        noteData: noteWin.noteData
                        isDetachedMode: true
                        isCompactMode: false
                        isHoldDragActive: noteWin.isDragging
                        hostInstanceKey: noteWin.editorFocusKey
                        isHostPointerOver: noteWin.isShown && (cardHover.hovered || noteWin.isDragging || noteWin.isResizing)

                        onFocusReleaseRequested: {
                            noteWin.isReleasingFocus = true;
                            noteFocusReleasePulse.restart();
                        }

                        onDockBackRequested: {
                            StickyNotesStore.attachPageToPad(noteWin.noteId);
                        }

                        onResizeDetachedRequested: {
                            StickyNotesStore.cycleDetachedSize(noteWin.noteId);
                        }

                        onPadHoldPressed: (sourceItem, mx, my) => noteWin.beginHold(sourceItem, mx, my)
                        onPadHoldMoved: (sourceItem, mx, my) => noteWin.updateHold(sourceItem, mx, my)
                        onPadHoldReleased: noteWin.endHold()
                    }

                    WidgetResizeCorner {
                        corner: "topLeft"
                        anchors.top: parent.top
                        anchors.left: parent.left
                        dragStage: stage
                        targetCard: noteCard
                        isShownActive: noteWin.isResizing
                        isPointerOverCard: cardHover.hovered
                        strokeColor: noteWin.palette.accent
                        onResizeStarted: noteWin.isResizing = true
                        onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                            StickyNotesStore.resizeDetachedByCorner(noteWin.noteId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                        onResizeEnded: {
                            noteWin.isResizing = false;
                            StickyNotesStore.saveNow();
                        }
                    }

                    WidgetResizeCorner {
                        corner: "topRight"
                        anchors.top: parent.top
                        anchors.right: parent.right
                        dragStage: stage
                        targetCard: noteCard
                        isShownActive: noteWin.isResizing
                        isPointerOverCard: cardHover.hovered
                        strokeColor: noteWin.palette.accent
                        onResizeStarted: noteWin.isResizing = true
                        onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                            StickyNotesStore.resizeDetachedByCorner(noteWin.noteId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                        onResizeEnded: {
                            noteWin.isResizing = false;
                            StickyNotesStore.saveNow();
                        }
                    }

                    WidgetResizeCorner {
                        corner: "bottomLeft"
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left
                        dragStage: stage
                        targetCard: noteCard
                        isShownActive: noteWin.isResizing
                        isPointerOverCard: cardHover.hovered
                        strokeColor: noteWin.palette.accent
                        onResizeStarted: noteWin.isResizing = true
                        onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                            StickyNotesStore.resizeDetachedByCorner(noteWin.noteId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                        onResizeEnded: {
                            noteWin.isResizing = false;
                            StickyNotesStore.saveNow();
                        }
                    }

                    WidgetResizeCorner {
                        corner: "bottomRight"
                        anchors.bottom: parent.bottom
                        anchors.right: parent.right
                        dragStage: stage
                        targetCard: noteCard
                        isShownActive: noteWin.isResizing
                        isPointerOverCard: cardHover.hovered
                        strokeColor: noteWin.palette.accent
                        onResizeStarted: noteWin.isResizing = true
                        onResizeDelta: (corner, anchorX, anchorY, startW, startH, dx, dy) =>
                            StickyNotesStore.resizeDetachedByCorner(noteWin.noteId, corner, anchorX, anchorY, startW, startH, dx, dy, false)
                        onResizeEnded: {
                            noteWin.isResizing = false;
                            StickyNotesStore.saveNow();
                        }
                    }
                }
            }
        }
    }
}
