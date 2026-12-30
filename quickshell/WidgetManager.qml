pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

QtObject {
    id: root

    readonly property string cachePath: Theme.cacheDir + "/widgets_state.json"
    readonly property string legacySysmonCachePath: Theme.cacheDir + "/sysmon_widget.json"
    readonly property string primaryMonitorPath: Theme.cacheDir + "/primary_monitor"

    readonly property int maxWidgetWidth: 728
    readonly property int maxWidgetHeight: 460

    // Catálogo extensível de widgets responsivos para a área de trabalho (tamanho máximo 728x460)
    readonly property var catalog: [
        {
            id: "sysmon",
            nameKey: "widgetSysmonName",
            descKey: "widgetSysmonDesc",
            icon: "󰨇",
            minW: 260,
            minH: 168,
            defaultW: 364,
            defaultH: 230,
            maxW: maxWidgetWidth,
            maxH: maxWidgetHeight
        },
        {
            id: "media",
            nameKey: "widgetMediaName",
            descKey: "widgetMediaDesc",
            icon: "󰝚",
            minW: 240,
            minH: 104,
            defaultW: 360,
            defaultH: 142,
            maxW: maxWidgetWidth,
            maxH: maxWidgetHeight
        },
        {
            id: "notes",
            nameKey: "widgetNotesName",
            descKey: "widgetNotesDesc",
            icon: "󰎞",
            minW: 260,
            minH: 180,
            defaultW: 364,
            defaultH: 230,
            maxW: maxWidgetWidth,
            maxH: maxWidgetHeight
        },
        {
            id: "battery",
            nameKey: "widgetBatteryName",
            descKey: "widgetBatteryDesc",
            icon: "󰁹",
            minW: 180,
            minH: 104,
            defaultW: 364,
            defaultH: 104,
            maxW: maxWidgetWidth,
            maxH: maxWidgetHeight
        }
    ]

    readonly property var legacyLayoutMap: ({
        "sysmon": {
            "compact": { w: 460, h: 168 },
            "square": { w: 364, h: 230 },
            "horizontal": { w: 640, h: 168 },
            "vertical": { w: 260, h: 420 }
        },
        "media": {
            "compact": { w: 296, h: 104 },
            "square": { w: 360, h: 142 },
            "lyrics": { w: 280, h: 420 }
        },
        "notes": {
            "square": { w: 364, h: 230 },
            "horizontal": { w: 640, h: 180 },
            "vertical": { w: 320, h: 460 },
            "large": { w: 728, h: 460 }
        },
        "battery": {
            "square": { w: 230, h: 230 },
            "compact": { w: 364, h: 104 },
            "horizontal": { w: 460, h: 104 },
            "vertical": { w: 260, h: 360 }
        }
    })

    // Interruptor mestre global (liga/desliga todos os widgets sem perder posicionamento)
    property bool widgetsEnabled: true
    property bool isLoaded: false
    property bool isGapsLoaded: false
    readonly property bool isReady: isLoaded && isGapsLoaded
    property bool isBootTransitionPending: false
    property bool isWallpaperReady: false
    property bool isShellOverviewReady: false
    property string activeWallpaperPath: ""
    property bool migratedFromLegacy: false
    property bool pendingSave: false
    property int stateVersion: 0

    // Modo Pseudo Game Bar (Widget Overlay sobre janelas)
    property bool overlayActive: false
    property bool quickAccessExpanded: false
    property bool isScreenLocked: false

    // Feedback discreto estilo notificação na tela de bloqueio (volume, brilho, microfone, mídia)
    property bool lockMediaFeedbackVisible: false
    property string lockMediaFeedbackKind: "volume"
    property string lockMediaFeedbackGlyph: ""
    property string lockMediaFeedbackTitle: ""
    property string lockMediaFeedbackSubtitle: ""
    property string lockMediaFeedbackArtUrl: ""
    property int lockMediaFeedbackValue: 0
    property bool lockMediaFeedbackMuted: false
    property bool lockMediaFeedbackActive: true
    property int lockMediaFeedbackRevision: 0

    function triggerLockFeedback(kind, glyph, title, subtitle, artUrl, val, muted, active): void {
        root.lockMediaFeedbackKind = kind || "volume";
        root.lockMediaFeedbackGlyph = glyph || "";
        root.lockMediaFeedbackTitle = title || "";
        root.lockMediaFeedbackSubtitle = subtitle || "";
        root.lockMediaFeedbackArtUrl = artUrl || "";
        root.lockMediaFeedbackValue = val !== undefined ? val : 0;
        root.lockMediaFeedbackMuted = !!muted;
        root.lockMediaFeedbackActive = active !== undefined ? !!active : true;
        root.lockMediaFeedbackRevision += 1;
        root.lockMediaFeedbackVisible = true;
    }

    // Estado da pseudo-notificação persistente de música na tela de bloqueio (ativa quando há música tocando)
    property bool hasLockMediaActive: false
    property string lockScreenMediaTitle: ""
    property string lockScreenMediaArtist: ""
    property string lockScreenMediaArtUrl: ""
    property bool lockScreenMediaPlaying: false
    property bool pendingLockExpandMedia: false

    function updateLockScreenMedia(avail, playing, title, artist, artUrl): void {
        if (!avail) {
            root.hasLockMediaActive = false;
            root.lockScreenMediaPlaying = false;
            root.lockScreenMediaTitle = "";
            root.lockScreenMediaArtist = "";
            root.lockScreenMediaArtUrl = "";
            return;
        }
        root.lockScreenMediaTitle = title || "";
        root.lockScreenMediaArtist = artist || "";
        root.lockScreenMediaArtUrl = artUrl || "";
        root.lockScreenMediaPlaying = !!playing;
        if (playing) {
            root.hasLockMediaActive = true;
        }
    }

    function clearLockScreenMedia(): void {
        root.hasLockMediaActive = false;
        root.lockScreenMediaPlaying = false;
        root.lockScreenMediaTitle = "";
        root.lockScreenMediaArtist = "";
        root.lockScreenMediaArtUrl = "";
        root.pendingLockExpandMedia = false;
    }

    function clearLockFeedback(): void {
        root.lockMediaFeedbackVisible = false;
        root.lockMediaFeedbackArtUrl = "";
    }

    onIsScreenLockedChanged: {
        if (!isScreenLocked) {
            clearLockFeedback();
            clearLockScreenMedia();
        }
    }
    property bool quickAccessModalEscapeActive: false
    property bool pinnedRevealed: false
    property bool gameModeEnabled: false
    property string activeChosenWidgetId: ""
    property string hoveredPinnedWidgetId: ""
    readonly property int pinnedRevealDurationMs: 5000
    property real dynamicBarWidth: 160
    property real dynamicBarHeight: 44
    property var activeGuideLines: []
    property bool isDragging: false
    property bool isResizing: false
    property var extraObstacleRects: []

    signal extraObstaclePushed(string obstacleId, real newX, real newY)

    function setExtraObstacles(rects): void {
        root.extraObstacleRects = Array.isArray(rects) ? rects : [];
    }

    property var pushSaveDebounceTimer: Timer {
        interval: 350
        repeat: false
        onTriggered: root.saveState()
    }

    property var gameModeProc: Process {
        id: gameModeProc
    }

    function setGameMode(enabled): void {
        let next = Boolean(enabled);
        if (root.gameModeEnabled === next) return;
        root.gameModeEnabled = next;
        gameModeProc.running = false;
        gameModeProc.command = [Theme.binDir + "/qs-control", "set-game-mode", next ? "1" : "0"];
        gameModeProc.running = true;
    }

    function toggleGameMode(): void {
        root.setGameMode(!root.gameModeEnabled);
    }

    function clearGuideLines() {
        root.isDragging = false;
        root.isResizing = false;
        if (root.activeGuideLines && root.activeGuideLines.length > 0) {
            root.activeGuideLines = [];
        }
        if (root.pushSaveDebounceTimer.running) {
            root.pushSaveDebounceTimer.stop();
            root.saveState();
        }
    }

    function getMovementBounds(sw, sh) {
        let effW = (sw !== undefined && sw > 0) ? sw : root.screenWidth;
        let effH = (sh !== undefined && sh > 0) ? sh : root.screenHeight;
        let minX = root.reservedLeft + root.gapsOutLeft;
        let minY = Math.max(49, root.reservedTop) + root.gapsOutTop;
        let maxX = Math.max(minX, effW - root.reservedRight - root.gapsOutRight);
        let maxY = Math.max(minY, effH - root.reservedBottom - root.gapsOutBottom);
        return { minX: minX, minY: minY, maxX: maxX, maxY: maxY };
    }

    readonly property var movementBounds: {
        let _v = screenWidth + screenHeight + reservedTop + reservedBottom + reservedLeft + reservedRight + gapsOutTop + gapsOutBottom + gapsOutLeft + gapsOutRight;
        return getMovementBounds(screenWidth, screenHeight);
    }

    // Estado por widget: { enabled, w, h, x, y, pinned, (media: showLyrics) }
    property var widgetStates: ({
        "sysmon": {
            enabled: true,
            w: 364,
            h: 230,
            x: -1,
            y: -1,
            pinned: false
        },
        "media": {
            enabled: false,
            w: 360,
            h: 142,
            x: -1,
            y: -1,
            pinned: false,
            showLyrics: false
        },
        "notes": {
            enabled: false,
            w: 364,
            h: 230,
            x: -1,
            y: -1,
            pinned: false
        },
        "battery": {
            enabled: false,
            w: 364,
            h: 104,
            x: -1,
            y: -1,
            pinned: false
        }
    })

    // Métricas reais do monitor ativo e gaps do Hyprland (atualizados dinamicamente)
    property string preferredMonitorName: ""
    property real screenWidth: 1920
    property real screenHeight: 1080

    // Barra superior ocupa 5px (margem) + 44px (altura compacta) = 49px reservados
    property int reservedTop: 49
    property int reservedRight: 0
    property int reservedBottom: 0
    property int reservedLeft: 0

    property int gapsOutTop: 20
    property int gapsOutRight: 20
    property int gapsOutBottom: 20
    property int gapsOutLeft: 20
    property int gapsIn: 5

    // Folga mínima obrigatória entre dois widgets distintos
    readonly property int interWidgetGap: Math.max(12, gapsIn * 2 + 2)

    readonly property int activeCount: {
        let _v = stateVersion;
        let count = 0;
        for (let i = 0; i < catalog.length; i++) {
            let st = widgetStates[catalog[i].id];
            if (st && st.enabled) count++;
        }
        return count;
    }

    function updateScreenMetrics(w, h) {
        if (w >= 640 && h >= 480 && (Math.abs(screenWidth - w) > 1 || Math.abs(screenHeight - h) > 1)) {
            screenWidth = w;
            screenHeight = h;
            enforceAllSafePlacements();
        }
    }

    function getDescriptor(widgetId) {
        for (let i = 0; i < catalog.length; i++) {
            if (catalog[i].id === widgetId) return catalog[i];
        }
        return null;
    }

    function isMediaLyricsEnabled() {
        let st = getWidgetState("media");
        return Boolean(st && st.showLyrics);
    }

    function getWidgetConstraints(widgetId) {
        let desc = getDescriptor(widgetId);
        let minW = desc ? desc.minW : 260;
        let minH = desc ? desc.minH : 168;
        let maxW = desc ? desc.maxW : root.maxWidgetWidth;
        let maxH = desc ? desc.maxH : root.maxWidgetHeight;
        let defaultW = desc ? desc.defaultW : 364;
        let defaultH = desc ? desc.defaultH : 230;

        let mb = getMovementBounds(root.screenWidth, root.screenHeight);
        let availW = Math.max(minW, Math.floor(mb.maxX - mb.minX));
        let availH = Math.max(minH, Math.floor(mb.maxY - mb.minY));
        return {
            minW: minW,
            minH: minH,
            maxW: Math.min(maxW, availW),
            maxH: Math.min(maxH, availH),
            defaultW: Math.min(defaultW, Math.min(maxW, availW)),
            defaultH: Math.min(defaultH, Math.min(maxH, availH))
        };
    }

    function clampWidgetSize(widgetId, rawW, rawH) {
        let c = getWidgetConstraints(widgetId);
        let w = (typeof rawW === "number" && rawW > 0) ? rawW : c.defaultW;
        let h = (typeof rawH === "number" && rawH > 0) ? rawH : c.defaultH;
        return {
            w: Math.round(Math.max(c.minW, Math.min(c.maxW, w))),
            h: Math.round(Math.max(c.minH, Math.min(c.maxH, h)))
        };
    }

    function resolveSizeFromIncoming(widgetId, incoming) {
        let c = getWidgetConstraints(widgetId);
        if (!incoming || typeof incoming !== "object") {
            return { w: c.defaultW, h: c.defaultH };
        }
        if (typeof incoming.w === "number" && incoming.w > 0 && typeof incoming.h === "number" && incoming.h > 0) {
            return clampWidgetSize(widgetId, incoming.w, incoming.h);
        }
        let legacyMap = root.legacyLayoutMap[widgetId];
        if (legacyMap && incoming.layout && legacyMap[incoming.layout]) {
            let lsz = legacyMap[incoming.layout];
            return clampWidgetSize(widgetId, lsz.w, lsz.h);
        }
        return { w: c.defaultW, h: c.defaultH };
    }

    function getWidgetSize(widgetId) {
        let st = getWidgetState(widgetId);
        return clampWidgetSize(widgetId, st.w, st.h);
    }

    function getWidgetState(widgetId) {
        let st = widgetStates ? widgetStates[widgetId] : null;
        if (st) return st;
        let c = getWidgetConstraints(widgetId);
        return {
            enabled: false,
            w: c.defaultW,
            h: c.defaultH,
            x: -1,
            y: -1,
            pinned: false
        };
    }

    function isWidgetEnabled(widgetId) {
        let st = widgetStates ? widgetStates[widgetId] : null;
        return Boolean(st && st.enabled);
    }

    // Limites seguros obrigatórios respeitando toda a área reservada da DynamicBar + gaps_out do Hyprland
    function getSafeBounds(w, h, sw, sh) {
        let effW = (sw !== undefined && sw >= 640) ? sw : root.screenWidth;
        let effH = (sh !== undefined && sh >= 480) ? sh : root.screenHeight;

        let minX = reservedLeft + gapsOutLeft;
        let minY = Math.max(49, reservedTop) + gapsOutTop; // Toda a faixa superior abaixo da DynamicBar + gaps_out
        let maxX = Math.max(minX, effW - reservedRight - gapsOutRight - w);
        let maxY = Math.max(minY, effH - reservedBottom - gapsOutBottom - h);

        return { minX: minX, minY: minY, maxX: maxX, maxY: maxY };
    }

    function rectsOverlap(ax, ay, aw, ah, bx, by, bw, bh, gap) {
        let g = (gap !== undefined) ? gap : root.interWidgetGap;
        return (ax < bx + bw + g)
            && (ax + aw + g > bx)
            && (ay < by + bh + g)
            && (ay + ah + g > by);
    }

    // Retorna lista de retângulos dos demais widgets ativos na área de trabalho (incluindo obstáculos extras como notas destacadas)
    function getOtherActiveRects(excludeId, customStates, extraExcludeId) {
        let statesMap = customStates || root.widgetStates;
        let rects = [];
        for (let key in statesMap) {
            if (key === excludeId || (extraExcludeId && key === extraExcludeId)) continue;
            let st = statesMap[key];
            if (!st || !st.enabled) continue;
            let sz = clampWidgetSize(key, st.w, st.h);
            let bounds = getSafeBounds(sz.w, sz.h, root.screenWidth, root.screenHeight);
            let rx = (st.x >= 0) ? Math.max(bounds.minX, Math.min(bounds.maxX, st.x)) : bounds.maxX;
            let ry = (st.y >= 0) ? Math.max(bounds.minY, Math.min(bounds.maxY, st.y)) : bounds.minY;
            rects.push({ id: key, x: rx, y: ry, w: sz.w, h: sz.h, isExtra: false });
        }
        if (root.extraObstacleRects && root.extraObstacleRects.length > 0) {
            for (let i = 0; i < root.extraObstacleRects.length; i++) {
                let o = root.extraObstacleRects[i];
                if (!o || o.id === excludeId || (extraExcludeId && o.id === extraExcludeId)) continue;
                rects.push({ id: o.id, x: o.x, y: o.y, w: o.w, h: o.h, isExtra: true });
            }
        }
        return rects;
    }

    // Retorna todos os retângulos de widgets ativos na tela
    function getAllActiveWidgetRects() {
        if (!root.widgetsEnabled) return [];
        return getOtherActiveRects("");
    }

    // Verifica se uma determinada região da tela está fisicamente coberta ou sobreposta por algum widget ativo
    function isRectOverlappedByWidget(x, y, w, h, padding) {
        try {
            let pad = (padding !== undefined) ? padding : 0;
            let rects = getAllActiveWidgetRects();
            if (!rects || !rects.length) return false;
            for (let i = 0; i < rects.length; i++) {
                let o = rects[i];
                if (!o || o.x === undefined || o.y === undefined || o.w === undefined || o.h === undefined) continue;
                let overlap = (x < o.x + o.w + pad)
                    && (x + w > o.x - pad)
                    && (y < o.y + o.h + pad)
                    && (y + h > o.y - pad);
                if (overlap) return true;
            }
        } catch (e) {
            return false;
        }
        return false;
    }

    function hasCollision(widgetId, x, y, w, h, sw, sh, customStates, extraExcludeId) {
        let b = getSafeBounds(w, h, sw, sh);
        if (x < b.minX || x > b.maxX || y < b.minY || y > b.maxY) {
            return true;
        }
        let others = getOtherActiveRects(widgetId, customStates, extraExcludeId);
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            if (rectsOverlap(x, y, w, h, o.x, o.y, o.w, o.h, root.interWidgetGap)) {
                return true;
            }
        }
        return false;
    }

    function computeWidgetXY(widgetId, sw, sh) {
        let st = getWidgetState(widgetId);
        let sz = clampWidgetSize(widgetId, st.w, st.h);
        let b = getSafeBounds(sz.w, sz.h, sw, sh);
        let rawX = (st.x >= 0) ? st.x : b.maxX;
        let rawY = (st.y >= 0) ? st.y : b.minY;
        return {
            x: Math.max(b.minX, Math.min(b.maxX, rawX)),
            y: Math.max(b.minY, Math.min(b.maxY, rawY))
        };
    }

    // Redimensionamento contínuo ancorado no canto oposto ao arrastado, com alinhamento magnético, igualdade de tamanho e zero colisões
    function resolveCornerResize(itemId, corner, anchorX, anchorY, startW, startH, prevW, prevH, dx, dy, minW, minH, maxW, maxH, sw, sh, extraExcludeId) {
        root.isResizing = true;
        let effW = (sw !== undefined && sw > 0) ? sw : root.screenWidth;
        let effH = (sh !== undefined && sh > 0) ? sh : root.screenHeight;
        let mb = getMovementBounds(effW, effH);
        let gap = root.interWidgetGap;
        let expandRight = (corner === "bottomRight" || corner === "topRight");
        let expandDown = (corner === "bottomRight" || corner === "bottomLeft");

        let boundMaxW = Math.min(maxW, expandRight ? (mb.maxX - anchorX) : (anchorX - mb.minX));
        let boundMaxH = Math.min(maxH, expandDown ? (mb.maxY - anchorY) : (anchorY - mb.minY));
        boundMaxW = Math.max(minW, Math.floor(boundMaxW));
        boundMaxH = Math.max(minH, Math.floor(boundMaxH));

        let rawW = expandRight ? (startW + dx) : (startW - dx);
        let rawH = expandDown ? (startH + dy) : (startH - dy);
        let candW = Math.round(Math.max(minW, Math.min(boundMaxW, rawW)));
        let candH = Math.round(Math.max(minH, Math.min(boundMaxH, rawH)));

        function buildRect(cw, ch) {
            return {
                x: Math.round(expandRight ? anchorX : (anchorX - cw)),
                y: Math.round(expandDown ? anchorY : (anchorY - ch)),
                w: Math.round(cw),
                h: Math.round(ch)
            };
        }

        let others = getOtherActiveRects(itemId, null, extraExcludeId);
        let snapThreshold = 8;

        // Candidatos de snap na largura / borda X móvel
        let snapWCandidates = [];
        function addWidthSnap(targetW, diff, type, guidesBuilder) {
            if (targetW < minW || targetW > boundMaxW) return;
            snapWCandidates.push({
                snapW: Math.round(targetW),
                diff: diff,
                type: type,
                buildGuides: guidesBuilder
            });
        }

        // Borda útil esquerda / direita
        let boundEdgeX = expandRight ? mb.maxX : mb.minX;
        let boundTargetW = expandRight ? (boundEdgeX - anchorX) : (anchorX - boundEdgeX);
        if (Math.abs(candW - boundTargetW) <= snapThreshold) {
            addWidthSnap(boundTargetW, Math.abs(candW - boundTargetW), "boundary", (r, oList) => [
                { orientation: "vertical", pos: boundEdgeX, type: "boundary", primary: true }
            ]);
        }

        // DynamicBar (bordas e centralização com a barra)
        let barCenterX = effW / 2;
        let barWidth = (root.dynamicBarWidth > 0) ? root.dynamicBarWidth : 160;
        let barLeftX = (effW - barWidth) / 2;
        let barRightX = (effW + barWidth) / 2;

        let barCenterTargetW = expandRight ? (2 * (barCenterX - anchorX)) : (2 * (anchorX - barCenterX));
        if (Math.abs(candW - barCenterTargetW) <= snapThreshold) {
            addWidthSnap(barCenterTargetW, Math.abs(candW - barCenterTargetW), "center", (r, oList) => [
                { orientation: "vertical", pos: barCenterX, type: "center", primary: true },
                { orientation: "vertical", pos: barLeftX, type: "lateral", primary: false },
                { orientation: "vertical", pos: barRightX, type: "lateral", primary: false }
            ]);
        }
        let barEdgeTargets = [barLeftX, barRightX, barCenterX];
        for (let bi = 0; bi < barEdgeTargets.length; bi++) {
            let bx = barEdgeTargets[bi];
            let btw = expandRight ? (bx - anchorX) : (anchorX - bx);
            if (Math.abs(candW - btw) <= snapThreshold) {
                addWidthSnap(btw, Math.abs(candW - btw), "edge", (r, oList) => [
                    { orientation: "vertical", pos: bx, type: "edge", primary: true }
                ]);
            }
        }

        // Demais widgets: borda alinhada, centro alinhado e mesma largura
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let oCenterX = o.x + o.w / 2;

            // Mesma largura que outro widget ativo
            if (Math.abs(candW - o.w) <= snapThreshold) {
                addWidthSnap(o.w, Math.abs(candW - o.w), "match", (r, oList) => [
                    { orientation: "horizontal", start: r.x, end: r.x + r.w, pos: r.y + r.h * 0.5, label: "= " + r.w + "px", type: "span", primary: true },
                    { orientation: "horizontal", start: o.x, end: o.x + o.w, pos: o.y + o.h * 0.5, label: o.w + "px", type: "span", primary: false },
                    { orientation: "vertical", pos: r.x, type: "edge", primary: false },
                    { orientation: "vertical", pos: r.x + r.w, type: "edge", primary: false }
                ]);
            }

            // Alinhamento da borda móvel com esquerda/direita do outro widget
            let edgeXs = [o.x, o.x + o.w];
            for (let ei = 0; ei < edgeXs.length; ei++) {
                let ex = edgeXs[ei];
                let etw = expandRight ? (ex - anchorX) : (anchorX - ex);
                if (Math.abs(candW - etw) <= snapThreshold) {
                    addWidthSnap(etw, Math.abs(candW - etw), "edge", (r, oList) => [
                        { orientation: "vertical", pos: ex, type: "edge", primary: true }
                    ]);
                }
            }

            // Centralização horizontal com o outro widget
            let ctw = expandRight ? (2 * (oCenterX - anchorX)) : (2 * (anchorX - oCenterX));
            if (Math.abs(candW - ctw) <= snapThreshold) {
                addWidthSnap(ctw, Math.abs(candW - ctw), "center", (r, oList) => [
                    { orientation: "vertical", pos: oCenterX, type: "center", primary: true },
                    { orientation: "vertical", pos: o.x, type: "lateral", primary: false },
                    { orientation: "vertical", pos: o.x + o.w, type: "lateral", primary: false }
                ]);
            }

            // Encaixe adjacente com gap
            let adjX = expandRight ? (o.x - gap) : (o.x + o.w + gap);
            let adjLineX = expandRight ? o.x : (o.x + o.w);
            let atw = expandRight ? (adjX - anchorX) : (anchorX - adjX);
            if (Math.abs(candW - atw) <= snapThreshold) {
                addWidthSnap(atw, Math.abs(candW - atw), "edge", (r, oList) => [
                    { orientation: "vertical", pos: adjLineX, type: "edge", primary: true }
                ]);
            }
        }

        // Candidatos de snap na altura / borda Y móvel
        let snapHCandidates = [];
        function addHeightSnap(targetH, diff, type, guidesBuilder) {
            if (targetH < minH || targetH > boundMaxH) return;
            snapHCandidates.push({
                snapH: Math.round(targetH),
                diff: diff,
                type: type,
                buildGuides: guidesBuilder
            });
        }

        let boundEdgeY = expandDown ? mb.maxY : mb.minY;
        let boundTargetH = expandDown ? (boundEdgeY - anchorY) : (anchorY - boundEdgeY);
        if (Math.abs(candH - boundTargetH) <= snapThreshold) {
            addHeightSnap(boundTargetH, Math.abs(candH - boundTargetH), "boundary", (r, oList) => [
                { orientation: "horizontal", pos: boundEdgeY, type: "boundary", primary: true }
            ]);
        }

        let screenCenterY = effH / 2;
        let screenCenterTargetH = expandDown ? (2 * (screenCenterY - anchorY)) : (2 * (anchorY - screenCenterY));
        if (Math.abs(candH - screenCenterTargetH) <= snapThreshold) {
            addHeightSnap(screenCenterTargetH, Math.abs(candH - screenCenterTargetH), "center", (r, oList) => [
                { orientation: "horizontal", pos: screenCenterY, type: "center", primary: true }
            ]);
        }

        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let oCenterY = o.y + o.h / 2;

            // Mesma altura que outro widget ativo
            if (Math.abs(candH - o.h) <= snapThreshold) {
                addHeightSnap(o.h, Math.abs(candH - o.h), "match", (r, oList) => [
                    { orientation: "vertical", start: r.y, end: r.y + r.h, pos: r.x + r.w * 0.5, label: "= " + r.h + "px", type: "span", primary: true },
                    { orientation: "vertical", start: o.y, end: o.y + o.h, pos: o.x + o.w * 0.5, label: o.h + "px", type: "span", primary: false },
                    { orientation: "horizontal", pos: r.y, type: "edge", primary: false },
                    { orientation: "horizontal", pos: r.y + r.h, type: "edge", primary: false }
                ]);
            }

            let edgeYs = [o.y, o.y + o.h];
            for (let ei = 0; ei < edgeYs.length; ei++) {
                let ey = edgeYs[ei];
                let eth = expandDown ? (ey - anchorY) : (anchorY - ey);
                if (Math.abs(candH - eth) <= snapThreshold) {
                    addHeightSnap(eth, Math.abs(candH - eth), "edge", (r, oList) => [
                        { orientation: "horizontal", pos: ey, type: "edge", primary: true }
                    ]);
                }
            }

            let cth = expandDown ? (2 * (oCenterY - anchorY)) : (2 * (anchorY - oCenterY));
            if (Math.abs(candH - cth) <= snapThreshold) {
                addHeightSnap(cth, Math.abs(candH - cth), "center", (r, oList) => [
                    { orientation: "horizontal", pos: oCenterY, type: "center", primary: true },
                    { orientation: "horizontal", pos: o.y, type: "lateral", primary: false },
                    { orientation: "horizontal", pos: o.y + o.h, type: "lateral", primary: false }
                ]);
            }

            let adjY = expandDown ? (o.y - gap) : (o.y + o.h + gap);
            let adjLineY = expandDown ? o.y : (o.y + o.h);
            let ath = expandDown ? (adjY - anchorY) : (anchorY - adjY);
            if (Math.abs(candH - ath) <= snapThreshold) {
                addHeightSnap(ath, Math.abs(candH - ath), "edge", (r, oList) => [
                    { orientation: "horizontal", pos: adjLineY, type: "edge", primary: true }
                ]);
            }
        }

        let bestW = null;
        let bestScoreW = Infinity;
        for (let i = 0; i < snapWCandidates.length; i++) {
            let sc = snapWCandidates[i];
            let bonus = (sc.type === "edge") ? 2 : ((sc.type === "center" || sc.type === "match") ? 1.5 : 0);
            let score = sc.diff - bonus;
            if (score < bestScoreW) {
                bestScoreW = score;
                bestW = sc;
            }
        }

        let bestH = null;
        let bestScoreH = Infinity;
        for (let i = 0; i < snapHCandidates.length; i++) {
            let sc = snapHCandidates[i];
            let bonus = (sc.type === "edge") ? 2 : ((sc.type === "center" || sc.type === "match") ? 1.5 : 0);
            let score = sc.diff - bonus;
            if (score < bestScoreH) {
                bestScoreH = score;
                bestH = sc;
            }
        }

        let testW = bestW ? bestW.snapW : candW;
        let testH = bestH ? bestH.snapH : candH;
        let finalRect = null;
        let snappedW = false;
        let snappedH = false;

        if (bestW && bestH && !hasCollision(itemId, buildRect(testW, testH).x, buildRect(testW, testH).y, testW, testH, effW, effH, null, extraExcludeId)) {
            finalRect = buildRect(testW, testH);
            snappedW = true;
            snappedH = true;
        } else if (bestW && !hasCollision(itemId, buildRect(testW, candH).x, buildRect(testW, candH).y, testW, candH, effW, effH, null, extraExcludeId)) {
            finalRect = buildRect(testW, candH);
            snappedW = true;
        } else if (bestH && !hasCollision(itemId, buildRect(candW, testH).x, buildRect(candW, testH).y, candW, testH, effW, effH, null, extraExcludeId)) {
            finalRect = buildRect(candW, testH);
            snappedH = true;
        }

        if (finalRect) {
            let collected = [];
            if (snappedW) {
                for (let i = 0; i < snapWCandidates.length; i++) {
                    if (Math.abs(snapWCandidates[i].snapW - finalRect.w) <= 1) {
                        collected = collected.concat(snapWCandidates[i].buildGuides(finalRect, others));
                    }
                }
            }
            if (snappedH) {
                for (let i = 0; i < snapHCandidates.length; i++) {
                    if (Math.abs(snapHCandidates[i].snapH - finalRect.h) <= 1) {
                        collected = collected.concat(snapHCandidates[i].buildGuides(finalRect, others));
                    }
                }
            }
            let uniqueGuides = [];
            let seen = {};
            for (let i = 0; i < collected.length; i++) {
                let g = collected[i];
                let key = (g.type === "span")
                    ? ("span_" + g.orientation + "_" + Math.round(g.start) + "_" + Math.round(g.end) + "_" + Math.round(g.pos))
                    : (g.orientation + "_" + Math.round(g.pos));
                if (!seen[key]) {
                    seen[key] = true;
                    uniqueGuides.push(g);
                }
            }
            root.activeGuideLines = uniqueGuides;
            return finalRect;
        }

        root.activeGuideLines = [];
        let targetRect = buildRect(candW, candH);
        if (!hasCollision(itemId, targetRect.x, targetRect.y, targetRect.w, targetRect.h, effW, effH, null, extraExcludeId)) {
            return targetRect;
        }

        let limitW = candW;
        let limitH = candH;

        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            if (!rectsOverlap(targetRect.x, targetRect.y, targetRect.w, targetRect.h, o.x, o.y, o.w, o.h, gap)) {
                continue;
            }
            let prevRect = buildRect(prevW, prevH);
            let yOverlapsPrev = (prevRect.y < o.y + o.h + gap) && (prevRect.y + prevRect.h + gap > o.y);
            let xOverlapsPrev = (prevRect.x < o.x + o.w + gap) && (prevRect.x + prevRect.w + gap > o.x);

            if (yOverlapsPrev) {
                if (expandRight && anchorX < o.x) {
                    limitW = Math.min(limitW, Math.floor(o.x - gap - anchorX));
                } else if (!expandRight && anchorX > o.x + o.w) {
                    limitW = Math.min(limitW, Math.floor(anchorX - (o.x + o.w + gap)));
                }
            }
            if (xOverlapsPrev) {
                if (expandDown && anchorY < o.y) {
                    limitH = Math.min(limitH, Math.floor(o.y - gap - anchorY));
                } else if (!expandDown && anchorY > o.y + o.h) {
                    limitH = Math.min(limitH, Math.floor(anchorY - (o.y + o.h + gap)));
                }
            }
        }

        limitW = Math.max(minW, Math.min(boundMaxW, limitW));
        limitH = Math.max(minH, Math.min(boundMaxH, limitH));

        let attempts = [
            buildRect(limitW, candH),
            buildRect(candW, limitH),
            buildRect(limitW, limitH),
            buildRect(candW, prevH),
            buildRect(prevW, candH),
            buildRect(limitW, prevH),
            buildRect(prevW, limitH)
        ];

        let best = null;
        let bestScore = Infinity;
        for (let i = 0; i < attempts.length; i++) {
            let r = attempts[i];
            if (!hasCollision(itemId, r.x, r.y, r.w, r.h, effW, effH, null, extraExcludeId)) {
                let dw = r.w - candW;
                let dh = r.h - candH;
                let score = dw * dw + dh * dh;
                if (score < bestScore) {
                    bestScore = score;
                    best = r;
                }
            }
        }

        if (best) return best;
        return buildRect(prevW, prevH);
    }

    // Garante que o arraste nunca ultrapasse os gaps do Hyprland nem invada outro widget,
    // calculando alinhamentos inteligentes e guias pontilhadas estilo Canva/Figma
    function resolveDragPosition(widgetId, targetX, targetY, w, h, currentX, currentY, sw, sh, extraExcludeId) {
        root.isDragging = true;
        let effW = (sw !== undefined && sw > 0) ? sw : root.screenWidth;
        let effH = (sh !== undefined && sh > 0) ? sh : root.screenHeight;
        let b = getSafeBounds(w, h, effW, effH);
        let tx = Math.max(b.minX, Math.min(b.maxX, targetX));
        let ty = Math.max(b.minY, Math.min(b.maxY, targetY));
        let gap = root.interWidgetGap;
        let others = getOtherActiveRects(widgetId, null, extraExcludeId);

        // Tolerância de atração magnética (snap threshold estilo Canva: 10px)
        let snapThreshold = 10;

        // Candidatos de alinhamento no eixo X (Linhas verticais)
        let snapXCandidates = [];

        // 1. Alinhamento com a DynamicBar (centro e laterais)
        let barCenterX = effW / 2;
        let barWidth = (root.dynamicBarWidth > 0) ? root.dynamicBarWidth : 160;
        let barLeftX = (effW - barWidth) / 2;
        let barRightX = (effW + barWidth) / 2;

        // DynamicBar: Centro
        let diffBarCenter = Math.abs((tx + w / 2) - barCenterX);
        if (diffBarCenter <= snapThreshold) {
            snapXCandidates.push({
                snapX: barCenterX - w / 2,
                diff: diffBarCenter,
                type: "center",
                guides: [
                    { orientation: "vertical", pos: barCenterX, type: "center", primary: true },
                    { orientation: "vertical", pos: barLeftX, type: "lateral", primary: false },
                    { orientation: "vertical", pos: barRightX, type: "lateral", primary: false }
                ]
            });
        }

        // DynamicBar: Borda Esquerda (left-to-left e right-to-left)
        let diffBarLeftL = Math.abs(tx - barLeftX);
        if (diffBarLeftL <= snapThreshold) {
            snapXCandidates.push({
                snapX: barLeftX,
                diff: diffBarLeftL,
                type: "edge",
                guides: [
                    { orientation: "vertical", pos: barLeftX, type: "edge", primary: true }
                ]
            });
        }
        let diffBarLeftR = Math.abs((tx + w) - barLeftX);
        if (diffBarLeftR <= snapThreshold) {
            snapXCandidates.push({
                snapX: barLeftX - w,
                diff: diffBarLeftR,
                type: "edge",
                guides: [
                    { orientation: "vertical", pos: barLeftX, type: "edge", primary: true }
                ]
            });
        }

        // DynamicBar: Borda Direita (right-to-right e left-to-right)
        let diffBarRightR = Math.abs((tx + w) - barRightX);
        if (diffBarRightR <= snapThreshold) {
            snapXCandidates.push({
                snapX: barRightX - w,
                diff: diffBarRightR,
                type: "edge",
                guides: [
                    { orientation: "vertical", pos: barRightX, type: "edge", primary: true }
                ]
            });
        }
        let diffBarRightL = Math.abs(tx - barRightX);
        if (diffBarRightL <= snapThreshold) {
            snapXCandidates.push({
                snapX: barRightX,
                diff: diffBarRightL,
                type: "edge",
                guides: [
                    { orientation: "vertical", pos: barRightX, type: "edge", primary: true }
                ]
            });
        }

        // 2. Alinhamento com demais widgets ativos (centro, laterais e adjacência)
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let oCenterX = o.x + o.w / 2;

            // Centro-com-Centro
            let diffOCenter = Math.abs((tx + w / 2) - oCenterX);
            if (diffOCenter <= snapThreshold) {
                snapXCandidates.push({
                    snapX: oCenterX - w / 2,
                    diff: diffOCenter,
                    type: "center",
                    guides: [
                        { orientation: "vertical", pos: oCenterX, type: "center", primary: true },
                        { orientation: "vertical", pos: o.x, type: "lateral", primary: false },
                        { orientation: "vertical", pos: o.x + o.w, type: "lateral", primary: false }
                    ]
                });
            }

            // Esquerda-com-Esquerda
            let diffOLeftL = Math.abs(tx - o.x);
            if (diffOLeftL <= snapThreshold) {
                snapXCandidates.push({
                    snapX: o.x,
                    diff: diffOLeftL,
                    type: "edge",
                    guides: [
                        { orientation: "vertical", pos: o.x, type: "edge", primary: true }
                    ]
                });
            }

            // Direita-com-Direita
            let diffORightR = Math.abs((tx + w) - (o.x + o.w));
            if (diffORightR <= snapThreshold) {
                snapXCandidates.push({
                    snapX: o.x + o.w - w,
                    diff: diffORightR,
                    type: "edge",
                    guides: [
                        { orientation: "vertical", pos: o.x + o.w, type: "edge", primary: true }
                    ]
                });
            }

            // Adjacência Lateral Direita com gap (esquerda do widget encaixa na direita do outro)
            let diffOAdjRight = Math.abs(tx - (o.x + o.w + gap));
            if (diffOAdjRight <= snapThreshold) {
                snapXCandidates.push({
                    snapX: o.x + o.w + gap,
                    diff: diffOAdjRight,
                    type: "edge",
                    guides: [
                        { orientation: "vertical", pos: o.x + o.w, type: "edge", primary: true }
                    ]
                });
            }

            // Adjacência Lateral Esquerda com gap (direita do widget encaixa na esquerda do outro)
            let diffOAdjLeft = Math.abs((tx + w) - (o.x - gap));
            if (diffOAdjLeft <= snapThreshold) {
                snapXCandidates.push({
                    snapX: o.x - gap - w,
                    diff: diffOAdjLeft,
                    type: "edge",
                    guides: [
                        { orientation: "vertical", pos: o.x, type: "edge", primary: true }
                    ]
                });
            }
        }

        // 3. Delimitações de movimento no eixo X (Bordas esquerda e direita do workspace útil)
        let diffBoundLeft = Math.abs(tx - b.minX);
        if (diffBoundLeft <= snapThreshold) {
            snapXCandidates.push({
                snapX: b.minX,
                diff: diffBoundLeft,
                type: "boundary",
                guides: [
                    { orientation: "vertical", pos: b.minX, type: "boundary", primary: true }
                ]
            });
        }
        let diffBoundRight = Math.abs(tx - b.maxX);
        if (diffBoundRight <= snapThreshold) {
            snapXCandidates.push({
                snapX: b.maxX,
                diff: diffBoundRight,
                type: "boundary",
                guides: [
                    { orientation: "vertical", pos: effW - root.reservedRight - root.gapsOutRight, type: "boundary", primary: true }
                ]
            });
        }

        // Escolhe o melhor candidato X (menor diff, com preferência para centro)
        let bestCandidateX = null;
        let bestScoreX = Infinity;
        for (let i = 0; i < snapXCandidates.length; i++) {
            let sc = snapXCandidates[i];
            let score = sc.diff - (sc.type === "center" ? 2 : 0);
            if (score < bestScoreX) {
                bestScoreX = score;
                bestCandidateX = sc;
            }
        }

        // Candidatos de alinhamento no eixo Y (Linhas horizontais)
        let snapYCandidates = [];

        // 1. Delimitações de movimento no eixo Y (Topo útil e base inferior útil)
        let diffBoundTop = Math.abs(ty - b.minY);
        if (diffBoundTop <= snapThreshold) {
            snapYCandidates.push({
                snapY: b.minY,
                diff: diffBoundTop,
                type: "boundary",
                guides: [
                    { orientation: "horizontal", pos: b.minY, type: "boundary", primary: true }
                ]
            });
        }
        let diffBoundBottom = Math.abs(ty - b.maxY);
        if (diffBoundBottom <= snapThreshold) {
            snapYCandidates.push({
                snapY: b.maxY,
                diff: diffBoundBottom,
                type: "boundary",
                guides: [
                    { orientation: "horizontal", pos: effH - root.reservedBottom - root.gapsOutBottom, type: "boundary", primary: true }
                ]
            });
        }

        // Centro vertical da tela
        let screenCenterY = effH / 2;
        let diffScreenCenterY = Math.abs((ty + h / 2) - screenCenterY);
        if (diffScreenCenterY <= snapThreshold) {
            snapYCandidates.push({
                snapY: screenCenterY - h / 2,
                diff: diffScreenCenterY,
                type: "center",
                guides: [
                    { orientation: "horizontal", pos: screenCenterY, type: "center", primary: true }
                ]
            });
        }

        // 2. Alinhamento com demais widgets ativos no eixo Y
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let oCenterY = o.y + o.h / 2;

            // Centro-com-Centro Y
            let diffOCenterY = Math.abs((ty + h / 2) - oCenterY);
            if (diffOCenterY <= snapThreshold) {
                snapYCandidates.push({
                    snapY: oCenterY - h / 2,
                    diff: diffOCenterY,
                    type: "center",
                    guides: [
                        { orientation: "horizontal", pos: oCenterY, type: "center", primary: true },
                        { orientation: "horizontal", pos: o.y, type: "lateral", primary: false },
                        { orientation: "horizontal", pos: o.y + o.h, type: "lateral", primary: false }
                    ]
                });
            }

            // Topo-com-Topo
            let diffOTop = Math.abs(ty - o.y);
            if (diffOTop <= snapThreshold) {
                snapYCandidates.push({
                    snapY: o.y,
                    diff: diffOTop,
                    type: "edge",
                    guides: [
                        { orientation: "horizontal", pos: o.y, type: "edge", primary: true }
                    ]
                });
            }

            // Base-com-Base
            let diffOBottom = Math.abs((ty + h) - (o.y + o.h));
            if (diffOBottom <= snapThreshold) {
                snapYCandidates.push({
                    snapY: o.y + o.h - h,
                    diff: diffOBottom,
                    type: "edge",
                    guides: [
                        { orientation: "horizontal", pos: o.y + o.h, type: "edge", primary: true }
                    ]
                });
            }

            // Adjacência Inferior com gap (topo do widget encaixa na base do outro)
            let diffOAdjBottom = Math.abs(ty - (o.y + o.h + gap));
            if (diffOAdjBottom <= snapThreshold) {
                snapYCandidates.push({
                    snapY: o.y + o.h + gap,
                    diff: diffOAdjBottom,
                    type: "edge",
                    guides: [
                        { orientation: "horizontal", pos: o.y + o.h, type: "edge", primary: true }
                    ]
                });
            }

            // Adjacência Superior com gap (base do widget encaixa no topo do outro)
            let diffOAdjTop = Math.abs((ty + h) - (o.y - gap));
            if (diffOAdjTop <= snapThreshold) {
                snapYCandidates.push({
                    snapY: o.y - gap - h,
                    diff: diffOAdjTop,
                    type: "edge",
                    guides: [
                        { orientation: "horizontal", pos: o.y, type: "edge", primary: true }
                    ]
                });
            }
        }

        // Escolhe o melhor candidato Y (menor diff, com preferência para centro)
        let bestCandidateY = null;
        let bestScoreY = Infinity;
        for (let i = 0; i < snapYCandidates.length; i++) {
            let sc = snapYCandidates[i];
            let score = sc.diff - (sc.type === "center" ? 2 : 0);
            if (score < bestScoreY) {
                bestScoreY = score;
                bestCandidateY = sc;
            }
        }

        // Aplica o snap testando colisão
        let testX = bestCandidateX ? Math.max(b.minX, Math.min(b.maxX, bestCandidateX.snapX)) : tx;
        let testY = bestCandidateY ? Math.max(b.minY, Math.min(b.maxY, bestCandidateY.snapY)) : ty;

        let appliedX = tx;
        let appliedY = ty;
        let appliedGuides = [];

        if (bestCandidateX && bestCandidateY) {
            if (!hasCollision(widgetId, testX, testY, w, h, effW, effH, null, extraExcludeId)) {
                appliedX = testX;
                appliedY = testY;
                appliedGuides = bestCandidateX.guides.concat(bestCandidateY.guides);
            } else if (!hasCollision(widgetId, testX, ty, w, h, effW, effH, null, extraExcludeId)) {
                appliedX = testX;
                appliedY = ty;
                appliedGuides = bestCandidateX.guides;
            } else if (!hasCollision(widgetId, tx, testY, w, h, effW, effH, null, extraExcludeId)) {
                appliedX = tx;
                appliedY = testY;
                appliedGuides = bestCandidateY.guides;
            }
        } else if (bestCandidateX) {
            if (!hasCollision(widgetId, testX, ty, w, h, effW, effH, null, extraExcludeId)) {
                appliedX = testX;
                appliedGuides = bestCandidateX.guides;
            }
        } else if (bestCandidateY) {
            if (!hasCollision(widgetId, tx, testY, w, h, effW, effH, null, extraExcludeId)) {
                appliedY = testY;
                appliedGuides = bestCandidateY.guides;
            }
        }

        // Se o resultado final não tiver colisão, junta todas as guias que coincidem com a posição aplicada e retorna
        if (!hasCollision(widgetId, appliedX, appliedY, w, h, effW, effH, null, extraExcludeId)) {
            let mergedGuides = [];
            for (let i = 0; i < snapXCandidates.length; i++) {
                let sc = snapXCandidates[i];
                let sx = Math.max(b.minX, Math.min(b.maxX, sc.snapX));
                if (Math.abs(sx - appliedX) <= 0.5) {
                    mergedGuides = mergedGuides.concat(sc.guides);
                }
            }
            for (let i = 0; i < snapYCandidates.length; i++) {
                let sc = snapYCandidates[i];
                let sy = Math.max(b.minY, Math.min(b.maxY, sc.snapY));
                if (Math.abs(sy - appliedY) <= 0.5) {
                    mergedGuides = mergedGuides.concat(sc.guides);
                }
            }
            let uniqueGuides = [];
            let seen = {};
            for (let i = 0; i < mergedGuides.length; i++) {
                let g = mergedGuides[i];
                let key = g.orientation + "_" + Math.round(g.pos);
                if (!seen[key]) {
                    seen[key] = true;
                    uniqueGuides.push(g);
                }
            }
            root.activeGuideLines = uniqueGuides;
            return { x: appliedX, y: appliedY };
        }

        // Em caso de colisão, tenta primeiro empurrar os widgets na direção do movimento (cima/baixo/lados, inclusive em cadeia)
        root.activeGuideLines = [];
        let pushedResult = tryResolvePushDrag(tx, ty, w, h, currentX, currentY, others, effW, effH);
        if (pushedResult) {
            return pushedResult;
        }

        // Caso o empurrão não seja possível (widget encostado na borda útil), busca a posição livre mais próxima para deslizar ao redor
        let cx = Math.max(b.minX, Math.min(b.maxX, currentX));
        let cy = Math.max(b.minY, Math.min(b.maxY, currentY));

        let candidates = [
            { x: tx, y: cy },
            { x: cx, y: ty }
        ];

        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let edgesX = [o.x - w - gap, o.x + o.w + gap];
            let edgesY = [o.y - h - gap, o.y + o.h + gap];

            for (let xi = 0; xi < edgesX.length; xi++) {
                candidates.push({ x: Math.max(b.minX, Math.min(b.maxX, edgesX[xi])), y: ty });
                candidates.push({ x: Math.max(b.minX, Math.min(b.maxX, edgesX[xi])), y: cy });
            }
            for (let yi = 0; yi < edgesY.length; yi++) {
                candidates.push({ x: tx, y: Math.max(b.minY, Math.min(b.maxY, edgesY[yi])) });
                candidates.push({ x: cx, y: Math.max(b.minY, Math.min(b.maxY, edgesY[yi])) });
            }
            for (let xi = 0; xi < edgesX.length; xi++) {
                for (let yi = 0; yi < edgesY.length; yi++) {
                    candidates.push({
                        x: Math.max(b.minX, Math.min(b.maxX, edgesX[xi])),
                        y: Math.max(b.minY, Math.min(b.maxY, edgesY[yi]))
                    });
                }
            }
        }

        let best = null;
        let bestDist = Infinity;
        for (let i = 0; i < candidates.length; i++) {
            let c = candidates[i];
            if (!hasCollision(widgetId, c.x, c.y, w, h, effW, effH, null, extraExcludeId)) {
                let d2 = (c.x - tx) * (c.x - tx) + (c.y - ty) * (c.y - ty);
                if (d2 < bestDist) {
                    bestDist = d2;
                    best = c;
                }
            }
        }

        if (best) return best;
        return { x: cx, y: cy };
    }

    // Verifica se o alvo está estritamente à frente da origem na direção de empurrão (nunca puxa de trás)
    function isTargetInPushFront(srcX, srcY, srcW, srcH, dstX, dstY, dstW, dstH, dir) {
        let srcCx = srcX + srcW * 0.5;
        let srcCy = srcY + srcH * 0.5;
        let dstCx = dstX + dstW * 0.5;
        let dstCy = dstY + dstH * 0.5;
        if (dir === "up") return dstCy < srcCy - 1;
        if (dir === "down") return dstCy > srcCy + 1;
        if (dir === "left") return dstCx < srcCx - 1;
        if (dir === "right") return dstCx > srcCx + 1;
        return false;
    }

    // Detecta se o widget arrastado está tentando encaixar no espaço entre dois widgets (cunha horizontal ou vertical)
    function detectWedgeAxis(rTx, rTy, w, h, rCx, rCy, colliders, others, gap) {
        let dx = rTx - rCx;
        let dy = rTy - rCy;
        let moverCx = rTx + w * 0.5;
        let moverCy = rTy + h * 0.5;

        let hasColLeft = false;
        let hasColRight = false;
        let hasColUp = false;
        let hasColDown = false;

        for (let i = 0; i < colliders.length; i++) {
            let c = colliders[i];
            let ccx = c.x + c.w * 0.5;
            let ccy = c.y + c.h * 0.5;
            if (ccx < moverCx) hasColLeft = true;
            else hasColRight = true;
            if (ccy < moverCy) hasColUp = true;
            else hasColDown = true;
        }

        // Caso 1: colidiu simultaneamente com widgets em lados opostos
        if (hasColLeft && hasColRight && Math.abs(dy) >= Math.abs(dx) * 0.4) {
            return "x";
        }
        if (hasColUp && hasColDown && Math.abs(dx) >= Math.abs(dy) * 0.4) {
            return "y";
        }
        if (hasColLeft && hasColRight) return "x";
        if (hasColUp && hasColDown) return "y";

        // Caso 2: aproximação vertical na fenda entre dois widgets lado a lado
        if (Math.abs(dy) > Math.abs(dx) && Math.abs(dy) > 0.5 && colliders.length === 1) {
            let c = colliders[0];
            let cIsLeft = (c.x + c.w * 0.5) < moverCx;
            for (let i = 0; i < others.length; i++) {
                let o = others[i];
                if (o.id === c.id) continue;
                let yOverlap = (rTy < o.y + o.h + gap) && (rTy + h + gap > o.y);
                if (!yOverlap) continue;
                if (cIsLeft && (o.x + o.w * 0.5) >= moverCx && (o.x - (c.x + c.w)) < (w + gap * 2 + 24)) {
                    return "x";
                }
                if (!cIsLeft && (o.x + o.w * 0.5) < moverCx && (c.x - (o.x + o.w)) < (w + gap * 2 + 24)) {
                    return "x";
                }
            }
        }

        // Caso 3: aproximação horizontal na fenda entre dois widgets empilhados
        if (Math.abs(dx) > Math.abs(dy) && Math.abs(dx) > 0.5 && colliders.length === 1) {
            let c = colliders[0];
            let cIsUp = (c.y + c.h * 0.5) < moverCy;
            for (let i = 0; i < others.length; i++) {
                let o = others[i];
                if (o.id === c.id) continue;
                let xOverlap = (rTx < o.x + o.w + gap) && (rTx + w + gap > o.x);
                if (!xOverlap) continue;
                if (cIsUp && (o.y + o.h * 0.5) >= moverCy && (o.y - (c.y + c.h)) < (h + gap * 2 + 24)) {
                    return "y";
                }
                if (!cIsUp && (o.y + o.h * 0.5) < moverCy && (c.y - (o.y + o.h)) < (h + gap * 2 + 24)) {
                    return "y";
                }
            }
        }

        return "";
    }

    // Simula abertura de espaço (cunha) afastando widgets para lados opostos (esquerda/direita ou cima/baixo)
    function simulateWedgePush(ax, ay, w, h, others, axis, gap, effW, effH) {
        let sim = [];
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let ob = getSafeBounds(o.w, o.h, effW, effH);
            sim.push({
                id: o.id,
                isExtra: Boolean(o.isExtra),
                x: Math.round(o.x),
                y: Math.round(o.y),
                origX: Math.round(o.x),
                origY: Math.round(o.y),
                w: o.w,
                h: o.h,
                minX: ob.minX,
                maxX: ob.maxX,
                minY: ob.minY,
                maxY: ob.maxY,
                moved: false,
                side: ""
            });
        }

        let mover = { x: Math.round(ax), y: Math.round(ay), w: w, h: h };
        let moverCx = mover.x + mover.w * 0.5;
        let moverCy = mover.y + mover.h * 0.5;
        let negDir = (axis === "x") ? "left" : "up";
        let posDir = (axis === "x") ? "right" : "down";

        function pushAlongSide(src, dst, sideDir) {
            if (!rectsOverlap(src.x, src.y, src.w, src.h, dst.x, dst.y, dst.w, dst.h, gap)) {
                return false;
            }
            let nextX = dst.x;
            let nextY = dst.y;
            if (sideDir === "left") nextX = Math.min(dst.x, src.x - gap - dst.w);
            else if (sideDir === "right") nextX = Math.max(dst.x, src.x + src.w + gap);
            else if (sideDir === "up") nextY = Math.min(dst.y, src.y - gap - dst.h);
            else if (sideDir === "down") nextY = Math.max(dst.y, src.y + src.h + gap);

            // Nunca puxar na direção contrária ao deslocamento inicial
            if (sideDir === "left" && nextX >= dst.x) return false;
            if (sideDir === "right" && nextX <= dst.x) return false;
            if (sideDir === "up" && nextY >= dst.y) return false;
            if (sideDir === "down" && nextY <= dst.y) return false;

            dst.x = nextX;
            dst.y = nextY;
            dst.moved = true;
            dst.side = sideDir;
            return true;
        }

        let maxPasses = sim.length * sim.length + 8;
        for (let pass = 0; pass < maxPasses; pass++) {
            let changed = false;
            for (let i = 0; i < sim.length; i++) {
                let item = sim[i];
                if (!rectsOverlap(mover.x, mover.y, mover.w, mover.h, item.x, item.y, item.w, item.h, gap)) {
                    continue;
                }
                let sideDir = item.side;
                if (!sideDir) {
                    if (axis === "x") {
                        sideDir = ((item.origX + item.w * 0.5) < moverCx) ? negDir : posDir;
                    } else {
                        sideDir = ((item.origY + item.h * 0.5) < moverCy) ? negDir : posDir;
                    }
                }
                if (pushAlongSide(mover, item, sideDir)) {
                    changed = true;
                }
            }
            for (let i = 0; i < sim.length; i++) {
                let src = sim[i];
                if (!src.moved || !src.side) continue;
                for (let j = 0; j < sim.length; j++) {
                    if (i === j) continue;
                    let dst = sim[j];
                    if (dst.side && dst.side !== src.side) continue;
                    if (!isTargetInPushFront(src.x, src.y, src.w, src.h, dst.origX, dst.origY, dst.w, dst.h, src.side)) {
                        continue;
                    }
                    if (pushAlongSide(src, dst, src.side)) {
                        changed = true;
                    }
                }
            }
            if (!changed) break;
        }

        let overflowNeg = 0;
        let overflowPos = 0;
        let movedItems = [];
        for (let i = 0; i < sim.length; i++) {
            let item = sim[i];
            if (!item.moved) continue;
            movedItems.push(item);
            if (axis === "x") {
                if (item.side === "left") overflowNeg = Math.max(overflowNeg, Math.max(0, item.minX - item.x));
                else if (item.side === "right") overflowPos = Math.max(overflowPos, Math.max(0, item.x - item.maxX));
            } else {
                if (item.side === "up") overflowNeg = Math.max(overflowNeg, Math.max(0, item.minY - item.y));
                else if (item.side === "down") overflowPos = Math.max(overflowPos, Math.max(0, item.y - item.maxY));
            }
        }

        if (overflowNeg > 0 || overflowPos > 0) {
            return { ok: false, overflowNeg: overflowNeg, overflowPos: overflowPos, movedItems: movedItems };
        }

        for (let i = 0; i < sim.length; i++) {
            let item = sim[i];
            if (item.x < item.minX - 0.5 || item.x > item.maxX + 0.5 || item.y < item.minY - 0.5 || item.y > item.maxY + 0.5) {
                return { ok: false, overflowNeg: 0, overflowPos: 0, movedItems: [] };
            }
            if (rectsOverlap(mover.x, mover.y, mover.w, mover.h, item.x, item.y, item.w, item.h, gap - 0.5)) {
                return { ok: false, overflowNeg: 0, overflowPos: 0, movedItems: [] };
            }
            for (let j = i + 1; j < sim.length; j++) {
                if (rectsOverlap(item.x, item.y, item.w, item.h, sim[j].x, sim[j].y, sim[j].w, sim[j].h, gap - 0.5)) {
                    return { ok: false, overflowNeg: 0, overflowPos: 0, movedItems: [] };
                }
            }
        }

        return { ok: true, overflowNeg: 0, overflowPos: 0, movedItems: movedItems };
    }

    // Identifica a direção prioritária de empurrão com base na face de contato anterior e vetor de arraste
    function detectPushDirections(tx, ty, w, h, currentX, currentY, colliders, gap) {
        let dx = tx - currentX;
        let dy = ty - currentY;
        let dirs = [];

        function pushUnique(dir) {
            if (dirs.indexOf(dir) === -1) dirs.push(dir);
        }

        let verticalFaceDir = "";
        let horizontalFaceDir = "";
        for (let i = 0; i < colliders.length; i++) {
            let o = colliders[i];
            if (dy < -0.5 && currentY >= o.y + o.h + gap - 2 && isTargetInPushFront(currentX, currentY, w, h, o.x, o.y, o.w, o.h, "up")) {
                verticalFaceDir = "up";
            } else if (dy > 0.5 && currentY + h + gap <= o.y + 2 && isTargetInPushFront(currentX, currentY, w, h, o.x, o.y, o.w, o.h, "down")) {
                verticalFaceDir = "down";
            }
            if (dx < -0.5 && currentX >= o.x + o.w + gap - 2 && isTargetInPushFront(currentX, currentY, w, h, o.x, o.y, o.w, o.h, "left")) {
                horizontalFaceDir = "left";
            } else if (dx > 0.5 && currentX + w + gap <= o.x + 2 && isTargetInPushFront(currentX, currentY, w, h, o.x, o.y, o.w, o.h, "right")) {
                horizontalFaceDir = "right";
            }
        }

        if (verticalFaceDir && horizontalFaceDir) {
            if (Math.abs(dy) >= Math.abs(dx)) {
                pushUnique(verticalFaceDir);
                pushUnique(horizontalFaceDir);
            } else {
                pushUnique(horizontalFaceDir);
                pushUnique(verticalFaceDir);
            }
        } else if (verticalFaceDir) {
            pushUnique(verticalFaceDir);
        } else if (horizontalFaceDir) {
            pushUnique(horizontalFaceDir);
        }

        // Fallback estritamente para direções onde exista algum collider na frente (jamais puxar)
        function hasFrontCollider(dir) {
            for (let i = 0; i < colliders.length; i++) {
                let o = colliders[i];
                if (isTargetInPushFront(currentX, currentY, w, h, o.x, o.y, o.w, o.h, dir)) {
                    return true;
                }
            }
            return false;
        }

        if (Math.abs(dy) >= Math.abs(dx)) {
            if (dy < -0.5 && hasFrontCollider("up")) pushUnique("up");
            else if (dy > 0.5 && hasFrontCollider("down")) pushUnique("down");
            if (dx < -0.5 && hasFrontCollider("left")) pushUnique("left");
            else if (dx > 0.5 && hasFrontCollider("right")) pushUnique("right");
        } else {
            if (dx < -0.5 && hasFrontCollider("left")) pushUnique("left");
            else if (dx > 0.5 && hasFrontCollider("right")) pushUnique("right");
            if (dy < -0.5 && hasFrontCollider("up")) pushUnique("up");
            else if (dy > 0.5 && hasFrontCollider("down")) pushUnique("down");
        }
        return dirs;
    }

    // Simula o empurrão em cadeia de widgets na direção escolhida sem nunca puxar widgets de trás
    function simulateDirectionalPush(ax, ay, w, h, currentX, currentY, others, dir, gap, effW, effH) {
        let sim = [];
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            let ob = getSafeBounds(o.w, o.h, effW, effH);
            sim.push({
                id: o.id,
                isExtra: Boolean(o.isExtra),
                x: Math.round(o.x),
                y: Math.round(o.y),
                origX: Math.round(o.x),
                origY: Math.round(o.y),
                w: o.w,
                h: o.h,
                minX: ob.minX,
                maxX: ob.maxX,
                minY: ob.minY,
                maxY: ob.maxY,
                moved: false
            });
        }

        let mover = { x: Math.round(ax), y: Math.round(ay), w: w, h: h };

        function pushTargetBySource(src, dst, isMoverSource) {
            if (!rectsOverlap(src.x, src.y, src.w, src.h, dst.x, dst.y, dst.w, dst.h, gap)) {
                return { changed: false, invalidPull: false };
            }
            let refX = isMoverSource ? currentX : src.x;
            let refY = isMoverSource ? currentY : src.y;
            if (!isTargetInPushFront(refX, refY, src.w, src.h, dst.origX, dst.origY, dst.w, dst.h, dir)) {
                return { changed: false, invalidPull: true };
            }

            let nextX = dst.x;
            let nextY = dst.y;
            if (dir === "up") nextY = Math.min(dst.y, src.y - gap - dst.h);
            else if (dir === "down") nextY = Math.max(dst.y, src.y + src.h + gap);
            else if (dir === "left") nextX = Math.min(dst.x, src.x - gap - dst.w);
            else if (dir === "right") nextX = Math.max(dst.x, src.x + src.w + gap);

            // Impede deslocamento invertido (puxar)
            if (dir === "up" && nextY >= dst.y) return { changed: false, invalidPull: false };
            if (dir === "down" && nextY <= dst.y) return { changed: false, invalidPull: false };
            if (dir === "left" && nextX >= dst.x) return { changed: false, invalidPull: false };
            if (dir === "right" && nextX <= dst.x) return { changed: false, invalidPull: false };

            dst.x = nextX;
            dst.y = nextY;
            dst.moved = true;
            return { changed: true, invalidPull: false };
        }

        let maxPasses = sim.length * sim.length + 8;
        for (let pass = 0; pass < maxPasses; pass++) {
            let changed = false;
            for (let i = 0; i < sim.length; i++) {
                let res = pushTargetBySource(mover, sim[i], true);
                if (res.invalidPull) return { ok: false, maxOverflow: 0, movedItems: [] };
                if (res.changed) changed = true;
            }
            for (let i = 0; i < sim.length; i++) {
                if (!sim[i].moved) continue;
                for (let j = 0; j < sim.length; j++) {
                    if (i === j) continue;
                    let res = pushTargetBySource(sim[i], sim[j], false);
                    if (res.invalidPull) return { ok: false, maxOverflow: 0, movedItems: [] };
                    if (res.changed) changed = true;
                }
            }
            if (!changed) break;
        }

        let maxOverflow = 0;
        let movedItems = [];
        for (let i = 0; i < sim.length; i++) {
            let item = sim[i];
            if (!item.moved) continue;
            movedItems.push(item);
            if (dir === "up") maxOverflow = Math.max(maxOverflow, Math.max(0, item.minY - item.y));
            else if (dir === "down") maxOverflow = Math.max(maxOverflow, Math.max(0, item.y - item.maxY));
            else if (dir === "left") maxOverflow = Math.max(maxOverflow, Math.max(0, item.minX - item.x));
            else if (dir === "right") maxOverflow = Math.max(maxOverflow, Math.max(0, item.x - item.maxX));
        }

        if (maxOverflow > 0) {
            return { ok: false, maxOverflow: maxOverflow, movedItems: movedItems };
        }

        // Validação estrita de limites e zero sobreposição entre todos os retângulos finais
        for (let i = 0; i < sim.length; i++) {
            let item = sim[i];
            if (item.x < item.minX - 0.5 || item.x > item.maxX + 0.5 || item.y < item.minY - 0.5 || item.y > item.maxY + 0.5) {
                return { ok: false, maxOverflow: 0, movedItems: [] };
            }
            if (rectsOverlap(mover.x, mover.y, mover.w, mover.h, item.x, item.y, item.w, item.h, gap - 0.5)) {
                return { ok: false, maxOverflow: 0, movedItems: [] };
            }
            for (let j = i + 1; j < sim.length; j++) {
                if (rectsOverlap(item.x, item.y, item.w, item.h, sim[j].x, sim[j].y, sim[j].w, sim[j].h, gap - 0.5)) {
                    return { ok: false, maxOverflow: 0, movedItems: [] };
                }
            }
        }

        return { ok: true, maxOverflow: 0, movedItems: movedItems };
    }

    // Aplica fisicamente as novas posições dos widgets e notas destacadas empurrados
    function commitPushedItems(movedItems) {
        let regularChanged = false;
        let updatedStates = null;
        let extraChanged = false;
        let updatedExtras = null;

        for (let i = 0; i < movedItems.length; i++) {
            let m = movedItems[i];
            let nx = Math.round(m.x);
            let ny = Math.round(m.y);
            if (nx === m.origX && ny === m.origY) continue;

            if (m.isExtra) {
                if (!updatedExtras) updatedExtras = root.extraObstacleRects.slice();
                for (let j = 0; j < updatedExtras.length; j++) {
                    if (updatedExtras[j] && updatedExtras[j].id === m.id) {
                        updatedExtras[j] = Object.assign({}, updatedExtras[j], { x: nx, y: ny });
                        extraChanged = true;
                        break;
                    }
                }
            } else if (root.widgetStates && root.widgetStates[m.id]) {
                if (!updatedStates) updatedStates = Object.assign({}, root.widgetStates);
                updatedStates[m.id] = Object.assign({}, updatedStates[m.id], { x: nx, y: ny });
                regularChanged = true;
            }
        }

        if (regularChanged && updatedStates) {
            root.widgetStates = updatedStates;
            root.stateVersion += 1;
            root.pushSaveDebounceTimer.restart();
        }
        if (extraChanged && updatedExtras) {
            root.extraObstacleRects = updatedExtras;
            for (let i = 0; i < movedItems.length; i++) {
                let m = movedItems[i];
                if (m.isExtra && (Math.round(m.x) !== m.origX || Math.round(m.y) !== m.origY)) {
                    root.extraObstaclePushed(m.id, Math.round(m.x), Math.round(m.y));
                }
            }
        }
    }

    // Tenta abrir espaço entre dois widgets (cunha) ou empurrar estritamente na direção do arraste (jamais puxar)
    function tryResolvePushDrag(tx, ty, w, h, currentX, currentY, others, effW, effH) {
        let gap = root.interWidgetGap;
        let b = getSafeBounds(w, h, effW, effH);
        let rTx = Math.round(tx);
        let rTy = Math.round(ty);
        let rCx = Math.round(currentX);
        let rCy = Math.round(currentY);

        let colliders = [];
        for (let i = 0; i < others.length; i++) {
            let o = others[i];
            if (rectsOverlap(rTx, rTy, w, h, o.x, o.y, o.w, o.h, gap)) {
                colliders.push(o);
            }
        }
        if (colliders.length === 0) return null;

        // 1. Cunha entre dois widgets: abre espaço para lados opostos (esquerda/direita ou cima/baixo)
        let wedgeAxis = detectWedgeAxis(rTx, rTy, w, h, rCx, rCy, colliders, others, gap);
        if (wedgeAxis.length > 0) {
            let wax = Math.max(b.minX, Math.min(b.maxX, rTx));
            let way = Math.max(b.minY, Math.min(b.maxY, rTy));
            let wSim = simulateWedgePush(wax, way, w, h, others, wedgeAxis, gap, effW, effH);

            if (!wSim.ok && ((wSim.overflowNeg > 0) !== (wSim.overflowPos > 0))) {
                let shift = (wSim.overflowNeg > 0) ? wSim.overflowNeg : -wSim.overflowPos;
                if (wedgeAxis === "x") {
                    wax = Math.max(b.minX, Math.min(b.maxX, Math.round(wax + shift)));
                } else {
                    way = Math.max(b.minY, Math.min(b.maxY, Math.round(way + shift)));
                }
                wSim = simulateWedgePush(wax, way, w, h, others, wedgeAxis, gap, effW, effH);
            }

            if (wSim.ok && wSim.movedItems.length > 0) {
                commitPushedItems(wSim.movedItems);
                return { x: wax, y: way };
            }
        }

        // 2. Empurrão unidirecional (estritamente para frente, jamais puxando widgets de trás)
        let dirs = detectPushDirections(rTx, rTy, w, h, rCx, rCy, colliders, gap);
        for (let d = 0; d < dirs.length; d++) {
            let dir = dirs[d];
            let isVert = (dir === "up" || dir === "down");
            let attempts = isVert
                ? [{ x: rTx, y: rTy }, { x: rCx, y: rTy }]
                : [{ x: rTx, y: rTy }, { x: rTx, y: rCy }];

            for (let a = 0; a < attempts.length; a++) {
                let ax = Math.max(b.minX, Math.min(b.maxX, attempts[a].x));
                let ay = Math.max(b.minY, Math.min(b.maxY, attempts[a].y));
                let sim = simulateDirectionalPush(ax, ay, w, h, rCx, rCy, others, dir, gap, effW, effH);

                if (!sim.ok && sim.maxOverflow > 0) {
                    if (dir === "up") ay = ay + sim.maxOverflow;
                    else if (dir === "down") ay = ay - sim.maxOverflow;
                    else if (dir === "left") ax = ax + sim.maxOverflow;
                    else if (dir === "right") ax = ax - sim.maxOverflow;

                    ax = Math.max(b.minX, Math.min(b.maxX, Math.round(ax)));
                    ay = Math.max(b.minY, Math.min(b.maxY, Math.round(ay)));
                    sim = simulateDirectionalPush(ax, ay, w, h, rCx, rCy, others, dir, gap, effW, effH);
                }

                if (!sim.ok || sim.movedItems.length === 0) continue;

                let madeProgress = (dir === "up" && ay < rCy)
                    || (dir === "down" && ay > rCy)
                    || (dir === "left" && ax < rCx)
                    || (dir === "right" && ax > rCx);
                if (!madeProgress) continue;

                commitPushedItems(sim.movedItems);
                return { x: ax, y: ay };
            }
        }
        return null;
    }

    // Localiza posição livre sem sobrepor outros widgets; quando preferredX/Y é fornecido, escolhe sempre a posição livre MAIS PRÓXIMA do ponto onde o usuário soltou
    function findFreePosition(widgetId, w, h, preferredX, preferredY, sw, sh, customStates) {
        let b = getSafeBounds(w, h, sw, sh);
        let gap = root.interWidgetGap;
        let hasPreferred = (preferredX !== undefined && preferredX >= 0 && preferredY !== undefined && preferredY >= 0);
        let prefX = hasPreferred ? Math.max(b.minX, Math.min(b.maxX, preferredX)) : b.maxX;
        let prefY = hasPreferred ? Math.max(b.minY, Math.min(b.maxY, preferredY)) : b.minY;

        if (hasPreferred && !hasCollision(widgetId, prefX, prefY, w, h, sw, sh, customStates)) {
            return { ok: true, x: Math.round(prefX), y: Math.round(prefY) };
        }

        let candidates = [];
        let others = getOtherActiveRects(widgetId, customStates);

        if (hasPreferred) {
            // 1. Empurrões mínimos para sair da borda exata dos obstáculos próximos ao ponto solto
            for (let i = 0; i < others.length; i++) {
                let o = others[i];
                let xs = [prefX, o.x - w - gap, o.x + o.w + gap, o.x, o.x + o.w - w];
                let ys = [prefY, o.y - h - gap, o.y + o.h + gap, o.y, o.y + o.h - h];
                for (let xi = 0; xi < xs.length; xi++) {
                    for (let yi = 0; yi < ys.length; yi++) {
                        candidates.push({
                            x: Math.max(b.minX, Math.min(b.maxX, xs[xi])),
                            y: Math.max(b.minY, Math.min(b.maxY, ys[yi]))
                        });
                    }
                }
            }

            // 2. Anéis concêntricos crescentes em torno do ponto onde o usuário soltou
            let radii = [16, 32, 56, 88, 128, 176, 240];
            for (let ri = 0; ri < radii.length; ri++) {
                let r = radii[ri];
                let offsets = [
                    [r, 0], [-r, 0], [0, r], [0, -r],
                    [r, r], [-r, r], [r, -r], [-r, -r]
                ];
                for (let oi = 0; oi < offsets.length; oi++) {
                    candidates.push({
                        x: Math.max(b.minX, Math.min(b.maxX, prefX + offsets[oi][0])),
                        y: Math.max(b.minY, Math.min(b.maxY, prefY + offsets[oi][1]))
                    });
                }
            }
        }

        // Âncoras principais alinhadas aos gaps do Hyprland
        candidates.push({ x: b.maxX, y: b.minY });
        candidates.push({ x: b.minX, y: b.minY });
        candidates.push({ x: b.maxX, y: b.maxY });
        candidates.push({ x: b.minX, y: b.maxY });

        if (!hasPreferred) {
            for (let i = 0; i < others.length; i++) {
                let o = others[i];
                let xs = [o.x, o.x - w - gap, o.x + o.w + gap, o.x + o.w - w];
                let ys = [o.y, o.y - h - gap, o.y + o.h + gap, o.y + o.h - h];
                for (let xi = 0; xi < xs.length; xi++) {
                    for (let yi = 0; yi < ys.length; yi++) {
                        candidates.push({
                            x: Math.max(b.minX, Math.min(b.maxX, xs[xi])),
                            y: Math.max(b.minY, Math.min(b.maxY, ys[yi]))
                        });
                    }
                }
            }
        }

        if (hasPreferred) {
            let best = null;
            let bestDist2 = Infinity;
            for (let i = 0; i < candidates.length; i++) {
                let c = candidates[i];
                if (!hasCollision(widgetId, c.x, c.y, w, h, sw, sh, customStates)) {
                    let dx = c.x - prefX;
                    let dy = c.y - prefY;
                    let d2 = dx * dx + dy * dy;
                    if (d2 < bestDist2) {
                        bestDist2 = d2;
                        best = c;
                    }
                }
            }
            if (best) {
                return { ok: true, x: Math.round(best.x), y: Math.round(best.y) };
            }
        } else {
            for (let i = 0; i < candidates.length; i++) {
                let c = candidates[i];
                if (!hasCollision(widgetId, c.x, c.y, w, h, sw, sh, customStates)) {
                    return { ok: true, x: Math.round(c.x), y: Math.round(c.y) };
                }
            }
        }

        // Varredura completa na área útil escolhendo o ponto válido mais próximo do alvo
        let step = 16;
        let scanBest = null;
        let scanBestDist2 = Infinity;
        for (let sy = b.minY; sy <= b.maxY; sy += step) {
            for (let sx = b.minX; sx <= b.maxX; sx += step) {
                if (!hasCollision(widgetId, sx, sy, w, h, sw, sh, customStates)) {
                    if (!hasPreferred) {
                        return { ok: true, x: Math.round(sx), y: Math.round(sy) };
                    }
                    let dx = sx - prefX;
                    let dy = sy - prefY;
                    let d2 = dx * dx + dy * dy;
                    if (d2 < scanBestDist2) {
                        scanBestDist2 = d2;
                        scanBest = { x: sx, y: sy };
                    }
                }
            }
        }

        if (scanBest) {
            return { ok: true, x: Math.round(scanBest.x), y: Math.round(scanBest.y) };
        }

        return { ok: false, x: b.maxX, y: b.minY };
    }

    function setWidgetsEnabled(val) {
        let nextVal = Boolean(val);
        if (root.widgetsEnabled !== nextVal) {
            root.widgetsEnabled = nextVal;
            saveState();
        }
    }

    function toggleGlobalEnabled() {
        setWidgetsEnabled(!root.widgetsEnabled);
    }

    // Insere widget garantindo zero sobreposição e respeito aos gaps
    function insertWidget(widgetId) {
        let desc = getDescriptor(widgetId);
        if (!desc) return false;
        let current = getWidgetState(widgetId);
        let sz = clampWidgetSize(widgetId, current.w, current.h);

        let placement = findFreePosition(widgetId, sz.w, sz.h, current.x, current.y, root.screenWidth, root.screenHeight);
        if (!placement.ok) {
            return false;
        }

        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: true,
            w: sz.w,
            h: sz.h,
            x: placement.x,
            y: placement.y,
            pinned: Boolean(current.pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        saveState();
        return true;
    }

    function removeWidget(widgetId) {
        let current = getWidgetState(widgetId);
        let sz = clampWidgetSize(widgetId, current.w, current.h);
        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: false,
            w: sz.w,
            h: sz.h,
            x: current.x,
            y: current.y,
            pinned: Boolean(current.pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        saveState();
    }

    function toggleWidget(widgetId) {
        if (isWidgetEnabled(widgetId)) {
            removeWidget(widgetId);
            return true;
        }
        return insertWidget(widgetId);
    }

    function setWidgetPosition(widgetId, rawX, rawY, shouldSave) {
        let current = getWidgetState(widgetId);
        let sz = clampWidgetSize(widgetId, current.w, current.h);
        let currPos = computeWidgetXY(widgetId, root.screenWidth, root.screenHeight);
        let resolved = resolveDragPosition(widgetId, rawX, rawY, sz.w, sz.h, currPos.x, currPos.y, root.screenWidth, root.screenHeight);

        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: current.enabled,
            w: sz.w,
            h: sz.h,
            x: Math.round(resolved.x),
            y: Math.round(resolved.y),
            pinned: Boolean(current.pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        if (shouldSave) saveState();
    }

    function setWidgetSize(widgetId, rawW, rawH, shouldSave) {
        let desc = getDescriptor(widgetId);
        if (!desc) return false;
        let current = getWidgetState(widgetId);
        let sz = clampWidgetSize(widgetId, rawW, rawH);
        let b = getSafeBounds(sz.w, sz.h, root.screenWidth, root.screenHeight);
        let cx = (current.x >= 0) ? Math.max(b.minX, Math.min(b.maxX, current.x)) : b.maxX;
        let cy = (current.y >= 0) ? Math.max(b.minY, Math.min(b.maxY, current.y)) : b.minY;

        let check = !hasCollision(widgetId, cx, cy, sz.w, sz.h, root.screenWidth, root.screenHeight)
            ? { ok: true, x: cx, y: cy }
            : findFreePosition(widgetId, sz.w, sz.h, cx, cy, root.screenWidth, root.screenHeight);
        if (!check.ok) return false;

        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: current.enabled,
            w: sz.w,
            h: sz.h,
            x: Math.round(check.x),
            y: Math.round(check.y),
            pinned: Boolean(current.pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        if (shouldSave !== false) saveState();
        return true;
    }

    function resizeWidgetByCorner(widgetId, corner, anchorX, anchorY, startW, startH, dx, dy, shouldSave) {
        let desc = getDescriptor(widgetId);
        if (!desc) return false;
        let current = getWidgetState(widgetId);
        let prevSz = clampWidgetSize(widgetId, current.w, current.h);
        let c = getWidgetConstraints(widgetId);
        let nextRect = resolveCornerResize(
            widgetId,
            corner,
            anchorX,
            anchorY,
            startW,
            startH,
            prevSz.w,
            prevSz.h,
            dx,
            dy,
            c.minW,
            c.minH,
            c.maxW,
            c.maxH,
            root.screenWidth,
            root.screenHeight
        );

        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: current.enabled,
            w: nextRect.w,
            h: nextRect.h,
            x: nextRect.x,
            y: nextRect.y,
            pinned: Boolean(current.pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        if (shouldSave) saveState();
        return true;
    }

    function setMediaLyrics(enabled) {
        let next = Boolean(enabled);
        let current = getWidgetState("media");
        if (Boolean(current.showLyrics) === next) return;

        let updated = Object.assign({}, root.widgetStates);
        updated["media"] = Object.assign({}, current, {
            showLyrics: next
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        saveState();
    }

    function toggleMediaLyrics() {
        setMediaLyrics(!isMediaLyricsEnabled());
    }

    function setWidgetLayout(widgetId, layoutId, shouldSave) {
        let legacyMap = root.legacyLayoutMap[widgetId];
        if (legacyMap && legacyMap[layoutId]) {
            let lsz = legacyMap[layoutId];
            return setWidgetSize(widgetId, lsz.w, lsz.h, shouldSave);
        }
        let c = getWidgetConstraints(widgetId);
        return setWidgetSize(widgetId, c.defaultW, c.defaultH, shouldSave);
    }

    function resetWidgetPosition(widgetId) {
        let desc = getDescriptor(widgetId);
        if (!desc) return;
        let c = getWidgetConstraints(widgetId);
        let freePos = findFreePosition(widgetId, c.defaultW, c.defaultH, -1, -1, root.screenWidth, root.screenHeight);
        let current = getWidgetState(widgetId);

        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: current.enabled,
            w: c.defaultW,
            h: c.defaultH,
            x: freePos.x,
            y: freePos.y,
            pinned: Boolean(current.pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        saveState();
    }

    // -------------------------------------------------------------
    // CONTROLE DE GAME BAR (OVERLAY) E FIXAÇÃO (PIN) DE WIDGETS
    // -------------------------------------------------------------
    function toggleOverlay() {
        root.overlayActive = !root.overlayActive;
        if (!root.overlayActive) {
            root.hidePinned();
        }
        root.refreshActiveWorkspaceWindows();
    }

    function openOverlay() {
        root.overlayActive = true;
        root.refreshActiveWorkspaceWindows();
    }

    function closeOverlay() {
        root.overlayActive = false;
        root.hidePinned();
        root.refreshActiveWorkspaceWindows();
    }

    function isWidgetPinned(widgetId) {
        let st = getWidgetState(widgetId);
        return Boolean(st && st.pinned);
    }

    function toggleWidgetPin(widgetId) {
        let current = getWidgetState(widgetId);
        let updated = Object.assign({}, root.widgetStates);
        let nextPinned = !Boolean(current.pinned);
        updated[widgetId] = Object.assign({}, current, {
            enabled: current.enabled,
            w: current.w,
            h: current.h,
            x: current.x,
            y: current.y,
            pinned: nextPinned
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        saveState();
        root.refreshActiveWorkspaceWindows();
        return nextPinned;
    }

    function setWidgetPin(widgetId, pinned) {
        let current = getWidgetState(widgetId);
        let updated = Object.assign({}, root.widgetStates);
        updated[widgetId] = Object.assign({}, current, {
            enabled: current.enabled,
            w: current.w,
            h: current.h,
            x: current.x,
            y: current.y,
            pinned: Boolean(pinned)
        });
        root.widgetStates = updated;
        root.stateVersion += 1;
        saveState();
        root.refreshActiveWorkspaceWindows();
    }

    // Rastreamento dinâmico de janelas abertas no workspace ativo do Hyprland
    property bool activeWorkspaceHasWindows: false

    function refreshActiveWorkspaceWindows() {
        if (!activeWsCheckerProc.running) {
            activeWsCheckerProc.running = true;
        }
    }

    property var activeWsCheckerProc: Process {
        id: activeWsCheckerProc
        command: [
            "sh", "-c",
            "W=$(hyprctl -j activeworkspace 2>/dev/null | grep -o '\"windows\": *[0-9]*' | head -n1 | grep -o '[0-9]*'); " +
            "S=$(hyprctl -j monitors 2>/dev/null | grep -o '\"name\": *\"special:[^\"]*\"' | head -n1); " +
            "if [ \"${W:-0}\" -gt 0 ] || [ -n \"$S\" ]; then echo 1; else echo 0; fi"
        ]
        running: true
        stdout: SplitParser {
            onRead: line => {
                let val = line.trim();
                if (val === "1") {
                    root.activeWorkspaceHasWindows = true;
                } else if (val === "0") {
                    root.activeWorkspaceHasWindows = false;
                }
            }
        }
    }

    property var activeWsDebounceTimer: Timer {
        id: activeWsDebounceTimer
        interval: 150
        repeat: false
        onTriggered: root.refreshActiveWorkspaceWindows()
    }

    property var activeWsConn: Connections {
        target: Hyprland
        function onFocusedWorkspaceChanged() {
            activeWsDebounceTimer.restart();
        }
        function onRawEvent(event) {
            if (!event || !event.name) return;
            if (event.name === "custom") {
                let payload = (event.data || "").trim();
                if (payload === "qs:widget_overlay_toggle") {
                    root.toggleOverlay();
                } else if (payload === "qs:widget_overlay_reveal_pinned") {
                    root.togglePinnedReveal();
                } else if (payload === "qs:quick_access_toggle") {
                    if (!root.isScreenLocked) {
                        root.quickAccessExpanded = !root.quickAccessExpanded;
                    }
                } else if (payload === "qs:widget_overlay_escape") {
                    root.handlePinnedRevealEscape();
                }
                return;
            }
            if (event.name === "openwindow" || event.name === "closewindow"
                || event.name === "movewindow" || event.name === "movewindowv2"
                || event.name === "workspace" || event.name === "workspacev2"
                || event.name === "focusedmon" || event.name === "focusedmonv2"
                || event.name === "activespecial") {
                activeWsDebounceTimer.restart();
            }
        }
    }

    property var activeWsPollTimer: Timer {
        id: activeWsPollTimer
        interval: 15000
        repeat: true
        running: true
        onTriggered: root.refreshActiveWorkspaceWindows()
    }

    function onCtrlPressed() {
        revealPinned();
    }

    property var pinnedFadeTimer: Timer {
        id: pinnedFadeTimer
        interval: root.pinnedRevealDurationMs
        repeat: false
        onTriggered: root.hidePinned()
    }

    function revealPinned() {
        root.refreshActiveWorkspaceWindows();
        root.pinnedRevealed = true;
        root.activeChosenWidgetId = "";
        root.hoveredPinnedWidgetId = "";
        pinnedFadeTimer.restart();
    }

    function hidePinned() {
        pinnedFadeTimer.stop();
        root.pinnedRevealed = false;
        root.activeChosenWidgetId = "";
        root.hoveredPinnedWidgetId = "";
    }

    function togglePinnedReveal() {
        if (root.pinnedRevealed) {
            root.hidePinned();
        } else {
            root.revealPinned();
        }
    }

    // Esc (capturado globalmente pelo Hyprland) fecha o WidgetGameBar (ou encerra edição de nota/central rápida primeiro) e oculta revelações do Alt+Space
    function handlePinnedRevealEscape() {
        if (root.overlayActive) {
            if (StickyNotesStore.isOverlayTyping || root.quickAccessModalEscapeActive) return;
            root.closeOverlay();
            return;
        }
        if (!root.pinnedRevealed) return;
        if (root.hoveredPinnedWidgetId.length === 0) return;
        root.hidePinned();
    }

    function onWidgetHovered(widgetId, isHovered) {
        if (isHovered) {
            root.activeChosenWidgetId = widgetId;
            root.hoveredPinnedWidgetId = widgetId;
            pinnedFadeTimer.stop();
            return;
        }
        if (root.hoveredPinnedWidgetId === widgetId) {
            root.hoveredPinnedWidgetId = "";
        }
        if (root.activeChosenWidgetId !== widgetId) return;
        // Mantém activeChosenWidgetId para que os demais widgets não voltem a acender
        // e reinicia a contagem de 5s para ocultar o widget que estava ativo.
        if (root.pinnedRevealed) {
            pinnedFadeTimer.restart();
        }
    }

    function setHoveredPinnedWidget(widgetId, isHovered) {
        onWidgetHovered(widgetId, isHovered);
    }


    // Reajusta widgets em memória caso a resolução/gaps reais mudem — NUNCA sobrescreve o cache salvo pelo usuário na inicialização
    function enforceAllSafePlacements() {
        if (!root.isLoaded || !root.isGapsLoaded) return;
        let updated = Object.assign({}, root.widgetStates);
        let changed = false;

        for (let i = 0; i < catalog.length; i++) {
            let wid = catalog[i].id;
            let st = updated[wid];
            if (!st) continue;
            let sz = clampWidgetSize(wid, st.w, st.h);
            let b = getSafeBounds(sz.w, sz.h, root.screenWidth, root.screenHeight);
            let px = (st.x >= 0) ? Math.max(b.minX, Math.min(b.maxX, st.x)) : b.maxX;
            let py = (st.y >= 0) ? Math.max(b.minY, Math.min(b.maxY, st.y)) : b.minY;

            // Valida apenas colisões reais (>1px) para evitar realocação por arredondamento de 1px
            let realCollision = false;
            if (st.enabled) {
                let others = getOtherActiveRects(wid, updated);
                for (let j = 0; j < others.length; j++) {
                    let o = others[j];
                    if (rectsOverlap(px, py, sz.w, sz.h, o.x, o.y, o.w, o.h, Math.max(0, root.interWidgetGap - 1))) {
                        realCollision = true;
                        break;
                    }
                }
            }

            if (realCollision) {
                let relocated = findFreePosition(wid, sz.w, sz.h, px, py, root.screenWidth, root.screenHeight, updated);
                if (relocated.ok) {
                    px = relocated.x;
                    py = relocated.y;
                } else {
                    updated[wid] = Object.assign({}, st, { enabled: false, w: sz.w, h: sz.h, x: px, y: py, pinned: Boolean(st.pinned) });
                    changed = true;
                    continue;
                }
            }

            if (px !== st.x || py !== st.y || sz.w !== st.w || sz.h !== st.h) {
                updated[wid] = Object.assign({}, st, { enabled: st.enabled, w: sz.w, h: sz.h, x: Math.round(px), y: Math.round(py), pinned: Boolean(st.pinned) });
                changed = true;
            }
        }

        if (changed) {
            root.widgetStates = updated;
            root.stateVersion += 1;
        }
    }

    function saveState() {
        if (!root.isLoaded) return;
        if (saverProc.running) {
            root.pendingSave = true;
            return;
        }
        root.pendingSave = false;
        let payload = JSON.stringify({
            widgetsEnabled: root.widgetsEnabled,
            widgets: root.widgetStates
        });
        saverProc.command = [
            "sh", "-c",
            "mkdir -p '" + Theme.cacheDir + "' && cat << 'EOF' > " + root.cachePath + ".tmp && mv -f " + root.cachePath + ".tmp " + root.cachePath + "\n" + payload + "\nEOF"
        ];
        saverProc.running = true;
    }

    function parseCssFourInts(cssText, fallback) {
        if (!cssText || typeof cssText !== "string") return [fallback, fallback, fallback, fallback];
        let parts = cssText.trim().split(/\s+/).map(v => parseInt(v, 10)).filter(v => !isNaN(v) && v >= 0);
        if (parts.length === 1) return [parts[0], parts[0], parts[0], parts[0]];
        if (parts.length === 2) return [parts[0], parts[1], parts[0], parts[1]];
        if (parts.length === 3) return [parts[0], parts[1], parts[2], parts[1]];
        if (parts.length >= 4) return [parts[0], parts[1], parts[2], parts[3]];
        return [fallback, fallback, fallback, fallback];
    }

    function refreshHyprlandGaps() {
        if (!gapsLoaderProc.running) {
            gapsLoaderProc.running = true;
        }
    }

    property var saverProc: Process {
        id: saverProc
        onExited: {
            if (root.pendingSave) {
                root.pendingSave = false;
                root.saveState();
            }
        }
    }

    property var cacheLoaderProc: Process {
        id: cacheLoaderProc
        command: [
            "sh", "-c",
            "if [ -f '" + root.cachePath + "' ]; then cat '" + root.cachePath + "'; echo; " +
            "elif [ -f '" + root.legacySysmonCachePath + "' ]; then printf 'MIGRATE:'; cat '" + root.legacySysmonCachePath + "'; echo; fi; " +
            "if [ -f '" + root.primaryMonitorPath + "' ]; then printf 'PMON:'; cat '" + root.primaryMonitorPath + "'; echo; fi"
        ]
        running: true
        stdout: SplitParser {
            onRead: line => {
                let t = line.trim();
                if (t.length === 0) return;

                if (t.indexOf("PMON:") === 0) {
                    let m = t.substring(5).trim();
                    if (m.length > 0) root.preferredMonitorName = m;
                    return;
                }

                if (t.indexOf("MIGRATE:") === 0) {
                    try {
                        let old = JSON.parse(t.substring(8));
                        let upd = Object.assign({}, root.widgetStates);
                        let sz = root.resolveSizeFromIncoming("sysmon", old);
                        upd["sysmon"] = {
                            enabled: (typeof old.visible === "boolean") ? old.visible : true,
                            w: sz.w,
                            h: sz.h,
                            x: (typeof old.x === "number") ? old.x : -1,
                            y: (typeof old.y === "number") ? old.y : -1,
                            pinned: false
                        };
                        root.widgetStates = upd;
                        root.widgetsEnabled = true;
                        root.migratedFromLegacy = true;
                        root.stateVersion += 1;
                    } catch (e) {}
                    return;
                }

                try {
                    let parsed = JSON.parse(t);
                    if (typeof parsed.widgetsEnabled === "boolean") {
                        root.widgetsEnabled = parsed.widgetsEnabled;
                    }
                    if (parsed.widgets && typeof parsed.widgets === "object") {
                        let upd = Object.assign({}, root.widgetStates);
                        for (let i = 0; i < root.catalog.length; i++) {
                            let wid = root.catalog[i].id;
                            let incoming = parsed.widgets[wid];
                            if (incoming && typeof incoming === "object") {
                                let sz = root.resolveSizeFromIncoming(wid, incoming);
                                upd[wid] = {
                                    enabled: Boolean(incoming.enabled),
                                    w: sz.w,
                                    h: sz.h,
                                    x: (typeof incoming.x === "number") ? incoming.x : -1,
                                    y: (typeof incoming.y === "number") ? incoming.y : -1,
                                    pinned: Boolean(incoming.pinned),
                                    showLyrics: wid === "media"
                                        ? (typeof incoming.showLyrics === "boolean"
                                            ? incoming.showLyrics
                                            : (incoming.layout === "lyrics"))
                                        : false
                                };
                            }
                        }
                        root.widgetStates = upd;
                        root.stateVersion += 1;
                    }
                } catch (e) {
                    console.warn("WidgetManager: Falha ao ler widgets_state.json:", e);
                }
            }
        }
        onExited: (code, status) => {
            root.isLoaded = true;
            if (root.isGapsLoaded) {
                root.enforceAllSafePlacements();
            }
            if (root.migratedFromLegacy) {
                root.migratedFromLegacy = false;
                root.saveState();
            }
        }
    }

    property var gapsLoaderProc: Process {
        id: gapsLoaderProc
        command: [
            "sh", "-c",
            "printf 'GOUT:'; hyprctl -j getoption general:gaps_out 2>/dev/null | tr -d '\\n'; echo; " +
            "printf 'GIN:';  hyprctl -j getoption general:gaps_in  2>/dev/null | tr -d '\\n'; echo; " +
            "printf 'MONS:'; hyprctl -j monitors 2>/dev/null | tr -d '\\n'; echo"
        ]
        running: true
        stdout: SplitParser {
            onRead: line => {
                let t = line.trim();
                if (t.indexOf("GOUT:") === 0) {
                    try {
                        let g = JSON.parse(t.substring(5));
                        let vals = root.parseCssFourInts(g.css, 20);
                        root.gapsOutTop = vals[0];
                        root.gapsOutRight = vals[1];
                        root.gapsOutBottom = vals[2];
                        root.gapsOutLeft = vals[3];
                    } catch (e) {}
                } else if (t.indexOf("GIN:") === 0) {
                    try {
                        let g = JSON.parse(t.substring(4));
                        let vals = root.parseCssFourInts(g.css, 5);
                        root.gapsIn = Math.max(0, vals[0]);
                    } catch (e) {}
                } else if (t.indexOf("MONS:") === 0) {
                    try {
                        let mons = JSON.parse(t.substring(5));
                        if (Array.isArray(mons) && mons.length > 0) {
                            let target = null;
                            if (root.preferredMonitorName.length > 0) {
                                for (let i = 0; i < mons.length; i++) {
                                    if (mons[i].name === root.preferredMonitorName) { target = mons[i]; break; }
                                }
                            }
                            if (!target) {
                                for (let i = 0; i < mons.length; i++) {
                                    if (mons[i].name === "eDP-1") { target = mons[i]; break; }
                                }
                            }
                            if (!target) target = mons[0];

                            if (target) {
                                if (target.width > 0) root.screenWidth = target.width;
                                if (target.height > 0) root.screenHeight = target.height;
                                if (Array.isArray(target.reserved) && target.reserved.length >= 4) {
                                    root.reservedLeft = Math.max(0, Number(target.reserved[0] || 0));
                                    // DynamicBar possui exclusiveZone fixo em 49px (5px margem + 44px barra).
                                    // Ignora picos transitórios (ex.: 98px) quando o processo antigo do Quickshell ainda está encerrando durante Super+R.
                                    root.reservedTop = 49;
                                    root.reservedRight = Math.max(0, Number(target.reserved[2] || 0));
                                    root.reservedBottom = Math.max(0, Number(target.reserved[3] || 0));
                                }
                            }
                        }
                    } catch (e) {}
                }
            }
        }
        onExited: (code, status) => {
            root.isGapsLoaded = true;
            if (root.isLoaded) {
                root.enforceAllSafePlacements();
            }
        }
    }

    // =========================================================================
    // TELEMETRIA E ESTADO COMPARTILHADO PARA ESPELHAMENTO MULTITELA EM TEMPO REAL
    // (1 único watcher C por recurso para TODOS os monitores e overlays)
    // =========================================================================
    property string lastSysmonJson: ""
    property string sysmonGpuVendor: ""
    property bool sysmonGpuMissingTools: false
    property string sysmonGpuMissingReason: ""
    property string sysmonGpuInstallPackages: ""
    property string _sysmonGpuAutoPromptedKey: ""

    function buildGpuInstallScript(vendor, missingReason, installPkgs) {
        let headerTitle = I18n.t("sysmonGpuSetupTitle");
        let doneMsg = I18n.t("sysmonGpuDoneMsg");
        let safeVendor = String(vendor || "gpu").replace(/[^a-zA-Z0-9_-]/g, "");
        let safeReason = String(missingReason || "").replace(/[^a-zA-Z0-9_.-]/g, "");
        let safePkgs = String(installPkgs || "").replace(/[^a-zA-Z0-9_.+ :-]/g, "");
        let safeDone = doneMsg.replace(/'/g, "");
        let safeTitle = headerTitle.replace(/'/g, "");

        return [
            "echo '=== " + safeTitle + " ==='",
            "echo 'GPU: " + safeVendor + " (" + safeReason + ")'",
            "echo 'Pacotes/Packages: " + safePkgs + "'",
            "echo ''",
            "if command -v apt-get >/dev/null 2>&1; then",
            "  if [ '" + safeVendor + "' = 'nvidia' ]; then",
            "    if ! apt-cache policy nvidia-smi 2>/dev/null | grep -Eq 'Candidate:[[:space:]]+[^ (]'; then",
            "      sudo apt-get update -qq || true",
            "      sudo apt-get install -y extrepo || true",
            "      [ -f /etc/extrepo/config.yaml ] && sudo sed -i 's/^# - non-free$/- non-free/' /etc/extrepo/config.yaml || true",
            "      sudo extrepo enable nvidia-cuda || { [ -f /etc/extrepo/config.yaml ] && sudo sed -i -E 's/^version: .*/version: trixie/' /etc/extrepo/config.yaml && sudo extrepo enable nvidia-cuda; } || true",
            "    fi",
            "  fi",
            "  sudo apt-get update && sudo apt-get install -y " + safePkgs,
            "elif command -v pacman >/dev/null 2>&1; then",
            "  ARCH_PKGS='mesa'",
            "  [ '" + safeVendor + "' = 'nvidia' ] && ARCH_PKGS='nvidia-utils'",
            "  [ '" + safeVendor + "' = 'amd' ] && ARCH_PKGS='radeontop vulkan-radeon'",
            "  [ '" + safeVendor + "' = 'intel' ] && ARCH_PKGS='intel-gpu-tools intel-media-driver'",
            "  sudo pacman -Sy --needed $ARCH_PKGS",
            "elif command -v dnf >/dev/null 2>&1; then",
            "  FED_PKGS='mesa-vulkan-drivers'",
            "  [ '" + safeVendor + "' = 'nvidia' ] && FED_PKGS='xorg-x11-drv-nvidia-cuda'",
            "  [ '" + safeVendor + "' = 'amd' ] && FED_PKGS='radeontop'",
            "  [ '" + safeVendor + "' = 'intel' ] && FED_PKGS='intel-gpu-tools'",
            "  sudo dnf install -y $FED_PKGS",
            "elif command -v zypper >/dev/null 2>&1; then",
            "  sudo zypper install -y " + safePkgs,
            "fi",
            "echo ''",
            "echo '" + safeDone + "'",
            "read -r _"
        ].join("\n");
    }

    function maybeAutoInstallGpuTools(forceOpen) {
        if (!root.sysmonGpuMissingTools || root.sysmonGpuInstallPackages.length === 0) return;
        let key = root.sysmonGpuVendor + ":" + root.sysmonGpuMissingReason + ":" + root.sysmonGpuInstallPackages;
        if (!forceOpen && root._sysmonGpuAutoPromptedKey === key) return;
        root._sysmonGpuAutoPromptedKey = key;
        let script = root.buildGpuInstallScript(root.sysmonGpuVendor, root.sysmonGpuMissingReason, root.sysmonGpuInstallPackages);
        Quickshell.execDetached(["kitty", "--title", I18n.t("sysmonGpuSetupTitle"), "bash", "-c", script]);
    }

    property var sysmonFlippedMap: ({ "cpu": false, "gpu": false, "ram": false, "disk": false })
    property int sysmonFlippedVersion: 0

    function isSysmonTileFlipped(key) {
        if (!key) return false;
        let _v = root.sysmonFlippedVersion;
        return Boolean(root.sysmonFlippedMap[key]);
    }

    function toggleSysmonTileFlip(key) {
        if (!key) return false;
        let map = Object.assign({}, root.sysmonFlippedMap);
        map[key] = !map[key];
        root.sysmonFlippedMap = map;
        root.sysmonFlippedVersion++;
        return map[key];
    }

    function hasAnySysmonFlippedTile() {
        let _v = root.sysmonFlippedVersion;
        return Boolean(root.sysmonFlippedMap.cpu || root.sysmonFlippedMap.gpu || root.sysmonFlippedMap.ram || root.sysmonFlippedMap.disk);
    }

    function unflipAllSysmonTiles() {
        root.sysmonFlippedMap = ({ "cpu": false, "gpu": false, "ram": false, "disk": false });
        root.sysmonFlippedVersion++;
    }

    readonly property bool shouldRunSharedSysmon: {
        let _v = root.stateVersion;
        return root.isLoaded && root.widgetsEnabled && root.isWidgetEnabled("sysmon") && (!root.gameModeEnabled || root.overlayActive);
    }

    property var sharedSysmonWatchProc: Process {
        id: sharedSysmonWatchProc
        command: [Theme.binDir + "/qs-sysmon", "watch", "3000"]
        running: root.shouldRunSharedSysmon
        stdout: SplitParser {
            onRead: line => {
                let t = (line || "").trim();
                if (t.length === 0) return;
                try {
                    let parsed = JSON.parse(t);
                    if (parsed && parsed.gpu) {
                        root.sysmonGpuVendor = String(parsed.gpu.vendor || "");
                        root.sysmonGpuMissingTools = Boolean(parsed.gpu.missingTools);
                        root.sysmonGpuMissingReason = String(parsed.gpu.missingReason || "");
                        root.sysmonGpuInstallPackages = String(parsed.gpu.installPackages || "");
                        if (!root.sysmonGpuMissingTools) {
                            root._sysmonGpuAutoPromptedKey = "";
                        }
                    }
                } catch (e) {}
                root.lastSysmonJson = t;
            }
        }
    }

    property string lastMediaJson: ""
    property string sharedLyricsJson: ""
    property string sharedLyricsTrackKey: ""
    property bool sharedLyricsLoading: false

    readonly property bool shouldRunSharedMedia: {
        let _v = root.stateVersion;
        return root.isLoaded && root.widgetsEnabled && root.isWidgetEnabled("media") && (!root.gameModeEnabled || root.overlayActive);
    }

    property var sharedMediaWatchProc: Process {
        id: sharedMediaWatchProc
        command: [Theme.binDir + "/qs-media", "watch"]
        running: root.shouldRunSharedMedia
        stdout: SplitParser {
            onRead: line => {
                let t = (line || "").trim();
                if (t.length > 0) root.lastMediaJson = t;
            }
        }
    }

    property var sharedLyricsProc: Process {
        id: sharedLyricsProc
        command: [Theme.binDir + "/qs-media", "lyrics"]
        stdout: SplitParser {
            onRead: line => {
                let t = (line || "").trim();
                if (t.length > 0) {
                    root.sharedLyricsLoading = false;
                    root.sharedLyricsJson = t;
                }
            }
        }
        onExited: {
            root.sharedLyricsLoading = false;
        }
    }

    function requestSharedLyrics(artist, title, force) {
        if (!artist || !title || artist.length === 0 || title.length === 0) return;
        let trackKey = artist + " - " + title;
        if (!force && trackKey === root.sharedLyricsTrackKey && (root.sharedLyricsLoading || root.sharedLyricsJson.length > 0)) {
            return;
        }
        root.sharedLyricsTrackKey = trackKey;
        if (force) {
            root.sharedLyricsJson = "";
        }
        root.sharedLyricsLoading = true;
        sharedLyricsProc.running = false;
        sharedLyricsProc.command = [Theme.binDir + "/qs-media", "lyrics", artist, title];
        sharedLyricsProc.running = true;
    }

    // Telemetria compartilhada de bateria (Sistema + Bluetooth + USB/HID + Controles + Baterias Externas)
    property string lastBatteryJson: ""

    readonly property bool shouldRunSharedBattery: {
        let _v = root.stateVersion;
        return root.isLoaded && root.widgetsEnabled && root.isWidgetEnabled("battery") && (!root.gameModeEnabled || root.overlayActive);
    }

    onShouldRunSharedBatteryChanged: {
        if (shouldRunSharedBattery) {
            root.refreshSharedBattery();
        }
    }

    property var sharedBatteryProc: Process {
        id: sharedBatteryProc
        command: [Theme.binDir + "/qs-battery", "devices"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: line => {
                let t = (line || "").trim();
                if (t.length > 0) root.lastBatteryJson = t;
            }
        }
    }

    property var sharedBatteryPollTimer: Timer {
        id: sharedBatteryPollTimer
        interval: 4000
        repeat: true
        running: root.shouldRunSharedBattery
        triggeredOnStart: true
        onTriggered: root.refreshSharedBattery()
    }

    function refreshSharedBattery(): void {
        if (!sharedBatteryProc.running) {
            sharedBatteryProc.running = true;
        }
    }
}
