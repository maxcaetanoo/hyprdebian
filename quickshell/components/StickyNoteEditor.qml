import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

// Editor contínuo de Nota Adesiva (documento único sem blocos fragmentados)
// - Texto contínuo com negrito (**), itálico (*), checklists clicáveis ([ ]/[x]) e tópicos (•)
// - Copiar/recortar (Ctrl+C, Ctrl+X, y, Y, dd) SEMPRE remove marcadores de checkbox e bullet
// - Modos estilo Neovim (Normal / Insert / Visual) + barra inferior auto-ocultável + seletor circular de cor + conta-gotas
Item {
    id: editorRoot

    required property var noteData
    property bool isDetachedMode: false
    property bool isCompactMode: false
    property bool isEditLocked: false
    property bool isHoldDragActive: false
    property bool showHeaderControls: true
    property bool reserveTopRightControls: true
    property real cornerRadius: 18
    property bool topLeftFlat: false
    property bool topRightFlat: false
    property int padPageIndex: 0
    property int padPageCount: 1
    property string hostInstanceKey: ""
    property bool isHostPointerOver: false

    // Modos estilo Neovim: "none" | "normal" | "insert" | "visual"
    property string vimMode: "none"
    property string pendingOperator: ""
    property string statusToastText: ""
    property string liveContent: ""
    property int selectedLineIndex: 0
    property bool isTitleEditing: false
    property string pendingDeleteTabId: ""
    property var activeTrashHitTarget: null
    readonly property bool hasPendingDelete: !editorRoot.isDetachedMode && pendingDeleteTabId.length > 0
    readonly property color deleteInkColor: Theme.dangerRedInk
    property real pageWheelAccum: 0
    property bool isFooterRevealed: false
    property bool isColorPickerOpen: false
    property bool isPageBadgeVisible: false
    property int lastNotifiedPageIndex: -1
    property string lastSyncedNoteId: ""
    property bool isApplyingExternalSync: false

    readonly property int footerFullHeight: editorRoot.isCompactMode ? 24 : 28
    readonly property bool isBodyEditing: !editorRoot.isEditLocked && (vimMode === "insert" || vimMode === "visual") && !isTitleEditing
    readonly property bool isTyping: isBodyEditing || isTitleEditing
    readonly property bool isKeyboardRequested: !editorRoot.isEditLocked && (vimMode !== "none" || isTitleEditing)
    property bool wasKeyboardActiveInCurrentTab: false

    onIsKeyboardRequestedChanged: {
        if (isKeyboardRequested) {
            wasKeyboardActiveInCurrentTab = true;
            return;
        }
        if (!editorRoot.isDetachedMode && wasKeyboardActiveInCurrentTab) {
            wasKeyboardActiveInCurrentTab = false;
            Qt.callLater(() => {
                if (!editorRoot.isDetachedMode && editorRoot.noteData) {
                    editorRoot.flushAndBroadcastEdits();
                    StickyNotesStore.pruneEmptyGenericPadTabs("", "", true);
                }
            });
        }
    }

    function ensureRequestedKeyboardFocus(): void {
        if (!editorRoot.isKeyboardRequested) return;
        if (editorRoot.isTitleEditing && titleInput) {
            titleInput.forceActiveFocus();
        } else if (editorRoot.isBodyEditing && mainEdit) {
            mainEdit.forceActiveFocus();
        } else if (editorRoot.vimMode === "normal" && normalKeyScope) {
            normalKeyScope.forceActiveFocus();
        }
    }
    readonly property bool isPointerOverFooterArea: bottomSensorHover.hovered
        || footerHoverHandler.hovered
        || colorPopoverHover.hovered
        || editorRoot.isColorPickerOpen
        || padFooterHoldArea.pressed
        || editorRoot.isHoldDragActive
    readonly property var palette: StickyNotesStore.getPaperPalette(noteData ? noteData.paperColor : "color3")
    readonly property var nextPalette: StickyNotesStore.nextPadPalette
    readonly property var displayLines: StickyNotesStore.parseDisplayLines(editorRoot.liveContent)
    readonly property var checkLinesMeta: {
        let lines = (editorRoot.liveContent || "").split("\n");
        let list = [];
        let offset = 0;
        for (let i = 0; i < lines.length; i++) {
            let line = lines[i];
            let m = line.match(/^\[([ xX])\](?: |$)/);
            if (m) {
                list.push({
                    lineIndex: i,
                    charStart: offset,
                    checked: (m[1] === "x" || m[1] === "X")
                });
            }
            offset += line.length + 1;
        }
        return list;
    }

    function syncHostHoverState(): void {
        if (!editorRoot.isHostPointerOver && editorRoot.noteData) {
            editorRoot.flushAndBroadcastEdits();
        }
        if (editorRoot.hostInstanceKey.length > 0) {
            StickyNotesStore.setNotePointerHovered(
                editorRoot.hostInstanceKey,
                editorRoot.noteData ? editorRoot.noteData.id : "",
                editorRoot.isHostPointerOver
            );
        }
    }

    onIsHostPointerOverChanged: syncHostHoverState()
    Component.onDestruction: {
        if (editorRoot.hostInstanceKey.length > 0) {
            StickyNotesStore.setNotePointerHovered(editorRoot.hostInstanceKey, "", false);
        }
    }

    function toggleCheckInLiveEdit(charStart): void {
        if (!editorRoot.noteData || !mainEdit) return;
        let src = mainEdit.text;
        if (charStart < 0 || charStart + 3 > src.length) return;
        let slice = src.slice(charStart, charStart + 3);
        let replacement = (slice === "[ ]") ? "[x]" : ((slice === "[x]" || slice === "[X]") ? "[ ]" : "");
        if (replacement.length === 0) return;
        let savedCur = mainEdit.cursorPosition;
        let updated = src.slice(0, charStart) + replacement + src.slice(charStart + 3);
        editorRoot.isApplyingExternalSync = true;
        mainEdit.text = updated;
        mainEdit.cursorPosition = Math.min(updated.length, savedCur);
        editorRoot.isApplyingExternalSync = false;
        editorRoot.liveContent = updated;
        StickyNotesStore.setNoteContent(editorRoot.noteData.id, updated, false);
        StickyNotesStore.broadcastNoteSync(editorRoot.noteData.id);
        mainEdit.layoutVersion += 1;
        mainEdit.forceActiveFocus();
    }

    signal tearOffRequested()
    signal tearDragStarted(var sourceItem, real mx, real my)
    signal tearDragMoved(var sourceItem, real mx, real my)
    signal tearDragFinished(var sourceItem, real mx, real my, bool committed)
    signal dockBackRequested()
    signal resizeDetachedRequested()
    signal padHoldPressed(var sourceItem, real mx, real my)
    signal padHoldMoved(var sourceItem, real mx, real my)
    signal padHoldReleased()
    signal focusReleaseRequested()

    onIsPointerOverFooterAreaChanged: {
        if (isPointerOverFooterArea) {
            footerHideTimer.stop();
            editorRoot.isFooterRevealed = true;
        } else if (editorRoot.isFooterRevealed) {
            footerHideTimer.restart();
        }
    }

    onSelectedLineIndexChanged: {
        if (editorRoot.vimMode === "normal" && richLinesRepeater && bodyFlick && bodyFlick.height > 40) {
            let item = richLinesRepeater.itemAt(editorRoot.selectedLineIndex);
            if (!item) return;
            let pt = item.mapToItem(bodyFlick.contentItem, 0, 0);
            let itemTop = pt.y;
            let itemBottom = pt.y + item.height;
            let bottomSafeReserve = editorRoot.footerFullHeight + 14;
            let maxY = Math.max(0, bodyFlick.contentHeight - bodyFlick.height);
            let visibleTop = bodyFlick.contentY + 6;
            let visibleBottom = bodyFlick.contentY + Math.max(24, bodyFlick.height - bottomSafeReserve);
            if (itemBottom > visibleBottom) {
                bodyFlick.contentY = Math.max(0, Math.min(maxY, itemBottom - Math.max(24, bodyFlick.height - bottomSafeReserve)));
            } else if (itemTop < visibleTop) {
                bodyFlick.contentY = Math.max(0, Math.min(maxY, itemTop - 6));
            }
        }
    }

    onPadPageIndexChanged: {
        if (!editorRoot.isDetachedMode && editorRoot.padPageCount > 1 && lastNotifiedPageIndex !== -1 && lastNotifiedPageIndex !== padPageIndex) {
            editorRoot.triggerPageBadge();
        }
        lastNotifiedPageIndex = padPageIndex;
    }

    onNoteDataChanged: {
        if (!noteData) {
            lastSyncedNoteId = "";
            liveContent = "";
            clearTypingFocus();
            return;
        }
        let switchedPage = (noteData.id !== lastSyncedNoteId);
        lastSyncedNoteId = noteData.id;

        let incomingContent = noteData.content || "";
        if (switchedPage || !mainEdit.activeFocus) {
            liveContent = incomingContent;
            if (mainEdit && mainEdit.text !== incomingContent) {
                mainEdit.text = incomingContent;
            }
        }
        if (switchedPage) {
            let wasNormal = (editorRoot.vimMode === "normal");
            editorRoot.wasKeyboardActiveInCurrentTab = false;
            clearTypingFocus();
            selectedLineIndex = 0;
            if (wasNormal) {
                enterNormalMode(0);
            }
        }
        if (editorRoot.pendingDeleteTabId.length > 0) {
            let stillExists = StickyNotesStore.getNoteById(editorRoot.pendingDeleteTabId);
            if (!stillExists || stillExists.detached) {
                editorRoot.pendingDeleteTabId = "";
            }
        }
        if (titleInput && (!titleInput.activeFocus || switchedPage)) {
            let expectedTitle = noteData.title || "";
            if (titleInput.text !== expectedTitle) {
                titleInput.text = expectedTitle;
            }
        }
        Qt.callLater(editorRoot.syncHostHoverState);
    }

    function triggerPageBadge(): void {
        if (editorRoot.isDetachedMode || editorRoot.padPageCount <= 1) return;
        editorRoot.isPageBadgeVisible = true;
        pageBadgeHideTimer.restart();
    }

    function showToast(label): void {
        editorRoot.statusToastText = label;
        toastHideTimer.restart();
    }

    function handlePageWheel(deltaY, deltaX): void {
        if (editorRoot.isDetachedMode || editorRoot.isEditLocked || editorRoot.padPageCount <= 1) return;
        let dy = (deltaY !== undefined) ? deltaY : 0;
        let dx = (deltaX !== undefined) ? deltaX : 0;
        let delta = (Math.abs(dy) >= Math.abs(dx)) ? dy : dx;
        if (delta === 0) return;

        pageWheelAccum += delta;
        pageWheelResetTimer.restart();
        if (pageWheelAccum <= -45) {
            StickyNotesStore.stepPadPage(1);
            editorRoot.triggerPageBadge();
            pageWheelAccum = 0;
        } else if (pageWheelAccum >= 45) {
            StickyNotesStore.stepPadPage(-1);
            editorRoot.triggerPageBadge();
            pageWheelAccum = 0;
        }
    }

    Connections {
        target: StickyNotesStore
        function onNoteTextUpdated(noteId, content, title) {
            if (!editorRoot.noteData || editorRoot.noteData.id !== noteId) return;
            editorRoot.isApplyingExternalSync = true;
            if (!mainEdit || !mainEdit.activeFocus) {
                if (editorRoot.liveContent !== content) {
                    editorRoot.liveContent = content;
                }
                if (mainEdit && mainEdit.text !== content) {
                    mainEdit.text = content;
                }
            }
            if (!titleInput || !titleInput.activeFocus) {
                if (titleInput && titleInput.text !== title) {
                    titleInput.text = title;
                }
            }
            editorRoot.isApplyingExternalSync = false;
        }
    }

    function flushAndBroadcastEdits(): void {
        if (!editorRoot.noteData || !editorRoot.noteData.id) return;
        let id = editorRoot.noteData.id;
        if (mainEdit && (editorRoot.isBodyEditing || mainEdit.activeFocus)) {
            editorRoot.liveContent = mainEdit.text;
            StickyNotesStore.setNoteContent(id, mainEdit.text, false);
        }
        if (titleInput && (editorRoot.isTitleEditing || titleInput.activeFocus)) {
            StickyNotesStore.setNoteTitle(id, titleInput.text);
        }
        StickyNotesStore.broadcastNoteSync(id);
    }

    function clearTypingFocus(): void {
        editorRoot.flushAndBroadcastEdits();
        editorRoot.vimMode = "none";
        editorRoot.pendingOperator = "";
        editorRoot.isTitleEditing = false;
        editorRoot.isColorPickerOpen = false;
        if (titleInput && titleInput.activeFocus) {
            titleInput.focus = false;
        }
        if (mainEdit && mainEdit.activeFocus) {
            mainEdit.focus = false;
        }
    }

    function releaseKeyboardFocus(): void {
        editorRoot.clearTypingFocus();
        editorRoot.focusReleaseRequested();
    }

    // Calcula posição inicial e final (índices de caractere) de uma linha no texto contínuo
    function getLineCharBounds(text, lineIdx): var {
        let lines = (text || "").split("\n");
        let safeIdx = Math.max(0, Math.min(lines.length - 1, lineIdx));
        let start = 0;
        for (let i = 0; i < safeIdx; i++) {
            start += lines[i].length + 1;
        }
        let end = start + lines[safeIdx].length;
        return { index: safeIdx, start: start, end: end, text: lines[safeIdx], total: lines.length };
    }

    function getLineIndexFromCursor(text, cursorPos): int {
        let before = (text || "").slice(0, Math.max(0, cursorPos));
        let count = 0;
        for (let i = 0; i < before.length; i++) {
            if (before.charAt(i) === "\n") count++;
        }
        return count;
    }

    function enterNormalMode(lineIdx): void {
        if (editorRoot.isEditLocked || !editorRoot.noteData) return;
        let lines = (editorRoot.liveContent || "").split("\n");
        if (lineIdx !== undefined && lineIdx >= 0) {
            editorRoot.selectedLineIndex = Math.max(0, Math.min(lines.length - 1, lineIdx));
        } else if (mainEdit && mainEdit.visible) {
            editorRoot.selectedLineIndex = getLineIndexFromCursor(mainEdit.text, mainEdit.cursorPosition);
        } else {
            editorRoot.selectedLineIndex = Math.max(0, Math.min(lines.length - 1, editorRoot.selectedLineIndex));
        }
        editorRoot.isTitleEditing = false;
        editorRoot.pendingOperator = "";
        editorRoot.vimMode = "normal";
        if (titleInput && titleInput.activeFocus) titleInput.focus = false;
        if (mainEdit && mainEdit.activeFocus) mainEdit.focus = false;
        Qt.callLater(() => {
            if (editorRoot.vimMode === "normal") {
                vimNormalKeyScope.forceActiveFocus();
            }
        });
    }

    function enterInsertAtLine(lineIdx, atStart): void {
        if (editorRoot.isEditLocked || !editorRoot.noteData) return;
        if (titleInput && titleInput.activeFocus) titleInput.focus = false;
        editorRoot.isTitleEditing = false;
        editorRoot.pendingOperator = "";
        editorRoot.vimMode = "insert";
        let bounds = getLineCharBounds(editorRoot.liveContent, lineIdx !== undefined ? lineIdx : editorRoot.selectedLineIndex);
        editorRoot.selectedLineIndex = bounds.index;
        let pm = bounds.text.match(/^\[[ xX]\] ?/);
        let safeStart = bounds.start + (pm ? pm[0].length : 0);
        let targetPos = atStart ? safeStart : bounds.end;
        Qt.callLater(() => {
            if (mainEdit && editorRoot.isBodyEditing) {
                if (mainEdit.text !== editorRoot.liveContent) {
                    mainEdit.text = editorRoot.liveContent;
                }
                mainEdit.cursorPosition = Math.max(0, Math.min(mainEdit.text.length, targetPos));
                mainEdit.forceActiveFocus();
                mainEdit.layoutVersion += 1;
                editorRoot.ensureCaretVisible(mainEdit);
            }
        });
    }

    function enterVisualAtLine(lineIdx): void {
        if (editorRoot.isEditLocked || !editorRoot.noteData) return;
        if (titleInput && titleInput.activeFocus) titleInput.focus = false;
        editorRoot.isTitleEditing = false;
        editorRoot.pendingOperator = "";
        editorRoot.vimMode = "visual";
        let bounds = getLineCharBounds(editorRoot.liveContent, lineIdx !== undefined ? lineIdx : editorRoot.selectedLineIndex);
        editorRoot.selectedLineIndex = bounds.index;
        // Seleciona apenas o conteúdo da linha (pulando prefixo [ ] / [x] / • para nunca copiar caixa/bullet!)
        let prefixMatch = bounds.text.match(/^[ \t]*(?:\[[ xX]\]|•)\s*/);
        let contentStart = bounds.start + (prefixMatch ? prefixMatch[0].length : 0);
        Qt.callLater(() => {
            if (mainEdit && editorRoot.isBodyEditing) {
                if (mainEdit.text !== editorRoot.liveContent) {
                    mainEdit.text = editorRoot.liveContent;
                }
                mainEdit.forceActiveFocus();
                mainEdit.select(contentStart, bounds.end);
            }
        });
    }

    function clearPendingDelete(): void {
        editorRoot.pendingDeleteTabId = "";
        editorRoot.activeTrashHitTarget = null;
    }

    function requestTabDeleteConfirm(noteId): void {
        if (editorRoot.isDetachedMode || editorRoot.isEditLocked || !noteId) return;
        editorRoot.clearTypingFocus();
        if (editorRoot.pendingDeleteTabId === noteId) {
            editorRoot.clearPendingDelete();
            return;
        }
        editorRoot.pendingDeleteTabId = noteId;
        if (deleteConfirmKeyScope) {
            deleteConfirmKeyScope.forceActiveFocus();
        }
    }

    function confirmPendingTabDelete(noteId): void {
        if (!noteId) return;
        editorRoot.clearPendingDelete();
        StickyNotesStore.deleteNote(noteId);
    }

    onIsEditLockedChanged: {
        if (isEditLocked) {
            editorRoot.clearPendingDelete();
        }
    }

    FocusScope {
        id: deleteConfirmKeyScope
        Keys.onEscapePressed: event => {
            if (editorRoot.hasPendingDelete) {
                editorRoot.clearPendingDelete();
                event.accepted = true;
            }
        }
    }

    // Detector passivo: qualquer clique dentro do editor fora da lixeira cancela a remoção
    MouseArea {
        id: cancelDeleteClickDetector
        anchors.fill: parent
        z: 95
        visible: editorRoot.hasPendingDelete
        enabled: editorRoot.hasPendingDelete
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onPressed: mouse => {
            if (editorRoot.activeTrashHitTarget) {
                let pt = mapToItem(editorRoot.activeTrashHitTarget, mouse.x, mouse.y);
                if (pt.x >= 0 && pt.x <= editorRoot.activeTrashHitTarget.width
                    && pt.y >= 0 && pt.y <= editorRoot.activeTrashHitTarget.height) {
                    mouse.accepted = false;
                    return;
                }
            }
            editorRoot.clearPendingDelete();
            mouse.accepted = false;
        }
    }

    function focusTitleField(): void {
        if (editorRoot.isEditLocked) return;
        editorRoot.pendingOperator = "";
        editorRoot.vimMode = "insert";
        editorRoot.isTitleEditing = true;
        Qt.callLater(() => {
            if (titleInput) titleInput.forceActiveFocus();
        });
    }

    // Copia para o clipboard Wayland SEMPRE removendo caixas de checkbox e bullets de tópicos
    function copyCleanToClipboard(rawText, toastLabel): void {
        let clean = StickyNotesStore.stripListMarkers(rawText || "");
        yankProc.running = false;
        yankProc.command = [
            "sh", "-c",
            "printf '%s' \"$1\" | wl-copy",
            "sh", clean
        ];
        yankProc.running = true;
        editorRoot.showToast(toastLabel || "YANK");
    }

    function yankLineOrNote(wholeNote): void {
        if (!editorRoot.noteData) return;
        if (wholeNote) {
            copyCleanToClipboard(editorRoot.liveContent, "YANK ALL");
            return;
        }
        let bounds = getLineCharBounds(editorRoot.liveContent, editorRoot.selectedLineIndex);
        copyCleanToClipboard(bounds.text, "YANK");
    }

    function cutCurrentLine(): void {
        if (!editorRoot.noteData) return;
        let lines = (editorRoot.liveContent || "").split("\n");
        let idx = Math.max(0, Math.min(lines.length - 1, editorRoot.selectedLineIndex));
        copyCleanToClipboard(lines[idx], "CUT");
        if (lines.length > 1) {
            lines.splice(idx, 1);
            editorRoot.selectedLineIndex = Math.max(0, Math.min(lines.length - 1, idx));
        } else {
            lines[0] = "";
            editorRoot.selectedLineIndex = 0;
        }
        let nextText = lines.join("\n");
        editorRoot.liveContent = nextText;
        if (mainEdit) mainEdit.text = nextText;
        StickyNotesStore.setNoteContent(editorRoot.noteData.id, nextText, false);
    }

    function pasteFromClipboard(asNewLine): void {
        if (!editorRoot.noteData || pasteProc.running) return;
        pasteProc.asNewLine = Boolean(asNewLine);
        pasteProc.buffer = "";
        pasteProc.running = true;
    }

    // Insere ou alterna prefixo de lista ([ ] ou • ) na linha atual do texto contínuo
    function toggleLinePrefix(prefix): void {
        if (!editorRoot.noteData) return;
        let text = editorRoot.isBodyEditing && mainEdit ? mainEdit.text : editorRoot.liveContent;
        let curLineIdx = editorRoot.isBodyEditing && mainEdit
            ? getLineIndexFromCursor(text, mainEdit.cursorPosition)
            : editorRoot.selectedLineIndex;

        let lines = (text || "").split("\n");
        curLineIdx = Math.max(0, Math.min(lines.length - 1, curLineIdx));
        let line = lines[curLineIdx];

        let stripped = line.replace(/^(?:\[[ xX]\] |• )/, "");
        let alreadyHas = (prefix === "[ ] ") ? /^\[[ xX]\] /.test(line) : /^• /.test(line);

        if (alreadyHas) {
            lines[curLineIdx] = stripped;
        } else {
            lines[curLineIdx] = prefix + stripped;
        }

        let updated = lines.join("\n");
        editorRoot.liveContent = updated;
        StickyNotesStore.setNoteContent(editorRoot.noteData.id, updated, false);
        editorRoot.enterInsertAtLine(curLineIdx, false);
    }

    function applyFormatToActive(marker): void {
        if (!editorRoot.noteData) return;
        let text = editorRoot.isBodyEditing && mainEdit ? mainEdit.text : editorRoot.liveContent;
        let selStart = 0;
        let selEnd = 0;
        let cPos = text.length;

        if (editorRoot.isBodyEditing && mainEdit) {
            selStart = mainEdit.selectionStart;
            selEnd = mainEdit.selectionEnd;
            cPos = mainEdit.cursorPosition;
        } else {
            let bounds = getLineCharBounds(text, editorRoot.selectedLineIndex);
            let pm = bounds.text.match(/^(?:\[[ xX]\] |• )/);
            selStart = bounds.start + (pm ? pm[0].length : 0);
            selEnd = bounds.end;
            cPos = bounds.end;
        }

        let res = StickyNotesStore.toggleInlineFormat(text, selStart, selEnd, cPos, marker);
        editorRoot.liveContent = res.text;
        StickyNotesStore.setNoteContent(editorRoot.noteData.id, res.text, false);

        if (editorRoot.isBodyEditing && mainEdit) {
            mainEdit.text = res.text;
            mainEdit.cursorPosition = Math.max(0, Math.min(res.text.length, res.cursor));
            mainEdit.forceActiveFocus();
        }
    }

    function ensureCaretVisible(editItem): void {
        if (!editItem || !editItem.visible || !bodyFlick || bodyFlick.height <= 40) return;
        let rect = editItem.cursorRectangle;
        let pt = editItem.mapToItem(bodyFlick.contentItem, rect.x, rect.y);
        let caretTop = pt.y;
        let caretBottom = pt.y + Math.max(16, rect.height);

        let bottomSafeReserve = editorRoot.footerFullHeight + 16;
        let maxY = Math.max(0, bodyFlick.contentHeight - bodyFlick.height);
        let visibleTop = bodyFlick.contentY + 6;
        let visibleBottom = bodyFlick.contentY + Math.max(24, bodyFlick.height - bottomSafeReserve);

        if (caretBottom > visibleBottom) {
            let targetY = caretBottom - Math.max(24, bodyFlick.height - bottomSafeReserve);
            bodyFlick.contentY = Math.max(0, Math.min(maxY, targetY));
        } else if (caretTop < visibleTop) {
            bodyFlick.contentY = Math.max(0, Math.min(maxY, caretTop - 6));
        }
    }

    Connections {
        target: editorRoot.Window.window
        ignoreUnknownSignals: true
        function onActiveChanged() {
            if (editorRoot.Window.window && !editorRoot.Window.window.active) {
                editorRoot.clearTypingFocus();
            }
        }
    }

    Process {
        id: yankProc
    }

    Process {
        id: pasteProc
        property bool asNewLine: false
        property string buffer: ""
        command: ["wl-paste", "--no-newline"]
        stdout: SplitParser {
            splitMarker: ""
            onRead: chunk => { pasteProc.buffer += chunk; }
        }
        onExited: exitCode => {
            if (exitCode !== 0 || pasteProc.buffer.length === 0 || !editorRoot.noteData) return;
            let pasted = StickyNotesStore.stripListMarkers(pasteProc.buffer);
            let lines = (editorRoot.liveContent || "").split("\n");
            let idx = Math.max(0, Math.min(lines.length - 1, editorRoot.selectedLineIndex));

            if (pasteProc.asNewLine) {
                lines.splice(idx + 1, 0, pasted);
                editorRoot.selectedLineIndex = idx + 1;
            } else {
                lines[idx] = (lines[idx].length > 0) ? (lines[idx] + " " + pasted) : pasted;
            }
            let nextText = lines.join("\n");
            editorRoot.liveContent = nextText;
            if (mainEdit) mainEdit.text = nextText;
            StickyNotesStore.setNoteContent(editorRoot.noteData.id, nextText, false);
            editorRoot.showToast("PASTE");
        }
    }

    Timer {
        id: footerHideTimer
        interval: 1000
        repeat: false
        onTriggered: {
            if (!editorRoot.isPointerOverFooterArea) {
                editorRoot.isFooterRevealed = false;
            }
        }
    }

    Timer {
        id: pageBadgeHideTimer
        interval: 1400
        repeat: false
        onTriggered: editorRoot.isPageBadgeVisible = false
    }

    Timer {
        id: toastHideTimer
        interval: 900
        repeat: false
        onTriggered: editorRoot.statusToastText = ""
    }

    Timer {
        id: pageWheelResetTimer
        interval: 260
        repeat: false
        onTriggered: editorRoot.pageWheelAccum = 0
    }

    Timer {
        id: pendingOpTimer
        interval: 600
        repeat: false
        onTriggered: editorRoot.pendingOperator = ""
    }

    // Modo Normal estilo Neovim sobre o texto contínuo (por linha, sem blocos)
    Item {
        id: vimNormalKeyScope
        focus: editorRoot.vimMode === "normal"

        Keys.onPressed: event => {
            if (editorRoot.vimMode !== "normal" || editorRoot.isEditLocked) return;

            let ctrl = Boolean(event.modifiers & Qt.ControlModifier);
            let shift = Boolean(event.modifiers & Qt.ShiftModifier);
            let lines = (editorRoot.liveContent || "").split("\n");
            let idx = Math.max(0, Math.min(lines.length - 1, editorRoot.selectedLineIndex));

            if (event.key === Qt.Key_Escape) {
                event.accepted = true;
                editorRoot.releaseKeyboardFocus();
                return;
            }

            if (ctrl && event.key === Qt.Key_S) {
                event.accepted = true;
                StickyNotesStore.saveNow();
                editorRoot.showToast("SAVED");
                return;
            }

            if (!ctrl && shift && event.key === Qt.Key_H) {
                event.accepted = true;
                if (!editorRoot.isDetachedMode && editorRoot.padPageCount > 1) {
                    StickyNotesStore.stepPadPage(-1);
                    editorRoot.triggerPageBadge();
                }
                return;
            }
            if (!ctrl && shift && event.key === Qt.Key_L) {
                event.accepted = true;
                if (!editorRoot.isDetachedMode && editorRoot.padPageCount > 1) {
                    StickyNotesStore.stepPadPage(1);
                    editorRoot.triggerPageBadge();
                }
                return;
            }

            if (!ctrl && (event.key === Qt.Key_J || event.key === Qt.Key_Down)) {
                event.accepted = true;
                editorRoot.selectedLineIndex = Math.min(lines.length - 1, idx + 1);
                return;
            }
            if (!ctrl && (event.key === Qt.Key_K || event.key === Qt.Key_Up)) {
                event.accepted = true;
                editorRoot.selectedLineIndex = Math.max(0, idx - 1);
                return;
            }

            if (!ctrl && event.key === Qt.Key_I) {
                event.accepted = true;
                editorRoot.enterInsertAtLine(idx, shift);
                return;
            }
            if (!ctrl && event.key === Qt.Key_A) {
                event.accepted = true;
                editorRoot.enterInsertAtLine(idx, false);
                return;
            }
            if (!ctrl && event.key === Qt.Key_O) {
                event.accepted = true;
                let prefix = shift ? "[ ] " : (/^\[[ xX]\] /.test(lines[idx]) ? "[ ] " : (/^• /.test(lines[idx]) ? "• " : ""));
                lines.splice(idx + 1, 0, prefix);
                let updated = lines.join("\n");
                editorRoot.liveContent = updated;
                StickyNotesStore.setNoteContent(editorRoot.noteData.id, updated, false);
                editorRoot.enterInsertAtLine(idx + 1, false);
                return;
            }

            if (!ctrl && event.key === Qt.Key_V) {
                event.accepted = true;
                editorRoot.enterVisualAtLine(idx);
                return;
            }

            if ((ctrl && event.key === Qt.Key_C) || (!ctrl && event.key === Qt.Key_Y)) {
                event.accepted = true;
                editorRoot.pendingOperator = "";
                editorRoot.yankLineOrNote(shift && !ctrl);
                return;
            }

            if ((ctrl && event.key === Qt.Key_V) || (!ctrl && event.key === Qt.Key_P)) {
                event.accepted = true;
                editorRoot.pasteFromClipboard(!shift);
                return;
            }

            if (ctrl && event.key === Qt.Key_X) {
                event.accepted = true;
                editorRoot.cutCurrentLine();
                return;
            }
            if (!ctrl && event.key === Qt.Key_D) {
                event.accepted = true;
                if (editorRoot.pendingOperator === "d") {
                    editorRoot.pendingOperator = "";
                    pendingOpTimer.stop();
                    editorRoot.cutCurrentLine();
                } else {
                    editorRoot.pendingOperator = "d";
                    pendingOpTimer.restart();
                }
                return;
            }

            if (!ctrl && (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                event.accepted = true;
                if (/^\[[ xX]\] /.test(lines[idx])) {
                    StickyNotesStore.toggleCheckboxAtLine(editorRoot.noteData.id, idx);
                } else {
                    editorRoot.enterInsertAtLine(idx, false);
                }
                return;
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ----------------------------------------------------------
        // 1. FAIXA SUPERIOR ÚNICA (CurveRenderer sem serrilhado + abas em círculos expansíveis)
        // ----------------------------------------------------------
        Item {
            id: headerStrip
            Layout.fillWidth: true
            Layout.preferredHeight: editorRoot.isCompactMode ? 28 : 34

            Shape {
                id: headerBg
                anchors.fill: parent
                preferredRendererType: Shape.CurveRenderer
                antialiasing: true
                enabled: false

                readonly property real tl: Math.max(0, Math.min(editorRoot.topLeftFlat ? 0 : editorRoot.cornerRadius, width * 0.5, height))
                readonly property real tr: Math.max(0, Math.min(editorRoot.topRightFlat ? 0 : editorRoot.cornerRadius, width * 0.5, height))

                ShapePath {
                    strokeColor: "transparent"
                    strokeWidth: 0
                    fillColor: editorRoot.palette.header

                    startX: 0
                    startY: headerBg.tl

                    PathArc {
                        x: headerBg.tl
                        y: 0
                        radiusX: headerBg.tl
                        radiusY: headerBg.tl
                        direction: PathArc.Clockwise
                    }

                    PathLine {
                        x: Math.max(headerBg.tl, headerBg.width - headerBg.tr)
                        y: 0
                    }

                    PathArc {
                        x: headerBg.width
                        y: headerBg.tr
                        radiusX: headerBg.tr
                        radiusY: headerBg.tr
                        direction: PathArc.Clockwise
                    }

                    PathLine {
                        x: headerBg.width
                        y: headerBg.height
                    }

                    PathLine {
                        x: 0
                        y: headerBg.height
                    }

                    PathLine {
                        x: 0
                        y: headerBg.tl
                    }
                }
            }

            readonly property int rightMarginReserved: (editorRoot.isDetachedMode || !editorRoot.reserveTopRightControls)
                ? 12
                : (WidgetManager.overlayActive ? 60 : 32)

            readonly property var activeTabItem: {
                let _v = StickyNotesStore.storeVersion;
                let _idx = editorRoot.padPageIndex;
                if (editorRoot.isDetachedMode || !tabsRepeater) return null;
                if (_idx < 0 || _idx >= tabsRepeater.count) return null;
                return tabsRepeater.itemAt(_idx);
            }

            function ensureActiveTabVisible(): void {
                if (editorRoot.isDetachedMode || !tabsFlick || !headerStrip.activeTabItem) return;
                let item = headerStrip.activeTabItem;
                let leftX = item.x;
                let rightX = item.x + item.width;
                let maxCX = Math.max(0, tabsFlick.contentWidth - tabsFlick.width);
                if (leftX < tabsFlick.contentX) {
                    tabsFlick.contentX = Math.max(0, leftX);
                } else if (rightX > tabsFlick.contentX + tabsFlick.width) {
                    tabsFlick.contentX = Math.min(maxCX, rightX - tabsFlick.width);
                }
            }

            Connections {
                target: editorRoot
                function onPadPageIndexChanged() {
                    tabsBarContainer.hoveredInactiveTabId = "";
                    tabsBarContainer.hoveredInactiveWidth = 0;
                    Qt.callLater(headerStrip.ensureActiveTabVisible);
                }
                function onPadPageCountChanged() {
                    tabsBarContainer.hoveredInactiveTabId = "";
                    tabsBarContainer.hoveredInactiveWidth = 0;
                    Qt.callLater(headerStrip.ensureActiveTabVisible);
                }
                function onIsHostPointerOverChanged() {
                    if (!editorRoot.isHostPointerOver) {
                        tabsBarContainer.hoveredInactiveTabId = "";
                        tabsBarContainer.hoveredInactiveWidth = 0;
                    }
                }
            }

            MouseArea {
                id: padHeaderHoldArea
                anchors.fill: parent
                enabled: !editorRoot.isEditLocked || pressed
                acceptedButtons: Qt.LeftButton
                cursorShape: (pressed && (editorRoot.isEditLocked || editorRoot.isHoldDragActive))
                    ? Qt.ClosedHandCursor
                    : (editorRoot.isDetachedMode ? Qt.OpenHandCursor : Qt.ArrowCursor)
                onWheel: event => {
                    editorRoot.handlePageWheel(event.angleDelta.y, event.angleDelta.x);
                    event.accepted = true;
                }
                onPressed: mouse => editorRoot.padHoldPressed(padHeaderHoldArea, mouse.x, mouse.y)
                onPositionChanged: mouse => {
                    if (pressed) editorRoot.padHoldMoved(padHeaderHoldArea, mouse.x, mouse.y);
                }
                onReleased: editorRoot.padHoldReleased()
                onCanceled: editorRoot.padHoldReleased()
            }

            // Ícone fixo apenas para folha destacada (com ponto amarelo opcional se não salva)
            Rectangle {
                visible: editorRoot.isDetachedMode
                    && Boolean(editorRoot.noteData && StickyNotesStore.dirtyVersion >= 0 && StickyNotesStore.isNoteDirty(editorRoot.noteData.id))
                anchors.left: parent.left
                anchors.leftMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                width: 7
                height: 7
                radius: 3.5
                color: "#facc15"
                border.width: 0
            }

            Text {
                visible: editorRoot.isDetachedMode
                anchors.left: parent.left
                anchors.leftMargin: (editorRoot.noteData && StickyNotesStore.dirtyVersion >= 0 && StickyNotesStore.isNoteDirty(editorRoot.noteData.id)) ? 24 : 13
                anchors.verticalCenter: parent.verticalCenter
                text: "󰐃"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: editorRoot.isCompactMode ? 11 : 12
                color: editorRoot.palette.accent
                opacity: 0.85
            }

            // Linha única de abas em círculos + botão "+" no bloco principal
            Item {
                id: tabsBarContainer
                visible: !editorRoot.isDetachedMode
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 12
                anchors.rightMargin: headerStrip.rightMarginReserved

                readonly property int inactiveSlotW: 22
                readonly property int tabSpacing: 4
                readonly property int addBtnSize: 20
                property string hoveredInactiveTabId: ""
                property real hoveredInactiveWidth: 0
                readonly property real maxHoverTabW: Math.max(76, Math.floor(tabsFlick.width * 0.48))
                readonly property real resolvedHoverW: (hoveredInactiveTabId.length > 0)
                    ? Math.min(maxHoverTabW, Math.max(inactiveSlotW, hoveredInactiveWidth))
                    : inactiveSlotW
                readonly property int inactiveSlotsWidth: {
                    let _v = StickyNotesStore.storeVersion;
                    let _p = editorRoot.pendingDeleteTabId;
                    let _h = hoveredInactiveTabId;
                    let _hw = resolvedHoverW;
                    let pages = StickyNotesStore.padPages;
                    let total = 0;
                    for (let i = 0; i < pages.length; i++) {
                        if (i === editorRoot.padPageIndex) continue;
                        let isDel = pages[i] && (pages[i].id === editorRoot.pendingDeleteTabId);
                        let isHoverExp = !isDel && pages[i] && (pages[i].id === _h);
                        total += (isDel ? 22 : (isHoverExp ? _hw : inactiveSlotW)) + tabSpacing;
                    }
                    return total;
                }
                readonly property real expandedTabW: Math.max(
                    76,
                    Math.min(
                        tabsFlick.width,
                        tabsFlick.width - inactiveSlotsWidth
                    )
                )

                Flickable {
                    id: tabsFlick
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.left: parent.left
                    anchors.right: headerAddTabBtn.left
                    anchors.rightMargin: 4
                    contentWidth: tabsRow.implicitWidth
                    contentHeight: height
                    boundsBehavior: Flickable.StopAtBounds
                    clip: true

                    Row {
                        id: tabsRow
                        height: tabsFlick.height
                        spacing: tabsBarContainer.tabSpacing

                        Repeater {
                            id: tabsRepeater
                            model: StickyNotesStore.padPages

                            delegate: Item {
                                id: tabDelegate
                                required property var modelData
                                required property int index

                                readonly property bool isActiveTab: index === editorRoot.padPageIndex
                                readonly property bool isPendingDelete: Boolean(modelData && modelData.id === editorRoot.pendingDeleteTabId)
                                readonly property bool isUnsavedDotShown: Boolean(modelData && StickyNotesStore.dirtyVersion >= 0 && StickyNotesStore.isNoteDirty(modelData.id))
                                readonly property bool isHoveredExpanded: !isActiveTab && !isPendingDelete
                                    && Boolean(modelData && modelData.id === tabsBarContainer.hoveredInactiveTabId)
                                readonly property string tabDisplayTitle: (modelData && modelData.title && modelData.title.trim().length > 0)
                                    ? modelData.title.trim()
                                    : (I18n.t("notesUntitledPage") + " " + (index + 1))
                                readonly property var tabPal: StickyNotesStore.getPaperPalette(modelData.paperColor)

                                TextMetrics {
                                    id: inactiveTabMetrics
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 11
                                    text: tabDelegate.tabDisplayTitle
                                }

                                anchors.verticalCenter: parent.verticalCenter
                                width: isActiveTab
                                    ? tabsBarContainer.expandedTabW
                                    : (isPendingDelete ? 22 : (isHoveredExpanded ? tabsBarContainer.resolvedHoverW : tabsBarContainer.inactiveSlotW))
                                height: 22

                                Behavior on width {
                                    NumberAnimation { duration: 190; easing.type: Easing.OutCubic }
                                }

                                onWidthChanged: {
                                    if (isActiveTab && tabsBarContainer.hoveredInactiveTabId.length === 0) {
                                        headerStrip.ensureActiveTabVisible();
                                    }
                                }

                                onIsPendingDeleteChanged: {
                                    if (isPendingDelete) {
                                        editorRoot.activeTrashHitTarget = isActiveTab ? activeTrashBtn : tabDelegate;
                                    } else if (editorRoot.activeTrashHitTarget === activeTrashBtn || editorRoot.activeTrashHitTarget === tabDelegate) {
                                        editorRoot.activeTrashHitTarget = null;
                                    }
                                }

                                onIsActiveTabChanged: {
                                    if (isPendingDelete) {
                                        editorRoot.activeTrashHitTarget = isActiveTab ? activeTrashBtn : tabDelegate;
                                    }
                                }

                                // Pílula/círculo sem borda com altura uniforme (22px); inativa expande no hover para revelar o nome
                                Rectangle {
                                    id: tabPill
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.left: parent.left
                                    width: parent.width
                                    height: 22
                                    radius: 11
                                    clip: true
                                    color: tabDelegate.isPendingDelete
                                        ? Theme.dangerRed
                                        : (tabDelegate.isActiveTab
                                            ? Qt.rgba(editorRoot.palette.ink.r, editorRoot.palette.ink.g, editorRoot.palette.ink.b, editorRoot.palette.isAdaptive ? 0.16 : 0.065)
                                            : (tabDelegate.isHoveredExpanded
                                                ? Qt.rgba(editorRoot.palette.ink.r, editorRoot.palette.ink.g, editorRoot.palette.ink.b, editorRoot.palette.isAdaptive ? 0.22 : 0.105)
                                                : Qt.rgba(editorRoot.palette.ink.r, editorRoot.palette.ink.g, editorRoot.palette.ink.b, editorRoot.palette.isAdaptive ? 0.14 : 0.065)))
                                    border.width: tabDelegate.isPendingDelete ? 1 : 0
                                    border.color: tabDelegate.isPendingDelete ? Qt.darker(Theme.dangerRed, 1.2) : "transparent"

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    // Bolinha amarela apenas enquanto há alterações não salvas na nota ativa
                                    Rectangle {
                                        visible: tabDelegate.isActiveTab && !tabDelegate.isPendingDelete && tabDelegate.isUnsavedDotShown
                                        anchors.left: parent.left
                                        anchors.leftMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 7
                                        height: 7
                                        radius: 3.5
                                        color: "#facc15"
                                        border.width: 0
                                    }

                                    // Nome exibido dentro da aba inativa ao expandir sob o cursor
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.leftMargin: 9
                                        anchors.rightMargin: 9
                                        visible: !tabDelegate.isActiveTab && !tabDelegate.isPendingDelete && tabPill.width > 34
                                        opacity: (tabDelegate.isHoveredExpanded && tabPill.width > 38) ? 1.0 : 0.0
                                        text: tabDelegate.tabDisplayTitle
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: editorRoot.palette.ink
                                        elide: Text.ElideRight
                                        Behavior on opacity { NumberAnimation { duration: 130 } }
                                    }

                                    // Ícone de lixeira dentro do círculo vermelho quando a aba inativa for marcada para exclusão
                                    Text {
                                        visible: !tabDelegate.isActiveTab && tabDelegate.isPendingDelete
                                        anchors.centerIn: parent
                                        text: "󰆴"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: editorRoot.deleteInkColor
                                    }
                                }

                                // Botão de lixeira dentro da aba ativa quando marcada para exclusão (botão direito)
                                Item {
                                    id: activeTrashBtn
                                    visible: tabDelegate.isActiveTab && tabDelegate.isPendingDelete
                                    anchors.right: parent.right
                                    anchors.rightMargin: 3
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 18
                                    z: 15

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 18
                                        height: 18
                                        radius: 9
                                        color: activeTrashMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.18) : "transparent"
                                    }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰆴"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: editorRoot.deleteInkColor
                                    }

                                    MouseArea {
                                        id: activeTrashMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        acceptedButtons: Qt.LeftButton
                                        onClicked: editorRoot.confirmPendingTabDelete(tabDelegate.modelData.id)
                                    }
                                }

                                HoverHandler {
                                    id: tabCircleHover
                                    onHoveredChanged: {
                                        if (tabDelegate.isActiveTab || tabDelegate.isPendingDelete || editorRoot.isEditLocked) {
                                            if (tabDelegate.modelData && tabsBarContainer.hoveredInactiveTabId === tabDelegate.modelData.id) {
                                                tabsBarContainer.hoveredInactiveTabId = "";
                                                tabsBarContainer.hoveredInactiveWidth = 0;
                                            }
                                            return;
                                        }
                                        if (hovered && tabDelegate.modelData) {
                                            tabsBarContainer.hoveredInactiveTabId = tabDelegate.modelData.id;
                                            tabsBarContainer.hoveredInactiveWidth = Math.max(58, Math.ceil(inactiveTabMetrics.advanceWidth) + 22);
                                        } else if (!hovered && tabDelegate.modelData && tabsBarContainer.hoveredInactiveTabId === tabDelegate.modelData.id) {
                                            tabsBarContainer.hoveredInactiveTabId = "";
                                            tabsBarContainer.hoveredInactiveWidth = 0;
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    enabled: !editorRoot.isEditLocked && !(tabDelegate.isActiveTab && tabDelegate.isPendingDelete)
                                    cursorShape: Qt.PointingHandCursor
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    onWheel: event => {
                                        editorRoot.handlePageWheel(event.angleDelta.y, event.angleDelta.x);
                                        event.accepted = true;
                                    }
                                    onClicked: mouse => {
                                        if (mouse.button === Qt.RightButton) {
                                            editorRoot.requestTabDeleteConfirm(tabDelegate.modelData.id);
                                            return;
                                        }
                                        if (tabDelegate.isPendingDelete) {
                                            editorRoot.confirmPendingTabDelete(tabDelegate.modelData.id);
                                            return;
                                        }
                                        if (!tabDelegate.isActiveTab) {
                                            editorRoot.flushAndBroadcastEdits();
                                            StickyNotesStore.selectPadIndex(tabDelegate.index);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Item {
                    id: headerAddTabBtn
                    width: tabsBarContainer.addBtnSize
                    height: tabsBarContainer.addBtnSize
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter

                    Rectangle {
                        anchors.centerIn: parent
                        width: 18
                        height: 18
                        radius: 9
                        color: headerAddMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"
                    }

                    Text {
                        anchors.centerIn: parent
                        text: "󰐕"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: headerAddMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.muted
                    }

                    MouseArea {
                        id: headerAddMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        enabled: !editorRoot.isEditLocked
                        onClicked: {
                            editorRoot.flushAndBroadcastEdits();
                            StickyNotesStore.addPadPage("");
                            Qt.callLater(headerStrip.ensureActiveTabVisible);
                        }
                    }
                }
            }

            // Campo único de edição de título: posicionado na área expandida da aba ativa (ou barra inteira na folha destacada)
            Item {
                id: titleEditorBox
                z: 10
                clip: true

                readonly property bool isActivePendingDelete: !editorRoot.isDetachedMode
                    && Boolean(editorRoot.noteData && editorRoot.pendingDeleteTabId === editorRoot.noteData.id)
                readonly property bool isActiveUnsaved: Boolean(editorRoot.noteData && StickyNotesStore.dirtyVersion >= 0 && StickyNotesStore.isNoteDirty(editorRoot.noteData.id))

                x: editorRoot.isDetachedMode
                    ? (isActiveUnsaved ? 42 : 31)
                    : Math.max(
                        tabsBarContainer.x,
                        tabsBarContainer.x + (headerStrip.activeTabItem ? (headerStrip.activeTabItem.x - tabsFlick.contentX + ((isActiveUnsaved && !isActivePendingDelete) ? 20 : 9)) : 9)
                    )
                y: editorRoot.isDetachedMode ? 0 : (editorRoot.isCompactMode ? 3 : 6)
                width: editorRoot.isDetachedMode
                    ? Math.max(40, headerStrip.width - (isActiveUnsaved ? 39 : 28) - headerStrip.rightMarginReserved)
                    : Math.max(
                        32,
                        Math.min(
                            tabsBarContainer.x + tabsFlick.width - x - (isActivePendingDelete ? 25 : 6),
                            headerStrip.activeTabItem ? (headerStrip.activeTabItem.width - (isActivePendingDelete ? 34 : ((isActiveUnsaved ? 26 : 15)))) : 100
                        )
                    )
                height: editorRoot.isDetachedMode ? headerStrip.height : 22

                TextInput {
                    id: titleInput
                    anchors.fill: parent
                    verticalAlignment: TextInput.AlignVCenter
                    text: editorRoot.noteData ? (editorRoot.noteData.title || "") : ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: editorRoot.isDetachedMode ? (editorRoot.isCompactMode ? 11 : 12) : 11
                    color: titleEditorBox.isActivePendingDelete ? editorRoot.deleteInkColor : editorRoot.palette.ink
                    selectionColor: editorRoot.palette.accent
                    selectedTextColor: "#ffffff"
                    clip: true
                    readOnly: editorRoot.isEditLocked || titleEditorBox.isActivePendingDelete

                    onActiveFocusChanged: {
                        if (activeFocus) {
                            editorRoot.isTitleEditing = true;
                            editorRoot.vimMode = "insert";
                        } else {
                            if (editorRoot.noteData) {
                                StickyNotesStore.setNoteTitle(editorRoot.noteData.id, text);
                                StickyNotesStore.broadcastNoteSync(editorRoot.noteData.id);
                            }
                        }
                    }

                    TapHandler {
                        enabled: !editorRoot.isEditLocked && !titleEditorBox.isActivePendingDelete
                        acceptedButtons: Qt.LeftButton
                        onTapped: {
                            editorRoot.isTitleEditing = true;
                            editorRoot.vimMode = "insert";
                            titleInput.forceActiveFocus();
                        }
                    }

                    TapHandler {
                        enabled: !editorRoot.isDetachedMode && !editorRoot.isEditLocked
                        acceptedButtons: Qt.RightButton
                        onTapped: {
                            if (editorRoot.noteData) {
                                editorRoot.requestTabDeleteConfirm(editorRoot.noteData.id);
                            }
                        }
                    }

                    onTextEdited: {
                        if (editorRoot.noteData) {
                            StickyNotesStore.setNoteTitle(editorRoot.noteData.id, text);
                        }
                    }

                    Keys.onPressed: event => {
                        if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_S) {
                            event.accepted = true;
                            StickyNotesStore.saveNow();
                            editorRoot.showToast("SAVED");
                            editorRoot.enterNormalMode(editorRoot.selectedLineIndex);
                        } else if (event.key === Qt.Key_Escape) {
                            event.accepted = true;
                            editorRoot.enterNormalMode(editorRoot.selectedLineIndex);
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            event.accepted = true;
                            editorRoot.enterInsertAtLine(editorRoot.selectedLineIndex, false);
                        }
                    }

                    Text {
                        anchors.fill: parent
                        verticalAlignment: Text.AlignVCenter
                        visible: !titleInput.text && !titleInput.activeFocus
                        text: editorRoot.isDetachedMode
                            ? I18n.t("notesTitlePlaceholder")
                            : (I18n.t("notesUntitledPage") + " " + (editorRoot.padPageIndex + 1))
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: editorRoot.isDetachedMode ? (editorRoot.isCompactMode ? 10 : 11) : 10
                        color: titleEditorBox.isActivePendingDelete ? editorRoot.deleteInkColor : editorRoot.palette.muted
                        opacity: 1.0
                        elide: Text.ElideRight
                    }
                }

                MouseArea {
                    id: titleClickOrHoldArea
                    anchors.fill: parent
                    enabled: ((!editorRoot.isEditLocked && !titleInput.activeFocus && !titleEditorBox.isActivePendingDelete) || pressed)
                    cursorShape: (pressed && (editorRoot.isEditLocked || editorRoot.isHoldDragActive)) ? Qt.ClosedHandCursor : Qt.IBeamCursor
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    property real downX: 0
                    property real downY: 0
                    onWheel: event => {
                        editorRoot.handlePageWheel(event.angleDelta.y, event.angleDelta.x);
                        event.accepted = true;
                    }
                    onPressed: mouse => {
                        if (mouse.button === Qt.RightButton) {
                            if (!editorRoot.isDetachedMode && editorRoot.noteData) {
                                editorRoot.requestTabDeleteConfirm(editorRoot.noteData.id);
                            }
                            return;
                        }
                        downX = mouse.x;
                        downY = mouse.y;
                        editorRoot.padHoldPressed(titleClickOrHoldArea, mouse.x, mouse.y);
                    }
                    onPositionChanged: mouse => {
                        if (pressed && (mouse.buttons & Qt.LeftButton)) {
                            editorRoot.padHoldMoved(titleClickOrHoldArea, mouse.x, mouse.y);
                        }
                    }
                    onReleased: mouse => {
                        if (mouse.button === Qt.RightButton) return;
                        let becameDrag = editorRoot.isEditLocked || editorRoot.isHoldDragActive;
                        let moved = Math.hypot(mouse.x - downX, mouse.y - downY) > 8;
                        editorRoot.padHoldReleased();
                        if (!becameDrag && !editorRoot.isEditLocked && !editorRoot.isHoldDragActive && !moved) {
                            editorRoot.focusTitleField();
                        }
                    }
                    onCanceled: editorRoot.padHoldReleased()
                }
            }
        }

        // ----------------------------------------------------------
        // 2. CORPO ÚNICO CONTÍNUO (Visualização Rica + Editor Contínuo Único)
        // ----------------------------------------------------------
        Item {
            id: bodyContainer
            Layout.fillWidth: true
            Layout.fillHeight: true

            Flickable {
                id: bodyFlick
                anchors.fill: parent
                contentWidth: width
                contentHeight: Math.max(
                    height,
                    (editorRoot.isBodyEditing ? mainEdit.implicitHeight : richLinesCol.implicitHeight)
                        + editorRoot.footerFullHeight + 34
                )
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                property real lastBodyHeight: 0

                onHeightChanged: {
                    if (lastBodyHeight > 0 && height > 0) {
                        let dh = lastBodyHeight - height;
                        if (Math.abs(dh) > 0.1) {
                            let maxY = Math.max(0, contentHeight - height);
                            if (maxY > 0) {
                                contentY = Math.max(0, Math.min(maxY, contentY + dh));
                            } else if (contentY > 0) {
                                contentY = 0;
                            }
                        }
                    }
                    lastBodyHeight = height;
                }

                // Clique em área vazia entra em Inserção no final do texto
                MouseArea {
                    anchors.fill: parent
                    z: -1
                    enabled: !editorRoot.isEditLocked && !editorRoot.isBodyEditing
                    cursorShape: Qt.IBeamCursor
                    onClicked: {
                        let lines = (editorRoot.liveContent || "").split("\n");
                        editorRoot.enterInsertAtLine(lines.length - 1, false);
                    }
                }

                // A. MODO VISUALIZAÇÃO / NORMAL (Checklists clicáveis, Tópicos com bullet e Texto em Negrito/Itálico)
                Column {
                    id: richLinesCol
                    visible: !editorRoot.isBodyEditing
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.topMargin: 10
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    spacing: 5

                    // Placeholder quando a nota está completamente vazia
                    Text {
                        visible: editorRoot.liveContent.length === 0
                        width: parent.width
                        text: I18n.t("notesBodyPlaceholder")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: editorRoot.palette.muted
                        opacity: 1.0
                        wrapMode: Text.Wrap

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.IBeamCursor
                            enabled: !editorRoot.isEditLocked
                            onClicked: editorRoot.enterInsertAtLine(0, false)
                        }
                    }

                    Repeater {
                        id: richLinesRepeater
                        model: editorRoot.liveContent.length > 0 ? editorRoot.displayLines : []

                        delegate: Rectangle {
                            id: lineDelegate
                            required property var modelData

                            readonly property bool isCheck: modelData.type === "check"
                            readonly property bool isBullet: modelData.type === "bullet"
                            readonly property bool isChecked: Boolean(modelData.checked)
                            readonly property bool isSelectedLine: editorRoot.vimMode === "normal"
                                && editorRoot.selectedLineIndex === modelData.lineIndex

                            width: richLinesCol.width
                            height: Math.max(19, lineRow.implicitHeight)
                            radius: 6
                            color: isSelectedLine
                                ? Qt.rgba(editorRoot.palette.ink.r, editorRoot.palette.ink.g, editorRoot.palette.ink.b, editorRoot.palette.isAdaptive ? 0.14 : 0.06)
                                : "transparent"

                            RowLayout {
                                id: lineRow
                                anchors.left: parent.left
                                anchors.right: parent.right
                                spacing: 7

                                // Checkbox HTML interativa sem bordas (fundo suave da barra superior / accent quando marcada)
                                Item {
                                    visible: lineDelegate.isCheck
                                    Layout.preferredWidth: 18
                                    Layout.preferredHeight: 18
                                    Layout.alignment: Qt.AlignTop

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 16
                                        height: 16
                                        radius: 5
                                        color: lineDelegate.isChecked
                                            ? editorRoot.palette.accent
                                            : (lineCheckMouse.containsMouse
                                                ? Theme.mixOpaque(editorRoot.palette.header, editorRoot.palette.accent, 0.25)
                                                : editorRoot.palette.header)
                                        border.width: 0
                                        Behavior on color { ColorAnimation { duration: 140 } }

                                        Text {
                                            anchors.centerIn: parent
                                            visible: lineDelegate.isChecked
                                            text: "󰄬"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: true
                                            font.pixelSize: 10
                                            color: editorRoot.palette.isAdaptive ? "#11111b" : "#ffffff"
                                        }
                                    }

                                    MouseArea {
                                        id: lineCheckMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !editorRoot.isEditLocked
                                        onClicked: {
                                            if (editorRoot.noteData) {
                                                StickyNotesStore.toggleCheckboxAtLine(editorRoot.noteData.id, lineDelegate.modelData.lineIndex);
                                            }
                                        }
                                    }
                                }

                                // Marcador de tópico visual (não selecionável nem copiável!)
                                Item {
                                    visible: lineDelegate.isBullet
                                    Layout.preferredWidth: 14
                                    Layout.preferredHeight: 18
                                    Layout.alignment: Qt.AlignTop

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 5
                                        height: 5
                                        radius: 2.5
                                        color: editorRoot.palette.accent
                                    }
                                }

                                // Texto rico da linha (**negrito** / *itálico*)
                                Text {
                                    Layout.fillWidth: true
                                    textFormat: Text.RichText
                                    wrapMode: Text.Wrap
                                    text: lineDelegate.modelData.text.length > 0
                                        ? StickyNotesStore.renderFormattedHtml(lineDelegate.modelData.text)
                                        : "&nbsp;"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    font.strikeout: lineDelegate.isCheck && lineDelegate.isChecked
                                    color: (lineDelegate.isCheck && lineDelegate.isChecked) ? editorRoot.palette.muted : editorRoot.palette.ink
                                    opacity: (lineDelegate.isCheck && lineDelegate.isChecked) ? 0.65 : 1.0
                                    lineHeight: 1.30
                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.IBeamCursor
                                        enabled: !editorRoot.isEditLocked
                                        onClicked: editorRoot.enterInsertAtLine(lineDelegate.modelData.lineIndex, false)
                                    }
                                }
                            }
                        }
                    }
                }

                // B. MODO EDIÇÃO CONTÍNUA ÚNICA (Um único TextEdit com checkboxes HTML ao vivo sobre [ ] e [x]!)
                TextEdit {
                    id: mainEdit
                    visible: editorRoot.isBodyEditing
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.topMargin: 10
                    anchors.leftMargin: 14
                    anchors.rightMargin: 14
                    wrapMode: TextEdit.Wrap
                    text: editorRoot.liveContent
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: editorRoot.palette.ink
                    selectionColor: editorRoot.palette.accent
                    selectedTextColor: "#ffffff"
                    selectByMouse: true

                    property int layoutVersion: 0

                    onWidthChanged: Qt.callLater(() => mainEdit.layoutVersion += 1)
                    onVisibleChanged: if (visible) Qt.callLater(() => mainEdit.layoutVersion += 1)
                    onLineCountChanged: Qt.callLater(() => mainEdit.layoutVersion += 1)

                    onCursorPositionChanged: {
                        if (visible && activeFocus && selectedText.length === 0) {
                            let curIdx = editorRoot.getLineIndexFromCursor(text, cursorPosition);
                            let bounds = editorRoot.getLineCharBounds(text, curIdx);
                            let pm = bounds.text.match(/^\[[ xX]\](?: |$)/);
                            if (pm) {
                                let afterPrefix = bounds.start + pm[0].length;
                                if (cursorPosition > bounds.start && cursorPosition < afterPrefix) {
                                    cursorPosition = afterPrefix;
                                }
                            }
                        }
                    }

                    onCursorRectangleChanged: {
                        if (visible && activeFocus) {
                            editorRoot.selectedLineIndex = editorRoot.getLineIndexFromCursor(text, cursorPosition);
                            editorRoot.ensureCaretVisible(mainEdit);
                        }
                    }

                    onActiveFocusChanged: {
                        if (!activeFocus && editorRoot.noteData && !editorRoot.isApplyingExternalSync) {
                            editorRoot.liveContent = text;
                            StickyNotesStore.setNoteContent(editorRoot.noteData.id, text, false);
                            StickyNotesStore.broadcastNoteSync(editorRoot.noteData.id);
                        }
                    }

                    onTextChanged: {
                        if (!editorRoot.isApplyingExternalSync && visible && editorRoot.noteData && activeFocus) {
                            editorRoot.liveContent = text;
                            StickyNotesStore.setNoteContent(editorRoot.noteData.id, text, false);
                        }
                        Qt.callLater(() => mainEdit.layoutVersion += 1);
                    }

                    // Overlays ao vivo convertendo "[ ]" e "[x]" em checkboxes HTML clicáveis durante a escrita
                    Repeater {
                        model: editorRoot.isBodyEditing ? editorRoot.checkLinesMeta : []

                        delegate: Item {
                            id: liveCheckOverlay
                            required property var modelData

                            readonly property rect startRect: {
                                let _v = mainEdit.layoutVersion;
                                if (!mainEdit.visible || modelData.charStart < 0 || modelData.charStart + 3 > mainEdit.text.length) {
                                    return Qt.rect(0, 0, 0, 0);
                                }
                                return mainEdit.positionToRectangle(modelData.charStart);
                            }
                            readonly property rect endRect: {
                                let _v = mainEdit.layoutVersion;
                                if (!mainEdit.visible || modelData.charStart < 0 || modelData.charStart + 3 > mainEdit.text.length) {
                                    return Qt.rect(0, 0, 0, 0);
                                }
                                return mainEdit.positionToRectangle(modelData.charStart + 3);
                            }

                            visible: mainEdit.visible && endRect.x > startRect.x && startRect.height > 4
                            x: Math.floor(startRect.x) - 1
                            y: Math.floor(startRect.y)
                            width: Math.max(20, Math.ceil(endRect.x - startRect.x) + 2)
                            height: Math.max(17, Math.ceil(startRect.height))
                            z: 10

                            Rectangle {
                                anchors.fill: parent
                                color: editorRoot.palette.paper
                            }

                            Rectangle {
                                anchors.centerIn: parent
                                width: 16
                                height: 16
                                radius: 5
                                color: liveCheckOverlay.modelData.checked
                                    ? editorRoot.palette.accent
                                    : (liveChkMouse.containsMouse
                                        ? Theme.mixOpaque(editorRoot.palette.header, editorRoot.palette.accent, 0.25)
                                        : editorRoot.palette.header)
                                border.width: 0
                                Behavior on color { ColorAnimation { duration: 140 } }

                                Text {
                                    anchors.centerIn: parent
                                    visible: liveCheckOverlay.modelData.checked
                                    text: "󰄬"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: editorRoot.palette.isAdaptive ? "#11111b" : "#ffffff"
                                }
                            }

                            MouseArea {
                                id: liveChkMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onPressed: mouse => { mouse.accepted = true; }
                                onClicked: editorRoot.toggleCheckInLiveEdit(liveCheckOverlay.modelData.charStart)
                            }
                        }
                    }

                    Keys.onPressed: event => {
                        let ctrl = Boolean(event.modifiers & Qt.ControlModifier);
                        let shift = Boolean(event.modifiers & Qt.ShiftModifier);

                        // Backspace logo após a checkbox HTML remove todo o prefixo [ ] / [x] de uma vez
                        if (!ctrl && !shift && event.key === Qt.Key_Backspace && selectedText.length === 0) {
                            let curIdx = editorRoot.getLineIndexFromCursor(text, cursorPosition);
                            let bounds = editorRoot.getLineCharBounds(text, curIdx);
                            let pm = bounds.text.match(/^\[[ xX]\](?: |$)/);
                            if (pm && cursorPosition === bounds.start + pm[0].length) {
                                event.accepted = true;
                                remove(bounds.start, bounds.start + pm[0].length);
                                return;
                            }
                        }
                        if (!ctrl && !shift && event.key === Qt.Key_Left && selectedText.length === 0) {
                            let curIdx = editorRoot.getLineIndexFromCursor(text, cursorPosition);
                            let bounds = editorRoot.getLineCharBounds(text, curIdx);
                            let pm = bounds.text.match(/^\[[ xX]\](?: |$)/);
                            if (pm && cursorPosition === bounds.start + pm[0].length) {
                                event.accepted = true;
                                if (curIdx > 0) {
                                    cursorPosition = Math.max(0, bounds.start - 1);
                                }
                                return;
                            }
                        }

                        // Intercepta Ctrl+C e Ctrl+X para NUNCA copiar caixas de checkbox nem bullets de tópicos!
                        if (ctrl && event.key === Qt.Key_C) {
                            event.accepted = true;
                            let sel = selectedText.length > 0
                                ? selectedText
                                : editorRoot.getLineCharBounds(text, editorRoot.getLineIndexFromCursor(text, cursorPosition)).text;
                            editorRoot.copyCleanToClipboard(sel, "COPY");
                            return;
                        }
                        if (ctrl && event.key === Qt.Key_X) {
                            event.accepted = true;
                            if (selectedText.length > 0) {
                                editorRoot.copyCleanToClipboard(selectedText, "CUT");
                                remove(selectionStart, selectionEnd);
                            } else {
                                let b = editorRoot.getLineCharBounds(text, editorRoot.getLineIndexFromCursor(text, cursorPosition));
                                editorRoot.copyCleanToClipboard(b.text, "CUT");
                                let rmEnd = (b.end < text.length && text.charAt(b.end) === "\n") ? (b.end + 1) : b.end;
                                remove(b.start, rmEnd);
                            }
                            return;
                        }

                        // Atalhos do Modo Visual (y/d/p) também removem caixas/bullets ao copiar
                        if (editorRoot.vimMode === "visual" && !ctrl) {
                            if (event.key === Qt.Key_Y) {
                                event.accepted = true;
                                editorRoot.copyCleanToClipboard(selectedText.length > 0 ? selectedText : text, "YANK");
                                editorRoot.enterNormalMode(editorRoot.getLineIndexFromCursor(text, cursorPosition));
                                return;
                            }
                            if (event.key === Qt.Key_D || event.key === Qt.Key_X) {
                                event.accepted = true;
                                editorRoot.copyCleanToClipboard(selectedText, "CUT");
                                if (selectedText.length > 0) remove(selectionStart, selectionEnd);
                                editorRoot.enterNormalMode(editorRoot.getLineIndexFromCursor(text, cursorPosition));
                                return;
                            }
                            if (event.key === Qt.Key_P) {
                                event.accepted = true;
                                paste();
                                editorRoot.showToast("PASTE");
                                editorRoot.enterNormalMode(editorRoot.getLineIndexFromCursor(text, cursorPosition));
                                return;
                            }
                        }

                        // Continuação inteligente de checklists e tópicos ao pressionar Enter
                        if (!ctrl && !shift && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
                            let curIdx = editorRoot.getLineIndexFromCursor(text, cursorPosition);
                            let bounds = editorRoot.getLineCharBounds(text, curIdx);
                            if (cursorPosition === bounds.end) {
                                if (/^\[[ xX]\] $/.test(bounds.text) || /^• $/.test(bounds.text)) {
                                    // Enter em item de lista vazio remove o marcador e volta para texto normal
                                    event.accepted = true;
                                    remove(bounds.start, bounds.end);
                                    return;
                                }
                                if (/^\[[ xX]\] /.test(bounds.text)) {
                                    event.accepted = true;
                                    insert(cursorPosition, "\n[ ] ");
                                    return;
                                }
                                if (/^• /.test(bounds.text)) {
                                    event.accepted = true;
                                    insert(cursorPosition, "\n• ");
                                    return;
                                }
                            }
                        }

                        if (ctrl && event.key === Qt.Key_S) {
                            event.accepted = true;
                            StickyNotesStore.saveNow();
                            editorRoot.showToast("SAVED");
                            editorRoot.enterNormalMode(editorRoot.getLineIndexFromCursor(text, cursorPosition));
                        } else if (ctrl && event.key === Qt.Key_B) {
                            event.accepted = true;
                            editorRoot.applyFormatToActive("**");
                        } else if (ctrl && event.key === Qt.Key_I) {
                            event.accepted = true;
                            editorRoot.applyFormatToActive("*");
                        } else if (ctrl && shift && event.key === Qt.Key_L) {
                            event.accepted = true;
                            editorRoot.toggleLinePrefix("[ ] ");
                        } else if (event.key === Qt.Key_Escape) {
                            event.accepted = true;
                            editorRoot.enterNormalMode(editorRoot.getLineIndexFromCursor(text, cursorPosition));
                        }
                    }
                }
            }

            // Contador de páginas flutuante dentro da página (aparece SOMENTE ao alternar de página)
            GlassOuterShadow {
                anchors.fill: pageCounterOverlay
                active: pageCounterOverlay.visible && pageCounterOverlay.opacity > 0.05
                radius: pageCounterOverlay.radius
                opacity: pageCounterOverlay.opacity
                intensity: 0.65
                z: pageCounterOverlay.z - 1
            }

            Item {
                id: pageCounterOverlay
                readonly property real radius: 10
                visible: !editorRoot.isDetachedMode && editorRoot.padPageCount > 1 && opacity > 0.01
                opacity: editorRoot.isPageBadgeVisible ? 1.0 : 0.0
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 8
                anchors.rightMargin: 10
                height: 20
                width: pageCounterText.implicitWidth + 14
                z: 20

                Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

                SmoothRect {
                    anchors.fill: parent
                    radius: pageCounterOverlay.radius
                    color: editorRoot.palette.header
                    borderWidth: 1
                    borderColor: editorRoot.palette.border
                }

                Text {
                    id: pageCounterText
                    anchors.centerIn: parent
                    text: (editorRoot.padPageIndex + 1) + " / " + editorRoot.padPageCount
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 9
                    color: editorRoot.palette.ink
                }
            }

            // Popover flutuante de seleção de cor (CurveRenderer + Círculos alinhados 8x2)
            GlassOuterShadow {
                anchors.fill: colorPopover
                active: colorPopover.visible && colorPopover.opacity > 0.05
                radius: colorPopover.radius
                opacity: colorPopover.opacity
                scale: colorPopover.scale
                intensity: 0.75
                z: colorPopover.z - 1
            }

            Item {
                id: colorPopover
                readonly property real radius: 16
                visible: opacity > 0.01 && !editorRoot.isEditLocked
                opacity: editorRoot.isColorPickerOpen ? 1.0 : 0.0
                scale: editorRoot.isColorPickerOpen ? 1.0 : 0.92
                transformOrigin: Item.Bottom
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 6
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width - 12, colorSwatchesGrid.implicitWidth + 16)
                height: colorSwatchesGrid.implicitHeight + 12
                z: 30

                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                SmoothRect {
                    anchors.fill: parent
                    radius: colorPopover.radius
                    color: Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, 0.92)
                    borderWidth: 1
                    borderColor: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.16)
                }

                HoverHandler {
                    id: colorPopoverHover
                }

                Grid {
                    id: colorSwatchesGrid
                    anchors.centerIn: parent
                    columns: 8
                    columnSpacing: 5
                    rowSpacing: 4

                    Repeater {
                        model: StickyNotesStore.paperColors

                        delegate: Item {
                            id: swatchItem
                            required property string modelData

                            readonly property color swatchColor: Theme[modelData] !== undefined ? Theme[modelData] : "#89b4fa"
                            readonly property string swatchHex: Qt.color(swatchColor).toString().toLowerCase()
                            readonly property bool isSelected: {
                                if (!editorRoot.noteData) return false;
                                let cur = StickyNotesStore.normalizeColorKey(editorRoot.noteData.paperColor);
                                return cur === modelData || (cur.charAt(0) === "#" && cur === swatchItem.swatchHex);
                            }

                            width: 24
                            height: 24

                            Rectangle {
                                anchors.fill: parent
                                radius: 12
                                color: "transparent"
                                border.width: swatchItem.isSelected ? 2 : 0
                                border.color: swatchItem.swatchColor
                                opacity: swatchItem.isSelected ? 1.0 : 0.0

                                Behavior on opacity { NumberAnimation { duration: 140 } }
                            }

                            Rectangle {
                                id: swatchCircle
                                anchors.centerIn: parent
                                width: swatchItem.isSelected ? 16 : (swatchMouse.containsMouse ? 20 : 18)
                                height: width
                                radius: width / 2
                                color: swatchItem.swatchColor
                                border.width: 1
                                border.color: Qt.rgba(0, 0, 0, 0.25)

                                Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                                Text {
                                    anchors.centerIn: parent
                                    visible: swatchItem.isSelected
                                    text: "󰄬"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 9
                                    color: {
                                        let lum = swatchCircle.color.r * 0.299 + swatchCircle.color.g * 0.587 + swatchCircle.color.b * 0.114;
                                        return lum > 0.55 ? "#11111b" : "#ffffff";
                                    }
                                }
                            }

                            MouseArea {
                                id: swatchMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (editorRoot.noteData) {
                                        StickyNotesStore.setNoteColor(editorRoot.noteData.id, swatchItem.swatchHex);
                                    }
                                    editorRoot.isColorPickerOpen = false;
                                }
                            }
                        }
                    }

                    // 8ª cor da linha superior: Amarelo clássico de nota adesiva (fixo, independente do wallpaper)
                    Item {
                        id: stickyYellowItem

                        readonly property color swatchColor: Qt.color(StickyNotesStore.classicStickyYellowHex)
                        readonly property bool isSelected: editorRoot.noteData
                            && StickyNotesStore.normalizeColorKey(editorRoot.noteData.paperColor) === StickyNotesStore.classicStickyYellowHex

                        width: 24
                        height: 24

                        Rectangle {
                            anchors.fill: parent
                            radius: 12
                            color: "transparent"
                            border.width: stickyYellowItem.isSelected ? 2 : 0
                            border.color: stickyYellowItem.swatchColor
                            opacity: stickyYellowItem.isSelected ? 1.0 : 0.0

                            Behavior on opacity { NumberAnimation { duration: 140 } }
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: stickyYellowItem.isSelected ? 16 : (stickyYellowMouse.containsMouse ? 20 : 18)
                            height: width
                            radius: width / 2
                            color: stickyYellowItem.swatchColor
                            border.width: 1
                            border.color: Qt.rgba(0, 0, 0, 0.25)

                            Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                            Text {
                                anchors.centerIn: parent
                                visible: stickyYellowItem.isSelected
                                text: "󰄬"
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 9
                                color: "#11111b"
                            }
                        }

                        MouseArea {
                            id: stickyYellowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (editorRoot.noteData) {
                                    StickyNotesStore.setNoteColor(editorRoot.noteData.id, StickyNotesStore.classicStickyYellowHex);
                                }
                                editorRoot.isColorPickerOpen = false;
                            }
                        }
                    }

                    Repeater {
                        model: StickyNotesStore.customColors

                        delegate: Item {
                            id: customSwatchItem
                            required property int index
                            required property string modelData

                            readonly property bool hasColor: modelData.length === 7 && modelData.charAt(0) === "#"
                            readonly property color swatchColor: hasColor ? Qt.color(modelData) : "transparent"
                            readonly property bool isSelected: hasColor
                                && editorRoot.noteData
                                && StickyNotesStore.normalizeColorKey(editorRoot.noteData.paperColor) === modelData.toLowerCase()

                            width: 24
                            height: 24

                            Rectangle {
                                anchors.fill: parent
                                radius: 12
                                color: "transparent"
                                border.width: customSwatchItem.isSelected ? 2 : 0
                                border.color: customSwatchItem.swatchColor
                                opacity: customSwatchItem.isSelected ? 1.0 : 0.0

                                Behavior on opacity { NumberAnimation { duration: 140 } }
                            }

                            Rectangle {
                                id: customSwatchCircle
                                anchors.centerIn: parent
                                width: customSwatchItem.isSelected ? 16 : (customSwatchMouse.containsMouse ? 20 : 18)
                                height: width
                                radius: width / 2
                                color: customSwatchItem.hasColor
                                    ? customSwatchItem.swatchColor
                                    : (customSwatchMouse.containsMouse
                                        ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05))
                                border.width: 1
                                border.color: customSwatchItem.hasColor
                                    ? Qt.rgba(0, 0, 0, 0.25)
                                    : (customSwatchMouse.containsMouse
                                        ? Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.48)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.22))

                                Behavior on width { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                                Text {
                                    anchors.centerIn: parent
                                    visible: customSwatchItem.isSelected
                                    text: "󰄬"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 9
                                    color: {
                                        let lum = customSwatchCircle.color.r * 0.299 + customSwatchCircle.color.g * 0.587 + customSwatchCircle.color.b * 0.114;
                                        return lum > 0.55 ? "#11111b" : "#ffffff";
                                    }
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: !customSwatchItem.hasColor
                                    text: "󰐕"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: customSwatchMouse.containsMouse
                                        ? Theme.fg
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.55)
                                }
                            }

                            MouseArea {
                                id: customSwatchMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onClicked: mouse => {
                                    if (!editorRoot.noteData) return;
                                    if (mouse.button === Qt.RightButton) {
                                        if (customSwatchItem.hasColor) {
                                            StickyNotesStore.removeCustomColorSlot(customSwatchItem.index);
                                        }
                                        return;
                                    }
                                    if (mouse.button !== Qt.LeftButton) return;
                                    if (customSwatchItem.hasColor) {
                                        StickyNotesStore.setNoteColor(editorRoot.noteData.id, customSwatchItem.modelData);
                                        editorRoot.isColorPickerOpen = false;
                                    } else {
                                        let targetId = editorRoot.noteData.id;
                                        editorRoot.isColorPickerOpen = false;
                                        editorRoot.clearTypingFocus();
                                        StickyNotesStore.startColorPicker(targetId, customSwatchItem.index);
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Toast discreto de feedback (COPY / YANK / CUT / PASTE / SAVED)
            GlassOuterShadow {
                anchors.fill: statusToastRect
                active: statusToastRect.visible && statusToastRect.opacity > 0.05
                radius: statusToastRect.radius
                opacity: statusToastRect.opacity
                intensity: 0.65
                z: statusToastRect.z - 1
            }

            Item {
                id: statusToastRect
                readonly property real radius: 9
                visible: opacity > 0.01
                opacity: editorRoot.statusToastText.length > 0 ? 1.0 : 0.0
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                anchors.bottomMargin: 8
                anchors.rightMargin: 10
                height: 18
                width: toastText.implicitWidth + 12
                z: 21

                Behavior on opacity { NumberAnimation { duration: 150 } }

                SmoothRect {
                    anchors.fill: parent
                    radius: statusToastRect.radius
                    color: editorRoot.palette.accent
                }

                Text {
                    id: toastText
                    anchors.centerIn: parent
                    text: editorRoot.statusToastText
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 9
                    color: editorRoot.palette.paper
                }
            }
        }

        // ----------------------------------------------------------
        // 3. BARRA INFERIOR AUTO-OCULTÁVEL (CurveRenderer sem serrilhado)
        // ----------------------------------------------------------
        Item {
            id: footerSlot
            Layout.fillWidth: true
            Layout.preferredHeight: editorRoot.isFooterRevealed ? editorRoot.footerFullHeight : 0
            clip: true

            Behavior on Layout.preferredHeight {
                NumberAnimation { duration: 190; easing.type: Easing.OutCubic }
            }

            Item {
                id: footerBar
                anchors.left: parent.left
                anchors.right: parent.right
                y: Math.min(0, footerSlot.height - height)
                height: editorRoot.footerFullHeight

                Shape {
                    id: footerBg
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    antialiasing: true
                    enabled: false

                    readonly property real br: Math.max(0, Math.min(editorRoot.cornerRadius, width * 0.5, height))

                    ShapePath {
                        strokeColor: "transparent"
                        strokeWidth: 0
                        fillColor: editorRoot.palette.header

                        startX: 0
                        startY: 0

                        PathLine {
                            x: footerBg.width
                            y: 0
                        }

                        PathLine {
                            x: footerBg.width
                            y: Math.max(0, footerBg.height - footerBg.br)
                        }

                        PathArc {
                            x: Math.max(0, footerBg.width - footerBg.br)
                            y: footerBg.height
                            radiusX: footerBg.br
                            radiusY: footerBg.br
                            direction: PathArc.Clockwise
                        }

                        PathLine {
                            x: footerBg.br
                            y: footerBg.height
                        }

                        PathArc {
                            x: 0
                            y: Math.max(0, footerBg.height - footerBg.br)
                            radiusX: footerBg.br
                            radiusY: footerBg.br
                            direction: PathArc.Clockwise
                        }

                        PathLine {
                            x: 0
                            y: 0
                        }
                    }
                }

                HoverHandler {
                    id: footerHoverHandler
                }

                MouseArea {
                    id: padFooterHoldArea
                    anchors.fill: parent
                    enabled: !editorRoot.isEditLocked || pressed
                    acceptedButtons: Qt.LeftButton
                    cursorShape: (pressed && (editorRoot.isEditLocked || editorRoot.isHoldDragActive))
                    ? Qt.ClosedHandCursor
                    : (editorRoot.isDetachedMode ? Qt.OpenHandCursor : Qt.ArrowCursor)
                    onWheel: event => {
                        editorRoot.handlePageWheel(event.angleDelta.y, event.angleDelta.x);
                        event.accepted = true;
                    }
                    onPressed: mouse => editorRoot.padHoldPressed(padFooterHoldArea, mouse.x, mouse.y)
                    onPositionChanged: mouse => {
                        if (pressed) editorRoot.padHoldMoved(padFooterHoldArea, mouse.x, mouse.y);
                    }
                    onReleased: editorRoot.padHoldReleased()
                    onCanceled: editorRoot.padHoldReleased()
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: editorRoot.isDetachedMode ? 12 : 30
                    spacing: 4

                    // Esquerda: Negrito, Itálico, Checklist, Tópico + Modo Vim
                    Row {
                        visible: !editorRoot.isEditLocked
                        spacing: 2
                        Layout.alignment: Qt.AlignVCenter

                        Rectangle {
                            width: 22
                            height: 20
                            radius: 5
                            color: boldBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"

                            Text {
                                anchors.centerIn: parent
                                text: "B"
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 11
                                color: boldBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.ink
                            }

                            MouseArea {
                                id: boldBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.applyFormatToActive("**")
                            }
                        }

                        Rectangle {
                            width: 22
                            height: 20
                            radius: 5
                            color: italicBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"

                            Text {
                                anchors.centerIn: parent
                                text: "I"
                                font.family: "JetBrainsMono Nerd Font"
                                font.italic: true
                                font.bold: true
                                font.pixelSize: 11
                                color: italicBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.ink
                            }

                            MouseArea {
                                id: italicBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.applyFormatToActive("*")
                            }
                        }

                        Rectangle {
                            width: 22
                            height: 20
                            radius: 5
                            color: checkBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"

                            Text {
                                anchors.centerIn: parent
                                text: "󰄲"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: checkBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.ink
                            }

                            MouseArea {
                                id: checkBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.toggleLinePrefix("[ ] ")
                            }
                        }

                        Rectangle {
                            visible: !editorRoot.isCompactMode
                            width: 22
                            height: 20
                            radius: 5
                            color: bulletBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"

                            Text {
                                anchors.centerIn: parent
                                text: "󰉻"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: bulletBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.ink
                            }

                            MouseArea {
                                id: bulletBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.toggleLinePrefix("• ")
                            }
                        }

                        Rectangle {
                            visible: editorRoot.vimMode !== "none"
                            anchors.verticalCenter: parent.verticalCenter
                            height: 16
                            width: vimModeLabel.implicitWidth + 8
                            radius: 4
                            color: Qt.rgba(0, 0, 0, editorRoot.palette.isAdaptive ? 0.24 : 0.10)

                            Text {
                                id: vimModeLabel
                                anchors.centerIn: parent
                                text: editorRoot.vimMode === "insert"
                                    ? "INS"
                                    : (editorRoot.vimMode === "visual" ? "VIS" : "NOR")
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 9
                                color: editorRoot.palette.accent
                            }
                        }
                    }

                    Item { Layout.fillWidth: true }

                    // Direita: Cor, Destacar/Reacoplar, Nova Página/Tamanho, Lixeira
                    Row {
                        visible: editorRoot.showHeaderControls && !editorRoot.isEditLocked
                        spacing: 2
                        Layout.alignment: Qt.AlignVCenter

                        Item {
                            width: 22
                            height: 20

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: (colorToggleMouse.containsMouse || editorRoot.isColorPickerOpen)
                                    ? Qt.rgba(0, 0, 0, 0.14)
                                    : "transparent"
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰏘"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: (colorToggleMouse.containsMouse || editorRoot.isColorPickerOpen)
                                    ? editorRoot.palette.accent
                                    : editorRoot.palette.muted
                            }

                            MouseArea {
                                id: colorToggleMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onClicked: mouse => {
                                    if (!editorRoot.noteData) return;
                                    if (mouse.button === Qt.RightButton) {
                                        StickyNotesStore.cycleNoteColor(editorRoot.noteData.id, 1);
                                    } else {
                                        editorRoot.isColorPickerOpen = !editorRoot.isColorPickerOpen;
                                    }
                                }
                            }
                        }

                        Item {
                            visible: !editorRoot.isDetachedMode
                            width: 22
                            height: 20

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: tearBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰓩"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: tearBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.muted
                            }

                            MouseArea {
                                id: tearBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.tearOffRequested()
                            }
                        }

                        Item {
                            visible: !editorRoot.isDetachedMode && !editorRoot.isCompactMode
                            width: 22
                            height: 20

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: addPageMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰐕"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: addPageMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.muted
                            }

                            MouseArea {
                                id: addPageMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    StickyNotesStore.addPadPage("");
                                    editorRoot.triggerPageBadge();
                                }
                            }
                        }

                        Item {
                            visible: editorRoot.isDetachedMode
                            width: 22
                            height: 20

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: sizeBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰊓"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: sizeBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.muted
                            }

                            MouseArea {
                                id: sizeBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.resizeDetachedRequested()
                            }
                        }

                        Item {
                            visible: editorRoot.isDetachedMode
                            width: 22
                            height: 20

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: dockBtnMouse.containsMouse ? Qt.rgba(0, 0, 0, 0.12) : "transparent"
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰌷"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: dockBtnMouse.containsMouse ? editorRoot.palette.accent : editorRoot.palette.muted
                            }

                            MouseArea {
                                id: dockBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: editorRoot.dockBackRequested()
                            }
                        }

                        Item {
                            visible: editorRoot.isDetachedMode || editorRoot.padPageCount > 1
                            width: 22
                            height: 20

                            Rectangle {
                                anchors.centerIn: parent
                                width: 18
                                height: 18
                                radius: 9
                                color: delBtnMouse.containsMouse ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18) : "transparent"
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰆴"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: delBtnMouse.containsMouse ? Theme.dangerRed : editorRoot.palette.muted
                            }

                            MouseArea {
                                id: delBtnMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (editorRoot.noteData) {
                                        StickyNotesStore.deleteNote(editorRoot.noteData.id);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Orelha de papel levantada (Dog-Ear) respeitando fielmente o arredondamento de 18px do card:
    // ao passar o cursor, levanta a orelha com ponta arredondada e revela a folha seguinte logo abaixo
    Item {
        id: peelCorner
        visible: !editorRoot.isDetachedMode && !editorRoot.isEditLocked
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        width: 60
        height: 60
        z: 28

        property real foldSize: peelMouse.pressed ? 52 : (peelMouse.containsMouse ? 40 : 21)
        Behavior on foldSize {
            NumberAnimation { duration: 170; easing.type: Easing.OutCubic }
        }
        onFoldSizeChanged: peelCanvas.requestPaint()

        Canvas {
            id: peelCanvas
            anchors.fill: parent
            renderTarget: Canvas.Image
            antialiasing: true
            onPaint: {
                let ctx = getContext("2d");
                let w = width;
                let h = height;
                ctx.clearRect(0, 0, w, h);

                let r = Math.max(0, Math.min(24, editorRoot.cornerRadius));
                let f = Math.max(r + 3, Math.min(w - 4, peelCorner.foldSize));
                let ax = w;
                let ay = h - f;
                let bx = w - f;
                let by = h;
                // Orelha dobrada acompanhando a curvatura arredondada do canto da folha
                let bend = Math.max(4, Math.min(r * 0.55, f * 0.34));
                let fx = w - f * 0.88;
                let fy = h - f * 0.88;

                let curPal = editorRoot.palette;
                let nxtPal = editorRoot.nextPalette;

                // 1. Folha seguinte revelada no canto inferior direito, recortada estritamente no arco de raio r
                ctx.save();
                ctx.beginPath();
                ctx.moveTo(ax, ay);
                ctx.lineTo(w, h - r);
                if (r > 0) {
                    ctx.arcTo(w, h, w - r, h, r);
                } else {
                    ctx.lineTo(w, h);
                }
                ctx.lineTo(bx, by);
                ctx.closePath();
                ctx.fillStyle = nxtPal.paper;
                ctx.fill();

                // Sombra suave da dobra projetada sobre a folha seguinte
                let underGrad = ctx.createLinearGradient(w - f * 0.55, h - f * 0.55, w, h);
                underGrad.addColorStop(0.0, "rgba(0, 0, 0, 0.26)");
                underGrad.addColorStop(0.50, "rgba(0, 0, 0, 0.09)");
                underGrad.addColorStop(1.0, "rgba(0, 0, 0, 0.01)");
                ctx.fillStyle = underGrad;
                ctx.fill();

                // Borda fina da folha seguinte acompanhando o arco arredondado
                ctx.strokeStyle = nxtPal.border;
                ctx.lineWidth = 1;
                ctx.beginPath();
                ctx.moveTo(w - 0.5, ay);
                ctx.lineTo(w - 0.5, h - r);
                if (r > 0) {
                    ctx.arcTo(w - 0.5, h - 0.5, w - r, h - 0.5, Math.max(0, r - 0.5));
                } else {
                    ctx.lineTo(w - 0.5, h - 0.5);
                }
                ctx.lineTo(bx, h - 0.5);
                ctx.stroke();
                ctx.restore();

                // 2. Sombra suave projetada pela orelha levantada sobre a folha atual
                ctx.save();
                ctx.beginPath();
                ctx.moveTo(ax, ay);
                ctx.quadraticCurveTo(w - f * 0.52, h - f * 0.96, fx + bend * 0.45 - 2.5, fy - bend * 0.25 - 2.0);
                ctx.quadraticCurveTo(fx - 3.5, fy - 3.5, fx - bend * 0.25 - 2.0, fy + bend * 0.45 - 2.5);
                ctx.quadraticCurveTo(w - f * 0.96, h - f * 0.52, bx, by);
                ctx.closePath();
                ctx.fillStyle = "rgba(0, 0, 0, 0.14)";
                ctx.fill();
                ctx.restore();

                // 3. Verso da orelha levantada (curvatura de papel com ponta arredondada equivalente ao canto r)
                ctx.save();
                ctx.beginPath();
                ctx.moveTo(ax, ay);
                ctx.quadraticCurveTo(w - f * 0.44, h - f * 0.88, fx + bend * 0.45, fy - bend * 0.22);
                ctx.quadraticCurveTo(fx - 1.5, fy - 1.5, fx - bend * 0.22, fy + bend * 0.45);
                ctx.quadraticCurveTo(w - f * 0.88, h - f * 0.44, bx, by);
                ctx.closePath();

                let flapGrad = ctx.createLinearGradient(fx, fy, w - f * 0.42, h - f * 0.42);
                flapGrad.addColorStop(0.0, Qt.darker(curPal.paper, 1.14));
                flapGrad.addColorStop(0.65, curPal.header);
                flapGrad.addColorStop(1.0, Qt.lighter(curPal.paper, 1.05));
                ctx.fillStyle = flapGrad;
                ctx.fill();

                ctx.strokeStyle = curPal.border;
                ctx.lineWidth = 1;
                ctx.stroke();
                ctx.restore();
            }

            Connections {
                target: editorRoot
                function onPaletteChanged() { peelCanvas.requestPaint(); }
                function onNextPaletteChanged() { peelCanvas.requestPaint(); }
                function onCornerRadiusChanged() { peelCanvas.requestPaint(); }
            }
        }

        MouseArea {
            id: peelMouse
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            width: (peelMouse.containsMouse || peelMouse.pressed) ? 52 : 24
            height: (peelMouse.containsMouse || peelMouse.pressed) ? 52 : 24
            hoverEnabled: true
            cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
            property bool hasMoved: false
            property real pressX: 0
            property real pressY: 0

            onPressed: mouse => {
                hasMoved = false;
                pressX = mouse.x;
                pressY = mouse.y;
                editorRoot.tearDragStarted(peelMouse, mouse.x, mouse.y);
            }
            onPositionChanged: mouse => {
                if (!pressed) return;
                if (Math.hypot(mouse.x - pressX, mouse.y - pressY) > 6) {
                    hasMoved = true;
                }
                editorRoot.tearDragMoved(peelMouse, mouse.x, mouse.y);
            }
            onReleased: mouse => {
                if (hasMoved) {
                    editorRoot.tearDragFinished(peelMouse, mouse.x, mouse.y, true);
                } else {
                    editorRoot.tearDragFinished(peelMouse, mouse.x, mouse.y, false);
                    editorRoot.tearOffRequested();
                }
                hasMoved = false;
            }
            onCanceled: {
                editorRoot.tearDragFinished(peelMouse, 0, 0, false);
                hasMoved = false;
            }
        }
    }

    // Sensor passivo na base (HoverHandler puro: nunca intercepta cliques, seleção ou scroll no texto)
    Item {
        id: bottomSensorZone
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.rightMargin: (!editorRoot.isDetachedMode && !editorRoot.isEditLocked) ? 28 : 0
        anchors.bottom: parent.bottom
        height: editorRoot.footerFullHeight
        z: 50

        HoverHandler {
            id: bottomSensorHover
        }
    }
}
