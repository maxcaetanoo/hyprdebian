pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property string configPath: Theme.cacheDir + "/depth_clock.json"

    readonly property var availableModels: ["ios", "editorial", "stacked", "minimal"]
    readonly property var availableFonts: [
        { id: "Quicksand", label: "Quicksand" },
        { id: "P052", label: "Serif P052" },
        { id: "Nimbus Sans", label: "Sans" },
        { id: "JetBrainsMono Nerd Font", label: "JetBrains" },
        { id: "FiraCode Nerd Font", label: "FiraCode" },
        { id: "URW Bookman", label: "Bookman" }
    ]
    readonly property var availableColors: ["glass", "white", "black", "accent", "fg", "color1", "color2", "color3", "color5", "color6"]
    readonly property var availableDatePositions: ["above", "below", "left", "right", "hidden"]

    property bool desktopEnabled: true
    property bool lockEnabled: true
    property bool prevDesktopEnabled: true
    property bool prevLockEnabled: true
    property bool depthEffectEnabled: true
    property string clockModel: "ios"
    property string clockFont: "Quicksand"
    property real clockScale: 1.0
    property string clockColorKey: "glass"
    property string dateColorKey: "same"
    property bool clockTranslucent: true
    property real clockGlassOpacity: 0.36
    property real clockSolidOpacity: 0.65
    property string datePosition: "above"
    property string dateFormat: "full"
    property real clockXRatio: 0.50
    property real clockYRatio: 0.20
    property int depthLevel: -1
    property bool isEditMode: false
    property bool isLoaded: false
    property bool pendingSave: false
    property string activeProfilePath: ""
    property var profilesMap: ({})

    property string currentWallpaperPath: ""
    property string pendingProcPath: ""
    property string queuedWallpaperPath: ""
    property int queuedDepthLevel: -2
    property string activeMaskSource: ""
    property string maskForPath: ""
    property int maskForLevel: -2
    property bool hasSubject: false
    property real occludedRatio: 0.0
    property string occGrid: ""
    property bool isProcessing: false

    property var sharedNow: new Date()

    function resolvePaletteColor(key, allowTranslucent): color {
        let base = Qt.rgba(1.0, 1.0, 1.0, 1.0);
        switch (key) {
            case "white":
            case "glass":
                base = Qt.rgba(1.0, 1.0, 1.0, 1.0);
                break;
            case "black":
                base = Qt.rgba(0.05, 0.05, 0.08, 1.0);
                break;
            case "accent":
                base = Theme.accent;
                break;
            case "fg":
                base = Theme.fg;
                break;
            case "color1":
                base = Theme.color1;
                break;
            case "color2":
                base = Theme.color2;
                break;
            case "color3":
                base = Theme.color3;
                break;
            case "color5":
                base = Theme.color5;
                break;
            case "color6":
                base = Theme.color6;
                break;
            default:
                base = Qt.rgba(1.0, 1.0, 1.0, 1.0);
                break;
        }
        let alpha = !allowTranslucent
            ? 1.0
            : ((key === "glass" || root.clockTranslucent) ? root.clockGlassOpacity : root.clockSolidOpacity);
        return Qt.rgba(base.r, base.g, base.b, alpha);
    }

    function resolveBaseTintColor(key): color {
        return root.resolvePaletteColor(key, false);
    }

    function resolveClockColor(): color {
        return root.resolvePaletteColor(root.clockColorKey, true);
    }

    function resolveDateColor(): color {
        if (root.dateColorKey === "same" || !root.dateColorKey) {
            let c = root.resolveClockColor();
            let boost = root.clockTranslucent ? 0.14 : 0.06;
            return Qt.rgba(c.r, c.g, c.b, Math.min(1.0, c.a + boost));
        }
        let dc = root.resolvePaletteColor(root.dateColorKey, true);
        return Qt.rgba(dc.r, dc.g, dc.b, Math.min(1.0, dc.a + (root.clockTranslucent ? 0.14 : 0.0)));
    }

    function syncClockTimer(): void {
        let now = new Date();
        root.sharedNow = now;
        let msToNextMinute = (60 - now.getSeconds()) * 1000 - now.getMilliseconds() + 50;
        minuteTimer.interval = Math.max(1000, msToNextMinute);
        minuteTimer.restart();
    }

    property var minuteTimer: Timer {
        id: minuteTimer
        interval: 60000
        repeat: false
        running: true
        onTriggered: root.syncClockTimer()
    }

    property var saveDebounceTimer: Timer {
        id: saveDebounceTimer
        interval: 220
        repeat: false
        onTriggered: root.saveConfig()
    }

    property var depthDebounceTimer: Timer {
        id: depthDebounceTimer
        interval: 90
        repeat: false
        onTriggered: {
            if (root.currentWallpaperPath.length > 0) {
                root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
            }
        }
    }

    property var loaderProc: Process {
        id: loaderProc
        command: ["cat", root.configPath]
        running: true

        stdout: SplitParser {
            splitMarker: ""
            onRead: data => {
                try {
                    let trimmed = (data || "").trim();
                    if (trimmed.length > 0) {
                        let parsed = JSON.parse(trimmed);
                        if (parsed && typeof parsed === "object") {
                            if (parsed.desktopEnabled !== undefined) root.desktopEnabled = Boolean(parsed.desktopEnabled);
                            if (parsed.lockEnabled !== undefined) root.lockEnabled = Boolean(parsed.lockEnabled);
                            if (parsed.prevDesktopEnabled !== undefined) root.prevDesktopEnabled = Boolean(parsed.prevDesktopEnabled);
                            if (parsed.prevLockEnabled !== undefined) root.prevLockEnabled = Boolean(parsed.prevLockEnabled);
                            if (parsed.depthEffectEnabled !== undefined) root.depthEffectEnabled = Boolean(parsed.depthEffectEnabled);
                            if (parsed.profiles && typeof parsed.profiles === "object" && !Array.isArray(parsed.profiles)) {
                                root.profilesMap = Object.assign({}, parsed.profiles);
                            }
                            root.applyProfileData(parsed);
                        }
                    }
                } catch (e) {
                    console.warn("[DepthClockService] Falha ao ler config:", e);
                }
            }
        }

        onExited: (exitCode, status) => {
            root.isLoaded = true;
            if (root.currentWallpaperPath.length > 0) {
                root.activateWallpaperProfile(root.currentWallpaperPath);
                root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
            }
        }
    }

    function applyProfileData(src): void {
        if (!src || typeof src !== "object") return;
        if (typeof src.clockModel === "string" && src.clockModel.length > 0) root.clockModel = src.clockModel;
        if (typeof src.clockFont === "string" && src.clockFont.length > 0) root.clockFont = src.clockFont;
        if (src.clockScale !== undefined) root.clockScale = Math.max(0.45, Math.min(2.20, Number(src.clockScale)));
        if (typeof src.clockColorKey === "string" && src.clockColorKey.length > 0) root.clockColorKey = src.clockColorKey;
        if (typeof src.dateColorKey === "string" && src.dateColorKey.length > 0) root.dateColorKey = src.dateColorKey;
        if (src.clockTranslucent !== undefined) root.clockTranslucent = Boolean(src.clockTranslucent);
        if (src.clockGlassOpacity !== undefined) root.clockGlassOpacity = Math.max(0.05, Math.min(0.90, Number(src.clockGlassOpacity)));
        if (src.clockSolidOpacity !== undefined) root.clockSolidOpacity = Math.max(0.15, Math.min(1.00, Number(src.clockSolidOpacity)));
        if (typeof src.datePosition === "string" && src.datePosition.length > 0) root.datePosition = src.datePosition;
        if (typeof src.dateFormat === "string" && src.dateFormat.length > 0) root.dateFormat = src.dateFormat;
        if (src.clockXRatio !== undefined) root.clockXRatio = Math.max(0.08, Math.min(0.92, Number(src.clockXRatio)));
        if (src.clockYRatio !== undefined) root.clockYRatio = Math.max(0.06, Math.min(0.85, Number(src.clockYRatio)));
        if (src.depthLevel !== undefined) root.depthLevel = Math.max(-1, Math.min(100, Math.round(Number(src.depthLevel))));
    }

    function buildProfileSnapshot(): var {
        return {
            clockModel: root.clockModel,
            clockFont: root.clockFont,
            clockScale: Number(root.clockScale.toFixed(4)),
            clockColorKey: root.clockColorKey,
            dateColorKey: root.dateColorKey,
            clockTranslucent: root.clockTranslucent,
            clockGlassOpacity: Number(root.clockGlassOpacity.toFixed(2)),
            clockSolidOpacity: Number(root.clockSolidOpacity.toFixed(2)),
            datePosition: root.datePosition,
            dateFormat: root.dateFormat,
            clockXRatio: Number(root.clockXRatio.toFixed(4)),
            clockYRatio: Number(root.clockYRatio.toFixed(4)),
            depthLevel: root.depthLevel,
            updatedAt: Date.now()
        };
    }

    function pruneProfilesMap(): void {
        let keys = Object.keys(root.profilesMap);
        if (keys.length <= 100) return;
        keys.sort((a, b) => {
            let ta = (root.profilesMap[a] && root.profilesMap[a].updatedAt) ? Number(root.profilesMap[a].updatedAt) : 0;
            let tb = (root.profilesMap[b] && root.profilesMap[b].updatedAt) ? Number(root.profilesMap[b].updatedAt) : 0;
            return ta - tb;
        });
        let nextMap = Object.assign({}, root.profilesMap);
        let toRemove = keys.length - 100;
        for (let i = 0; i < keys.length && toRemove > 0; i++) {
            if (keys[i] === root.activeProfilePath) continue;
            delete nextMap[keys[i]];
            toRemove--;
        }
        root.profilesMap = nextMap;
    }

    function activateWallpaperProfile(wallpaperPath): bool {
        if (!root.isLoaded || !wallpaperPath || wallpaperPath.length === 0) return false;
        if (root.activeProfilePath === wallpaperPath) return false;

        saveDebounceTimer.stop();
        let nextMap = Object.assign({}, root.profilesMap);
        if (root.activeProfilePath.length > 0) {
            nextMap[root.activeProfilePath] = root.buildProfileSnapshot();
        }
        root.activeProfilePath = wallpaperPath;

        if (nextMap[wallpaperPath] && typeof nextMap[wallpaperPath] === "object") {
            root.applyProfileData(nextMap[wallpaperPath]);
            nextMap[wallpaperPath] = root.buildProfileSnapshot();
            root.profilesMap = nextMap;
            root.saveConfig();
        } else {
            nextMap[wallpaperPath] = root.buildProfileSnapshot();
            root.profilesMap = nextMap;
            root.pruneProfilesMap();
            root.saveConfig();
        }
        return true;
    }

    property var saverProc: Process {
        id: saverProc
        onExited: (exitCode, status) => {
            if (root.pendingSave) {
                root.pendingSave = false;
                root.saveConfig();
            }
        }
    }

    function saveConfig(): void {
        if (!root.isLoaded) return;
        if (root.activeProfilePath.length > 0) {
            let nextMap = Object.assign({}, root.profilesMap);
            nextMap[root.activeProfilePath] = root.buildProfileSnapshot();
            root.profilesMap = nextMap;
            root.pruneProfilesMap();
        }
        if (saverProc.running) {
            root.pendingSave = true;
            return;
        }
        let payload = JSON.stringify({
            desktopEnabled: root.desktopEnabled,
            lockEnabled: root.lockEnabled,
            prevDesktopEnabled: root.prevDesktopEnabled,
            prevLockEnabled: root.prevLockEnabled,
            depthEffectEnabled: root.depthEffectEnabled,
            clockModel: root.clockModel,
            clockFont: root.clockFont,
            clockScale: Number(root.clockScale.toFixed(4)),
            clockColorKey: root.clockColorKey,
            dateColorKey: root.dateColorKey,
            clockTranslucent: root.clockTranslucent,
            clockGlassOpacity: Number(root.clockGlassOpacity.toFixed(2)),
            clockSolidOpacity: Number(root.clockSolidOpacity.toFixed(2)),
            datePosition: root.datePosition,
            dateFormat: root.dateFormat,
            clockXRatio: Number(root.clockXRatio.toFixed(4)),
            clockYRatio: Number(root.clockYRatio.toFixed(4)),
            depthLevel: root.depthLevel,
            profiles: root.profilesMap
        });
        let tmpPath = root.configPath + ".tmp";
        saverProc.command = [
            "sh", "-c",
            "mkdir -p '" + Theme.cacheDir + "' && cat << 'EOF' > " + tmpPath + "\n" + payload + "\nEOF\nmv -f " + tmpPath + " " + root.configPath
        ];
        saverProc.running = true;
        sddmSyncDebounce.restart();
    }

    property var sddmSyncDebounce: Timer {
        id: sddmSyncDebounce
        interval: 600
        repeat: false
        onTriggered: {
            if (!saverProc.running) {
                sddmSyncProc.running = false;
                sddmSyncProc.running = true;
            }
        }
    }

    property var sddmSyncProc: Process {
        id: sddmSyncProc
        command: [Theme.binDir + "/qs-sddm", "sync"]
    }

    function setDesktopEnabled(enabled): void {
        let next = Boolean(enabled);
        if (root.desktopEnabled === next) return;
        root.desktopEnabled = next;
        if (!next) root.isEditMode = false;
        root.saveConfig();
        if (next && root.currentWallpaperPath.length > 0) {
            root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
        }
    }

    function setLockEnabled(enabled): void {
        let next = Boolean(enabled);
        if (root.lockEnabled === next) return;
        root.lockEnabled = next;
        root.saveConfig();
        if (next && root.currentWallpaperPath.length > 0) {
            root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
        }
    }

    function setAllEnabled(enabled): void {
        let next = Boolean(enabled);
        if (next) {
            if (root.desktopEnabled || root.lockEnabled) return;
            let restoreDesktop = root.prevDesktopEnabled;
            let restoreLock = root.prevLockEnabled;
            if (!restoreDesktop && !restoreLock) {
                restoreDesktop = true;
                restoreLock = true;
            }
            root.desktopEnabled = restoreDesktop;
            root.lockEnabled = restoreLock;
        } else {
            if (!root.desktopEnabled && !root.lockEnabled) return;
            root.prevDesktopEnabled = root.desktopEnabled;
            root.prevLockEnabled = root.lockEnabled;
            root.desktopEnabled = false;
            root.lockEnabled = false;
            root.isEditMode = false;
        }
        root.saveConfig();
        if (next && root.currentWallpaperPath.length > 0) {
            root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
        }
    }

    function setDepthEffectEnabled(enabled): void {
        let next = Boolean(enabled);
        if (root.depthEffectEnabled === next) return;
        root.depthEffectEnabled = next;
        root.saveConfig();
        if (next && root.currentWallpaperPath.length > 0) {
            root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
        }
    }

    function setClockModel(modelId): void {
        if (!modelId || root.clockModel === modelId) return;
        root.clockModel = modelId;
        root.saveConfig();
    }

    function cycleClockModel(): void {
        let idx = root.availableModels.indexOf(root.clockModel);
        let next = root.availableModels[(idx + 1) % root.availableModels.length];
        root.setClockModel(next);
    }

    function setClockFont(fontFam): void {
        if (!fontFam || root.clockFont === fontFam) return;
        root.clockFont = fontFam;
        root.saveConfig();
    }

    function cycleClockFont(): void {
        let idx = 0;
        for (let i = 0; i < root.availableFonts.length; i++) {
            if (root.availableFonts[i].id === root.clockFont) {
                idx = i;
                break;
            }
        }
        let next = root.availableFonts[(idx + 1) % root.availableFonts.length].id;
        root.setClockFont(next);
    }

    function setClockScale(scaleVal, immediateSave): void {
        let clamped = Math.max(0.45, Math.min(2.20, Number(scaleVal)));
        if (Math.abs(root.clockScale - clamped) < 0.002) return;
        root.clockScale = clamped;
        if (immediateSave === false) {
            saveDebounceTimer.restart();
        } else {
            saveDebounceTimer.stop();
            root.saveConfig();
        }
    }

    function setClockColorKey(key): void {
        if (!key || root.clockColorKey === key) return;
        root.clockColorKey = key;
        if (key === "glass") {
            root.clockTranslucent = true;
        }
        root.saveConfig();
    }

    function cycleClockColorKey(): void {
        let idx = root.availableColors.indexOf(root.clockColorKey);
        let next = root.availableColors[(idx + 1) % root.availableColors.length];
        root.setClockColorKey(next);
    }

    function setDateColorKey(key): void {
        if (!key || root.dateColorKey === key) return;
        root.dateColorKey = key;
        root.saveConfig();
    }

    function setClockTranslucent(translucent): void {
        let next = Boolean(translucent);
        if (root.clockTranslucent === next) return;
        root.clockTranslucent = next;
        if (!next && root.clockColorKey === "glass") {
            root.clockColorKey = "white";
        }
        root.saveConfig();
    }

    function setClockGlassOpacity(val, immediateSave): void {
        let clamped = Math.max(0.05, Math.min(0.90, Number(val)));
        if (Math.abs(root.clockGlassOpacity - clamped) < 0.005) return;
        root.clockGlassOpacity = clamped;
        if (immediateSave === false) {
            saveDebounceTimer.restart();
        } else {
            saveDebounceTimer.stop();
            root.saveConfig();
        }
    }

    function setClockSolidOpacity(val, immediateSave): void {
        let clamped = Math.max(0.15, Math.min(1.00, Number(val)));
        if (Math.abs(root.clockSolidOpacity - clamped) < 0.005) return;
        root.clockSolidOpacity = clamped;
        if (immediateSave === false) {
            saveDebounceTimer.restart();
        } else {
            saveDebounceTimer.stop();
            root.saveConfig();
        }
    }

    function setDatePosition(pos): void {
        if (!pos || root.datePosition === pos) return;
        root.datePosition = pos;
        root.saveConfig();
    }

    function cycleDatePosition(): void {
        let idx = root.availableDatePositions.indexOf(root.datePosition);
        let next = root.availableDatePositions[(idx + 1) % root.availableDatePositions.length];
        root.setDatePosition(next);
    }

    function setDateFormat(fmt): void {
        if (!fmt || root.dateFormat === fmt) return;
        root.dateFormat = fmt;
        root.saveConfig();
    }

    function setClockPosition(xRatio, yRatio, immediateSave): void {
        root.clockXRatio = Math.max(0.08, Math.min(0.92, Number(xRatio)));
        root.clockYRatio = Math.max(0.06, Math.min(0.85, Number(yRatio)));
        if (immediateSave) {
            saveDebounceTimer.stop();
            root.saveConfig();
        } else {
            saveDebounceTimer.restart();
        }
    }

    function resetPosition(): void {
        root.setClockPosition(0.50, 0.20, true);
    }

    function setDepthLevel(level): void {
        let clamped = Math.max(-1, Math.min(100, Math.round(Number(level))));
        if (root.depthLevel === clamped) return;
        root.depthLevel = clamped;
        saveDebounceTimer.restart();
        depthDebounceTimer.restart();
    }

    function enterDesktopEditMode(): void {
        if (!root.desktopEnabled) {
            root.desktopEnabled = true;
            root.saveConfig();
            if (root.currentWallpaperPath.length > 0) {
                root.requestDepthMask(root.currentWallpaperPath, root.depthLevel);
            }
        }
        root.isEditMode = true;
    }

    function exitDesktopEditMode(): void {
        if (!root.isEditMode) return;
        root.isEditMode = false;
        saveDebounceTimer.stop();
        root.saveConfig();
    }

    property var depthProc: Process {
        id: depthProc

        stdout: SplitParser {
            onRead: data => {
                let line = (data || "").trim();
                if (line.length === 0) return;
                try {
                    let res = JSON.parse(line);
                    if (res && res.status === "ok") {
                        let finishedPath = root.pendingProcPath || res.source || "";
                        if (root.currentWallpaperPath.length > 0 && finishedPath !== root.currentWallpaperPath) {
                            return;
                        }
                        let nextHasSubject = Boolean(res.has_subject && res.mask && res.mask.length > 0);
                        let nextMaskUrl = nextHasSubject ? ("file://" + res.mask) : "";
                        root.maskForLevel = (res.level !== undefined) ? Number(res.level) : root.depthLevel;
                        root.occludedRatio = (res.occluded_ratio !== undefined) ? Number(res.occluded_ratio) : 0.0;
                        root.occGrid = (typeof res.occ_grid === "string") ? res.occ_grid : "";
                        root.hasSubject = nextHasSubject;
                        root.activeMaskSource = nextMaskUrl;
                        root.maskForPath = finishedPath || root.currentWallpaperPath;
                    }
                } catch (e) {
                    console.warn("[DepthClockService] Falha ao interpretar saída do qs-depth:", e);
                }
            }
        }

        onExited: (exitCode, status) => {
            root.isProcessing = false;
            root.pendingProcPath = "";
            if (root.queuedWallpaperPath.length > 0 &&
                (root.queuedWallpaperPath !== root.maskForPath || root.queuedDepthLevel !== root.maskForLevel)) {
                let nextPath = root.queuedWallpaperPath;
                let nextLvl = root.queuedDepthLevel;
                root.queuedWallpaperPath = "";
                root.queuedDepthLevel = -2;
                root.requestDepthMask(nextPath, nextLvl);
            } else {
                root.queuedWallpaperPath = "";
                root.queuedDepthLevel = -2;
            }
        }
    }

    function requestDepthMask(wallpaperPath, levelOverride): void {
        let p = wallpaperPath ? String(wallpaperPath).trim() : "";
        if (p.length === 0) return;
        let wallpaperChanged = (root.currentWallpaperPath.length > 0 && root.currentWallpaperPath !== p);
        root.currentWallpaperPath = p;

        if (!root.isLoaded) {
            return;
        }

        let profileSwitched = root.activateWallpaperProfile(p);
        let targetLvl = (!profileSwitched && levelOverride !== undefined)
            ? Number(levelOverride)
            : root.depthLevel;

        if (wallpaperChanged || profileSwitched || (root.maskForPath.length > 0 && root.maskForPath !== p)) {
            root.maskForPath = "";
            root.maskForLevel = -2;
            root.hasSubject = false;
            root.occludedRatio = 0.0;
            root.occGrid = "";
            root.activeMaskSource = "";
        }

        if (!root.depthEffectEnabled || (!root.desktopEnabled && !root.lockEnabled)) {
            return;
        }
        if (root.maskForPath === p && root.maskForLevel === targetLvl && (root.activeMaskSource.length > 0 || !root.hasSubject)) {
            return;
        }
        if (depthProc.running) {
            root.queuedWallpaperPath = p;
            root.queuedDepthLevel = targetLvl;
            return;
        }

        root.isProcessing = true;
        root.pendingProcPath = p;
        let lvlArg = (targetLvl < 0) ? "auto" : String(targetLvl);
        depthProc.command = ["nice", "-n", "10", Theme.binDir + "/qs-depth", "ensure", p, lvlArg];
        depthProc.running = true;
    }

    Component.onCompleted: {
        root.syncClockTimer();
    }
}
