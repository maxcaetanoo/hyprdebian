pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root

    readonly property string cachePath: Theme.cacheDir + "/notifications_history.json"

    // Lista de notificações persistidas no histórico
    property var history: []
    property bool isLoaded: false

    // Estado do Não Perturbe (DND) sincronizado com a Central de Controle e cache central
    property bool isDndEnabled: false

    // Estado do menu de notificações (aberto no DynamicBar) e sinal para dispensar popups
    property bool isMenuOpen: false
    signal dismissAllPopupsRequested()

    // Estado de notificações na tela de bloqueio (ocultas até hover ou desbloqueio biométrico local)
    property var lockSessionNotifIds: []
    property bool isLockNotificationsUnlocked: false
    property bool isUnlockingNotificationsOnly: false
    property string pendingLockExpandNotifId: ""
    signal lockNotificationArrived()

    readonly property var lockScreenNotifications: {
        let hist = root.history || [];
        let ids = root.lockSessionNotifIds || [];
        if (root.isDndEnabled || hist.length === 0) return [];
        let out = [];
        for (let i = 0; i < hist.length; i++) {
            let h = hist[i];
            if (!h) continue;
            if (ids.indexOf(h.id) !== -1 || h.pendingCriticalPopup === true) {
                out.push(h);
            }
        }
        return out;
    }

    function resetLockNotificationSession(): void {
        root.lockSessionNotifIds = [];
        root.isLockNotificationsUnlocked = false;
        root.isUnlockingNotificationsOnly = false;
        root.pendingLockExpandNotifId = "";
    }

    function relockLockNotifications(): void {
        root.isLockNotificationsUnlocked = false;
        root.isUnlockingNotificationsOnly = false;
        root.pendingLockExpandNotifId = "";
    }

    function capturePendingPopupsForLock(): void {
        if (root.isDndEnabled || !root.history || root.history.length === 0) return;
        let ids = (root.lockSessionNotifIds || []).slice();
        let added = false;
        for (let i = 0; i < root.history.length; i++) {
            let h = root.history[i];
            if (!h || !h.id) continue;
            if (h.pendingPopup === true || h.pendingCriticalPopup === true) {
                if (ids.indexOf(h.id) === -1) {
                    ids.push(h.id);
                    added = true;
                }
            }
        }
        if (added) {
            root.lockSessionNotifIds = ids.slice(0, 50);
            root.lockNotificationArrived();
        }
    }

    property var lockStateWatcher: Connections {
        target: WidgetManager
        function onIsScreenLockedChanged() {
            if (WidgetManager.isScreenLocked) {
                root.capturePendingPopupsForLock();
            } else {
                root.resetLockNotificationSession();
            }
        }
    }

    // Referências em memória às notificações D-Bus vivas (nunca serializadas no JSON)
    property var liveNotifs: ({})
    property var liveNotifBindings: ({})
    property int liveRevision: 0

    function openMenu(): void {
        root.isMenuOpen = true;
        root.clearPendingNormalPopups();
        root.dismissAllPopupsRequested();
    }

    function closeMenu(): void {
        root.isMenuOpen = false;
    }

    property var dndProc: Process {
        id: dndProc
        command: ["cat", Theme.cacheDir + "/dnd"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let v = (data || "").trim();
                root.isDndEnabled = (v === "1");
            }
        }
    }

    property var dndTimer: Timer {
        interval: 5000
        repeat: true
        running: true
        onTriggered: {
            if (!dndProc.running) dndProc.running = true;
        }
    }

    // Carregamento do histórico a partir do cache centralizado
    property var loaderProc: Process {
        id: loaderProc
        command: ["cat", root.cachePath]
        running: true

        stdout: SplitParser {
            splitMarker: "\0"
            onRead: data => {
                try {
                    let trimmed = (data || "").trim();
                    if (trimmed.length > 0) {
                        let parsed = JSON.parse(trimmed);
                        if (Array.isArray(parsed)) {
                            root.history = parsed;
                        }
                    }
                } catch (e) {
                    console.warn("[NotificationHistory] Falha ao carregar cache:", e);
                }
                root.isLoaded = true;
            }
        }

        onExited: (exitCode, status) => {
            root.isLoaded = true;
        }
    }

    // Processo de salvamento atômico no diretório centralizado de cache
    property bool savePending: false
    property var saverProc: Process {
        id: saverProc
        onExited: (exitCode, status) => {
            if (root.savePending) {
                root.savePending = false;
                root.saveHistory();
            }
        }
    }

    // Processo para ações diretas da notificação final do Timer e Alarmes (Repetir / Finalizar / Soneca / Encerrar)
    property var timerActionProc: Process {
        id: timerActionProc
    }

    // Processo para fallback de abertura de arquivo/pasta caso o processo D-Bus original já tenha encerrado
    property var fallbackActionProc: Process {
        id: fallbackActionProc
    }

    function runTimerAction(args): void {
        if (!args || args.length === 0) return;
        timerActionProc.running = false;
        timerActionProc.command = [Theme.binDir + "/qs-timer"].concat(args);
        timerActionProc.running = true;
    }

    function saveHistory(): void {
        if (saverProc.running) {
            root.savePending = true;
            return;
        }
        let payload = JSON.stringify(root.history);
        let tmpPath = root.cachePath + ".tmp";
        saverProc.command = [
            "sh", "-c",
            "mkdir -p \"$1\" && printf '%s' \"$2\" > \"$3\" && mv -f \"$3\" \"$4\"",
            "_", Theme.cacheDir, payload, tmpPath, root.cachePath
        ];
        saverProc.running = true;
    }

    // ==============================================================
    // Helpers Compartilhados (Popup + NotificationMenuScreen)
    // ==============================================================
    function matchIconFile(haystack, fam): string {
        let rules = [
            [["firefox"], "firefox.svg"],
            [["chrome", "chromium"], "google-chrome.svg"],
            [["kitty", "terminal", "alacritty", "wezterm", "foot"], "kitty.svg"],
            [["nvim", "neovim"], "nvim.svg"],
            [["vim", "gvim"], "gvim.svg"],
            [["dolphin"], "org.kde.dolphin.svg"],
            [["steam"], "steam.svg"],
            [["telegram"], "telegram.svg"],
            [["discord"], "discord.svg"],
            [["spotify"], "spotify.svg"],
            [["code", "vsc", "vscode"], "code.svg"],
            [["twingate", "vpn", "wireguard", "openvpn", "protonvpn"], "com.protonvpn.www.svg"],
            [["timer", "tarefa", "task", "alarm", "alarme", "cronometro", "stopwatch", "clock"], "alarm-clock.svg"],
            [["screenshot", "captura", "flameshot", "ksnip"], "accessories-screenshot.svg"],
            [["screenrecord", "record", "gravacao", "gravação", "simplescreenrecorder", "media-record", "obs"], "simplescreenrecorder.svg"],
            [["fumonitor", "systemd", "failed unit", "sysmon", "system-monitor", "system monitor"], "utilities-system-monitor.svg"],
            [["calendar", "calendario", "calendário", "office-calendar", "agenda"], "office-calendar.svg"],
            [["audio", "volume", "sound", "som", "pipewire", "pulse", "pavucontrol", "kmix"], "multimedia-volume-control.svg"],
            [["wifi", "wi-fi", "network", "rede", "nm-applet"], "preferences-system-network.svg"],
            [["bluetooth", "bluez"], (fam === "papirus") ? "blueman.svg" : "bluetooth.svg"],
            [["power", "energia", "battery", "bateria"], (fam === "slot" && !Theme.isDark) ? "preferences-system.svg" : "preferences-system-power.svg"],
            [["setting", "config", "prefer", "system"], "preferences-system.svg"]
        ];

        for (let i = 0; i < rules.length; i++) {
            let keys = rules[i][0];
            for (let j = 0; j < keys.length; j++) {
                if (haystack.includes(keys[j])) {
                    return rules[i][1];
                }
            }
        }
        return "";
    }

    function resolveAppIcon(notif): string {
        if (!notif) return "";

        let fam = Theme.iconFamily || "slot";
        let basePath;
        if (fam === "papirus") {
            basePath = "file://" + Theme.iconsDir + "/Papirus/48x48/apps/";
        } else if (fam === "whitesur") {
            basePath = "file://" + Theme.iconsDir + "/WhiteSur/apps/scalable/";
        } else {
            let theme = Theme.isDark ? "Slot-Dark-Icons" : "Slot-Light-Icons";
            basePath = "file://" + Theme.iconsDir + "/" + theme + "/apps/48/";
        }

        let rawApp = notif.appName ? String(notif.appName).trim() : "";
        let rawIcon = notif.appIcon ? String(notif.appIcon).trim() : "";
        let rawEntry = notif.desktopEntry ? String(notif.desktopEntry).trim() : "";
        let rawSummary = notif.summary ? String(notif.summary).trim() : "";

        let isThemePath = rawIcon.includes(Theme.iconsDir);
        let lowerIcon = rawIcon.toLowerCase();
        let isRasterThumb = (lowerIcon.endsWith(".png") || lowerIcon.endsWith(".jpg")
            || lowerIcon.endsWith(".jpeg") || lowerIcon.endsWith(".webp")) && !isThemePath;

        if (!isThemePath && !isRasterThumb && (rawIcon.startsWith("file://") || rawIcon.startsWith("image://"))) {
            return rawIcon;
        }
        if (!isThemePath && !isRasterThumb && rawIcon.startsWith("/")) {
            return "file://" + rawIcon;
        }

        let app = rawApp.toLowerCase();
        let icon = isThemePath ? "" : lowerIcon;
        let entry = rawEntry.toLowerCase();
        let primaryHaystack = app + " " + icon + " " + entry;

        if (primaryHaystack.includes("transmission")) {
            return "file:///usr/share/icons/hicolor/scalable/apps/transmission-qt.svg";
        }

        let matched = root.matchIconFile(primaryHaystack, fam);
        if (matched.length > 0) {
            return basePath + matched;
        }

        if (icon.length > 0 && icon !== "notify-send" && !isRasterThumb && !icon.includes("/")) {
            return basePath + icon.replace(/\s+/g, "-") + ".svg";
        }
        if (entry.length > 0) {
            return basePath + entry.replace(/\s+/g, "-") + ".svg";
        }

        // Fallback semântico pelo resumo para notificações genéricas de sistema
        if (rawSummary.length > 0) {
            let summaryMatch = root.matchIconFile(rawSummary.toLowerCase(), fam);
            if (summaryMatch.length > 0) {
                return basePath + summaryMatch;
            }
        }

        if (isThemePath && rawIcon.length > 0) {
            return rawIcon;
        }

        return basePath + "preferences-system.svg";
    }

    function getAppGlyph(name, icon, summary): string {
        let n = ((name || "") + " " + (icon || "") + " " + (summary || "")).toLowerCase();
        if (n.includes("nvim") || n.includes("neovim") || n.includes("vim")) return "";
        if (n.includes("kitty") || n.includes("terminal") || n.includes("console") || n.includes("bash") || n.includes("zsh")) return "󰆍";
        if (n.includes("firefox")) return "󰈹";
        if (n.includes("chrome") || n.includes("chromium") || n.includes("browser")) return "󰊯";
        if (n.includes("telegram")) return "󰔧";
        if (n.includes("discord")) return "󰙯";
        if (n.includes("spotify") || n.includes("music")) return "󰓇";
        if (n.includes("dolphin") || n.includes("files") || n.includes("nautilus") || n.includes("thunar")) return "󰉋";
        if (n.includes("code") || n.includes("vsc")) return "󰨞";
        if (n.includes("steam")) return "󰓓";
        if (n.includes("git")) return "󰊢";
        if (n.includes("twingate") || n.includes("vpn") || n.includes("wireguard") || n.includes("openvpn")) return "";
        if (n.includes("timer") || n.includes("tarefa") || n.includes("task") || n.includes("alarm") || n.includes("cronometro") || n.includes("stopwatch")) return "󰔛";
        if (n.includes("screenshot") || n.includes("captura")) return "󰹑";
        if (n.includes("screenrecord") || n.includes("record") || n.includes("gravacao") || n.includes("gravação")) return "";
        if (n.includes("fumonitor") || n.includes("systemd") || n.includes("failed")) return "󰀦";
        if (n.includes("calendar") || n.includes("calendario") || n.includes("calendário")) return "󰃭";
        if (n.includes("bluetooth") || n.includes("bluez")) return "󰂯";
        if (n.includes("wifi") || n.includes("wi-fi") || n.includes("network") || n.includes("rede")) return "󰤨";
        if (n.includes("audio") || n.includes("volume") || n.includes("sound") || n.includes("som") || n.includes("pipewire")) return "󰕾";
        if (n.includes("battery") || n.includes("bateria")) return "󰁹";
        if (n.includes("power") || n.includes("energia")) return "";
        if (n.includes("package") || n.includes("update") || n.includes("apt")) return "󰏖";
        if (n.includes("settings") || n.includes("config") || n.includes("prefer") || n.includes("system")) return "󰒓";
        return "󰂚";
    }

    function resolveAttachedImage(notif): string {
        if (!notif) return "";

        if (notif.image && typeof notif.image === "string" && notif.image.length > 0) {
            let img = notif.image;
            if (img.startsWith("image://icon//")) {
                return "file:///" + img.slice(14);
            }
            if (img.startsWith("image://") || img.startsWith("file://")) {
                return img;
            }
            if (img.startsWith("/")) {
                return "file://" + img;
            }
            return img;
        }

        let hints = notif.hints || {};
        let p = hints["image-path"] || hints["image_path"] || hints["image-data"] || "";
        if (p && typeof p === "string" && p.length > 0) {
            if (p.startsWith("file://") || p.startsWith("image://")) return p;
            if (p.startsWith("/")) return "file://" + p;
            return p;
        }

        if (notif.appIcon && typeof notif.appIcon === "string") {
            let ic = notif.appIcon;
            let lower = ic.toLowerCase();
            if (lower.endsWith(".png") || lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".webp")) {
                if (!lower.includes("/usr/share/icons/")) {
                    if (ic.startsWith("file://")) return ic;
                    if (ic.startsWith("/")) return "file://" + ic;
                }
            }
        }

        return "";
    }

    function isTwingateNotification(item): bool {
        if (!item) return false;
        let haystack = (
            (item.appName ? String(item.appName) : "") + " "
            + (item.desktopEntry ? String(item.desktopEntry) : "") + " "
            + (item.appIcon ? String(item.appIcon) : "") + " "
            + (item.summary ? String(item.summary) : "")
        ).toLowerCase();
        return haystack.includes("twingate");
    }

    function isTwingateAuthNotification(item): bool {
        if (!root.isTwingateNotification(item)) return false;
        let acts = item.actions || [];
        for (let i = 0; i < acts.length; i++) {
            let act = acts[i];
            if (!act) continue;
            let id = String(act.identifier || "").toLowerCase();
            let txt = String(act.text || "").trim().toLowerCase();
            if (id === "default") continue;
            if (id === "open_url_action" || txt.includes("authenticate") || txt.includes("autenticar")) {
                return true;
            }
        }
        return false;
    }

    function isCriticalNotification(item): bool {
        if (!item) return false;
        return (item.urgency === 2 || String(item.urgency).toLowerCase() === "critical");
    }

    function isFinalTimerNotification(item): bool {
        if (!item) return false;
        if (item.isFinalTimer === true) return true;
        let h = item.hints || {};
        if (h["timer-final"] === "true" || h["timer-final"] === true || h["timer-final"] === 1) {
            return true;
        }
        let rawApp = item.appName ? String(item.appName).trim() : "";
        return root.isCriticalNotification(item) && (
            rawApp === "Timer de Tarefas" || rawApp === "Task Timer"
            || rawApp === "Timer Simples" || rawApp === "Simple Timer"
        );
    }

    function isAlarmNotification(item): bool {
        if (!item) return false;
        if (item.isAlarm === true) return true;
        let h = item.hints || {};
        if (h["alarm-final"] === "true" || h["alarm-final"] === true || h["alarm-final"] === 1) {
            return true;
        }
        let rawApp = item.appName ? String(item.appName).trim() : "";
        return (rawApp === "Alarme" || rawApp === "Alarm");
    }

    function getDisplayAppName(item): string {
        if (!item || !item.appName) return "";
        let raw = String(item.appName).trim();
        if (raw.length === 0 || raw.toLowerCase() === "notify-send") return "";
        return raw;
    }

    // ==============================================================
    // Rastreamento de Notificações D-Bus Vivas (Ações e Imagens)
    // ==============================================================
    function extractActionsMeta(notif): var {
        if (!notif || !notif.actions) return [];
        let list = [];
        for (let i = 0; i < notif.actions.length; i++) {
            let act = notif.actions[i];
            if (!act) continue;
            list.push({
                "identifier": String(act.identifier || ""),
                "text": String(act.text || "")
            });
        }
        return list;
    }

    function extractLocalFile(entry): string {
        if (!entry || !entry.image) return "";
        let img = String(entry.image).trim();
        let path = "";
        if (img.startsWith("file://")) {
            path = img.slice(7);
        } else if (img.startsWith("/")) {
            path = img;
        }
        if (path.length === 0) return "";
        let lower = path.toLowerCase();
        if (lower.includes("/usr/share/icons/") || lower.includes("/.local/share/icons/") || lower.includes("/usr/lib/")) {
            return "";
        }
        return path;
    }

    function syncEntryActionsFromLive(entryId, notif): void {
        if (!entryId || !notif || !root.history) return;
        let fresh = root.extractActionsMeta(notif);
        let updated = false;
        let nextHistory = [];
        for (let i = 0; i < root.history.length; i++) {
            let h = root.history[i];
            if (h && h.id === entryId) {
                let prevJson = JSON.stringify(h.actions || []);
                let freshJson = JSON.stringify(fresh);
                if (prevJson !== freshJson) {
                    let copy = Object.assign({}, h);
                    copy.actions = fresh;
                    nextHistory.push(copy);
                    updated = true;
                    continue;
                }
            }
            nextHistory.push(h);
        }
        if (updated) {
            root.history = nextHistory;
            root.saveHistory();
        }
    }

    function liveNotifObjectKey(notif): string {
        if (!notif) return "";
        return String(notif.id !== undefined ? notif.id : notif);
    }

    function registerLiveNotif(entryId, notif): void {
        if (!entryId || !notif) return;
        let nKey = root.liveNotifObjectKey(notif);
        let nextBindings = Object.assign({}, root.liveNotifBindings || {});
        let alreadyWatched = Boolean(nKey && nextBindings[nKey] !== undefined);
        if (nKey) {
            nextBindings[nKey] = entryId;
            root.liveNotifBindings = nextBindings;
        }

        if (!root.liveNotifs || root.liveNotifs[entryId] !== notif) {
            let next = Object.assign({}, root.liveNotifs || {});
            next[entryId] = notif;
            root.liveNotifs = next;
            root.liveRevision++;
        }

        if (alreadyWatched) return;

        try {
            notif.closed.connect(() => {
                if (nKey && root.liveNotifBindings && root.liveNotifBindings[nKey] !== undefined) {
                    let nextB = Object.assign({}, root.liveNotifBindings);
                    delete nextB[nKey];
                    root.liveNotifBindings = nextB;
                }
                let keys = Object.keys(root.liveNotifs || {});
                for (let i = 0; i < keys.length; i++) {
                    if (root.liveNotifs[keys[i]] === notif) {
                        root.unregisterLiveNotif(keys[i]);
                    }
                }
            });
            notif.actionsChanged.connect(() => {
                let targetId = (nKey && root.liveNotifBindings && root.liveNotifBindings[nKey])
                    ? root.liveNotifBindings[nKey]
                    : entryId;
                root.syncEntryActionsFromLive(targetId, notif);
                root.liveRevision++;
            });
        } catch (e) {}
    }

    function syncTrackedNotification(notif): bool {
        if (!notif || !root.history || root.history.length === 0) return false;
        let keys = Object.keys(root.liveNotifs || {});
        for (let i = 0; i < keys.length; i++) {
            if (root.liveNotifs[keys[i]] === notif) {
                return true;
            }
        }
        let nApp = notif.appName ? String(notif.appName).trim() : "";
        let nSum = notif.summary ? String(notif.summary).trim() : "";
        let nBody = notif.body ? String(notif.body).trim() : "";
        for (let j = 0; j < root.history.length; j++) {
            let h = root.history[j];
            if (!h) continue;
            if (root.liveNotifs && root.liveNotifs[h.id]) continue;
            if ((h.appName || "") === nApp && (h.summary || "") === nSum && (h.body || "") === nBody) {
                root.registerLiveNotif(h.id, notif);
                root.syncEntryActionsFromLive(h.id, notif);
                return true;
            }
        }
        return false;
    }

    function unregisterLiveNotif(entryId): void {
        if (!entryId || !root.liveNotifs || !root.liveNotifs[entryId]) return;
        let next = Object.assign({}, root.liveNotifs);
        delete next[entryId];
        root.liveNotifs = next;
        root.liveRevision++;
    }

    function dismissLiveNotif(entryId): void {
        if (!entryId || !root.liveNotifs) return;
        let n = root.liveNotifs[entryId];
        if (!n) return;
        root.unregisterLiveNotif(entryId);

        let keys = Object.keys(root.liveNotifs || {});
        for (let i = 0; i < keys.length; i++) {
            if (root.liveNotifs[keys[i]] === n) {
                return;
            }
        }
        try {
            n.dismiss();
        } catch (e) {}
    }

    function shouldKeepNotifAlive(notif): bool {
        if (!notif || !root.liveNotifs) return false;
        let isTrackedInHistory = false;
        let keys = Object.keys(root.liveNotifs);
        for (let i = 0; i < keys.length; i++) {
            if (root.liveNotifs[keys[i]] === notif) {
                isTrackedInHistory = true;
                break;
            }
        }
        if (!isTrackedInHistory) return false;

        let hasActs = Boolean(notif.actions && notif.actions.length > 0);
        let hasQsImg = Boolean(notif.image && typeof notif.image === "string" && notif.image.startsWith("image://qsimage"));
        return hasActs || hasQsImg;
    }

    function getLiveActions(entryOrId, _rev): var {
        let entry = (typeof entryOrId === "object" && entryOrId !== null) ? entryOrId : null;
        let entryId = entry ? entry.id : entryOrId;
        if (!entryId) return [];

        let n = root.liveNotifs ? root.liveNotifs[entryId] : null;
        if (n && n.actions && n.actions.length > 0) {
            let liveList = [];
            for (let i = 0; i < n.actions.length; i++) {
                let act = n.actions[i];
                if (!act) continue;
                liveList.push({
                    identifier: String(act.identifier || ""),
                    text: String(act.text || ""),
                    isLive: true
                });
            }
            return liveList;
        }

        if (!entry || !entry.actions || !Array.isArray(entry.actions) || entry.actions.length === 0) {
            return [];
        }

        // Fallback funcional para notificações de arquivo local (ex: capturas de tela/gravações após reload/restart)
        let localFile = root.extractLocalFile(entry);
        if (localFile.length === 0) return [];

        let fallbackList = [];
        for (let j = 0; j < entry.actions.length; j++) {
            let saved = entry.actions[j];
            if (!saved) continue;
            let sid = String(saved.identifier || "");
            if (sid === "default" || sid === "open" || sid === "open_dir") {
                fallbackList.push({
                    identifier: sid,
                    text: String(saved.text || ""),
                    isLive: false
                });
            }
        }
        return fallbackList;
    }

    function invokeAction(entryId, actionId): bool {
        if (!entryId) return false;
        let targetId = String(actionId || "");
        let n = root.liveNotifs ? root.liveNotifs[entryId] : null;

        if (n && n.actions) {
            for (let i = 0; i < n.actions.length; i++) {
                let act = n.actions[i];
                if (!act) continue;
                if (String(act.identifier || "") === targetId) {
                    try {
                        act.invoke();
                    } catch (e) {
                        return false;
                    }
                    if (!n.resident) {
                        root.dismissLiveNotif(entryId);
                    }
                    return true;
                }
            }
        }

        // Fallback para abertura direta de arquivo/pasta quando o processo original já encerrou
        let entry = null;
        for (let j = 0; j < root.history.length; j++) {
            if (root.history[j] && root.history[j].id === entryId) {
                entry = root.history[j];
                break;
            }
        }
        let localFile = root.extractLocalFile(entry);
        if (localFile.length === 0) return false;

        fallbackActionProc.running = false;
        if (targetId === "open_dir") {
            fallbackActionProc.command = ["sh", "-c", "dolphin --select \"$1\" 2>/dev/null || xdg-open \"$(dirname \"$1\")\" 2>/dev/null", "_", localFile];
        } else {
            fallbackActionProc.command = ["xdg-open", localFile];
        }
        fallbackActionProc.running = true;
        return true;
    }

    // Remove notificações anteriores do mesmo timer (identificado por timerId ou timerName)
    function removeByTimer(timerId, timerName): void {
        let tid = timerId ? String(timerId).trim() : "";
        let tname = timerName ? String(timerName).trim() : "";
        if (tid.length === 0 && tname.length === 0) return;

        let filtered = [];
        let changed = false;
        for (let i = 0; i < root.history.length; i++) {
            let h = root.history[i];
            if (!h) continue;
            let hId = h.timerId ? String(h.timerId).trim() : "";
            let hName = h.timerName ? String(h.timerName).trim() : "";
            let isSame = false;
            if (tid.length > 0 && hId.length > 0) {
                isSame = (hId === tid);
            } else if (tname.length > 0 && hName.length > 0) {
                isSame = (hName === tname);
            }
            if (isSame) {
                changed = true;
                root.dismissLiveNotif(h.id);
            } else {
                filtered.push(h);
            }
        }
        if (changed) {
            root.history = filtered;
            root.saveHistory();
        }
    }

    function updatePendingPopupFlags(target, clearPending, clearCritical): void {
        if (!target || !root.history || root.history.length === 0) return;

        let targetEntryId = "";
        if (typeof target === "string") {
            targetEntryId = target.trim();
        } else {
            if (target.id !== undefined && typeof target.id === "string") {
                targetEntryId = target.id.trim();
            }
            if (targetEntryId.length === 0 && root.liveNotifs) {
                let keys = Object.keys(root.liveNotifs);
                for (let k = 0; k < keys.length; k++) {
                    if (root.liveNotifs[keys[k]] === target) {
                        targetEntryId = keys[k];
                        break;
                    }
                }
            }
        }

        let tApp = (typeof target === "object" && target.appName) ? String(target.appName).trim() : "";
        let tSum = (typeof target === "object" && target.summary) ? String(target.summary).trim() : "";
        let tBody = (typeof target === "object" && target.body) ? String(target.body).trim() : "";

        let changed = false;
        let nextHistory = [];
        for (let i = 0; i < root.history.length; i++) {
            let h = root.history[i];
            if (!h) continue;
            let matched = (targetEntryId.length > 0 && h.id === targetEntryId)
                || (targetEntryId.length === 0
                    && (h.pendingCriticalPopup === true || h.pendingPopup === true)
                    && (h.appName || "") === tApp
                    && (h.summary || "") === tSum
                    && (h.body || "") === tBody);
            if (matched) {
                let nextPending = clearPending ? false : Boolean(h.pendingPopup);
                let nextCritical = clearCritical ? false : Boolean(h.pendingCriticalPopup);
                if (nextPending !== Boolean(h.pendingPopup) || nextCritical !== Boolean(h.pendingCriticalPopup)) {
                    let copy = Object.assign({}, h);
                    copy.pendingPopup = nextPending;
                    copy.pendingCriticalPopup = nextCritical;
                    nextHistory.push(copy);
                    changed = true;
                    continue;
                }
            }
            nextHistory.push(h);
        }
        if (changed) {
            root.history = nextHistory;
            root.saveHistory();
        }
    }

    // Marca qualquer notificação como já interagida pelo usuário (encerra reexibição como popup mantendo no histórico)
    function markCriticalInteracted(target): void {
        root.updatePendingPopupFlags(target, true, true);
    }

    // Marca notificação comum cujo temporizador expirou naturalmente (não volta em reinícios)
    function markNormalPopupCompleted(target): void {
        root.updatePendingPopupFlags(target, true, false);
    }

    // Limpa popups pendentes de notificações comuns ao abrir a central de notificações
    function clearPendingNormalPopups(): void {
        if (!root.history || root.history.length === 0) return;
        let changed = false;
        let nextHistory = [];
        for (let i = 0; i < root.history.length; i++) {
            let h = root.history[i];
            if (h && h.pendingPopup === true && h.pendingCriticalPopup !== true && !h.isFinalTimer && !h.isAlarm) {
                let copy = Object.assign({}, h);
                copy.pendingPopup = false;
                nextHistory.push(copy);
                changed = true;
            } else {
                nextHistory.push(h);
            }
        }
        if (changed) {
            root.history = nextHistory;
            root.saveHistory();
        }
    }

    // Adiciona uma notificação ao histórico (mais recente no topo, substituindo alerta anterior do mesmo timer)
    function addNotification(item, liveNotif): void {
        if (!item) return;

        let tid = item.timerId ? String(item.timerId).trim() : "";
        let tname = item.timerName ? String(item.timerName).trim() : "";
        let entryId = "notif_" + Date.now() + "_" + Math.floor(Math.random() * 100000);
        let savedActions = (item.actions && Array.isArray(item.actions))
            ? item.actions
            : root.extractActionsMeta(liveNotif);
        let effUrgency = (item.urgency !== undefined) ? Number(item.urgency) : 1;
        let isCriticalUrgency = (effUrgency === 2 || Boolean(item.pendingCriticalPopup));
        let effExpireTimeout = (item.expireTimeout !== undefined) ? Number(item.expireTimeout) : -1;

        let entry = {
            "id": entryId,
            "appName": item.appName ? String(item.appName).trim() : "",
            "appIcon": item.appIcon ? String(item.appIcon).trim() : "",
            "desktopEntry": item.desktopEntry ? String(item.desktopEntry).trim() : "",
            "summary": item.summary ? String(item.summary).trim() : "",
            "body": item.body ? String(item.body).trim() : "",
            "image": item.image ? String(item.image).trim() : "",
            "urgency": effUrgency,
            "expireTimeout": effExpireTimeout,
            "pendingCriticalPopup": isCriticalUrgency,
            "pendingPopup": Boolean(item.pendingPopup),
            "timerId": tid,
            "timerName": tname,
            "isFinalTimer": Boolean(item.isFinalTimer),
            "isAlarm": Boolean(item.isAlarm),
            "alarmId": item.alarmId ? String(item.alarmId).trim() : "",
            "actions": savedActions,
            "timestamp": item.timestamp ? Number(item.timestamp) : Date.now()
        };

        let baseHistory = root.history;
        if (tid.length > 0 || tname.length > 0) {
            let filtered = [];
            for (let i = 0; i < baseHistory.length; i++) {
                let h = baseHistory[i];
                if (!h) continue;
                let hId = h.timerId ? String(h.timerId).trim() : "";
                let hName = h.timerName ? String(h.timerName).trim() : "";
                let isSame = false;
                if (tid.length > 0 && hId.length > 0) {
                    isSame = (hId === tid);
                } else if (tname.length > 0 && hName.length > 0) {
                    isSame = (hName === tname);
                }
                if (isSame) {
                    root.dismissLiveNotif(h.id);
                } else {
                    filtered.push(h);
                }
            }
            baseHistory = filtered;
        }

        let list = [entry].concat(baseHistory);
        // Limite máximo de 50 notificações no histórico
        if (list.length > 50) {
            let evicted = list.slice(50);
            for (let j = 0; j < evicted.length; j++) {
                if (evicted[j]) root.dismissLiveNotif(evicted[j].id);
            }
            list = list.slice(0, 50);
        }
        if (liveNotif) {
            root.registerLiveNotif(entryId, liveNotif);
        }
        root.history = list;
        if (WidgetManager.isScreenLocked && !root.isDndEnabled) {
            let nextIds = [entryId].concat(root.lockSessionNotifIds || []).slice(0, 50);
            root.lockSessionNotifIds = nextIds;
            root.lockNotificationArrived();
        }
        root.saveHistory();
    }

    // Busca uma notificação no histórico pelo ID
    function findById(id): var {
        if (!id || !root.history) return null;
        for (let i = 0; i < root.history.length; i++) {
            if (root.history[i] && root.history[i].id === id) {
                return root.history[i];
            }
        }
        return null;
    }

    // Remove permanentemente uma notificação específica pelo ID
    function removeNotification(id): void {
        if (!id) return;
        root.dismissLiveNotif(id);
        let filtered = [];
        for (let i = 0; i < root.history.length; i++) {
            if (root.history[i].id !== id) {
                filtered.push(root.history[i]);
            }
        }
        root.history = filtered;
        root.saveHistory();
    }

    // Limpa todas as notificações do histórico
    function clearAll(): void {
        for (let i = 0; i < root.history.length; i++) {
            if (root.history[i]) {
                root.dismissLiveNotif(root.history[i].id);
            }
        }
        root.history = [];
        root.saveHistory();
    }
}
