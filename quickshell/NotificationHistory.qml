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
    property var liveKeyToEntryId: ({})
    property var preLoadPendingAdds: []
    readonly property real bootTimestampMs: Date.now()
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
                root.flushPreLoadBuffer();
                root.isLoaded = true;
            }
        }

        onExited: (exitCode, status) => {
            if (!root.isLoaded) {
                root.flushPreLoadBuffer();
                root.isLoaded = true;
            }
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

    // Fila leve para descarte D-Bus diferido (garante que o app receba ActionInvoked antes de NotificationClosed)
    property var pendingDelayedDismissIds: []
    property var delayedDismissTimer: Timer {
        interval: 350
        repeat: false
        onTriggered: {
            let queue = root.pendingDelayedDismissIds || [];
            root.pendingDelayedDismissIds = [];
            for (let i = 0; i < queue.length; i++) {
                root.dismissLiveNotif(queue[i]);
            }
        }
    }

    // Consulta janelas do Hyprland via qs-windows (C) para focar/trazer à frente ou lançar o aplicativo ao clicar em Abrir
    property var pendingFocusCtx: null
    property string windowQueryRaw: ""
    property var appWindowQueryProc: Process {
        command: [Theme.binDir + "/qs-windows", "list"]
        stdout: SplitParser {
            splitMarker: ""
            onRead: data => {
                root.windowQueryRaw += (data || "");
            }
        }
        onExited: {
            let raw = (root.windowQueryRaw || "").trim();
            root.windowQueryRaw = "";
            let ctx = root.pendingFocusCtx;
            root.pendingFocusCtx = null;
            if (!ctx) return;
            root.executeAppFocusOrLaunch(ctx, raw);
        }
    }
    property var focusDispatchProc: Process {
        id: focusDispatchProc
    }
    property var appLaunchProc: Process {
        id: appLaunchProc
    }

    function scheduleDelayedDismiss(entryId): void {
        if (!entryId) return;
        let q = (root.pendingDelayedDismissIds || []).slice();
        if (q.indexOf(entryId) === -1) {
            q.push(entryId);
            root.pendingDelayedDismissIds = q;
        }
        delayedDismissTimer.restart();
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
    function isSystemIconUrl(rawValue): bool {
        if (!rawValue || typeof rawValue !== "string") return false;
        let v = rawValue.trim();
        if (v.length === 0) return false;
        let low = v.toLowerCase();
        if (low.startsWith("image://icon/")) return true;
        if (low.includes("/usr/share/icons/") || low.includes("/.local/share/icons/") || low.includes("/usr/share/pixmaps/")) {
            return true;
        }
        let hasExt = low.endsWith(".png") || low.endsWith(".jpg") || low.endsWith(".jpeg") || low.endsWith(".webp") || low.endsWith(".svg");
        if (!v.includes("/") && !v.startsWith("image://") && !v.startsWith("file://") && !hasExt) {
            return true;
        }
        return false;
    }

    function extractIconHintFromImage(notif): string {
        if (!notif) return "";
        let candidates = [];
        if (notif.image && typeof notif.image === "string") candidates.push(notif.image);
        let hints = notif.hints || {};
        if (hints["image-path"] && typeof hints["image-path"] === "string") candidates.push(hints["image-path"]);
        if (hints["image_path"] && typeof hints["image_path"] === "string") candidates.push(hints["image_path"]);

        for (let i = 0; i < candidates.length; i++) {
            let raw = String(candidates[i] || "").trim();
            if (raw.length === 0) continue;
            if (raw.startsWith("image://icon//")) {
                return raw.slice(13);
            }
            if (raw.startsWith("image://icon/")) {
                return raw.slice(13);
            }
            if (root.isSystemIconUrl(raw)) {
                return raw;
            }
        }
        return "";
    }

    function matchBuiltinVectorIcon(haystack): string {
        let h = String(haystack || "").toLowerCase();
        if (h.length === 0) return "";

        if (h.includes("battery-empty") || h.includes("battery-000") || h.includes("battery-missing")
                || h.includes("battery-critical") || h.includes("critical battery") || h.includes("bateria crítica")) {
            return String(Qt.resolvedUrl("assets/icons/battery-empty.svg"));
        }
        if (h.includes("battery-low") || h.includes("battery-010") || h.includes("battery low") || h.includes("bateria fraca")) {
            return String(Qt.resolvedUrl("assets/icons/battery-low.svg"));
        }
        if (h.includes("battery-good") || h.includes("battery-full") || h.includes("battery-charged") || h.includes("battery-charging")) {
            return String(Qt.resolvedUrl("assets/icons/battery-good.svg"));
        }
        if (h.includes("battery-caution") || h.includes("battery-020") || h.includes("battery-030")
                || h.includes("battery") || h.includes("bateria")) {
            return String(Qt.resolvedUrl("assets/icons/battery-caution.svg"));
        }
        if (h.includes("dialog-error") || h.includes("system-error") || h.includes("script-error")
                || h.includes("network-error") || h.includes("security-low") || h.includes("fumonitor")
                || h.includes("failed unit") || h === "error" || h.endsWith("/error.svg")) {
            return String(Qt.resolvedUrl("assets/icons/notif-error.svg"));
        }
        if (h.includes("dialog-warning") || h.includes("gnome-warning") || h.includes("state-warning")
                || h.includes("emblem-important") || h.includes("security-medium")
                || h.includes("warning") || h.includes("caution") || h.includes("alert") || h.includes("alerta") || h.includes("aviso")) {
            return String(Qt.resolvedUrl("assets/icons/notif-warning.svg"));
        }
        if (h.includes("dialog-information") || h.includes("help-about") || h === "info" || h === "dialog-info") {
            return String(Qt.resolvedUrl("assets/icons/notif-info.svg"));
        }
        return "";
    }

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
            [["calendar", "calendario", "calendário", "office-calendar", "agenda"], "office-calendar.svg"],
            [["audio", "volume", "sound", "som", "pipewire", "pulse", "pavucontrol", "kmix"], "multimedia-volume-control.svg"],
            [["wifi", "wi-fi", "network", "rede", "nm-applet"], "preferences-system-network.svg"],
            [["bluetooth", "bluez"], (fam === "papirus") ? "blueman.svg" : "bluetooth.svg"],
            [["power", "energia"], (fam === "slot" && !Theme.isDark) ? "preferences-system.svg" : "preferences-system-power.svg"],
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
        let imgIconHint = root.extractIconHintFromImage(notif);

        let isThemePath = rawIcon.includes(Theme.iconsDir);
        let lowerIcon = rawIcon.toLowerCase();
        let isRasterThumb = (lowerIcon.endsWith(".png") || lowerIcon.endsWith(".jpg")
            || lowerIcon.endsWith(".jpeg") || lowerIcon.endsWith(".webp")) && !isThemePath;

        // Prioriza ícones vetoriais internos para bateria e alertas (evita usar status/16 rasterizado ou expandido)
        let explicitHint = ((isThemePath ? "" : lowerIcon) + " " + imgIconHint.toLowerCase()).trim();
        let vecFromHint = root.matchBuiltinVectorIcon(explicitHint);
        if (vecFromHint.length > 0) {
            return vecFromHint;
        }

        if (!isThemePath && !isRasterThumb && (rawIcon.startsWith("file://") || (rawIcon.startsWith("image://") && !rawIcon.startsWith("image://icon/")))) {
            return rawIcon;
        }
        if (!isThemePath && !isRasterThumb && rawIcon.startsWith("/") && !root.isSystemIconUrl(rawIcon)) {
            return "file://" + rawIcon;
        }

        let app = rawApp.toLowerCase();
        let icon = isThemePath ? "" : lowerIcon;
        let entry = rawEntry.toLowerCase();
        let imgIconLow = imgIconHint.toLowerCase();
        let primaryHaystack = app + " " + icon + " " + entry + " " + imgIconLow;

        if (primaryHaystack.includes("transmission")) {
            return "file:///usr/share/icons/hicolor/scalable/apps/transmission-qt.svg";
        }

        let matched = root.matchIconFile(primaryHaystack, fam);
        if (matched.length > 0) {
            return basePath + matched;
        }

        let vecFromApp = root.matchBuiltinVectorIcon(primaryHaystack);
        if (vecFromApp.length > 0) {
            return vecFromApp;
        }

        let cleanName = (icon.length > 0 && icon !== "notify-send" && !isRasterThumb && !icon.includes("/"))
            ? icon
            : ((!imgIconLow.includes("/") && !imgIconLow.endsWith(".png")) ? imgIconLow : "");
        if (cleanName.length > 0) {
            return basePath + cleanName.replace(/\s+/g, "-") + ".svg";
        }
        if (entry.length > 0) {
            return basePath + entry.replace(/\s+/g, "-") + ".svg";
        }

        // Fallback semântico pelo resumo para notificações genéricas de sistema
        if (rawSummary.length > 0) {
            let summaryLow = rawSummary.toLowerCase();
            let summaryVec = root.matchBuiltinVectorIcon(summaryLow);
            if (summaryVec.length > 0) {
                return summaryVec;
            }
            let summaryMatch = root.matchIconFile(summaryLow, fam);
            if (summaryMatch.length > 0) {
                return basePath + summaryMatch;
            }
        }

        if (isThemePath && rawIcon.length > 0) {
            return rawIcon;
        }

        if (root.isCriticalNotification(notif)) {
            return String(Qt.resolvedUrl("assets/icons/notif-warning.svg"));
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
            let img = notif.image.trim();
            if (!root.isSystemIconUrl(img)) {
                if (img.startsWith("image://") || img.startsWith("file://")) {
                    return img;
                }
                if (img.startsWith("/")) {
                    return "file://" + img;
                }
                if (img.includes("/")) {
                    return img;
                }
            }
        }

        let hints = notif.hints || {};
        let p = hints["image-path"] || hints["image_path"] || hints["image-data"] || "";
        if (p && typeof p === "string" && p.length > 0) {
            let pt = p.trim();
            if (!root.isSystemIconUrl(pt)) {
                if (pt.startsWith("file://") || pt.startsWith("image://")) return pt;
                if (pt.startsWith("/")) return "file://" + pt;
                if (pt.includes("/")) return pt;
            }
        }

        if (notif.appIcon && typeof notif.appIcon === "string") {
            let ic = notif.appIcon.trim();
            let lower = ic.toLowerCase();
            if ((lower.endsWith(".png") || lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".webp"))
                    && !root.isSystemIconUrl(ic)) {
                if (ic.startsWith("file://")) return ic;
                if (ic.startsWith("/")) return "file://" + ic;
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
            + (item.summary ? String(item.summary) : "") + " "
            + (item.body ? String(item.body) : "")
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
            if (id === "open_url_action" || id === "open_url"
                    || txt.includes("authenticate") || txt.includes("autenticar")
                    || txt.includes("sign in") || txt.includes("log in")) {
                return true;
            }
        }
        let textBlob = (
            (item.summary ? String(item.summary) : "") + " "
            + (item.body ? String(item.body) : "")
        ).toLowerCase();
        if (textBlob.includes("authentication completed")
                || textBlob.includes("authentication succeeded")
                || textBlob.includes("autenticação concluída")) {
            return false;
        }
        return textBlob.includes("authenticate")
            || textBlob.includes("authentication")
            || textBlob.includes("autenticar")
            || textBlob.includes("autenticação")
            || textBlob.includes("sign in")
            || textBlob.includes("signing in")
            || textBlob.includes("log in")
            || textBlob.includes("re-authenticate")
            || textBlob.includes("reauthenticate");
    }

    function isCriticalNotification(item): bool {
        if (!item) return false;
        return (item.urgency === 2
            || String(item.urgency).toLowerCase() === "critical"
            || root.isTwingateAuthNotification(item));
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

            let nextPersist = Object.assign({}, root.liveKeyToEntryId || {});
            nextPersist[nKey] = entryId;
            let pKeys = Object.keys(nextPersist);
            if (pKeys.length > 100) {
                delete nextPersist[pKeys[0]];
            }
            root.liveKeyToEntryId = nextPersist;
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

    function entryIdForLiveNotif(notif): string {
        if (!notif) return "";
        if (typeof notif === "string") return notif;
        if (notif.id !== undefined && typeof notif.id === "string" && notif.id.startsWith("notif_")) {
            return notif.id;
        }
        let nKey = root.liveNotifObjectKey(notif);
        if (nKey && root.liveNotifBindings && root.liveNotifBindings[nKey]) {
            return String(root.liveNotifBindings[nKey]);
        }
        if (nKey && root.liveKeyToEntryId && root.liveKeyToEntryId[nKey]) {
            return String(root.liveKeyToEntryId[nKey]);
        }
        let keys = Object.keys(root.liveNotifs || {});
        for (let i = 0; i < keys.length; i++) {
            if (root.liveNotifs[keys[i]] === notif) {
                return keys[i];
            }
        }
        let nApp = notif.appName ? String(notif.appName).trim() : "";
        let nSum = notif.summary ? String(notif.summary).trim() : "";
        let nBody = notif.body ? String(notif.body).trim() : "";
        let hist = root.history || [];
        for (let j = 0; j < hist.length; j++) {
            let h = hist[j];
            if (!h) continue;
            if ((h.appName || "") === nApp && (h.summary || "") === nSum && (h.body || "") === nBody) {
                return String(h.id || "");
            }
        }
        return "";
    }

    function shouldShowLivePopup(notif): bool {
        if (!notif) return false;
        let eid = root.entryIdForLiveNotif(notif);
        if (eid.length > 0) {
            let entry = root.findById(eid);
            if (entry) {
                return entry.pendingPopup === true || entry.pendingCriticalPopup === true;
            }
        }
        // Fallback por conteúdo caso ainda esteja em fase de vínculo no reload
        let nApp = notif.appName ? String(notif.appName).trim() : "";
        let nSum = notif.summary ? String(notif.summary).trim() : "";
        let nBody = notif.body ? String(notif.body).trim() : "";
        let hist = root.history || [];
        for (let i = 0; i < hist.length; i++) {
            let h = hist[i];
            if (!h) continue;
            if ((h.appName || "") === nApp && (h.summary || "") === nSum && (h.body || "") === nBody) {
                return h.pendingPopup === true || h.pendingCriticalPopup === true;
            }
        }
        return true;
    }

    function isLiveNotifDismissedPopup(notif): bool {
        return !root.shouldShowLivePopup(notif);
    }

    function flushPreLoadBuffer(): void {
        let buf = root.preLoadPendingAdds || [];
        if (buf.length === 0) return;
        root.preLoadPendingAdds = [];
        for (let i = 0; i < buf.length; i++) {
            let pkg = buf[i];
            if (pkg) {
                root.mergeLoadedOrReplayNotification(pkg.item, pkg.liveNotif);
            }
        }
    }

    function syncTrackedNotification(notif): bool {
        if (!notif || !root.history || root.history.length === 0) return false;
        let keys = Object.keys(root.liveNotifs || {});
        for (let i = 0; i < keys.length; i++) {
            if (root.liveNotifs[keys[i]] === notif) {
                return true;
            }
        }
        let existingId = root.entryIdForLiveNotif(notif);
        if (existingId.length > 0 && root.findById(existingId)) {
            root.registerLiveNotif(existingId, notif);
            root.syncEntryActionsFromLive(existingId, notif);
            return true;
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

        // Fallback funcional para arquivo local (capturas/gravações) ou reabertura/foco de aplicativo após reload
        let localFile = root.extractLocalFile(entry);
        let hasAppHint = (root.getDisplayAppName(entry).length > 0) || Boolean(entry.desktopEntry && String(entry.desktopEntry).trim().length > 0);
        if (localFile.length === 0 && !hasAppHint) return [];

        let fallbackList = [];
        for (let j = 0; j < entry.actions.length; j++) {
            let saved = entry.actions[j];
            if (!saved) continue;
            let sid = String(saved.identifier || "");
            let stxt = String(saved.text || "");
            if (localFile.length > 0) {
                if (sid === "default" || sid === "open" || sid === "open_dir") {
                    fallbackList.push({
                        identifier: sid,
                        text: stxt,
                        isLive: false
                    });
                }
            } else if (root.isOpenLikeAction(sid, stxt)) {
                fallbackList.push({
                    identifier: sid,
                    text: stxt,
                    isLive: false
                });
            }
        }
        return fallbackList;
    }

    function isOpenLikeAction(actionId, actionText): bool {
        let aid = String(actionId || "").trim().toLowerCase();
        let txt = String(actionText || "").trim().toLowerCase();
        if (aid === "open_url_action" || aid === "close" || aid === "dismiss" || aid === "cancel") {
            return false;
        }
        if (aid === "default" || aid === "open" || aid === "open-app" || aid === "open_app"
                || aid === "view" || aid === "show" || aid === "activate" || aid === "focus"
                || aid === "reply") {
            return true;
        }
        return (txt === "open" || txt === "abrir" || txt === "view" || txt === "ver"
            || txt === "show" || txt === "mostrar" || txt.startsWith("open ") || txt.startsWith("abrir "));
    }

    function buildAppSearchTokens(ctx): var {
        let tokens = [];
        function addTok(s) {
            let clean = String(s || "").trim().toLowerCase();
            if (clean.length < 2) return;
            if (tokens.indexOf(clean) === -1) tokens.push(clean);
            let parts = clean.split(/[\s._\-\/]+/);
            for (let i = 0; i < parts.length; i++) {
                let p = parts[i];
                if (p.length >= 3 && p !== "org" && p !== "com" && p !== "net" && p !== "desktop" && p !== "app" && p !== "qt" && p !== "gtk") {
                    if (tokens.indexOf(p) === -1) tokens.push(p);
                }
            }
        }

        addTok(ctx.desktopEntry);
        addTok(ctx.appName);
        if (ctx.appIcon && !String(ctx.appIcon).includes("/")) addTok(ctx.appIcon);

        let haystack = (String(ctx.appName || "") + " " + String(ctx.desktopEntry || "") + " " + String(ctx.appIcon || "")).toLowerCase();
        let aliases = {
            "chrome": ["google-chrome", "chromium", "chrome"],
            "google-chrome": ["google-chrome", "chromium", "chrome"],
            "chromium": ["chromium", "google-chrome"],
            "firefox": ["firefox", "librewolf", "navigator"],
            "vscode": ["code", "code-oss", "vscodium"],
            "code": ["code", "code-oss", "vscodium"],
            "telegram": ["telegram", "telegramdesktop", "org.telegram.desktop"],
            "discord": ["discord", "vesktop", "armcord"],
            "spotify": ["spotify"],
            "dolphin": ["dolphin", "org.kde.dolphin"],
            "kitty": ["kitty"],
            "slack": ["slack"],
            "steam": ["steam", "steamwebhelper"],
            "thunderbird": ["thunderbird"],
            "transmission": ["transmission", "transmission-qt", "transmission-gtk"],
            "obs": ["obs", "com.obsproject.studio"]
        };
        let aliasKeys = Object.keys(aliases);
        for (let k = 0; k < aliasKeys.length; k++) {
            if (haystack.includes(aliasKeys[k])) {
                let arr = aliases[aliasKeys[k]];
                for (let m = 0; m < arr.length; m++) {
                    if (tokens.indexOf(arr[m]) === -1) tokens.push(arr[m]);
                }
            }
        }
        return tokens;
    }

    function executeAppFocusOrLaunch(ctx, windowsJsonRaw): void {
        let windows = [];
        try {
            if (windowsJsonRaw && windowsJsonRaw.length > 0) {
                let parsed = JSON.parse(windowsJsonRaw);
                if (parsed && Array.isArray(parsed.windows)) {
                    windows = parsed.windows;
                }
            }
        } catch (e) {}

        let tokens = root.buildAppSearchTokens(ctx);
        let sumLower = String(ctx.summary || "").trim().toLowerCase();
        let bestAddr = "";
        let bestScore = 0;

        for (let i = 0; i < windows.length; i++) {
            let w = windows[i];
            if (!w || !w.address) continue;
            let cls = String(w["class"] || "").toLowerCase();
            let initCls = String(w.initialClass || "").toLowerCase();
            let title = String(w.title || "").toLowerCase();
            let score = 0;

            for (let t = 0; t < tokens.length; t++) {
                let tok = tokens[t];
                if (cls === tok || initCls === tok) {
                    score = Math.max(score, 100);
                } else if (cls.includes(tok) || initCls.includes(tok)) {
                    score = Math.max(score, 65);
                } else if (title.includes(tok)) {
                    score = Math.max(score, 35);
                }
            }

            if (score > 0 && sumLower.length >= 3 && title.includes(sumLower)) {
                score += 40;
            }
            if (score > 0 && !w.isMinimized) {
                score += 5;
            }

            if (score > bestScore) {
                bestScore = score;
                bestAddr = String(w.address);
            }
        }

        if (bestAddr.length > 0 && bestScore >= 35) {
            focusDispatchProc.running = false;
            focusDispatchProc.command = [Theme.binDir + "/qs-windows", "focus", bestAddr];
            focusDispatchProc.running = true;
            return;
        }

        // Se não há janela aberta, tenta lançar o .desktop ou binário correspondente em segundo plano
        let candidates = [];
        if (ctx.desktopEntry) {
            candidates.push(String(ctx.desktopEntry).trim());
        }
        for (let j = 0; j < tokens.length; j++) {
            if (candidates.indexOf(tokens[j]) === -1) candidates.push(tokens[j]);
        }
        if (candidates.length === 0) return;

        let launchArgs = [candidates[0]];
        let desktopTry = "";
        for (let c = 0; c < candidates.length; c++) {
            let cid = candidates[c].replace(/[^a-zA-Z0-9._-]/g, "");
            if (cid.length === 0) continue;
            desktopTry += "gtk-launch \"" + cid + "\" >/dev/null 2>&1 && exit 0; ";
        }
        let cmdTry = "";
        if (candidates.length > 0) {
            let bin = candidates[0].replace(/[^a-zA-Z0-9._-]/g, "");
            if (bin.length > 0) {
                cmdTry = "if command -v \"" + bin + "\" >/dev/null 2>&1; then setsid -f \"" + bin + "\" >/dev/null 2>&1; fi";
            }
        }
        appLaunchProc.running = false;
        appLaunchProc.command = ["sh", "-c", desktopTry + cmdTry];
        appLaunchProc.running = true;
    }

    function focusOrLaunchApp(notifOrEntry): void {
        if (!notifOrEntry) return;
        let rawApp = notifOrEntry.appName ? String(notifOrEntry.appName).trim() : "";
        let rawEntry = notifOrEntry.desktopEntry ? String(notifOrEntry.desktopEntry).trim() : "";
        let rawIcon = notifOrEntry.appIcon ? String(notifOrEntry.appIcon).trim() : "";
        let rawSum = notifOrEntry.summary ? String(notifOrEntry.summary).trim() : "";
        if (rawApp.toLowerCase() === "notify-send") rawApp = "";
        if (rawApp.length === 0 && rawEntry.length === 0 && rawIcon.length === 0) return;

        root.pendingFocusCtx = {
            "appName": rawApp,
            "desktopEntry": rawEntry,
            "appIcon": rawIcon,
            "summary": rawSum
        };
        root.windowQueryRaw = "";
        appWindowQueryProc.running = false;
        appWindowQueryProc.running = true;
    }

    function invokeNotificationAction(notifOrEntry, actionId, actionText): bool {
        if (!notifOrEntry) return false;
        let targetId = String(actionId || "");
        let entryId = "";
        let liveNotif = null;
        let entry = null;

        if (typeof notifOrEntry === "string") {
            entryId = notifOrEntry;
            entry = root.findById(entryId);
            liveNotif = root.liveNotifs ? root.liveNotifs[entryId] : null;
        } else if (typeof notifOrEntry.dismiss === "function") {
            liveNotif = notifOrEntry;
            entryId = root.entryIdForLiveNotif(liveNotif);
            entry = entryId.length > 0 ? root.findById(entryId) : null;
        } else {
            entry = notifOrEntry;
            entryId = entry.id ? String(entry.id) : "";
            liveNotif = (entryId.length > 0 && root.liveNotifs) ? root.liveNotifs[entryId] : null;
        }

        let invokedLive = false;
        if (liveNotif && liveNotif.actions) {
            for (let i = 0; i < liveNotif.actions.length; i++) {
                let act = liveNotif.actions[i];
                if (!act) continue;
                if (String(act.identifier || "") === targetId) {
                    try {
                        act.invoke();
                        invokedLive = true;
                    } catch (e) {}
                    if (invokedLive && !liveNotif.resident && entryId.length > 0) {
                        root.scheduleDelayedDismiss(entryId);
                    }
                    break;
                }
            }
        }

        // Marca interação após capturar/executar a ação viva para não destruir delegates de popup antes do invoke()
        root.markCriticalInteracted(entryId.length > 0 ? entryId : notifOrEntry);

        let localFile = root.extractLocalFile(entry || notifOrEntry);
        if (localFile.length > 0) {
            if (!invokedLive) {
                fallbackActionProc.running = false;
                if (targetId === "open_dir") {
                    fallbackActionProc.command = ["sh", "-c", "dolphin --select \"$1\" 2>/dev/null || xdg-open \"$(dirname \"$1\")\" 2>/dev/null", "_", localFile];
                } else {
                    fallbackActionProc.command = ["xdg-open", localFile];
                }
                fallbackActionProc.running = true;
                return true;
            }
            return true;
        }

        if (root.isOpenLikeAction(targetId, actionText)) {
            root.focusOrLaunchApp(entry || liveNotif || notifOrEntry);
            return true;
        }
        return invokedLive;
    }

    function invokeAction(entryId, actionId): bool {
        return root.invokeNotificationAction(entryId, actionId, "");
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
            if (targetEntryId.length === 0) {
                targetEntryId = root.entryIdForLiveNotif(target);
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

    function mergeLoadedOrReplayNotification(item, liveNotif): void {
        if (!item) return;

        // 1. Se o objeto liveNotif já está ligado a um registro existente, atualiza em vigor (ex: Twingate escalado para crítico/novo texto) sem duplicar
        let existingId = liveNotif ? root.entryIdForLiveNotif(liveNotif) : "";
        let existingEntry = (existingId.length > 0) ? root.findById(existingId) : null;
        if (existingEntry) {
            root.registerLiveNotif(existingId, liveNotif);
            let nextUrg = (item.urgency !== undefined) ? Number(item.urgency) : existingEntry.urgency;
            let nextCrit = (nextUrg === 2 || Boolean(item.pendingCriticalPopup) || root.isTwingateAuthNotification(item));
            if (nextCrit) nextUrg = 2;
            let nextSum = (item.summary !== undefined) ? String(item.summary).trim() : (existingEntry.summary || "");
            let nextBody = (item.body !== undefined) ? String(item.body).trim() : (existingEntry.body || "");
            let nextIcon = (item.appIcon !== undefined && String(item.appIcon).trim().length > 0)
                ? String(item.appIcon).trim()
                : (existingEntry.appIcon || "");
            let nextActs = (item.actions && Array.isArray(item.actions))
                ? item.actions
                : root.extractActionsMeta(liveNotif);
            let nextPendingPopup = (item.pendingPopup !== undefined) ? Boolean(item.pendingPopup) : Boolean(existingEntry.pendingPopup);

            let changedExisting = (existingEntry.urgency !== nextUrg)
                || (Boolean(existingEntry.pendingCriticalPopup) !== nextCrit)
                || (Boolean(existingEntry.pendingPopup) !== nextPendingPopup)
                || ((existingEntry.summary || "") !== nextSum)
                || ((existingEntry.body || "") !== nextBody)
                || ((existingEntry.appIcon || "") !== nextIcon)
                || (JSON.stringify(existingEntry.actions || []) !== JSON.stringify(nextActs || []));

            if (changedExisting) {
                let updatedHistory = [];
                for (let u = 0; u < root.history.length; u++) {
                    let h = root.history[u];
                    if (h && h.id === existingId) {
                        let copy = Object.assign({}, h);
                        copy.urgency = nextUrg;
                        copy.pendingCriticalPopup = nextCrit;
                        copy.pendingPopup = nextPendingPopup;
                        copy.summary = nextSum;
                        copy.body = nextBody;
                        copy.appIcon = nextIcon;
                        copy.actions = nextActs;
                        if (nextCrit) {
                            copy.timestamp = Date.now();
                        }
                        updatedHistory.push(copy);
                    } else {
                        updatedHistory.push(h);
                    }
                }
                root.history = updatedHistory;
                root.saveHistory();
            }
            return;
        }

        let tid = item.timerId ? String(item.timerId).trim() : "";
        let tname = item.timerName ? String(item.timerName).trim() : "";
        let nApp = item.appName ? String(item.appName).trim() : "";
        let nSum = item.summary ? String(item.summary).trim() : "";
        let nBody = item.body ? String(item.body).trim() : "";

        // 2. Durante boot/reload (keepOnReload), vincula replay D-Bus ao registro salvo sem criar cópia nem ressuscitar popup já fechado
        let withinBootReplay = (Date.now() - root.bootTimestampMs) < 3500;
        if (liveNotif && withinBootReplay && root.history && root.history.length > 0) {
            for (let k = 0; k < Math.min(25, root.history.length); k++) {
                let h = root.history[k];
                if (!h) continue;
                if ((h.appName || "") === nApp && (h.summary || "") === nSum && (h.body || "") === nBody) {
                    if (!root.liveNotifs || !root.liveNotifs[h.id]) {
                        root.registerLiveNotif(h.id, liveNotif);
                        root.syncEntryActionsFromLive(h.id, liveNotif);
                        return;
                    }
                }
            }
        }

        let entryId = "notif_" + Date.now() + "_" + Math.floor(Math.random() * 100000);
        let savedActions = (item.actions && Array.isArray(item.actions))
            ? item.actions
            : root.extractActionsMeta(liveNotif);
        let effUrgency = (item.urgency !== undefined) ? Number(item.urgency) : 1;
        let isCriticalUrgency = (effUrgency === 2 || Boolean(item.pendingCriticalPopup) || root.isTwingateAuthNotification(item));
        if (isCriticalUrgency) {
            effUrgency = 2;
        }
        let effExpireTimeout = (item.expireTimeout !== undefined) ? Number(item.expireTimeout) : -1;

        let entry = {
            "id": entryId,
            "appName": nApp,
            "appIcon": item.appIcon ? String(item.appIcon).trim() : "",
            "desktopEntry": item.desktopEntry ? String(item.desktopEntry).trim() : "",
            "summary": nSum,
            "body": nBody,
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

    // Adiciona uma notificação ao histórico (aguarda loaderProc se o cache ainda estiver carregando)
    function addNotification(item, liveNotif): void {
        if (!item) return;
        if (!root.isLoaded) {
            let nextBuf = (root.preLoadPendingAdds || []).slice();
            nextBuf.push({ "item": item, "liveNotif": liveNotif });
            root.preLoadPendingAdds = nextBuf;
            return;
        }
        root.mergeLoadedOrReplayNotification(item, liveNotif);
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

    // Remove permanentemente uma notificação por ID, registro restaurado ou notificação D-Bus viva
    function removeNotificationTarget(target): void {
        if (!target) return;
        let targetId = "";
        if (typeof target === "string") {
            targetId = target.trim();
        } else {
            if (typeof target.id === "string" && target.id.startsWith("notif_")) {
                targetId = target.id.trim();
            }
            if (targetId.length === 0) {
                targetId = root.entryIdForLiveNotif(target);
            }
        }
        if (targetId.length > 0) {
            root.removeNotification(targetId);
            if (typeof target === "object" && typeof target.dismiss === "function") {
                try {
                    target.dismiss();
                } catch (e) {}
            }
            return;
        }
        let tApp = (typeof target === "object" && target.appName) ? String(target.appName).trim() : "";
        let tSum = (typeof target === "object" && target.summary) ? String(target.summary).trim() : "";
        let tBody = (typeof target === "object" && target.body) ? String(target.body).trim() : "";
        let filtered = [];
        let changed = false;
        for (let i = 0; i < root.history.length; i++) {
            let h = root.history[i];
            if (!h) continue;
            let sameLive = Boolean(root.liveNotifs && root.liveNotifs[h.id] === target);
            let sameContent = (tApp.length > 0 || tSum.length > 0 || tBody.length > 0)
                && (h.appName || "") === tApp
                && (h.summary || "") === tSum
                && (h.body || "") === tBody;
            if (!changed && (sameLive || sameContent)) {
                root.dismissLiveNotif(h.id);
                changed = true;
                continue;
            }
            filtered.push(h);
        }
        if (changed) {
            root.history = filtered;
            root.saveHistory();
        }
        if (typeof target === "object" && typeof target.dismiss === "function") {
            try {
                target.dismiss();
            } catch (e) {}
        }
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
