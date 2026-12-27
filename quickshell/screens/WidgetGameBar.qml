import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import ".."
import "../components"
import "../i18n"

Scope {
    id: gameBarScope

    readonly property string hubCachePath: Theme.cacheDir + "/gamebar_hub.json"
    readonly property string quickAppsCachePath: Theme.cacheDir + "/gamebar_quick_apps.json"
    readonly property color hubBaseColor: Theme.bg
    readonly property color hubFgColor: Theme.fg
    readonly property color hubMutedColor: Theme.muted
    readonly property color hubAccentColor: Theme.accent

    readonly property int maxQuickApps: 6
    readonly property real hubSize: 44
    readonly property real optionSize: 44
    readonly property real ringRadius: 60

    readonly property bool isQuickAccessExpanded: WidgetManager.quickAccessExpanded
    property bool isRingMorphingOut: false
    property bool isClosingRing: false
    property bool isHubPostCloseHold: false
    property bool isBackdropActive: WidgetManager.overlayActive
    property real ringAnimProgress: 0.0
    property string radialMenuMode: "main"
    property string pendingSubmenuMode: "main"
    property bool isAppPickerOpen: false
    property bool isHubDragging: false
    property bool isHubCacheLoaded: false
    property bool isQuickAppsLoaded: false
    property real dragStartCenterX: 0
    property real dragStartCenterY: 0
    property real savedHubNx: 0.96
    property real savedHubNy: 0.84
    property bool isRecordActive: false
    property bool isRecordPaused: false
    property bool isRecordAudioEnabled: true
    property int screenshotDelaySec: 0
    property int selectedCircleIndex: -1
    property int hoveredCircleIndex: -1
    property var quickApps: []

    readonly property bool isHubReady: gameBarScope.isHubCacheLoaded
        && gameBarScope.isQuickAppsLoaded
        && WidgetManager.isReady
        && Theme.isBarPrefsLoaded
    readonly property bool isRingActive: gameBarScope.isQuickAccessExpanded
        || gameBarScope.isClosingRing
        || gameBarScope.isAppPickerOpen
    readonly property bool isRingVisibleState: gameBarScope.isQuickAccessExpanded && !gameBarScope.isRingMorphingOut

    readonly property string focusScreenName: {
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
            return Hyprland.focusedMonitor.name;
        }
        let screens = Quickshell.screens;
        if (!screens || screens.length === 0) return "";
        if (WidgetManager.preferredMonitorName.length > 0) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i].name === WidgetManager.preferredMonitorName) return screens[i].name;
            }
        }
        return screens[0].name;
    }

    readonly property var activeRingItems: {
        if (gameBarScope.radialMenuMode === "screenshot") {
            return [
                { kind: "screenshot", id: "shot_full", icon: "󰹑", label: I18n.t("captureFullScreen"), activeColor: gameBarScope.hubAccentColor },
                { kind: "screenshot", id: "shot_area", icon: "󰩭", label: I18n.t("captureArea"), activeColor: gameBarScope.hubAccentColor },
                { kind: "screenshot", id: "shot_window", icon: "󰖲", label: I18n.t("captureWindow"), activeColor: gameBarScope.hubAccentColor },
                {
                    kind: "screenshot",
                    id: "shot_delay",
                    icon: "󰔛",
                    label: I18n.t("captureDelay") + ": " + gameBarScope.screenshotDelaySec + "s",
                    activeColor: gameBarScope.hubAccentColor,
                    isToggle: true,
                    isOn: gameBarScope.screenshotDelaySec > 0
                },
                { kind: "screenshot", id: "shot_more", icon: "󰍜", label: I18n.t("moreOptions"), activeColor: gameBarScope.hubAccentColor }
            ];
        }
        if (gameBarScope.radialMenuMode === "record") {
            if (gameBarScope.isRecordActive) {
                return [
                    { kind: "record", id: "rec_stop", icon: "", label: I18n.t("recordingStop"), activeColor: Theme.powerOff, isAlert: true },
                    {
                        kind: "record",
                        id: "rec_pause_toggle",
                        icon: gameBarScope.isRecordPaused ? "󰐊" : "󰏤",
                        label: gameBarScope.isRecordPaused ? I18n.t("resume") : I18n.t("pause"),
                        activeColor: gameBarScope.hubAccentColor
                    },
                    { kind: "record", id: "rec_more", icon: "󰍜", label: I18n.t("moreOptions"), activeColor: gameBarScope.hubAccentColor }
                ];
            }
            return [
                { kind: "record", id: "rec_full", icon: "", label: I18n.t("recordingFullScreen"), activeColor: gameBarScope.hubAccentColor },
                { kind: "record", id: "rec_area", icon: "󰩭", label: I18n.t("captureArea"), activeColor: gameBarScope.hubAccentColor },
                { kind: "record", id: "rec_window", icon: "󰖲", label: I18n.t("recordingWindow"), activeColor: gameBarScope.hubAccentColor },
                {
                    kind: "record",
                    id: "rec_audio",
                    icon: "󰍬",
                    label: gameBarScope.isRecordAudioEnabled ? I18n.t("recordingAudioOn") : I18n.t("recordingAudioOff"),
                    activeColor: gameBarScope.hubAccentColor,
                    isToggle: true,
                    isOn: gameBarScope.isRecordAudioEnabled
                },
                { kind: "record", id: "rec_more", icon: "󰍜", label: I18n.t("moreOptions"), activeColor: gameBarScope.hubAccentColor }
            ];
        }
        if (gameBarScope.radialMenuMode === "power") {
            return [
                { kind: "power", id: "shutdown", icon: "", label: I18n.t("shutdown"), activeColor: Theme.powerOff },
                { kind: "power", id: "reboot", icon: "", label: I18n.t("reboot"), activeColor: Theme.reboot },
                { kind: "power", id: "lock", icon: "", label: I18n.t("lockScreenAction"), activeColor: Theme.lock },
                { kind: "power", id: "suspend", icon: "󰤄", label: I18n.t("suspend"), activeColor: gameBarScope.hubAccentColor },
                { kind: "power", id: "logout", icon: "", label: I18n.t("logout"), activeColor: Theme.logout }
            ];
        }
        if (gameBarScope.radialMenuMode === "apps") {
            let items = [];
            let list = Array.isArray(gameBarScope.quickApps) ? gameBarScope.quickApps : [];
            let limit = Math.min(gameBarScope.maxQuickApps, list.length);
            for (let i = 0; i < limit; i++) {
                let app = list[i];
                if (!app || !app.exec) continue;
                items.push({
                    kind: "app",
                    appIndex: i,
                    id: app.exec,
                    name: app.name || app.exec,
                    exec: app.exec,
                    icon: app.icon || "",
                    terminal: Boolean(app.terminal),
                    label: app.name || app.exec
                });
            }
            if (items.length < gameBarScope.maxQuickApps) {
                items.push({
                    kind: "addApp",
                    id: "addApp",
                    icon: "󰐕",
                    label: I18n.t("quickAppsAdd"),
                    activeColor: gameBarScope.hubAccentColor
                });
            }
            return items;
        }
        return [
            { kind: "main", id: "screenshot", icon: "", label: I18n.t("screenshot"), activeColor: gameBarScope.hubAccentColor },
            { kind: "main", id: "record", icon: gameBarScope.isRecordActive ? "" : "", label: I18n.t("screenRecord"), activeColor: Theme.powerOff },
            {
                kind: "main",
                id: "gamemode",
                icon: "󰊗",
                label: I18n.t("gameMode"),
                activeColor: gameBarScope.hubAccentColor,
                isToggle: true,
                isOn: WidgetManager.gameModeEnabled
            },
            { kind: "main", id: "power", icon: "", label: I18n.t("powerMenu"), activeColor: Theme.powerOff },
            { kind: "main", id: "apps", icon: "󰀻", label: I18n.t("quickApps"), activeColor: gameBarScope.hubAccentColor },
            { kind: "main", id: "lock", icon: "", label: I18n.t("lockScreenAction"), activeColor: Theme.lock }
        ];
    }

    readonly property var addedAppExecs: {
        let out = [];
        let list = Array.isArray(gameBarScope.quickApps) ? gameBarScope.quickApps : [];
        for (let i = 0; i < list.length; i++) {
            if (list[i] && list[i].exec) out.push(list[i].exec);
        }
        return out;
    }

    readonly property string activeTooltipText: {
        if (gameBarScope.isAppPickerOpen || gameBarScope.isRingMorphingOut) return "";
        let idx = (gameBarScope.hoveredCircleIndex >= 0) ? gameBarScope.hoveredCircleIndex : gameBarScope.selectedCircleIndex;
        let items = gameBarScope.activeRingItems;
        if (idx >= 0 && idx < items.length && items[idx]) {
            return items[idx].label || "";
        }
        return "";
    }

    function setQuickAccessExpanded(expanded): void {
        WidgetManager.quickAccessExpanded = Boolean(expanded);
    }

    function clamp01(val): real {
        if (isNaN(val)) return 0.5;
        return Math.max(0.0, Math.min(1.0, val));
    }

    function computeCenterBounds(winW, winH): var {
        let w = (winW > 0) ? winW : (WidgetManager.screenWidth > 0 ? WidgetManager.screenWidth : 1920);
        let h = (winH > 0) ? winH : (WidgetManager.screenHeight > 0 ? WidgetManager.screenHeight : 1080);
        let halfHub = gameBarScope.hubSize / 2;
        let minX = halfHub;
        let maxX = Math.max(minX, w - halfHub);
        let minY = halfHub;
        let maxY = Math.max(minY, h - halfHub);
        return {
            w: w,
            h: h,
            minX: minX,
            maxX: maxX,
            minY: minY,
            maxY: maxY,
            cx: minX + (maxX - minX) * gameBarScope.savedHubNx,
            cy: minY + (maxY - minY) * gameBarScope.savedHubNy
        };
    }

    function beginHubDrag(currentCx, currentCy): void {
        gameBarScope.dragStartCenterX = currentCx;
        gameBarScope.dragStartCenterY = currentCy;
        gameBarScope.isHubDragging = true;
    }

    function resolveBarClearance(cx, cy, minX, maxX, minY, maxY, winW, padRadius): var {
        let x = Math.max(minX, Math.min(maxX, cx));
        let y = Math.max(minY, Math.min(maxY, cy));
        let barW = (WidgetManager.dynamicBarWidth > 0) ? WidgetManager.dynamicBarWidth : 160;
        let barH = (WidgetManager.dynamicBarHeight > 0) ? WidgetManager.dynamicBarHeight : 44;
        let barGap = 9;
        let halfForbiddenW = (barW * 0.5) + barGap + padRadius;
        let barCenterX = winW * 0.5;
        let barLeftX = barCenterX - halfForbiddenW;
        let barRightX = barCenterX + halfForbiddenW;
        let barBottomY = 5 + barH + barGap + padRadius;

        if (x > barLeftX && x < barRightX && y < barBottomY) {
            let bestDist = Infinity;
            let bestX = x;
            let bestY = y;

            if (barBottomY <= maxY) {
                let dDown = barBottomY - y;
                if (dDown < bestDist) {
                    bestDist = dDown;
                    bestX = x;
                    bestY = barBottomY;
                }
            }
            if (barLeftX >= minX) {
                let dLeft = x - barLeftX;
                if (dLeft < bestDist) {
                    bestDist = dLeft;
                    bestX = barLeftX;
                    bestY = y;
                }
            }
            if (barRightX <= maxX) {
                let dRight = barRightX - x;
                if (dRight < bestDist) {
                    bestDist = dRight;
                    bestX = barRightX;
                    bestY = y;
                }
            }

            x = bestX;
            y = bestY;
        }

        return { x: x, y: y };
    }

    function applyHubDragDelta(totalDx, totalDy, winW, winH, expandPad, bottomReserve): void {
        let b = gameBarScope.computeCenterBounds(winW, winH);
        let spanX = Math.max(1, b.maxX - b.minX);
        let spanY = Math.max(1, b.maxY - b.minY);
        let isExpanded = gameBarScope.isQuickAccessExpanded && expandPad > 0;
        let clampMinX = isExpanded ? expandPad : b.minX;
        let clampMaxX = isExpanded ? Math.max(clampMinX, b.w - expandPad) : b.maxX;
        let clampMinY = isExpanded ? expandPad : b.minY;
        let clampMaxY = isExpanded ? Math.max(clampMinY, b.h - (expandPad + bottomReserve)) : b.maxY;
        let clearancePad = isExpanded ? expandPad : (gameBarScope.hubSize / 2);

        let resolved = gameBarScope.resolveBarClearance(
            gameBarScope.dragStartCenterX + totalDx,
            gameBarScope.dragStartCenterY + totalDy,
            clampMinX,
            clampMaxX,
            clampMinY,
            clampMaxY,
            b.w,
            clearancePad
        );

        gameBarScope.savedHubNx = gameBarScope.clamp01((resolved.x - b.minX) / spanX);
        gameBarScope.savedHubNy = gameBarScope.clamp01((resolved.y - b.minY) / spanY);
    }

    function easeOutBack(t, overshoot): real {
        let u = Math.max(0.0, Math.min(1.0, t));
        let c1 = (overshoot !== undefined) ? overshoot : 1.55;
        let c3 = c1 + 1.0;
        let x = u - 1.0;
        return 1.0 + (c3 * x * x * x) + (c1 * x * x);
    }

    // Coreografia polar em 1100ms: item 0 nasce no topo e os demais saem quase um a um com efeito jelly em sentido horário
    function computeCirclePose(idx, totalCount, progress, radius): var {
        let n = Math.max(1, totalCount);
        let p = Math.max(0.0, Math.min(1.0, progress));
        let topAngle = -Math.PI / 2;

        if (n === 1) {
            let e = gameBarScope.easeOutBack(p, 1.35);
            let s = gameBarScope.easeOutBack(p, 1.85);
            return {
                x: 0,
                y: -radius * e,
                scale: 0.30 + (0.70 * s),
                opacity: Math.min(1.0, p / 0.25)
            };
        }

        let t0End = 0.22;
        let stepStart = (1.0 - t0End) / (n - 0.85);
        let itemSpan = stepStart * 1.15;
        let stepAngle = (Math.PI * 2) / n;

        if (idx === 0) {
            let local = Math.max(0.0, Math.min(1.0, p / t0End));
            let e = gameBarScope.easeOutBack(local, 1.35);
            let s = gameBarScope.easeOutBack(local, 1.85);
            return {
                x: 0,
                y: -radius * e,
                scale: 0.30 + (0.70 * s),
                opacity: Math.min(1.0, local / 0.28)
            };
        }

        let startT = t0End + ((idx - 1) * stepStart);
        if (p <= startT) {
            return {
                x: 0,
                y: -radius,
                scale: 0.30,
                opacity: 0.0
            };
        }

        let local = Math.max(0.0, Math.min(1.0, (p - startT) / itemSpan));
        let angEase = gameBarScope.easeOutBack(local, 1.20);
        let popEase = gameBarScope.easeOutBack(Math.min(1.0, local / 0.72), 1.90);
        let radPull = radius * (0.86 + (0.14 * gameBarScope.easeOutBack(local, 1.15)));
        let curAngle = topAngle + (idx * stepAngle * angEase);

        return {
            x: Math.cos(curAngle) * radPull,
            y: Math.sin(curAngle) * radPull,
            scale: 0.30 + (0.70 * popEase),
            opacity: Math.min(1.0, local / 0.22)
        };
    }

    function startClockwiseReveal(): void {
        hubIdleDiscreetDelayTimer.stop();
        collapseAnim.stop();
        ringOpenAnim.stop();
        gameBarScope.isHubPostCloseHold = false;
        gameBarScope.isClosingRing = false;
        let rem = Math.max(0.0, 1.0 - gameBarScope.ringAnimProgress);
        ringOpenAnim.from = gameBarScope.ringAnimProgress;
        ringOpenAnim.duration = Math.max(180, Math.round(1100 * rem));
        ringOpenAnim.start();
    }

    function syncEscapeGuard(): void {
        WidgetManager.quickAccessModalEscapeActive = Boolean(
            gameBarScope.isAppPickerOpen || gameBarScope.isQuickAccessExpanded
        );
    }

    function saveHubPosition(): void {
        let payload = JSON.stringify({
            nx: Number(gameBarScope.savedHubNx.toFixed(4)),
            ny: Number(gameBarScope.savedHubNy.toFixed(4))
        });
        hubCacheSaver.running = false;
        hubCacheSaver.command = [
            "/bin/sh",
            "-c",
            "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + payload + "' > '" + gameBarScope.hubCachePath + ".tmp' && mv -f '" + gameBarScope.hubCachePath + ".tmp' '" + gameBarScope.hubCachePath + "'"
        ];
        hubCacheSaver.running = true;
    }

    function saveQuickApps(): void {
        let payload = JSON.stringify(gameBarScope.quickApps || []);
        let b64 = Qt.btoa(unescape(encodeURIComponent(payload)));
        quickAppsSaver.running = false;
        quickAppsSaver.command = [
            "/bin/sh",
            "-c",
            "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + b64 + "' | base64 -d > '" + gameBarScope.quickAppsCachePath + ".tmp' && mv -f '" + gameBarScope.quickAppsCachePath + ".tmp' '" + gameBarScope.quickAppsCachePath + "'"
        ];
        quickAppsSaver.running = true;
    }

    function addQuickApp(app): void {
        if (!app || !app.exec) return;
        let current = Array.isArray(gameBarScope.quickApps) ? gameBarScope.quickApps.slice() : [];
        if (current.length >= gameBarScope.maxQuickApps) {
            gameBarScope.isAppPickerOpen = false;
            return;
        }
        for (let i = 0; i < current.length; i++) {
            if (current[i] && current[i].exec === app.exec) {
                gameBarScope.isAppPickerOpen = false;
                return;
            }
        }
        current.push({
            name: app.name || app.exec,
            exec: app.exec,
            icon: app.icon || "",
            terminal: Boolean(app.terminal)
        });
        gameBarScope.quickApps = current;
        gameBarScope.saveQuickApps();
        gameBarScope.isAppPickerOpen = false;
        gameBarScope.selectedCircleIndex = -1;
    }

    function removeQuickAppAt(ringIndex): bool {
        if (gameBarScope.radialMenuMode !== "apps") return false;
        let items = gameBarScope.activeRingItems;
        if (ringIndex < 0 || ringIndex >= items.length) return false;
        let item = items[ringIndex];
        if (!item || item.kind !== "app") return false;

        let current = Array.isArray(gameBarScope.quickApps) ? gameBarScope.quickApps.slice() : [];
        if (item.appIndex < 0 || item.appIndex >= current.length) return false;
        current.splice(item.appIndex, 1);
        gameBarScope.quickApps = current;
        gameBarScope.saveQuickApps();

        let nextCount = Math.min(gameBarScope.maxQuickApps, current.length + (current.length < gameBarScope.maxQuickApps ? 1 : 0));
        if (gameBarScope.selectedCircleIndex >= nextCount) {
            gameBarScope.selectedCircleIndex = Math.max(0, nextCount - 1);
        }
        if (gameBarScope.hoveredCircleIndex === ringIndex) {
            gameBarScope.hoveredCircleIndex = -1;
        }
        return true;
    }

    function switchSubmenu(nextMode): void {
        if (gameBarScope.radialMenuMode === nextMode && !gameBarScope.isRingMorphingOut) return;
        ringOpenAnim.stop();
        collapseAnim.stop();
        gameBarScope.isAppPickerOpen = false;
        gameBarScope.hoveredCircleIndex = -1;
        gameBarScope.selectedCircleIndex = -1;
        gameBarScope.pendingSubmenuMode = nextMode;
        if (gameBarScope.ringAnimProgress <= 0.01) {
            gameBarScope.radialMenuMode = nextMode;
            gameBarScope.isRingMorphingOut = false;
            Qt.callLater(() => gameBarScope.startClockwiseReveal());
            return;
        }
        gameBarScope.isRingMorphingOut = true;
        collapseAnim.from = gameBarScope.ringAnimProgress;
        collapseAnim.duration = Math.max(180, Math.round(900 * gameBarScope.ringAnimProgress));
        collapseAnim.start();
    }

    function stepRingSelection(delta): void {
        let count = gameBarScope.activeRingItems.length;
        if (count <= 0) return;
        if (gameBarScope.selectedCircleIndex < 0 || gameBarScope.selectedCircleIndex >= count) {
            gameBarScope.selectedCircleIndex = (delta >= 0) ? 0 : (count - 1);
        } else {
            gameBarScope.selectedCircleIndex = (gameBarScope.selectedCircleIndex + delta + count) % count;
        }
    }

    // Atalhos numéricos ocultos em sentido horário (1..6 a partir do topo; 0 retorna de submenus ou fecha no menu principal)
    function handleNumberShortcut(key): bool {
        if (!gameBarScope.isQuickAccessExpanded || gameBarScope.isAppPickerOpen || gameBarScope.isRingMorphingOut) {
            return false;
        }
        if (key === Qt.Key_0) {
            if (gameBarScope.radialMenuMode !== "main") {
                gameBarScope.switchSubmenu("main");
            } else {
                gameBarScope.setQuickAccessExpanded(false);
            }
            return true;
        }
        if (key >= Qt.Key_1 && key <= Qt.Key_6) {
            let targetIdx = key - Qt.Key_1;
            let items = gameBarScope.activeRingItems;
            if (targetIdx >= 0 && targetIdx < items.length && items[targetIdx]) {
                gameBarScope.selectedCircleIndex = targetIdx;
                gameBarScope.triggerRingItem(items[targetIdx]);
                return true;
            }
        }
        return false;
    }

    function selectRingDirection(dirX, dirY): void {
        let count = gameBarScope.activeRingItems.length;
        if (count <= 0) return;
        if (count === 1) {
            gameBarScope.selectedCircleIndex = 0;
            return;
        }

        let topAngle = -Math.PI / 2;
        let stepAngle = (Math.PI * 2) / count;
        let bestProj = -Infinity;
        let entries = [];

        for (let i = 0; i < count; i++) {
            let ang = topAngle + (i * stepAngle);
            let ux = Math.cos(ang);
            let uy = Math.sin(ang);
            let proj = (ux * dirX) + (uy * dirY);
            if (proj > bestProj) bestProj = proj;
            entries.push({ idx: i, ux: ux, uy: uy, proj: proj });
        }

        let candidates = [];
        for (let j = 0; j < entries.length; j++) {
            if (entries[j].proj >= bestProj - 0.05) {
                candidates.push(entries[j]);
            }
        }

        let curIdx = gameBarScope.selectedCircleIndex;

        // 1. Eixo vertical em colunas laterais: percorre a mesma lateral antes de ir ao extremo central
        if (Math.abs(dirY) > 0 && curIdx >= 0 && curIdx < entries.length) {
            let cur = entries[curIdx];
            if (Math.abs(cur.ux) > 0.15) {
                let curSideSign = (cur.ux > 0) ? 1 : -1;
                let bestSameSide = null;
                let bestDist = Infinity;
                for (let s = 0; s < entries.length; s++) {
                    let e = entries[s];
                    if (e.idx === curIdx) continue;
                    if ((e.ux * curSideSign) <= 0.15) continue;
                    let stepY = (e.uy - cur.uy) * dirY;
                    if (stepY > 0.05 && stepY < bestDist) {
                        bestDist = stepY;
                        bestSameSide = e;
                    }
                }
                if (bestSameSide) {
                    gameBarScope.selectedCircleIndex = bestSameSide.idx;
                    return;
                }
                if (bestProj <= cur.proj + 0.05) {
                    return;
                }
            }
        }

        // 2. Eixo horizontal: prioriza a mesma faixa vertical antes de subir/descer no anel (ex.: base do submenu Power)
        if (Math.abs(dirX) > 0 && curIdx >= 0 && curIdx < entries.length) {
            let cur = entries[curIdx];
            let bestHoriz = null;
            let bestHorizScore = Infinity;
            for (let h = 0; h < entries.length; h++) {
                let e = entries[h];
                if (e.idx === curIdx) continue;
                let stepX = (e.ux - cur.ux) * dirX;
                if (stepX <= 0.08) continue;
                let score = (2.5 * Math.abs(e.uy - cur.uy)) + stepX;
                if (score < bestHorizScore) {
                    bestHorizScore = score;
                    bestHoriz = e;
                }
            }
            if (bestHoriz) {
                gameBarScope.selectedCircleIndex = bestHoriz.idx;
                return;
            }
        }

        if (candidates.length === 1) {
            gameBarScope.selectedCircleIndex = candidates[0].idx;
            return;
        }

        for (let k = 0; k < candidates.length; k++) {
            if (candidates[k].idx === curIdx) {
                gameBarScope.selectedCircleIndex = candidates[(k + 1) % candidates.length].idx;
                return;
            }
        }

        if (curIdx >= 0 && curIdx < entries.length) {
            let cur = entries[curIdx];
            let bestTie = candidates[0];
            let bestAlign = -Infinity;
            for (let m = 0; m < candidates.length; m++) {
                let c = candidates[m];
                let align = (Math.abs(dirX) > 0) ? (c.uy * cur.uy) : (c.ux * cur.ux);
                if (align > bestAlign) {
                    bestAlign = align;
                    bestTie = c;
                }
            }
            if (bestAlign > 0.05) {
                gameBarScope.selectedCircleIndex = bestTie.idx;
                return;
            }
        }

        // Em empates vindos do centro ou de eixo perpendicular, prioriza o item superior/mais próximo no sentido horário
        let bestDefault = candidates[0];
        for (let d = 1; d < candidates.length; d++) {
            let c = candidates[d];
            if (Math.abs(dirX) > 0) {
                if (c.uy < bestDefault.uy - 0.05) bestDefault = c;
            } else if (c.ux > bestDefault.ux + 0.05) {
                bestDefault = c;
            }
        }
        gameBarScope.selectedCircleIndex = bestDefault.idx;
    }

    function refreshRecordStatus(): void {
        if (!screenRecStatusProc.running) {
            screenRecStatusProc.running = true;
        }
    }

    function runScreenCmd(args): void {
        screenRecActionProc.running = false;
        screenRecActionProc.command = args;
        screenRecActionProc.running = true;
        Qt.callLater(() => gameBarScope.refreshRecordStatus());
    }

    function runIpcCmd(args): void {
        ipcActionProc.running = false;
        ipcActionProc.command = args;
        ipcActionProc.running = true;
    }

    function closeAllRevealOverlays(): void {
        gameBarScope.isAppPickerOpen = false;
        gameBarScope.setQuickAccessExpanded(false);
        if (WidgetManager.overlayActive) WidgetManager.closeOverlay();
    }

    function adjustScreenshotDelay(delta): void {
        gameBarScope.screenshotDelaySec = Math.max(0, Math.min(30, gameBarScope.screenshotDelaySec + delta));
    }

    function launchQuickApp(appItem): void {
        if (!appItem || !appItem.exec) return;
        let cmd = appItem.terminal ? ("kitty -e " + appItem.exec) : appItem.exec;
        gameBarScope.closeAllRevealOverlays();
        appLaunchProc.running = false;
        appLaunchProc.command = [Theme.binDir + "/qs-search", "launch", cmd];
        appLaunchProc.running = true;
    }

    function triggerRingItem(item): void {
        if (!item) return;

        if (item.kind === "main") {
            if (item.id === "screenshot") {
                gameBarScope.switchSubmenu("screenshot");
            } else if (item.id === "record") {
                gameBarScope.switchSubmenu("record");
            } else if (item.id === "gamemode") {
                WidgetManager.toggleGameMode();
            } else if (item.id === "power") {
                gameBarScope.switchSubmenu("power");
            } else if (item.id === "apps") {
                gameBarScope.switchSubmenu("apps");
            } else if (item.id === "lock") {
                gameBarScope.closeAllRevealOverlays();
                ipcDelayTimer.pendingArgs = ["quickshell", "ipc", "call", "lockScreen", "lock"];
                ipcDelayTimer.restart();
            }
            return;
        }

        if (item.kind === "screenshot") {
            if (item.id === "shot_delay") {
                gameBarScope.adjustScreenshotDelay(1);
                return;
            }
            if (item.id === "shot_more") {
                gameBarScope.closeAllRevealOverlays();
                ipcDelayTimer.pendingArgs = ["quickshell", "ipc", "call", "controlCenter", "openScreenshot"];
                ipcDelayTimer.restart();
                return;
            }
            let shotType = (item.id === "shot_area") ? "area" : ((item.id === "shot_window") ? "window" : "full");
            let args = [Theme.binDir + "/qs-screen", "screenshot", shotType];
            if (gameBarScope.screenshotDelaySec > 0) {
                args.push(String(gameBarScope.screenshotDelaySec));
            }
            gameBarScope.closeAllRevealOverlays();
            screenshotDelayTimer.pendingArgs = args;
            screenshotDelayTimer.restart();
            return;
        }

        if (item.kind === "record") {
            if (item.id === "rec_audio") {
                gameBarScope.isRecordAudioEnabled = !gameBarScope.isRecordAudioEnabled;
                return;
            }
            if (item.id === "rec_stop") {
                gameBarScope.closeAllRevealOverlays();
                gameBarScope.runScreenCmd([Theme.binDir + "/qs-screen", "record", "stop"]);
                return;
            }
            if (item.id === "rec_pause_toggle") {
                let recAction = gameBarScope.isRecordPaused ? "resume" : "pause";
                gameBarScope.runScreenCmd([Theme.binDir + "/qs-screen", "record", recAction]);
                return;
            }
            if (item.id === "rec_more") {
                gameBarScope.closeAllRevealOverlays();
                ipcDelayTimer.pendingArgs = ["quickshell", "ipc", "call", "controlCenter", "openRecord"];
                ipcDelayTimer.restart();
                return;
            }
            let recType = (item.id === "rec_area") ? "area" : ((item.id === "rec_window") ? "window" : "full");
            let args = [Theme.binDir + "/qs-screen", "record", recType];
            if (gameBarScope.isRecordAudioEnabled) {
                args.push("audio");
            }
            gameBarScope.closeAllRevealOverlays();
            recordDelayTimer.pendingArgs = args;
            recordDelayTimer.restart();
            return;
        }

        if (item.kind === "power") {
            gameBarScope.closeAllRevealOverlays();
            if (item.id === "lock") {
                ipcDelayTimer.pendingArgs = ["quickshell", "ipc", "call", "lockScreen", "lock"];
                ipcDelayTimer.restart();
            } else {
                sessionActionProc.command = [Theme.binDir + "/qs-session", item.id];
                sessionActionProc.startDetached();
            }
            return;
        }

        if (item.kind === "app") {
            gameBarScope.launchQuickApp(item);
            return;
        }

        if (item.kind === "addApp") {
            gameBarScope.isAppPickerOpen = true;
        }
    }

    Component.onDestruction: {
        WidgetManager.quickAccessModalEscapeActive = false;
    }

    NumberAnimation {
        id: ringOpenAnim
        target: gameBarScope
        property: "ringAnimProgress"
        from: 0.0
        to: 1.0
        duration: 1100
        easing.type: Easing.Linear
    }

    NumberAnimation {
        id: collapseAnim
        target: gameBarScope
        property: "ringAnimProgress"
        from: 1.0
        to: 0.0
        duration: 900
        easing.type: Easing.Linear
        onFinished: {
            if (gameBarScope.isRingMorphingOut) {
                gameBarScope.radialMenuMode = gameBarScope.pendingSubmenuMode;
                gameBarScope.isRingMorphingOut = false;
                Qt.callLater(() => gameBarScope.startClockwiseReveal());
            } else if (!gameBarScope.isQuickAccessExpanded) {
                gameBarScope.isClosingRing = false;
                gameBarScope.radialMenuMode = "main";
                gameBarScope.pendingSubmenuMode = "main";
                gameBarScope.isHubPostCloseHold = true;
                hubIdleDiscreetDelayTimer.restart();
            }
        }
    }

    Timer {
        id: hubIdleDiscreetDelayTimer
        interval: 1000
        repeat: false
        onTriggered: {
            gameBarScope.isHubPostCloseHold = false;
        }
    }

    Timer {
        id: backdropUnloadTimer
        interval: 210
        repeat: false
        onTriggered: {
            if (!WidgetManager.overlayActive) {
                gameBarScope.isBackdropActive = false;
            }
        }
    }

    Process {
        id: hubCacheLoader
        command: ["cat", gameBarScope.hubCachePath]
        running: true
        stdout: SplitParser {
            onRead: line => {
                let trimmed = (line || "").trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (typeof parsed.nx === "number") {
                        gameBarScope.savedHubNx = gameBarScope.clamp01(parsed.nx);
                    }
                    if (typeof parsed.ny === "number") {
                        gameBarScope.savedHubNy = gameBarScope.clamp01(parsed.ny);
                    }
                } catch (e) {}
            }
        }
        onExited: {
            gameBarScope.isHubCacheLoaded = true;
        }
    }

    Process {
        id: quickAppsLoader
        command: ["cat", gameBarScope.quickAppsCachePath]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let trimmed = (data || "").trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (Array.isArray(parsed)) {
                        gameBarScope.quickApps = parsed.slice(0, gameBarScope.maxQuickApps);
                    }
                } catch (e) {}
            }
        }
        onExited: {
            gameBarScope.isQuickAppsLoaded = true;
        }
    }

    Process {
        id: hubCacheSaver
    }

    Process {
        id: quickAppsSaver
    }

    Process {
        id: screenRecActionProc
    }

    Process {
        id: ipcActionProc
    }

    Process {
        id: sessionActionProc
    }

    Process {
        id: appLaunchProc
    }

    Process {
        id: screenRecStatusProc
        command: [Theme.binDir + "/qs-screen", "record", "status"]
        stdout: SplitParser {
            onRead: line => {
                try {
                    let d = JSON.parse((line || "").trim());
                    gameBarScope.isRecordActive = Boolean(d.recording);
                    gameBarScope.isRecordPaused = Boolean(d.paused);
                } catch (e) {}
            }
        }
    }

    Timer {
        id: screenRecPollTimer
        interval: 1000
        repeat: true
        running: WidgetManager.overlayActive || gameBarScope.isQuickAccessExpanded || gameBarScope.isRecordActive
        onTriggered: gameBarScope.refreshRecordStatus()
    }

    Timer {
        id: screenshotDelayTimer
        property var pendingArgs: [Theme.binDir + "/qs-screen", "screenshot", "full"]
        interval: 220
        repeat: false
        onTriggered: {
            if (pendingArgs && pendingArgs.length > 0) {
                gameBarScope.runScreenCmd(pendingArgs);
            }
        }
    }

    Timer {
        id: recordDelayTimer
        property var pendingArgs: [Theme.binDir + "/qs-screen", "record", "full", "audio"]
        interval: 220
        repeat: false
        onTriggered: {
            if (pendingArgs && pendingArgs.length > 0) {
                gameBarScope.runScreenCmd(pendingArgs);
            }
        }
    }

    Timer {
        id: ipcDelayTimer
        property var pendingArgs: []
        interval: 60
        repeat: false
        onTriggered: {
            if (pendingArgs && pendingArgs.length > 0) {
                gameBarScope.runIpcCmd(pendingArgs);
                pendingArgs = [];
            }
        }
    }

    onRadialMenuModeChanged: gameBarScope.syncEscapeGuard()
    onIsAppPickerOpenChanged: gameBarScope.syncEscapeGuard()

    Connections {
        target: WidgetManager
        function onQuickAccessExpandedChanged() {
            if (WidgetManager.quickAccessExpanded) {
                gameBarScope.refreshRecordStatus();
                gameBarScope.isRingMorphingOut = false;
                gameBarScope.startClockwiseReveal();
            } else {
                ringOpenAnim.stop();
                collapseAnim.stop();
                gameBarScope.isRingMorphingOut = false;
                gameBarScope.isAppPickerOpen = false;
                gameBarScope.selectedCircleIndex = -1;
                gameBarScope.hoveredCircleIndex = -1;
                if (gameBarScope.ringAnimProgress > 0.01) {
                    hubIdleDiscreetDelayTimer.stop();
                    gameBarScope.isHubPostCloseHold = false;
                    gameBarScope.isClosingRing = true;
                    collapseAnim.from = gameBarScope.ringAnimProgress;
                    collapseAnim.duration = Math.max(180, Math.round(900 * gameBarScope.ringAnimProgress));
                    collapseAnim.start();
                } else {
                    gameBarScope.isClosingRing = false;
                    gameBarScope.radialMenuMode = "main";
                    gameBarScope.pendingSubmenuMode = "main";
                    gameBarScope.isHubPostCloseHold = true;
                    hubIdleDiscreetDelayTimer.restart();
                }
            }
            gameBarScope.syncEscapeGuard();
        }
        function onOverlayActiveChanged() {
            if (WidgetManager.overlayActive) {
                backdropUnloadTimer.stop();
                gameBarScope.isBackdropActive = true;
                gameBarScope.refreshRecordStatus();
            } else {
                backdropUnloadTimer.restart();
                gameBarScope.setQuickAccessExpanded(false);
            }
        }
        function onIsScreenLockedChanged() {
            if (WidgetManager.isScreenLocked) {
                gameBarScope.setQuickAccessExpanded(false);
            }
        }
    }

    Variants {
        model: Quickshell.screens

        delegate: Scope {
            id: monitorScope
            required property var modelData

            readonly property bool isPrimaryFocusHost: !gameBarScope.focusScreenName
                || !monitorScope.modelData
                || monitorScope.modelData.name === gameBarScope.focusScreenName

            // 1. Scrim escuro do Super+D carregado sob demanda apenas enquanto o overlay estiver aberto
            LazyLoader {
                id: backdropLoader
                active: gameBarScope.isBackdropActive

                component: PanelWindow {
                    id: backdropWin

                    screen: monitorScope.modelData
                    property bool hasEnteredFrame: false

                    anchors {
                        top: true
                        bottom: true
                        left: true
                        right: true
                    }
                    color: "transparent"

                    exclusionMode: ExclusionMode.Ignore
                    WlrLayershell.namespace: "qs-gamebar-backdrop"
                    WlrLayershell.layer: WlrLayer.Top
                    WlrLayershell.keyboardFocus: (WidgetManager.overlayActive
                        && monitorScope.isPrimaryFocusHost
                        && !StickyNotesStore.isOverlayTyping
                        && !gameBarScope.isQuickAccessExpanded)
                        ? WlrKeyboardFocus.Exclusive
                        : WlrKeyboardFocus.None

                    visible: WidgetManager.overlayActive || backdrop.opacity > 0.01

                    mask: Region {
                        item: WidgetManager.overlayActive ? backdrop : emptyBackdropMask
                    }

                    Item {
                        id: emptyBackdropMask
                        width: 0
                        height: 0
                    }

                    Timer {
                        id: revealFallbackTimer
                        interval: 120
                        repeat: false
                        onTriggered: {
                            if (WidgetManager.overlayActive) backdropWin.hasEnteredFrame = true;
                        }
                    }

                    Connections {
                        target: WidgetManager
                        function onOverlayActiveChanged() {
                            if (WidgetManager.overlayActive) {
                                backdropWin.hasEnteredFrame = false;
                                revealFallbackTimer.restart();
                                if (monitorScope.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping && !gameBarScope.isQuickAccessExpanded) {
                                    keyScope.forceActiveFocus();
                                }
                            } else {
                                revealFallbackTimer.stop();
                                backdropWin.hasEnteredFrame = false;
                                StickyNotesStore.clearOverlayEditorTyping();
                            }
                        }
                        function onQuickAccessExpandedChanged() {
                            if (WidgetManager.overlayActive && monitorScope.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping && !gameBarScope.isQuickAccessExpanded) {
                                Qt.callLater(() => keyScope.forceActiveFocus());
                            }
                        }
                    }

                    Component.onCompleted: {
                        if (WidgetManager.overlayActive) {
                            revealFallbackTimer.restart();
                            if (monitorScope.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping && !gameBarScope.isQuickAccessExpanded) {
                                keyScope.forceActiveFocus();
                            }
                        }
                    }

                    Connections {
                        target: StickyNotesStore
                        function onIsOverlayTypingChanged() {
                            if (WidgetManager.overlayActive && monitorScope.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping && !gameBarScope.isQuickAccessExpanded) {
                                Qt.callLater(() => keyScope.forceActiveFocus());
                            }
                        }
                    }

                    Item {
                        id: keyScope
                        anchors.fill: parent
                        focus: monitorScope.isPrimaryFocusHost && !gameBarScope.isQuickAccessExpanded

                        Connections {
                            target: keyScope.Window.window
                            ignoreUnknownSignals: true
                            function onFrameSwapped() {
                                if (WidgetManager.overlayActive && !backdropWin.hasEnteredFrame) {
                                    revealFallbackTimer.stop();
                                    backdropWin.hasEnteredFrame = true;
                                }
                            }
                            function onActiveChanged() {
                                if (keyScope.Window.window && keyScope.Window.window.active
                                    && WidgetManager.overlayActive && monitorScope.isPrimaryFocusHost
                                    && !StickyNotesStore.isOverlayTyping && !gameBarScope.isQuickAccessExpanded) {
                                    keyScope.forceActiveFocus();
                                }
                            }
                        }

                        Keys.onReturnPressed: event => {
                            gameBarScope.setQuickAccessExpanded(true);
                            event.accepted = true;
                        }
                        Keys.onEnterPressed: event => {
                            gameBarScope.setQuickAccessExpanded(true);
                            event.accepted = true;
                        }
                        Keys.onSpacePressed: event => {
                            gameBarScope.setQuickAccessExpanded(true);
                            event.accepted = true;
                        }

                        Keys.onEscapePressed: event => {
                            WidgetManager.closeOverlay();
                            event.accepted = true;
                        }

                        Keys.onPressed: event => {
                            if (event.key === Qt.Key_Escape) {
                                WidgetManager.closeOverlay();
                                event.accepted = true;
                            } else if (event.key === Qt.Key_D && (event.modifiers & Qt.MetaModifier)) {
                                WidgetManager.closeOverlay();
                                event.accepted = true;
                            }
                        }

                        Rectangle {
                            id: backdrop
                            anchors.fill: parent
                            visible: WidgetManager.overlayActive || backdrop.opacity > 0.01
                            color: Qt.rgba(0, 0, 0, 0.65)
                            opacity: (WidgetManager.overlayActive && backdropWin.hasEnteredFrame) ? 1.0 : 0.0
                            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                            MouseArea {
                                anchors.fill: parent
                                enabled: WidgetManager.overlayActive
                                hoverEnabled: true
                                cursorShape: Qt.ArrowCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                onClicked: {
                                    if (gameBarScope.isAppPickerOpen) {
                                        gameBarScope.isAppPickerOpen = false;
                                    } else if (gameBarScope.isQuickAccessExpanded) {
                                        gameBarScope.setQuickAccessExpanded(false);
                                    } else {
                                        WidgetManager.closeOverlay();
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 2. Superfície Única Leve do AssistiveTouch (sem blur/canvas, canvas fixo para arraste fluido em 60fps e carregamento radial sob demanda)
            PanelWindow {
                id: quickAccessWin

                readonly property real expandPad: gameBarScope.ringRadius + (gameBarScope.optionSize / 2) + 16
                readonly property real bottomTooltipReserve: 38
                readonly property real effectiveWinW: (quickAccessWin.width > 0)
                    ? quickAccessWin.width
                    : ((monitorScope.modelData && monitorScope.modelData.width > 0) ? monitorScope.modelData.width : WidgetManager.screenWidth)
                readonly property real effectiveWinH: (quickAccessWin.height > 0)
                    ? quickAccessWin.height
                    : ((monitorScope.modelData && monitorScope.modelData.height > 0) ? monitorScope.modelData.height : WidgetManager.screenHeight)
                readonly property var bounds: gameBarScope.computeCenterBounds(quickAccessWin.effectiveWinW, quickAccessWin.effectiveWinH)
                readonly property var collapsedCenter: gameBarScope.resolveBarClearance(
                    bounds.cx,
                    bounds.cy,
                    bounds.minX,
                    bounds.maxX,
                    bounds.minY,
                    bounds.maxY,
                    bounds.w,
                    gameBarScope.hubSize / 2
                )
                readonly property var expandedCenter: gameBarScope.resolveBarClearance(
                    bounds.cx,
                    bounds.cy,
                    expandPad,
                    Math.max(expandPad, bounds.w - expandPad),
                    expandPad,
                    Math.max(expandPad, bounds.h - (expandPad + bottomTooltipReserve)),
                    bounds.w,
                    expandPad
                )

                readonly property bool isHubIdleDiscreet: !WidgetManager.overlayActive
                    && !gameBarScope.isQuickAccessExpanded
                    && !gameBarScope.isClosingRing
                    && !gameBarScope.isHubPostCloseHold
                    && !hubButton.isHovered
                    && !gameBarScope.isHubDragging

                screen: monitorScope.modelData
                anchors {
                    top: true
                    bottom: true
                    left: true
                    right: true
                }
                color: "transparent"
                exclusionMode: ExclusionMode.Ignore
                WlrLayershell.namespace: "qs-quick-access"
                WlrLayershell.layer: WlrLayer.Overlay
                WlrLayershell.keyboardFocus: (monitorScope.isPrimaryFocusHost
                    && !WidgetManager.isScreenLocked
                    && !StickyNotesStore.isOverlayTyping
                    && gameBarScope.isQuickAccessExpanded)
                    ? WlrKeyboardFocus.Exclusive
                    : WlrKeyboardFocus.None

                visible: gameBarScope.isHubReady && monitorScope.isPrimaryFocusHost && !WidgetManager.isScreenLocked

                mask: Region {
                    Region {
                        item: (!quickAccessWin.visible)
                            ? emptyQuickMask
                            : (gameBarScope.isHubDragging
                                ? fullScreenDragMask
                                : ((gameBarScope.isAppPickerOpen || (!WidgetManager.overlayActive && gameBarScope.isQuickAccessExpanded))
                                    ? dismissMaskLayer
                                    : hubButton))
                    }
                    Region { item: (quickAccessWin.visible && radialRingLoader.item && radialRingLoader.item.optAt(0)) ? radialRingLoader.item.optAt(0) : emptyQuickMask }
                    Region { item: (quickAccessWin.visible && radialRingLoader.item && radialRingLoader.item.optAt(1)) ? radialRingLoader.item.optAt(1) : emptyQuickMask }
                    Region { item: (quickAccessWin.visible && radialRingLoader.item && radialRingLoader.item.optAt(2)) ? radialRingLoader.item.optAt(2) : emptyQuickMask }
                    Region { item: (quickAccessWin.visible && radialRingLoader.item && radialRingLoader.item.optAt(3)) ? radialRingLoader.item.optAt(3) : emptyQuickMask }
                    Region { item: (quickAccessWin.visible && radialRingLoader.item && radialRingLoader.item.optAt(4)) ? radialRingLoader.item.optAt(4) : emptyQuickMask }
                    Region { item: (quickAccessWin.visible && radialRingLoader.item && radialRingLoader.item.optAt(5)) ? radialRingLoader.item.optAt(5) : emptyQuickMask }
                    Region { item: (quickAccessWin.visible && gameBarScope.isAppPickerOpen && appPickerLoader.item) ? appPickerLoader.item : emptyQuickMask }
                }

                Item {
                    id: emptyQuickMask
                    width: 0
                    height: 0
                }

                Item {
                    id: fullScreenDragMask
                    anchors.fill: parent
                }

                Item {
                    id: dismissMaskLayer
                    anchors.fill: parent
                    visible: quickAccessWin.visible && (gameBarScope.isAppPickerOpen || (!WidgetManager.overlayActive && gameBarScope.isQuickAccessExpanded))

                    MouseArea {
                        anchors.fill: parent
                        enabled: dismissMaskLayer.visible
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onClicked: {
                            if (gameBarScope.isAppPickerOpen) {
                                gameBarScope.isAppPickerOpen = false;
                            } else {
                                gameBarScope.setQuickAccessExpanded(false);
                            }
                        }
                    }
                }

                Item {
                    id: hubScene

                    property bool hasInitializedGeo: false
                    property real animCenterX: (gameBarScope.isQuickAccessExpanded || gameBarScope.isClosingRing) ? quickAccessWin.expandedCenter.x : quickAccessWin.collapsedCenter.x
                    property real animCenterY: (gameBarScope.isQuickAccessExpanded || gameBarScope.isClosingRing) ? quickAccessWin.expandedCenter.y : quickAccessWin.collapsedCenter.y

                    function syncGeoInitialization(): void {
                        if (!quickAccessWin.visible) {
                            hubScene.hasInitializedGeo = false;
                            return;
                        }
                        if (quickAccessWin.width > 0 && quickAccessWin.height > 0 && !hubScene.hasInitializedGeo) {
                            Qt.callLater(() => {
                                if (quickAccessWin.visible && quickAccessWin.width > 0 && quickAccessWin.height > 0) {
                                    hubScene.hasInitializedGeo = true;
                                }
                            });
                        }
                    }

                    Connections {
                        target: quickAccessWin
                        function onVisibleChanged() { hubScene.syncGeoInitialization(); }
                        function onWidthChanged() { hubScene.syncGeoInitialization(); }
                        function onHeightChanged() { hubScene.syncGeoInitialization(); }
                    }

                    Component.onCompleted: hubScene.syncGeoInitialization()

                    Behavior on animCenterX {
                        enabled: hubScene.hasInitializedGeo && !gameBarScope.isHubDragging
                        NumberAnimation { duration: 240; easing.type: Easing.OutBack; easing.overshoot: 1.08 }
                    }
                    Behavior on animCenterY {
                        enabled: hubScene.hasInitializedGeo && !gameBarScope.isHubDragging
                        NumberAnimation { duration: 240; easing.type: Easing.OutBack; easing.overshoot: 1.08 }
                    }

                    anchors.fill: parent
                    focus: !StickyNotesStore.isOverlayTyping && !gameBarScope.isAppPickerOpen && gameBarScope.isQuickAccessExpanded
                    opacity: quickAccessWin.isHubIdleDiscreet ? 0.22 : 1.0

                    Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                    onVisibleChanged: {
                        if (visible && focus) {
                            Qt.callLater(() => hubScene.forceActiveFocus());
                        }
                    }

                    Connections {
                        target: gameBarScope
                        function onIsAppPickerOpenChanged() {
                            if (!gameBarScope.isAppPickerOpen && gameBarScope.isQuickAccessExpanded && !StickyNotesStore.isOverlayTyping) {
                                Qt.callLater(() => hubScene.forceActiveFocus());
                            }
                        }
                    }

                    Connections {
                        target: WidgetManager
                        function onQuickAccessExpandedChanged() {
                            if (WidgetManager.quickAccessExpanded && monitorScope.isPrimaryFocusHost && !StickyNotesStore.isOverlayTyping && !gameBarScope.isAppPickerOpen) {
                                Qt.callLater(() => hubScene.forceActiveFocus());
                            }
                        }
                    }

                    Keys.onLeftPressed: event => {
                        gameBarScope.selectRingDirection(-1, 0);
                        event.accepted = true;
                    }
                    Keys.onUpPressed: event => {
                        gameBarScope.selectRingDirection(0, -1);
                        event.accepted = true;
                    }
                    Keys.onRightPressed: event => {
                        gameBarScope.selectRingDirection(1, 0);
                        event.accepted = true;
                    }
                    Keys.onDownPressed: event => {
                        gameBarScope.selectRingDirection(0, 1);
                        event.accepted = true;
                    }
                    Keys.onTabPressed: event => {
                        gameBarScope.stepRingSelection(1);
                        event.accepted = true;
                    }
                    Keys.onBacktabPressed: event => {
                        gameBarScope.stepRingSelection(-1);
                        event.accepted = true;
                    }
                    Keys.onReturnPressed: event => {
                        let items = gameBarScope.activeRingItems;
                        if (gameBarScope.selectedCircleIndex >= 0 && gameBarScope.selectedCircleIndex < items.length) {
                            gameBarScope.triggerRingItem(items[gameBarScope.selectedCircleIndex]);
                        }
                        event.accepted = true;
                    }
                    Keys.onEnterPressed: event => {
                        let items = gameBarScope.activeRingItems;
                        if (gameBarScope.selectedCircleIndex >= 0 && gameBarScope.selectedCircleIndex < items.length) {
                            gameBarScope.triggerRingItem(items[gameBarScope.selectedCircleIndex]);
                        }
                        event.accepted = true;
                    }
                    Keys.onSpacePressed: event => {
                        let items = gameBarScope.activeRingItems;
                        if (gameBarScope.selectedCircleIndex >= 0 && gameBarScope.selectedCircleIndex < items.length) {
                            gameBarScope.triggerRingItem(items[gameBarScope.selectedCircleIndex]);
                        }
                        event.accepted = true;
                    }
                    Keys.onPressed: event => {
                        let hasChordMod = Boolean(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
                        if (!hasChordMod && gameBarScope.handleNumberShortcut(event.key)) {
                            event.accepted = true;
                            return;
                        }
                        if (event.key === Qt.Key_Delete) {
                            let targetIdx = (gameBarScope.selectedCircleIndex >= 0)
                                ? gameBarScope.selectedCircleIndex
                                : gameBarScope.hoveredCircleIndex;
                            if (gameBarScope.removeQuickAppAt(targetIdx)) {
                                event.accepted = true;
                            }
                        } else if (event.key === Qt.Key_Backspace) {
                            if (gameBarScope.radialMenuMode !== "main") {
                                gameBarScope.switchSubmenu("main");
                            } else {
                                gameBarScope.setQuickAccessExpanded(false);
                            }
                            event.accepted = true;
                        } else if (event.key === Qt.Key_Escape) {
                            if (gameBarScope.isAppPickerOpen) {
                                gameBarScope.isAppPickerOpen = false;
                            } else if (gameBarScope.radialMenuMode !== "main") {
                                gameBarScope.switchSubmenu("main");
                            } else {
                                gameBarScope.setQuickAccessExpanded(false);
                            }
                            event.accepted = true;
                        } else if (gameBarScope.radialMenuMode === "screenshot"
                            && (event.key === Qt.Key_Plus || event.key === Qt.Key_Equal || event.text === "+")) {
                            gameBarScope.selectedCircleIndex = 3;
                            gameBarScope.adjustScreenshotDelay(1);
                            event.accepted = true;
                        } else if (gameBarScope.radialMenuMode === "screenshot"
                            && (event.key === Qt.Key_Minus || event.key === Qt.Key_Underscore || event.text === "-")) {
                            gameBarScope.selectedCircleIndex = 3;
                            gameBarScope.adjustScreenshotDelay(-1);
                            event.accepted = true;
                        } else if (event.key === Qt.Key_D && (event.modifiers & Qt.MetaModifier) && WidgetManager.overlayActive) {
                            WidgetManager.closeOverlay();
                            event.accepted = true;
                        }
                    }

                    // Anel Radial + Legenda carregados sob demanda via Loader (0 nós e 0 timers em repouso)
                    Loader {
                        id: radialRingLoader
                        anchors.fill: parent
                        active: gameBarScope.isRingActive

                        sourceComponent: Component {
                            Item {
                                anchors.fill: parent

                                function optAt(idx) {
                                    return (idx >= 0 && idx < optionRepeater.count) ? optionRepeater.itemAt(idx) : null;
                                }

                                Repeater {
                                    id: optionRepeater
                                    model: gameBarScope.activeRingItems

                                    delegate: DynamicCircleButton {
                                        id: optionBtn
                                        required property var modelData
                                        required property int index

                                        readonly property int itemCount: Math.max(1, gameBarScope.activeRingItems.length)
                                        readonly property var pose: gameBarScope.computeCirclePose(optionBtn.index, optionBtn.itemCount, gameBarScope.ringAnimProgress, gameBarScope.ringRadius)
                                        readonly property bool isAppItem: modelData.kind === "app"
                                        readonly property bool isToggleOption: Boolean(modelData.isToggle)
                                        readonly property bool isToggleOn: Boolean(modelData.isOn)
                                        readonly property bool isRecordOption: modelData.kind === "main" && modelData.id === "record"
                                        readonly property bool isOptionActive: (isToggleOption && isToggleOn)
                                            || (isRecordOption && gameBarScope.isRecordActive)
                                            || Boolean(modelData.isAlert)
                                        readonly property bool isHighlighted: optionBtn.isHovered || optionBtn.isSelected

                                        circleSize: gameBarScope.optionSize
                                        baseColor: gameBarScope.hubBaseColor
                                        selectionAccentColor: gameBarScope.hubAccentColor
                                        x: Math.round(hubScene.animCenterX + pose.x - (width / 2))
                                        y: Math.round(hubScene.animCenterY + pose.y - (height / 2))
                                        opacity: pose.opacity
                                        scale: pose.scale
                                        visible: opacity > 0.01
                                        z: (optionBtn.index === 0) ? 15 : (optionBtn.isSelected ? 14 : (14 - optionBtn.index))

                                        isSelected: gameBarScope.selectedCircleIndex === optionBtn.index
                                        iconText: isAppItem ? "" : (modelData.icon || "")
                                        iconSize: (modelData.kind === "addApp") ? 18 : 17
                                        iconColor: {
                                            if ((isRecordOption && gameBarScope.isRecordActive) || modelData.isAlert) return Theme.powerOff;
                                            if (modelData.kind === "power") return isHighlighted ? (modelData.activeColor || gameBarScope.hubAccentColor) : gameBarScope.hubFgColor;
                                            if (isOptionActive || isHighlighted) return modelData.activeColor || gameBarScope.hubAccentColor;
                                            return gameBarScope.hubFgColor;
                                        }
                                        iconOpacity: isToggleOption
                                            ? (isToggleOn ? 1.0 : (isHighlighted ? 0.85 : 0.40))
                                            : 1.0
                                        isPulseActive: isRecordOption && gameBarScope.isRecordActive

                                        onIsHoveredChanged: {
                                            if (optionBtn.isHovered) {
                                                gameBarScope.hoveredCircleIndex = optionBtn.index;
                                            } else if (gameBarScope.hoveredCircleIndex === optionBtn.index) {
                                                gameBarScope.hoveredCircleIndex = -1;
                                            }
                                        }

                                        onClicked: mouse => {
                                            if (optionBtn.modelData.id === "shot_delay" && mouse && mouse.button === Qt.RightButton) {
                                                gameBarScope.adjustScreenshotDelay(-1);
                                                return;
                                            }
                                            gameBarScope.triggerRingItem(optionBtn.modelData);
                                        }

                                        onWheeled: angleDeltaY => {
                                            if (optionBtn.modelData.id === "shot_delay" && angleDeltaY !== 0) {
                                                gameBarScope.adjustScreenshotDelay(angleDeltaY > 0 ? 1 : -1);
                                            }
                                        }

                                        Item {
                                            anchors.fill: parent
                                            visible: optionBtn.isAppItem

                                            Image {
                                                id: quickAppIcon
                                                anchors.centerIn: parent
                                                width: 22
                                                height: 22
                                                source: (optionBtn.modelData.icon && optionBtn.modelData.icon.startsWith("/"))
                                                    ? ("file://" + optionBtn.modelData.icon)
                                                    : ""
                                                visible: status === Image.Ready
                                                fillMode: Image.PreserveAspectFit
                                                sourceSize.width: 44
                                                sourceSize.height: 44
                                                smooth: true
                                                mipmap: true
                                                asynchronous: true
                                            }

                                            Text {
                                                anchors.centerIn: parent
                                                visible: !quickAppIcon.visible
                                                text: "󰣆"
                                                font.family: "JetBrainsMono Nerd Font Propo"
                                                font.pixelSize: 17
                                                renderType: Text.CurveRendering
                                                antialiasing: true
                                                color: optionBtn.isHighlighted ? gameBarScope.hubAccentColor : gameBarScope.hubFgColor
                                                Behavior on color { ColorAnimation { duration: 150 } }
                                            }
                                        }
                                    }
                                }

                                // Legenda flutuante leve e sem bordas (sólida quando aberta para maior destaque)
                                Item {
                                    id: tooltipPill

                                    readonly property bool shouldShow: gameBarScope.activeTooltipText.length > 0

                                    x: Math.round(hubScene.animCenterX - (width / 2))
                                    y: Math.round(hubScene.animCenterY + gameBarScope.ringRadius + (gameBarScope.optionSize / 2) + 12)
                                    width: Math.max(48, tooltipLabel.implicitWidth + 22)
                                    height: 28
                                    opacity: shouldShow ? 1.0 : 0.0
                                    scale: shouldShow ? 1.0 : 0.88
                                    visible: opacity > 0.01
                                    z: 16

                                    Behavior on width { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                                    Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                                    Behavior on scale { NumberAnimation { duration: 170; easing.type: Easing.OutBack; easing.overshoot: 1.1 } }

                                    SmoothRect {
                                        anchors.fill: parent
                                        radius: 14
                                        color: Theme.isBarTranslucent
                                            ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.40 : 0.52)
                                            : Theme.bg
                                        z: -2
                                    }

                                    LiquidGlassOverlay {
                                        active: Theme.isBarTranslucent
                                        radius: 14
                                        showRim: false
                                        showGradient: true
                                        z: -1
                                    }

                                    Text {
                                        id: tooltipLabel
                                        anchors.centerIn: parent
                                        text: gameBarScope.activeTooltipText
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: gameBarScope.hubFgColor
                                    }
                                }
                            }
                        }
                    }

                    // Popup sob demanda para escolher programas ao clicar em +
                    Loader {
                        id: appPickerLoader

                        readonly property real estW: appPickerLoader.item ? appPickerLoader.item.width : 320
                        readonly property real estH: appPickerLoader.item ? appPickerLoader.item.height : 264
                        readonly property real idealX: hubScene.animCenterX - (estW / 2)
                        readonly property real idealY: hubScene.animCenterY - (estH / 2)

                        active: gameBarScope.isAppPickerOpen
                        sourceComponent: Component {
                            QuickAppsPicker {
                                addedExecs: gameBarScope.addedAppExecs
                                onAppChosen: app => gameBarScope.addQuickApp(app)
                                onCloseRequested: gameBarScope.isAppPickerOpen = false
                            }
                        }

                        x: Math.round(Math.max(16, Math.min(quickAccessWin.width - estW - 16, idealX)))
                        y: Math.round(Math.max(58, Math.min(quickAccessWin.height - estH - 16, idealY)))
                        z: 30
                    }

                    // Botão Circular Central (canvas fixo para arraste fluido em 60fps como no iPhone)
                    DynamicCircleButton {
                        id: hubButton

                        readonly property bool isSubmenu: gameBarScope.radialMenuMode !== "main"

                        circleSize: gameBarScope.hubSize
                        baseColor: gameBarScope.hubBaseColor
                        selectionAccentColor: gameBarScope.hubAccentColor
                        centerFillOpacity: 1.0
                        edgeFillOpacity: gameBarScope.isQuickAccessExpanded ? 0.92 : 0.55
                        dragEnabled: true
                        dragSpaceItem: hubScene
                        x: Math.round(hubScene.animCenterX - (width / 2))
                        y: Math.round(hubScene.animCenterY - (height / 2))
                        z: 20

                        onDragStarted: gameBarScope.beginHubDrag(hubScene.animCenterX, hubScene.animCenterY)

                        onDragMoved: (totalDx, totalDy) => gameBarScope.applyHubDragDelta(
                            totalDx,
                            totalDy,
                            quickAccessWin.bounds.w,
                            quickAccessWin.bounds.h,
                            quickAccessWin.expandPad,
                            quickAccessWin.bottomTooltipReserve
                        )

                        onDragEnded: wasDragged => {
                            gameBarScope.isHubDragging = false;
                            if (wasDragged) {
                                gameBarScope.saveHubPosition();
                            }
                        }

                        onClicked: {
                            if (gameBarScope.isAppPickerOpen) {
                                gameBarScope.isAppPickerOpen = false;
                            } else if (hubButton.isSubmenu) {
                                gameBarScope.switchSubmenu("main");
                            } else {
                                gameBarScope.setQuickAccessExpanded(!gameBarScope.isQuickAccessExpanded);
                            }
                        }

                        Item {
                            anchors.centerIn: parent
                            width: 28
                            height: 28

                            SmoothRect {
                                anchors.centerIn: parent
                                width: gameBarScope.isQuickAccessExpanded ? 28 : 26
                                height: width
                                radius: width / 2
                                color: Qt.rgba(1.0, 1.0, 1.0, gameBarScope.isQuickAccessExpanded ? 0.20 : 0.14)

                                Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutBack } }
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            SmoothRect {
                                anchors.centerIn: parent
                                width: gameBarScope.isQuickAccessExpanded ? 20 : 18
                                height: width
                                radius: width / 2
                                color: Qt.rgba(1.0, 1.0, 1.0, gameBarScope.isQuickAccessExpanded ? 0.36 : 0.28)

                                Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutBack } }
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            SmoothRect {
                                anchors.centerIn: parent
                                width: gameBarScope.isQuickAccessExpanded ? 11 : 10
                                height: width
                                radius: width / 2
                                color: "#ffffff"
                                opacity: (gameBarScope.isQuickAccessExpanded || hubButton.isHovered) ? 1.0 : 0.90

                                Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.OutBack } }
                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }
                        }
                    }
                }
            }
        }
    }
}
