import QtQuick
import ".."

// Conteúdo unificado do Bloco de Notas Adesivas:
// utiliza barra superior única com abas em círculos expansíveis diretamente no título do StickyNoteEditor.
Item {
    id: padBodyRoot

    required property var activeNote
    required property var activePalette
    required property var padPages
    required property real cardRadius
    required property bool isEditMode
    required property bool isDragging
    property string hostInstanceKey: ""
    property bool isHostPointerOver: false

    readonly property alias editor: padEditor

    signal focusReleaseRequested()
    signal padHoldPressed(var sourceItem, real mx, real my)
    signal padHoldMoved(var sourceItem, real mx, real my)
    signal padHoldReleased()
    signal tearOffRequested()
    signal tearDragStarted(var sourceItem, real mx, real my)
    signal tearDragMoved(var sourceItem, real mx, real my)
    signal tearDragFinished(var sourceItem, real mx, real my, bool committed)

    function clearTypingFocus(): void {
        if (padEditor) padEditor.clearTypingFocus();
    }

    function clearPendingDelete(): void {
        if (padEditor) padEditor.clearPendingDelete();
    }

    function ensureRequestedKeyboardFocus(): void {
        if (padEditor) padEditor.ensureRequestedKeyboardFocus();
    }

    readonly property bool isKeyboardRequested: Boolean(padEditor && padEditor.isKeyboardRequested)
    readonly property bool hasPendingDelete: Boolean(padEditor && padEditor.hasPendingDelete)

    StickyNoteEditor {
        id: padEditor
        anchors.fill: parent

        noteData: padBodyRoot.activeNote
        isDetachedMode: false
        isCompactMode: false
        isEditLocked: padBodyRoot.isEditMode
        isHoldDragActive: padBodyRoot.isDragging
        cornerRadius: padBodyRoot.cardRadius
        topLeftFlat: false
        topRightFlat: false
        reserveTopRightControls: true
        padPageIndex: StickyNotesStore.activePadIndex
        padPageCount: padBodyRoot.padPages.length
        hostInstanceKey: padBodyRoot.hostInstanceKey
        isHostPointerOver: padBodyRoot.isHostPointerOver

        onFocusReleaseRequested: padBodyRoot.focusReleaseRequested()
        onPadHoldPressed: (sourceItem, mx, my) => padBodyRoot.padHoldPressed(sourceItem, mx, my)
        onPadHoldMoved: (sourceItem, mx, my) => padBodyRoot.padHoldMoved(sourceItem, mx, my)
        onPadHoldReleased: padBodyRoot.padHoldReleased()
        onTearOffRequested: padBodyRoot.tearOffRequested()
        onTearDragStarted: (sourceItem, mx, my) => padBodyRoot.tearDragStarted(sourceItem, mx, my)
        onTearDragMoved: (sourceItem, mx, my) => padBodyRoot.tearDragMoved(sourceItem, mx, my)
        onTearDragFinished: (sourceItem, mx, my, committed) => padBodyRoot.tearDragFinished(sourceItem, mx, my, committed)
    }
}
