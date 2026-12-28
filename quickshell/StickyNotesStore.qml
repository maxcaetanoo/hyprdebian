pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property string cachePath: Theme.cacheDir + "/sticky_notes.json"

    // Sequência exata de cores do Pywal definida em screens/ThemeScreen.qml (100% reativa ao Theme.qml)
    readonly property var paperColors: [
        "color4",
        "color6",
        "color2",
        "color3",
        "color1",
        "color5",
        "color7"
    ]
    readonly property string classicStickyYellowHex: "#ffe36e"

    function normalizeColorKey(colorId): string {
        if (!colorId) return "color3";
        if (typeof colorId === "string" && /^#[0-9a-fA-F]{6}$/.test(colorId)) {
            return colorId.toLowerCase();
        }
        if (paperColors.indexOf(colorId) !== -1) return colorId;
        switch (colorId) {
            case "sky": return "color4";
            case "peach": return "color6";
            case "mint": return "color2";
            case "yellow": return "color3";
            case "pink": return "color1";
            case "lavender": return "color5";
            case "theme": return "color7";
            default: return "color3";
        }
    }

    property bool isLoaded: false
    property int storeVersion: 0
    property int activePadIndex: 0
    property string padDefaultColor: "color3"
    property var notes: []
    property var detachedIds: []

    // Sinal reativo leve para espelhar texto/título em tempo real entre todas as telas sem reconstruir editores nem perder foco
    signal noteTextUpdated(string noteId, string content, string title)

    // Controle de foco exclusivo de teclado para editores abertos dentro do WidgetGameBar (Super + D)
    // Garante que WidgetGameBar ceda WlrKeyboardFocus.Exclusive ao StickyNotesOverlay / StickyNotesDetachedLayer durante digitação
    property string activeOverlayEditorKey: ""
    readonly property bool isOverlayTyping: activeOverlayEditorKey.length > 0

    function setOverlayEditorTyping(editorKey, isActive): void {
        if (!editorKey || editorKey.length === 0) return;
        if (isActive) {
            root.activeOverlayEditorKey = editorKey;
        } else if (root.activeOverlayEditorKey === editorKey) {
            root.activeOverlayEditorKey = "";
        }
    }

    function clearOverlayEditorTyping(): void {
        root.activeOverlayEditorKey = "";
    }
    property bool isDetachedHoveringPad: false
    property string colorPickTargetNoteId: ""
    property int colorPickTargetSlot: -1
    readonly property int customColorSlotCount: 8
    property var customColors: ["", "", "", "", "", "", "", ""]
    readonly property bool isColorPickerActive: colorPickTargetNoteId.length > 0
    property var dirtyNoteIds: ({})
    property int dirtyVersion: 0
    property var hoveredInstanceMap: ({})

    function markNoteDirty(noteId): void {
        if (!noteId) return;
        let next = Object.assign({}, root.dirtyNoteIds);
        next[noteId] = true;
        root.dirtyNoteIds = next;
        root.dirtyVersion += 1;
    }

    function isNoteDirty(noteId): bool {
        let _v = root.dirtyVersion;
        return Boolean(noteId && root.dirtyNoteIds && root.dirtyNoteIds[noteId]);
    }

    function isNotePointerHovered(noteId): bool {
        if (!noteId) return false;
        for (let k in root.hoveredInstanceMap) {
            let entry = root.hoveredInstanceMap[k];
            if (entry && entry.hovered && entry.noteId === noteId) return true;
        }
        return false;
    }

    function setNotePointerHovered(instanceKey, noteId, isOver): void {
        if (!instanceKey) return;
        let prevEntry = root.hoveredInstanceMap[instanceKey];
        let prevNoteId = prevEntry ? prevEntry.noteId : "";
        let next = Object.assign({}, root.hoveredInstanceMap);
        next[instanceKey] = { noteId: noteId || "", hovered: Boolean(isOver) };
        root.hoveredInstanceMap = next;

        if (prevNoteId && (!isOver || prevNoteId !== noteId)) {
            if (!isNotePointerHovered(prevNoteId) && isNoteDirty(prevNoteId)) {
                saveDebounceTimer.stop();
                saveNow();
            }
        }
        if (!isOver && noteId && !isNotePointerHovered(noteId) && isNoteDirty(noteId)) {
            saveDebounceTimer.stop();
            saveNow();
        }
    }

    readonly property var padPages: {
        let _v = storeVersion;
        let list = [];
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && !notes[i].detached) {
                list.push(notes[i]);
            }
        }
        return list;
    }

    readonly property var detachedPages: {
        let _v = storeVersion;
        let list = [];
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].detached) {
                list.push(notes[i]);
            }
        }
        return list;
    }

    readonly property var activePadNote: {
        let pages = padPages;
        if (pages.length === 0) return null;
        let idx = Math.max(0, Math.min(pages.length - 1, activePadIndex));
        return pages[idx];
    }

    // Paleta da folha logo abaixo no bloco (exibida sob a orelha levantada ao destacar)
    readonly property var nextPadPalette: {
        let pages = padPages;
        if (pages.length > 1) {
            let nextIdx = (Math.max(0, Math.min(pages.length - 1, activePadIndex)) + 1) % pages.length;
            if (pages[nextIdx]) {
                return getPaperPalette(pages[nextIdx].paperColor);
            }
        }
        return getPaperPalette(root.padDefaultColor);
    }

    function normalizeCustomColors(rawList): var {
        let out = [];
        for (let i = 0; i < root.customColorSlotCount; i++) {
            let v = (Array.isArray(rawList) && i < rawList.length && typeof rawList[i] === "string")
                ? rawList[i].trim().toLowerCase()
                : "";
            out.push(/^#[0-9a-f]{6}$/.test(v) ? v : "");
        }
        return out;
    }

    function startColorPicker(noteId, slotIndex): void {
        if (!noteId) return;
        root.colorPickTargetSlot = (typeof slotIndex === "number" && slotIndex >= 0 && slotIndex < root.customColorSlotCount)
            ? slotIndex
            : -1;
        root.colorPickTargetNoteId = noteId;
    }

    function finishColorPicker(hexColor): void {
        let targetId = root.colorPickTargetNoteId;
        let targetSlot = root.colorPickTargetSlot;
        root.colorPickTargetNoteId = "";
        root.colorPickTargetSlot = -1;
        if (targetId.length > 0 && hexColor && /^#[0-9a-fA-F]{6}$/.test(hexColor)) {
            let normalized = hexColor.toLowerCase();
            if (targetSlot >= 0 && targetSlot < root.customColorSlotCount) {
                let nextColors = root.normalizeCustomColors(root.customColors);
                nextColors[targetSlot] = normalized;
                root.customColors = nextColors;
            }
            setNoteColor(targetId, normalized);
        }
    }

    function cancelColorPicker(): void {
        root.colorPickTargetNoteId = "";
        root.colorPickTargetSlot = -1;
    }

    function removeCustomColorSlot(slotIndex): void {
        if (typeof slotIndex !== "number" || slotIndex < 0 || slotIndex >= root.customColorSlotCount) return;
        let nextColors = root.normalizeCustomColors(root.customColors);
        if (!nextColors[slotIndex]) return;
        nextColors[slotIndex] = "";
        root.customColors = nextColors;
        commitMutation(true);
    }

    function generateId(prefix): string {
        return (prefix || "n") + "_" + Date.now().toString(36) + "_" + Math.floor(Math.random() * 100000).toString(36);
    }

    // Migra notas antigas baseadas em blocks[] para texto contínuo único (sem perda de conteúdo)
    function normalizeNoteObject(raw): var {
        if (!raw || typeof raw !== "object") return createDefaultNote("color3", "", "");
        let contentStr = "";
        if (typeof raw.content === "string") {
            contentStr = raw.content;
        } else if (Array.isArray(raw.blocks)) {
            let lines = [];
            for (let i = 0; i < raw.blocks.length; i++) {
                let blk = raw.blocks[i];
                if (!blk) continue;
                let txt = blk.text || "";
                if (blk.type === "check") {
                    lines.push((blk.checked ? "[x] " : "[ ] ") + txt);
                } else if (blk.type === "bullet") {
                    lines.push("• " + txt);
                } else {
                    lines.push(txt);
                }
            }
            contentStr = lines.join("\n");
        }
        let sz = resolveDetachedDims(raw.w, raw.h, raw.sizeMode || "square");
        return {
            id: raw.id || generateId("note"),
            title: raw.title || "",
            paperColor: normalizeColorKey(raw.paperColor || "color3"),
            detached: Boolean(raw.detached),
            x: (typeof raw.x === "number") ? raw.x : 120,
            y: (typeof raw.y === "number") ? raw.y : 120,
            w: sz.w,
            h: sz.h,
            content: contentStr
        };
    }

    function createDefaultNote(paperColor, title, content): var {
        return {
            id: generateId("note"),
            title: title || "",
            paperColor: normalizeColorKey(paperColor || "color3"),
            detached: false,
            x: 120,
            y: 120,
            w: 350,
            h: 222,
            content: content || ""
        };
    }

    function createStarterNotes(): var {
        let starterContent = I18n.t("notesStarterHint")
            + "\n[ ] " + I18n.t("notesStarterCheck1")
            + "\n[ ] " + I18n.t("notesStarterCheck2");
        return [createDefaultNote("color3", "", starterContent)];
    }

    function getPaperPalette(colorId): var {
        let key = normalizeColorKey(colorId);
        let isCustomHex = key.charAt(0) === "#";
        let base = isCustomHex ? Qt.color(key) : (Theme[key] !== undefined ? Theme[key] : Theme.color4);
        let lum = base.r * 0.299 + base.g * 0.587 + base.b * 0.114;
        let isLightPaper = lum > 0.45;
        let inkColor = isLightPaper ? Qt.color("#11111b") : Qt.color("#f8f9fc");
        let mutedColor = Theme.mixOpaque(inkColor, base, 0.34);
        let headerColor = isLightPaper
            ? Theme.mixOpaque(base, Qt.color("#ffffff"), 0.18)
            : Qt.lighter(base, 1.07);
        let borderColor = Theme.mixOpaque(inkColor, base, 0.80);
        let accentColor = isLightPaper ? Qt.darker(base, 1.85) : Qt.color("#ffffff");

        return {
            id: key,
            paper: base,
            paperSolid: base,
            header: headerColor,
            border: borderColor,
            ink: inkColor,
            muted: mutedColor,
            accent: accentColor,
            isAdaptive: !isLightPaper,
            isCustomHex: isCustomHex
        };
    }

    readonly property int detachedMinW: 260
    readonly property int detachedMinH: 160
    readonly property int detachedDefaultW: 350
    readonly property int detachedDefaultH: 222

    function legacyDetachedDims(sizeMode): var {
        if (sizeMode === "horizontal") return { w: 616, h: 160 };
        if (sizeMode === "vertical" || sizeMode === "tall") return { w: 308, h: 444 };
        if (sizeMode === "large") return { w: WidgetManager.maxWidgetWidth, h: WidgetManager.maxWidgetHeight };
        return { w: detachedDefaultW, h: detachedDefaultH };
    }

    function clampDetachedDims(rawW, rawH): var {
        let mb = WidgetManager.getMovementBounds(WidgetManager.screenWidth, WidgetManager.screenHeight);
        let maxW = Math.min(WidgetManager.maxWidgetWidth, Math.max(detachedMinW, Math.floor(mb.maxX - mb.minX)));
        let maxH = Math.min(WidgetManager.maxWidgetHeight, Math.max(detachedMinH, Math.floor(mb.maxY - mb.minY)));
        let w = (typeof rawW === "number" && rawW > 0) ? rawW : detachedDefaultW;
        let h = (typeof rawH === "number" && rawH > 0) ? rawH : detachedDefaultH;
        return {
            w: Math.round(Math.max(detachedMinW, Math.min(maxW, w))),
            h: Math.round(Math.max(detachedMinH, Math.min(maxH, h)))
        };
    }

    function resolveDetachedDims(rawW, rawH, legacyMode): var {
        if (typeof rawW === "number" && rawW > 0 && typeof rawH === "number" && rawH > 0) {
            return clampDetachedDims(rawW, rawH);
        }
        let lsz = legacyDetachedDims(legacyMode);
        return clampDetachedDims(lsz.w, lsz.h);
    }

    function getDetachedSize(note): var {
        if (!note) return { w: detachedDefaultW, h: detachedDefaultH, radius: 18 };
        if (typeof note === "string") {
            let lsz = legacyDetachedDims(note);
            let clamped = clampDetachedDims(lsz.w, lsz.h);
            return { w: clamped.w, h: clamped.h, radius: 18 };
        }
        let clamped = resolveDetachedDims(note.w, note.h, note.sizeMode);
        return { w: clamped.w, h: clamped.h, radius: 18 };
    }

    function syncObstaclesToWidgetManager(): void {
        let rects = [];
        for (let i = 0; i < notes.length; i++) {
            let n = notes[i];
            if (!n || !n.detached) continue;
            let sz = getDetachedSize(n);
            rects.push({ id: n.id, x: n.x, y: n.y, w: sz.w, h: sz.h });
        }
        WidgetManager.setExtraObstacles(rects);
    }

    function isRectOverlappingPad(x, y, w, h): bool {
        if (!WidgetManager.widgetsEnabled || !WidgetManager.isWidgetEnabled("notes")) return false;
        let padSz = WidgetManager.getWidgetSize("notes");
        let padPos = WidgetManager.computeWidgetXY("notes", WidgetManager.screenWidth, WidgetManager.screenHeight);
        let cx = x + w * 0.5;
        let cy = y + h * 0.5;
        if (cx >= padPos.x && cx <= padPos.x + padSz.w && cy >= padPos.y && cy <= padPos.y + padSz.h) {
            return true;
        }
        let overlapW = Math.max(0, Math.min(x + w, padPos.x + padSz.w) - Math.max(x, padPos.x));
        let overlapH = Math.max(0, Math.min(y + h, padPos.y + padSz.h) - Math.max(y, padPos.y));
        return (overlapW * overlapH) >= Math.min(w * h, padSz.w * padSz.h) * 0.22;
    }

    function getNoteById(noteId): var {
        let _v = storeVersion;
        if (!noteId) return null;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId) return notes[i];
        }
        return null;
    }

    function syncDetachedIds(): void {
        let nextIds = [];
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].detached) {
                nextIds.push(notes[i].id);
            }
        }
        let changed = (nextIds.length !== detachedIds.length);
        if (!changed) {
            for (let i = 0; i < nextIds.length; i++) {
                if (nextIds[i] !== detachedIds[i]) {
                    changed = true;
                    break;
                }
            }
        }
        if (changed) {
            detachedIds = nextIds;
        }
    }

    function isGenericEmptyPadNote(note): bool {
        if (!note || note.detached) return false;
        let cleanTitle = String(note.title || "").trim();
        let cleanContent = String(note.content || "").trim();
        return cleanTitle.length === 0 && cleanContent.length === 0;
    }

    function findExistingEmptyGenericPadNote(): var {
        let pages = padPages;
        if (pages.length === 0) return null;
        let cur = activePadNote;
        if (isGenericEmptyPadNote(cur)) return cur;
        for (let i = 0; i < pages.length; i++) {
            if (isGenericEmptyPadNote(pages[i])) return pages[i];
        }
        return null;
    }

    function pruneEmptyGenericPadTabs(keepNoteId, preferredActiveId, shouldCommit): bool {
        let padList = [];
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && !notes[i].detached) {
                padList.push(notes[i]);
            }
        }
        if (padList.length <= 1) return false;

        let currentActive = (activePadIndex >= 0 && activePadIndex < padList.length) ? padList[activePadIndex] : null;
        let fallbackActiveId = currentActive ? currentActive.id : "";
        let hasValidKeep = Boolean(keepNoteId && keepNoteId.length > 0 && padList.some(n => n.id === keepNoteId));

        let survivingIds = {};
        let survivingCount = 0;
        for (let i = 0; i < padList.length; i++) {
            let n = padList[i];
            if (!isGenericEmptyPadNote(n) || (hasValidKeep && n.id === keepNoteId)) {
                survivingIds[n.id] = true;
                survivingCount++;
            }
        }
        if (survivingCount === 0 && padList.length > 0) {
            survivingIds[padList[0].id] = true;
        }

        let nextNotes = [];
        let survivingPads = [];
        let removedAny = false;
        for (let i = 0; i < notes.length; i++) {
            let n = notes[i];
            if (!n) continue;
            if (n.detached) {
                nextNotes.push(n);
            } else if (survivingIds[n.id]) {
                nextNotes.push(n);
                survivingPads.push(n);
            } else {
                removedAny = true;
            }
        }

        let targetId = (preferredActiveId && preferredActiveId.length > 0) ? preferredActiveId : fallbackActiveId;
        let nextActiveIdx = 0;
        if (targetId.length > 0) {
            let idx = survivingPads.findIndex(n => n.id === targetId);
            if (idx >= 0) nextActiveIdx = idx;
        }

        let activeChanged = (nextActiveIdx !== activePadIndex);
        if (!removedAny && !activeChanged) return false;

        notes = nextNotes;
        activePadIndex = nextActiveIdx;
        if (shouldCommit) {
            commitMutation(true);
        } else if (activeChanged && !removedAny) {
            saveDebounceTimer.restart();
        }
        return removedAny;
    }

    function ensureAtLeastOnePadPage(): void {
        let hasPad = false;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && !notes[i].detached) {
                hasPad = true;
                break;
            }
        }
        if (!hasPad) {
            let next = notes.slice();
            next.push(createDefaultNote(root.padDefaultColor, "", ""));
            notes = next;
            activePadIndex = 0;
        }
    }

    function commitMutation(immediateSave): void {
        ensureAtLeastOnePadPage();
        let padCount = 0;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && !notes[i].detached) padCount++;
        }
        if (activePadIndex >= padCount) {
            activePadIndex = Math.max(0, padCount - 1);
        }
        syncDetachedIds();
        syncObstaclesToWidgetManager();
        storeVersion += 1;
        if (immediateSave) {
            saveDebounceTimer.stop();
            saveNow();
        } else {
            saveDebounceTimer.restart();
        }
    }

    function selectPadIndex(idx): void {
        let pages = padPages;
        let count = pages.length;
        if (count === 0) return;
        let nextIdx = Math.max(0, Math.min(count - 1, idx));
        let targetNote = pages[nextIdx];
        if (!targetNote) return;

        let pruned = pruneEmptyGenericPadTabs(targetNote.id, targetNote.id, true);
        if (pruned) return;

        let postPages = padPages;
        let resolvedIdx = postPages.findIndex(n => n.id === targetNote.id);
        if (resolvedIdx < 0 || resolvedIdx === activePadIndex) return;
        activePadIndex = resolvedIdx;
        saveDebounceTimer.restart();
    }

    function stepPadPage(delta): void {
        let count = padPages.length;
        if (count <= 1) return;
        let nextIdx = (activePadIndex + delta + count) % count;
        selectPadIndex(nextIdx);
    }

    function addPadPage(paperColor): string {
        let existingEmpty = findExistingEmptyGenericPadNote();
        if (existingEmpty) {
            let pruned = pruneEmptyGenericPadTabs(existingEmpty.id, existingEmpty.id, true);
            if (!pruned) {
                let idx = padPages.findIndex(n => n.id === existingEmpty.id);
                if (idx >= 0 && idx !== activePadIndex) {
                    activePadIndex = idx;
                    saveDebounceTimer.restart();
                }
            }
            return existingEmpty.id;
        }

        let chosen = (paperColor && paperColor.length > 0)
            ? normalizeColorKey(paperColor)
            : normalizeColorKey(root.padDefaultColor);
        let created = createDefaultNote(chosen, "", "");
        let next = notes.slice();
        next.push(created);
        notes = next;

        let padIdx = 0;
        for (let i = 0; i < next.length; i++) {
            if (!next[i].detached) {
                if (next[i].id === created.id) break;
                padIdx++;
            }
        }
        activePadIndex = padIdx;
        commitMutation(true);
        return created.id;
    }

    function detachPage(noteId, targetX, targetY): bool {
        if (!noteId) return false;
        let next = notes.slice();
        let foundIdx = -1;
        for (let i = 0; i < next.length; i++) {
            if (next[i] && next[i].id === noteId) {
                foundIdx = i;
                break;
            }
        }
        if (foundIdx < 0) return false;

        let item = Object.assign({}, next[foundIdx]);
        let padSize = WidgetManager.getWidgetSize("notes");
        let sz = clampDetachedDims(
            (typeof item.w === "number" && item.w > 0) ? item.w : Math.round(padSize.w * 0.96),
            (typeof item.h === "number" && item.h > 0) ? item.h : Math.round(padSize.h * 0.96)
        );

        let rx = targetX;
        let ry = targetY;
        if (rx === undefined || ry === undefined || rx < 0 || ry < 0) {
            let padPos = WidgetManager.computeWidgetXY("notes", WidgetManager.screenWidth, WidgetManager.screenHeight);
            let gap = WidgetManager.interWidgetGap;
            let b = WidgetManager.getSafeBounds(sz.w, sz.h, WidgetManager.screenWidth, WidgetManager.screenHeight);
            let tryLeft = padPos.x - sz.w - gap;
            let tryRight = padPos.x + padSize.w + gap;
            rx = (tryLeft >= b.minX) ? tryLeft : ((tryRight <= b.maxX) ? tryRight : b.minX);
            ry = padPos.y;
        }

        let placed = WidgetManager.findFreePosition(item.id, sz.w, sz.h, rx, ry, WidgetManager.screenWidth, WidgetManager.screenHeight);
        if (!placed || !placed.ok) return false;

        item.detached = true;
        item.x = Math.round(placed.x);
        item.y = Math.round(placed.y);
        item.w = sz.w;
        item.h = sz.h;
        next[foundIdx] = item;
        notes = next;
        pruneEmptyGenericPadTabs("", "", false);
        commitMutation(true);
        return true;
    }

    function attachPageToPad(noteId): bool {
        if (!noteId) return false;
        let next = notes.slice();
        let foundIdx = -1;
        for (let i = 0; i < next.length; i++) {
            if (next[i] && next[i].id === noteId) {
                foundIdx = i;
                break;
            }
        }
        if (foundIdx < 0) return false;

        let item = Object.assign({}, next[foundIdx]);
        item.detached = false;
        next[foundIdx] = item;
        notes = next;

        let padIdx = 0;
        for (let i = 0; i < next.length; i++) {
            if (!next[i].detached) {
                if (next[i].id === noteId) break;
                padIdx++;
            }
        }
        activePadIndex = padIdx;
        pruneEmptyGenericPadTabs(noteId, noteId, false);
        commitMutation(true);
        return true;
    }

    function deleteNote(noteId): void {
        if (!noteId) return;
        let next = [];
        let targetWasDetached = false;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId) {
                targetWasDetached = Boolean(notes[i].detached);
                continue;
            }
            next.push(notes[i]);
        }

        if (!targetWasDetached) {
            let remainingPad = 0;
            for (let i = 0; i < next.length; i++) {
                if (next[i] && !next[i].detached) remainingPad++;
            }
            if (remainingPad === 0) {
                next.push(createDefaultNote(root.padDefaultColor, "", ""));
            }
        }

        notes = next;
        commitMutation(true);
    }

    function resolveFixedHexColor(colorId): string {
        let normalized = normalizeColorKey(colorId);
        if (normalized.charAt(0) === "#") {
            return normalized;
        }
        let col = Theme[normalized] !== undefined ? Theme[normalized] : Theme.color3;
        return Qt.color(col).toString().toLowerCase();
    }

    // Alterar cor no bloco principal define a cor padrão fixa em HEX (preservada entre wallpapers);
    // alterar cor em uma folha destacada modifica exclusivamente aquela folha destacada.
    function setNoteColor(noteId, colorId): void {
        if (!noteId || !colorId) return;
        let fixedHex = resolveFixedHexColor(colorId);
        let next = notes.slice();
        let targetIdx = -1;
        for (let i = 0; i < next.length; i++) {
            if (next[i] && next[i].id === noteId) {
                targetIdx = i;
                break;
            }
        }
        if (targetIdx < 0) return;

        if (!next[targetIdx].detached) {
            root.padDefaultColor = fixedHex;
            for (let j = 0; j < next.length; j++) {
                if (next[j] && !next[j].detached) {
                    next[j] = Object.assign({}, next[j], { paperColor: fixedHex });
                }
            }
        } else {
            next[targetIdx] = Object.assign({}, next[targetIdx], { paperColor: fixedHex });
        }

        notes = next;
        commitMutation(true);
    }

    function cycleNoteColor(noteId, step): void {
        if (!noteId) return;
        let delta = (step !== undefined && step < 0) ? -1 : 1;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId) {
                let curKey = normalizeColorKey(notes[i].paperColor);
                let idx = paperColors.indexOf(curKey);
                if (idx < 0 && curKey.charAt(0) === "#") {
                    for (let k = 0; k < paperColors.length; k++) {
                        if (resolveFixedHexColor(paperColors[k]) === curKey) {
                            idx = k;
                            break;
                        }
                    }
                }
                if (idx < 0) idx = 0;
                let nextKey = paperColors[(idx + delta + paperColors.length) % paperColors.length];
                setNoteColor(noteId, resolveFixedHexColor(nextKey));
                return;
            }
        }
    }

    // Mutação in-place para digitação contínua sem nunca reconstruir o editor nem perder foco
    function setNoteTitle(noteId, title): void {
        if (!noteId) return;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId) {
                if (notes[i].title === title) return;
                notes[i].title = title;
                markNoteDirty(noteId);
                root.noteTextUpdated(noteId, notes[i].content || "", notes[i].title || "");
                if (isNotePointerHovered(noteId)) {
                    saveDebounceTimer.stop();
                } else {
                    saveDebounceTimer.restart();
                }
                return;
            }
        }
    }

    function setNoteContent(noteId, content, triggerNotify): void {
        if (!noteId) return;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId) {
                if (notes[i].content === content && !triggerNotify) return;
                notes[i].content = content;
                if (!triggerNotify) {
                    markNoteDirty(noteId);
                }
                root.noteTextUpdated(noteId, notes[i].content || "", notes[i].title || "");
                if (triggerNotify) {
                    commitMutation(true);
                } else if (isNotePointerHovered(noteId)) {
                    saveDebounceTimer.stop();
                } else {
                    saveDebounceTimer.restart();
                }
                return;
            }
        }
    }

    // Força sincronização imediata de uma nota (ou de todas) para todas as instâncias espelhadas (ex.: ao pressionar Esc ou perder foco)
    function broadcastNoteSync(noteId): void {
        for (let i = 0; i < notes.length; i++) {
            let n = notes[i];
            if (!n || !n.id) continue;
            if (!noteId || noteId.length === 0 || n.id === noteId) {
                root.noteTextUpdated(n.id, n.content || "", n.title || "");
                if (noteId && noteId.length > 0) return;
            }
        }
    }

    function toggleCheckboxAtLine(noteId, lineIndex): void {
        if (!noteId || lineIndex < 0) return;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId) {
                let lines = (notes[i].content || "").split("\n");
                if (lineIndex >= lines.length) return;
                let line = lines[lineIndex];
                if (/^\[ \](?: |$)/.test(line)) {
                    lines[lineIndex] = "[x] " + line.replace(/^\[ \] ?/, "");
                } else if (/^\[[xX]\](?: |$)/.test(line)) {
                    lines[lineIndex] = "[ ] " + line.replace(/^\[[xX]\] ?/, "");
                } else {
                    return;
                }
                let updated = Object.assign({}, notes[i]);
                updated.content = lines.join("\n");
                let next = notes.slice();
                next[i] = updated;
                notes = next;
                if (isNotePointerHovered(noteId)) {
                    markNoteDirty(noteId);
                    saveDebounceTimer.stop();
                    syncDetachedIds();
                    syncObstaclesToWidgetManager();
                    storeVersion += 1;
                } else {
                    commitMutation(true);
                }
                return;
            }
        }
    }

    function applyPushedDetachedPosition(noteId, newX, newY): void {
        if (!noteId) return;
        for (let i = 0; i < notes.length; i++) {
            if (notes[i] && notes[i].id === noteId && notes[i].detached) {
                let nx = Math.round(newX);
                let ny = Math.round(newY);
                if (notes[i].x === nx && notes[i].y === ny) return;
                let updated = Object.assign({}, notes[i], { x: nx, y: ny });
                let next = notes.slice();
                next[i] = updated;
                notes = next;
                storeVersion += 1;
                saveDebounceTimer.restart();
                return;
            }
        }
    }

    property var widgetManagerPushConn: Connections {
        target: WidgetManager
        function onExtraObstaclePushed(obstacleId, newX, newY) {
            root.applyPushedDetachedPosition(obstacleId, newX, newY);
        }
    }

    function setDetachedPosition(noteId, rawX, rawY, shouldSave): bool {
        if (!noteId) return false;
        let next = notes.slice();
        for (let i = 0; i < next.length; i++) {
            if (next[i] && next[i].id === noteId) {
                let updated = Object.assign({}, next[i]);
                let sz = getDetachedSize(updated);
                let resolved = WidgetManager.resolveDragPosition(
                    noteId,
                    rawX,
                    rawY,
                    sz.w,
                    sz.h,
                    updated.x,
                    updated.y,
                    WidgetManager.screenWidth,
                    WidgetManager.screenHeight,
                    "notes"
                );
                updated.x = Math.round(resolved.x);
                updated.y = Math.round(resolved.y);
                next[i] = updated;
                notes = next;
                let overPad = isRectOverlappingPad(updated.x, updated.y, sz.w, sz.h);
                root.isDetachedHoveringPad = overPad;
                syncObstaclesToWidgetManager();
                storeVersion += 1;
                if (shouldSave) {
                    saveDebounceTimer.stop();
                    saveNow();
                }
                return overPad;
            }
        }
        return false;
    }

    function resizeDetachedByCorner(noteId, corner, anchorX, anchorY, startW, startH, dx, dy, shouldSave): bool {
        if (!noteId) return false;
        let next = notes.slice();
        for (let i = 0; i < next.length; i++) {
            if (next[i] && next[i].id === noteId) {
                let updated = Object.assign({}, next[i]);
                let prevSz = getDetachedSize(updated);
                let mb = WidgetManager.getMovementBounds(WidgetManager.screenWidth, WidgetManager.screenHeight);
                let maxW = Math.min(WidgetManager.maxWidgetWidth, Math.max(detachedMinW, Math.floor(mb.maxX - mb.minX)));
                let maxH = Math.min(WidgetManager.maxWidgetHeight, Math.max(detachedMinH, Math.floor(mb.maxY - mb.minY)));
                let rect = WidgetManager.resolveCornerResize(
                    noteId,
                    corner,
                    anchorX,
                    anchorY,
                    startW,
                    startH,
                    prevSz.w,
                    prevSz.h,
                    dx,
                    dy,
                    detachedMinW,
                    detachedMinH,
                    maxW,
                    maxH,
                    WidgetManager.screenWidth,
                    WidgetManager.screenHeight,
                    "notes"
                );
                updated.x = rect.x;
                updated.y = rect.y;
                updated.w = rect.w;
                updated.h = rect.h;
                next[i] = updated;
                notes = next;
                syncObstaclesToWidgetManager();
                storeVersion += 1;
                if (shouldSave) {
                    saveDebounceTimer.stop();
                    saveNow();
                }
                return true;
            }
        }
        return false;
    }

    function setDetachedSize(noteId, targetW, targetH): bool {
        if (!noteId) return false;
        let next = notes.slice();
        for (let i = 0; i < next.length; i++) {
            if (next[i] && next[i].id === noteId) {
                let updated = Object.assign({}, next[i]);
                let sz = clampDetachedDims(targetW, targetH);
                let placed = WidgetManager.findFreePosition(
                    noteId,
                    sz.w,
                    sz.h,
                    updated.x,
                    updated.y,
                    WidgetManager.screenWidth,
                    WidgetManager.screenHeight
                );
                if (!placed || !placed.ok) return false;
                updated.w = sz.w;
                updated.h = sz.h;
                updated.x = Math.round(placed.x);
                updated.y = Math.round(placed.y);
                next[i] = updated;
                notes = next;
                commitMutation(true);
                return true;
            }
        }
        return false;
    }

    function cycleDetachedSize(noteId): void {
        if (!noteId) return;
        let note = getNoteById(noteId);
        if (!note) return;
        let cur = getDetachedSize(note);
        let isNearMax = (cur.w >= WidgetManager.maxWidgetWidth - 24 && cur.h >= WidgetManager.maxWidgetHeight - 24);
        if (isNearMax) {
            setDetachedSize(noteId, detachedDefaultW, detachedDefaultH);
        } else {
            setDetachedSize(noteId, WidgetManager.maxWidgetWidth, WidgetManager.maxWidgetHeight);
        }
    }

    // Remove marcadores de checkbox ([ ] / [x]) e bullets (•) ao copiar texto para a área de transferência
    // Normaliza \u2029 (separador de parágrafo retornado por TextEdit.selectedText no Qt) para \n
    function stripListMarkers(rawText): string {
        if (!rawText || rawText.length === 0) return "";
        return String(rawText)
            .replace(/\r\n/g, "\n")
            .replace(/\u2029/g, "\n")
            .split("\n")
            .map(line => line.replace(/^[ \t]*(?:\[[ xX]\]|•|󰄱|󰄲)\s*/, ""))
            .join("\n");
    }

    // Analisa o texto contínuo em linhas estruturadas para visualização (texto, checklist clicável, tópico)
    function parseDisplayLines(content): var {
        let rawLines = (content || "").split("\n");
        let parsed = [];
        for (let i = 0; i < rawLines.length; i++) {
            let line = rawLines[i];
            if (/^\[ \](?: |$)/.test(line)) {
                parsed.push({ lineIndex: i, type: "check", checked: false, text: line.replace(/^\[ \] ?/, "") });
            } else if (/^\[[xX]\](?: |$)/.test(line)) {
                parsed.push({ lineIndex: i, type: "check", checked: true, text: line.replace(/^\[[xX]\] ?/, "") });
            } else if (/^•(?: |$)/.test(line)) {
                parsed.push({ lineIndex: i, type: "bullet", checked: false, text: line.replace(/^• ?/, "") });
            } else {
                parsed.push({ lineIndex: i, type: "text", checked: false, text: line });
            }
        }
        return parsed;
    }

    // Converte sintaxe inline (**negrito**, *itálico*, ***ambos***) em HTML seguro para Text.RichText
    function renderFormattedHtml(rawText): string {
        if (!rawText || rawText.length === 0) return "";
        let escaped = String(rawText)
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;");

        escaped = escaped.replace(/\*\*\*([^*]+)\*\*\*/g, "<b><i>$1</i></b>");
        escaped = escaped.replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>");
        escaped = escaped.replace(/(^|[^\*])\*([^*\n]+)\*(?!\*)/g, "$1<i>$2</i>");
        escaped = escaped.replace(/\n/g, "<br/>");
        return escaped;
    }

    // Aplica ou remove formatação inline (** ou *) sobre seleção ou palavra sob o cursor
    function toggleInlineFormat(rawText, selStart, selEnd, cursorPos, marker): var {
        let src = rawText || "";
        let mLen = marker.length;
        let start = Math.min(selStart, selEnd);
        let end = Math.max(selStart, selEnd);

        if (start === end) {
            if (src.length === 0) {
                return { text: marker + marker, cursor: mLen };
            }
            let c = Math.max(0, Math.min(src.length, cursorPos));
            let left = c;
            let right = c;
            while (left > 0 && !/\s/.test(src.charAt(left - 1))) left--;
            while (right < src.length && !/\s/.test(src.charAt(right))) right++;
            if (right > left) {
                start = left;
                end = right;
            } else {
                let inserted = src.slice(0, c) + marker + marker + src.slice(c);
                return { text: inserted, cursor: c + mLen };
            }
        }

        let selected = src.slice(start, end);

        if (start >= mLen && src.slice(start - mLen, start) === marker && src.slice(end, end + mLen) === marker) {
            let unwrapped = src.slice(0, start - mLen) + selected + src.slice(end + mLen);
            return { text: unwrapped, cursor: end - mLen };
        }

        if (selected.length >= mLen * 2 && selected.slice(0, mLen) === marker && selected.slice(selected.length - mLen) === marker) {
            let inner = selected.slice(mLen, selected.length - mLen);
            let unwrapped = src.slice(0, start) + inner + src.slice(end);
            return { text: unwrapped, cursor: start + inner.length };
        }

        let wrapped = src.slice(0, start) + marker + selected + marker + src.slice(end);
        return { text: wrapped, cursor: end + mLen * 2 };
    }

    property bool pendingSave: false

    function saveNow(): void {
        if (!root.isLoaded) return;
        if (saverProc.running) {
            root.pendingSave = true;
            return;
        }
        root.pendingSave = false;
        root.dirtyNoteIds = ({});
        root.dirtyVersion += 1;
        let payload = JSON.stringify({
            activePadIndex: root.activePadIndex,
            padDefaultColor: root.padDefaultColor,
            customColors: root.normalizeCustomColors(root.customColors),
            notes: root.notes
        });
        saverProc.command = [
            "sh", "-c",
            "mkdir -p '" + Theme.cacheDir + "' && cat << 'QS_NOTES_EOF' > '" + root.cachePath + ".tmp' && mv -f '" + root.cachePath + ".tmp' '" + root.cachePath + "'\n" + payload + "\nQS_NOTES_EOF"
        ];
        saverProc.running = true;
    }

    property var saveDebounceTimer: Timer {
        interval: 450
        repeat: false
        onTriggered: root.saveNow()
    }

    property var saverProc: Process {
        id: saverProc
        onExited: {
            if (root.pendingSave) {
                root.pendingSave = false;
                root.saveNow();
            }
        }
    }

    property var loaderProc: Process {
        id: loaderProc
        command: [
            "sh", "-c",
            "if [ -f '" + root.cachePath + "' ]; then cat '" + root.cachePath + "'; fi"
        ]
        running: true
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: line => {
                let trimmed = line.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed && Array.isArray(parsed.customColors)) {
                        root.customColors = root.normalizeCustomColors(parsed.customColors);
                    }
                    if (parsed && Array.isArray(parsed.notes) && parsed.notes.length > 0) {
                        let normalized = [];
                        for (let i = 0; i < parsed.notes.length; i++) {
                            normalized.push(root.normalizeNoteObject(parsed.notes[i]));
                        }
                        root.notes = normalized;
                        if (typeof parsed.activePadIndex === "number") {
                            root.activePadIndex = Math.max(0, parsed.activePadIndex);
                        }
                        if (typeof parsed.padDefaultColor === "string" && parsed.padDefaultColor.length > 0) {
                            root.padDefaultColor = root.normalizeColorKey(parsed.padDefaultColor);
                        } else {
                            let activePad = normalized.find(n => n && !n.detached);
                            if (activePad && activePad.paperColor) {
                                root.padDefaultColor = root.normalizeColorKey(activePad.paperColor);
                            }
                        }
                    }
                } catch (e) {
                    console.warn("StickyNotesStore: Falha ao interpretar sticky_notes.json:", e);
                }
            }
        }
        onExited: {
            if (!root.notes || root.notes.length === 0) {
                root.notes = root.createStarterNotes();
            }
            root.ensureAtLeastOnePadPage();
            root.pruneEmptyGenericPadTabs("", "", false);
            root.syncDetachedIds();
            root.syncObstaclesToWidgetManager();
            root.storeVersion += 1;
            root.isLoaded = true;
        }
    }
}
