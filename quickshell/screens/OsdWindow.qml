import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import ".."
import "../i18n"
import "../components"

Scope {
    id: root

    // Padrão geométrico estilo iPhone Dynamic Island (46px de altura, badge 30x30 simétrico)
    readonly property int osdHeight: 46
    readonly property int osdCircleSize: 30
    readonly property int osdLeftPadding: 8
    readonly property int osdRightPadding: 14
    readonly property int osdSpacing: 10

    // Monitor em foco atual (mantém o OSD sempre na tela ativa, movendo imediatamente caso o foco mude)
    property string focusedMonitorName: {
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
            return Hyprland.focusedMonitor.name;
        }
        return (Quickshell.screens && Quickshell.screens.length > 0 && Quickshell.screens[0])
            ? Quickshell.screens[0].name
            : "";
    }

    // Propriedades do OSD
    property bool isOsdVisible: false
    property bool isOsdClosing: false
    property bool suppressInnerAnim: false
    property string lastOpenedKindKey: ""
    property bool isWarming: false
    property bool isWarmingHold: false
    property int warmPhase: 0
    property bool awaitingPresentConfirm: false
    property bool isTargetWindowActuallyOpen: false
    property string osdType: "volume" // "volume", "brightness", "micVolume", "microphone", "bluetooth", "wifi", "theme", "workspace", "media"
    property int osdValue: 50
    property bool osdMuted: false
    property string pendingMediaAction: "toggle"
    property bool osdActive: true
    property string osdTitle: ""
    property string osdSubtitle: ""
    property string osdGlyph: "󰕾"
    property string osdIconKey: "volume"
    readonly property string osdIconSource: root.resolveOsdIconUrl(root.osdIconKey)
    property string osdArtUrl: ""

    function resolveOsdIconUrl(iconKey): string {
        if (!iconKey || iconKey.length === 0) return "";
        let hasLightVariant = (
            iconKey === "volume" || iconKey === "microphone" || iconKey === "headset"
            || iconKey === "wifi" || iconKey === "glass" || iconKey === "solid"
            || iconKey === "display-extended" || iconKey === "display-clone" || iconKey === "magic"
        );
        let fileName = "osd-" + iconKey + ((hasLightVariant && !Theme.isDark) ? "-light" : "") + ".svg";
        return String(Qt.resolvedUrl("../assets/icons/" + fileName));
    }
    property bool isInitialized: false
    property bool hasSeenMediaBaseline: false
    property string lastMediaTrackKey: ""
    property var activeSpecialByMonitor: ({})
    property string lastReportedWorkspaceKey: ""
    property bool lastReportedThemeDark: Theme.isDark
    property bool lastReportedBarTranslucent: Theme.isBarTranslucent
    property bool hasPendingThemeOsd: false
    property bool hasPendingTranslucentOsd: false
    property string pendingAppearanceKind: ""
    property real lastBtPowerOffMs: 0

    // Sonda inicial única dos special workspaces já abertos por monitor (sem disparar OSD)
    property string initialMonitorsRaw: ""
    Process {
        id: initialMonitorsSpecialProc
        command: ["hyprctl", "monitors", "-j"]
        stdout: SplitParser {
            splitMarker: ""
            onRead: data => {
                root.initialMonitorsRaw += (data || "");
            }
        }
        onExited: {
            let raw = (root.initialMonitorsRaw || "").trim();
            root.initialMonitorsRaw = "";
            if (raw.length === 0) return;
            try {
                let mons = JSON.parse(raw);
                if (!Array.isArray(mons)) return;
                let map = {};
                let focusedMonName = "";
                for (let i = 0; i < mons.length; i++) {
                    let m = mons[i];
                    if (!m || !m.name) continue;
                    if (m.focused === true) focusedMonName = m.name;
                    let swName = (m.specialWorkspace && m.specialWorkspace.name)
                        ? String(m.specialWorkspace.name).trim()
                        : "";
                    if (swName.length > 0) {
                        map[m.name] = swName;
                    }
                }
                root.activeSpecialByMonitor = map;
                if (focusedMonName.length > 0) {
                    root.focusedMonitorName = focusedMonName;
                }
                if (!root.isInitialized) {
                    if (focusedMonName.length > 0 && map[focusedMonName]) {
                        root.lastReportedWorkspaceKey = map[focusedMonName];
                    } else if (Hyprland.focusedWorkspace) {
                        root.lastReportedWorkspaceKey = root.workspaceKeyFor(Hyprland.focusedWorkspace.id, Hyprland.focusedWorkspace.name);
                    }
                }
            } catch (e) {}
        }
    }

    // Silencia notificações espúrias de tema e espaço de trabalho durante o boot/reload do Quickshell
    Timer {
        id: startupSilenceTimer
        interval: 1200
        running: true
        repeat: false
        onTriggered: {
            root.lastReportedThemeDark = Theme.isDark;
            root.lastReportedBarTranslucent = Theme.isBarTranslucent;
            let monName = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) ? Hyprland.focusedMonitor.name : "";
            if (monName.length > 0 && root.activeSpecialByMonitor[monName]) {
                root.lastReportedWorkspaceKey = root.activeSpecialByMonitor[monName];
            } else if (Hyprland.focusedWorkspace) {
                root.lastReportedWorkspaceKey = root.workspaceKeyFor(Hyprland.focusedWorkspace.id, Hyprland.focusedWorkspace.name);
            }
            root.isInitialized = true;
        }
    }

    // Timeout de segurança caso uma troca externa de tema não emita endSwitch
    Timer {
        id: themeSwitchWatchdogTimer
        interval: 6000
        repeat: false
        onTriggered: {
            if (Theme.isThemeSwitching) {
                Theme.isThemeSwitching = false;
            }
            if (root.hasPendingThemeOsd || root.hasPendingTranslucentOsd) {
                appearanceSettleTimer.restart();
            }
        }
    }

    // Aguarda 2s após a conclusão completa do tema / modo vidro-sólido para exibir o OSD com o efeito final garantido
    Timer {
        id: appearanceSettleTimer
        interval: 2000
        repeat: false
        onTriggered: {
            if (Theme.isThemeSwitching) {
                return;
            }
            if (root.pendingAppearanceKind === "translucent" && root.hasPendingTranslucentOsd) {
                root.showTranslucentMode(Theme.isBarTranslucent);
            } else if (root.hasPendingThemeOsd) {
                root.showTheme(Theme.isDark);
            } else if (root.hasPendingTranslucentOsd) {
                root.showTranslucentMode(Theme.isBarTranslucent);
            }
            root.hasPendingThemeOsd = false;
            root.hasPendingTranslucentOsd = false;
            root.pendingAppearanceKind = "";
        }
    }

    function workspaceKeyFor(id, name): string {
        let n = (name && name.length > 0) ? name.trim() : (id ? id.toString() : "1");
        if (n.startsWith("special:")) return n;
        return (id && id > 0) ? String(id) : n;
    }

    function setMonitorSpecialWorkspace(monName, specialName): void {
        if (!monName || monName.length === 0) return;
        let next = Object.assign({}, root.activeSpecialByMonitor || {});
        if (specialName && specialName.length > 0) {
            next[monName] = specialName;
        } else {
            delete next[monName];
        }
        root.activeSpecialByMonitor = next;
    }

    // Timer de auto-ocultação do OSD (permanece 2s aberto e inicia o fechamento reverso pílula -> círculo)
    Timer {
        id: hideTimer
        interval: 2000
        repeat: false
        onTriggered: {
            root.awaitingPresentConfirm = false;
            if (root.isOsdVisible) {
                root.isOsdClosing = true;
            }
        }
    }

    // Pré-aquecimento gráfico silencioso do OSD (concluído em <= 2s após iniciar o Quickshell)
    Timer {
        id: warmupStartTimer
        interval: 220
        running: true
        repeat: false
        onTriggered: {
            if (root.isOsdVisible || WidgetManager.isScreenLocked || Theme.isThemeSwitching) {
                return;
            }
            root.isWarming = true;
            root.isWarmingHold = true;
            root.warmPhase = 0;
            root.applyWarmPhase(0);
            warmupStepTimer.restart();
            warmupDeadlineTimer.restart();
        }
    }

    Timer {
        id: warmupStepTimer
        interval: 280
        repeat: true
        onTriggered: {
            let nextPhase = root.warmPhase + 1;
            if (nextPhase <= 2) {
                root.warmPhase = nextPhase;
                root.applyWarmPhase(nextPhase);
            } else if (nextPhase === 3) {
                root.warmPhase = nextPhase;
                root.isWarmingHold = false;
            } else {
                root.finishWarmup(true);
            }
        }
    }

    Timer {
        id: warmupDeadlineTimer
        interval: 1750
        repeat: false
        onTriggered: {
            root.finishWarmup(true);
        }
    }

    function applyWarmPhase(phase): void {
        if (phase === 0) {
            root.osdType = "volume";
            root.osdValue = 50;
            root.osdMuted = false;
            root.osdActive = true;
            root.osdIconKey = "volume";
            root.osdGlyph = "󰕾";
            root.osdTitle = "";
            root.osdSubtitle = "";
            root.osdArtUrl = "";
        } else if (phase === 1) {
            root.osdType = "workspace";
            root.osdActive = true;
            root.osdIconKey = "";
            root.osdGlyph = "1";
            root.osdTitle = I18n.t("workspace");
            root.osdSubtitle = I18n.formatNumberWord(1);
            root.osdArtUrl = "";
        } else if (phase === 2) {
            root.osdType = "media";
            root.osdActive = true;
            root.osdIconKey = "media";
            root.osdGlyph = "󰎈";
            root.osdTitle = " ";
            root.osdSubtitle = " ";
            root.osdArtUrl = "";
        }
    }

    function finishWarmup(resetDefaults): void {
        warmupStartTimer.stop();
        warmupStepTimer.stop();
        warmupDeadlineTimer.stop();
        root.isWarmingHold = false;
        root.isWarming = false;
        root.warmPhase = 0;
        if (resetDefaults && !root.isOsdVisible) {
            root.osdType = "volume";
            root.osdIconKey = "volume";
            root.osdGlyph = "󰕾";
            root.osdTitle = "";
            root.osdSubtitle = "";
            root.osdArtUrl = "";
        }
    }

    function requestPresentOsd(): void {
        if (root.isWarming) {
            root.finishWarmup(false);
        }
        let nextKindKey = root.osdType + "|" + root.osdIconKey;
        let wasVisible = root.isOsdVisible;
        let switchedKind = wasVisible && (nextKindKey !== root.lastOpenedKindKey);
        root.lastOpenedKindKey = nextKindKey;

        if (switchedKind || root.isOsdClosing) {
            root.suppressInnerAnim = true;
            Qt.callLater(function() {
                root.suppressInnerAnim = false;
            });
        }

        root.isOsdClosing = false;
        root.isOsdVisible = true;
        if (root.isTargetWindowActuallyOpen) {
            root.awaitingPresentConfirm = false;
            hideTimer.restart();
        } else {
            hideTimer.stop();
            root.awaitingPresentConfirm = true;
        }
    }

    function notifyWindowActuallyOpen(isOpen): void {
        root.isTargetWindowActuallyOpen = !!isOpen;
        if (root.isTargetWindowActuallyOpen && root.awaitingPresentConfirm && !root.isOsdClosing) {
            root.awaitingPresentConfirm = false;
            hideTimer.restart();
        } else if (!root.isTargetWindowActuallyOpen && root.isOsdVisible && !root.isOsdClosing) {
            hideTimer.stop();
            root.awaitingPresentConfirm = true;
        }
    }

    // Garante que o OSD normal permaneça oculto sempre que a tela estiver bloqueada
    Connections {
        target: WidgetManager
        function onIsScreenLockedChanged() {
            if (WidgetManager.isScreenLocked) {
                if (root.isWarming) root.finishWarmup(true);
                root.awaitingPresentConfirm = false;
                root.isTargetWindowActuallyOpen = false;
                root.isOsdClosing = false;
                root.isOsdVisible = false;
                hideTimer.stop();
            }
        }
    }

    // Aguarda um pequeno intervalo após o comando MPRIS para ler o estado atualizado na tela de bloqueio
    Timer {
        id: mediaActionDelayTimer
        interval: 130
        repeat: false
        onTriggered: {
            if (!syncMediaActionProc.running) {
                syncMediaActionProc.running = true;
            }
        }
    }

    Process {
        id: syncMediaActionProc
        command: [Theme.binDir + "/qs-media", "status"]
        stdout: SplitParser {
            onRead: data => {
                if (!WidgetManager.isScreenLocked) return;
                let action = root.pendingMediaAction;
                let trimmed = (data || "").trim();
                let parsed = null;
                try {
                    if (trimmed.length > 0) parsed = JSON.parse(trimmed);
                } catch (e) {}

                let actionGlyph = (action === "next") ? "󰒭" : (action === "prev" ? "󰒮" : "󰐎");
                if (parsed && parsed.available === true) {
                    let title = parsed.title ? String(parsed.title).trim() : "";
                    let artist = parsed.artist ? String(parsed.artist).trim() : "";
                    let art = parsed.artUrl ? String(parsed.artUrl).trim() : "";
                    let isPlaying = String(parsed.status || "").toLowerCase() === "playing";
                    let glyph = (action === "next") ? "󰒭" : (action === "prev" ? "󰒮" : (isPlaying ? "󰎈" : "󰏤"));
                    let fallbackSub = (action === "next")
                        ? I18n.t("next")
                        : (action === "prev" ? I18n.t("previous") : (isPlaying ? I18n.t("play") : I18n.t("pause")));
                    WidgetManager.triggerLockFeedback(
                        "media",
                        glyph,
                        title.length > 0 ? title : I18n.t("media"),
                        artist.length > 0 ? artist : fallbackSub,
                        art,
                        0,
                        false,
                        isPlaying
                    );
                    return;
                }

                let subtitle = (action === "next")
                    ? I18n.t("next")
                    : (action === "prev" ? I18n.t("previous") : (I18n.t("play") + " / " + I18n.t("pause")));
                WidgetManager.triggerLockFeedback(
                    "media",
                    actionGlyph,
                    I18n.t("media"),
                    subtitle,
                    "",
                    0,
                    false,
                    action !== "toggle"
                );
            }
        }
    }

    // Monitoramento 100% orientado a eventos DBus exclusivo do Spotify para alerta de mudança de faixa (0 polls/s)
    Process {
        id: spotifyWatchProc
        command: [Theme.binDir + "/qs-media", "watch-events"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                root.handleSpotifyEvent(data);
            }
        }
    }

    // Monitoramento 100% orientado a eventos DBus BlueZ para alerta imediato de conexão de dispositivos Bluetooth (0 polls/s)
    Process {
        id: bluetoothWatchProc
        command: [Theme.binDir + "/qs-bluetooth", "watch-events"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                root.handleBluetoothEvent(data);
            }
        }
        onExited: {
            bluetoothWatchRetryTimer.restart();
        }
    }

    Timer {
        id: bluetoothWatchRetryTimer
        interval: 5000
        repeat: false
        onTriggered: {
            if (!bluetoothWatchProc.running) {
                bluetoothWatchProc.running = true;
            }
        }
    }

    // Processos de sincronização rápida via backend em C
    Process {
        id: syncVolumeProc
        command: [Theme.binDir + "/qs-control", "status"]
        stdout: SplitParser {
            onRead: data => {
                try {
                    let parsed = JSON.parse(data.trim());
                    if (parsed.volume !== undefined) {
                        root.showVolume(parsed.volume, parsed.muted === 1);
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: syncBrightnessProc
        command: [Theme.binDir + "/qs-control", "status"]
        stdout: SplitParser {
            onRead: data => {
                try {
                    let parsed = JSON.parse(data.trim());
                    if (parsed.brightness !== undefined) {
                        root.showBrightness(parsed.brightness);
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: syncMicProc
        command: [Theme.binDir + "/qs-control", "mic-status"]
        stdout: SplitParser {
            onRead: data => {
                try {
                    let parsed = JSON.parse(data.trim());
                    if (parsed.mic_muted !== undefined) {
                        root.showMicrophone(parsed.mic_muted === 1);
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: syncMicVolumeProc
        command: [Theme.binDir + "/qs-control", "mic-status"]
        stdout: SplitParser {
            onRead: data => {
                try {
                    let parsed = JSON.parse(data.trim());
                    if (parsed.mic_volume !== undefined) {
                        root.showMicVolume(parsed.mic_volume, parsed.mic_muted === 1);
                    } else if (parsed.mic_muted !== undefined) {
                        root.showMicrophone(parsed.mic_muted === 1);
                    }
                } catch (e) {}
            }
        }
    }

    // Funções de disparo do OSD
    function showMediaTrack(title, artist, artUrl, isPlaying): void {
        if (WidgetManager.isScreenLocked) {
            let activeState = isPlaying !== undefined ? !!isPlaying : true;
            WidgetManager.triggerLockFeedback(
                "media",
                "󰎈",
                title || I18n.t("media"),
                artist || "",
                artUrl || "",
                0,
                false,
                activeState
            );
            return;
        }
        root.osdType = "media";
        root.osdActive = true;
        root.osdGlyph = "󰎈";
        root.osdIconKey = "media";
        root.osdTitle = title || "";
        root.osdSubtitle = artist || "";
        root.osdArtUrl = artUrl || "";
        root.requestPresentOsd();
    }

    function handleSpotifyEvent(raw): void {
        let trimmed = (raw || "").trim();
        if (trimmed.length === 0) return;
        try {
            let obj = JSON.parse(trimmed);
            let avail = (obj.available === true);
            let title = obj.title ? String(obj.title).trim() : "";
            let artist = obj.artist ? String(obj.artist).trim() : "";
            let art = obj.artUrl ? String(obj.artUrl).trim() : "";
            let tid = obj.trackId ? String(obj.trackId).trim() : "";
            let isPlaying = String(obj.status || "").toLowerCase() === "playing";

            if (!avail) {
                root.hasSeenMediaBaseline = true;
                root.lastMediaTrackKey = "";
                return;
            }
            if (title.length === 0 && artist.length === 0) {
                return;
            }

            let key = tid + "::" + title + "::" + artist;
            if (!root.hasSeenMediaBaseline) {
                // Registra faixa inicial silenciosamente para alertar apenas em mudanças reais
                root.hasSeenMediaBaseline = true;
                root.lastMediaTrackKey = key;
                return;
            }

            if (key !== root.lastMediaTrackKey) {
                root.lastMediaTrackKey = key;
                root.showMediaTrack(title, artist, art, isPlaying);
            } else if (WidgetManager.isScreenLocked && WidgetManager.lockMediaFeedbackVisible && WidgetManager.lockMediaFeedbackKind === "media" && art.length > 0 && WidgetManager.lockMediaFeedbackArtUrl !== art) {
                WidgetManager.lockMediaFeedbackArtUrl = art;
            } else if (root.isOsdVisible && root.osdType === "media" && art.length > 0 && root.osdArtUrl !== art) {
                // Atualiza capa se o Spotify emitir a URL logo após trocar os metadados da faixa
                root.osdArtUrl = art;
            }
        } catch (e) {}
    }

    function showVolume(pct, muted): void {
        let clampedPct = Math.max(0, Math.min(100, pct));
        let isMuted = !!muted;
        if (WidgetManager.isScreenLocked) {
            let lockGlyph = (clampedPct === 0) ? "󰕿" : ((clampedPct < 50) ? "󰖀" : "󰕾");
            WidgetManager.triggerLockFeedback("volume", lockGlyph, "", "", "", clampedPct, isMuted, !isMuted);
            return;
        }
        root.osdType = "volume";
        root.osdValue = clampedPct;
        root.osdMuted = isMuted;
        root.osdIconKey = "volume";
        if (root.osdMuted) {
            root.osdGlyph = "󰝟";
        } else if (root.osdValue === 0) {
            root.osdGlyph = "󰕿";
        } else if (root.osdValue < 50) {
            root.osdGlyph = "󰖀";
        } else {
            root.osdGlyph = "󰕾";
        }
        root.requestPresentOsd();
    }

    function showBrightness(pct): void {
        let clampedPct = Math.max(0, Math.min(100, pct));
        let glyph = (clampedPct < 33) ? "󰃞" : ((clampedPct < 66) ? "󰃟" : "󰃠");
        if (WidgetManager.isScreenLocked) {
            WidgetManager.triggerLockFeedback("brightness", glyph, "", "", "", clampedPct, false, true);
            return;
        }
        root.osdType = "brightness";
        root.osdValue = clampedPct;
        root.osdMuted = false;
        root.osdGlyph = glyph;
        root.osdIconKey = "brightness";
        root.requestPresentOsd();
    }

    function showMicrophone(muted): void {
        let isMuted = !!muted;
        if (WidgetManager.isScreenLocked) {
            WidgetManager.triggerLockFeedback("microphone", "󰍬", "", isMuted ? I18n.t("muted") : I18n.t("active"), "", 0, isMuted, !isMuted);
            return;
        }
        root.osdType = "microphone";
        root.osdMuted = isMuted;
        root.osdActive = !isMuted;
        root.osdGlyph = isMuted ? "󰍭" : "󰍬";
        root.osdIconKey = "microphone";
        root.osdTitle = I18n.t("microphone");
        root.osdSubtitle = isMuted ? I18n.t("muted") : I18n.t("active");
        root.requestPresentOsd();
    }

    function showMicVolume(pct, muted): void {
        let clampedPct = Math.max(0, Math.min(100, pct));
        let isMuted = !!muted;
        if (WidgetManager.isScreenLocked) {
            WidgetManager.triggerLockFeedback("micVolume", "󰍬", "", "", "", clampedPct, isMuted, !isMuted);
            return;
        }
        root.osdType = "micVolume";
        root.osdValue = clampedPct;
        root.osdMuted = isMuted;
        root.osdGlyph = isMuted ? "󰍭" : "󰍬";
        root.osdIconKey = "microphone";
        root.requestPresentOsd();
    }

    function resolveBluetoothGlyph(iconName): string {
        let ic = (iconName || "").toLowerCase();
        if (ic.indexOf("headset") !== -1 || ic.indexOf("headphone") !== -1) return "󰋋";
        if (ic.indexOf("speaker") !== -1 || ic.indexOf("audio-card") !== -1) return "󰓃";
        if (ic.indexOf("keyboard") !== -1) return "󰌌";
        if (ic.indexOf("mouse") !== -1) return "󰍽";
        if (ic.indexOf("gaming") !== -1 || ic.indexOf("joystick") !== -1) return "󰊗";
        if (ic.indexOf("phone") !== -1) return "󰏲";
        return "󰂯";
    }

    function showBluetoothDevice(connected, deviceName, iconName, battery): void {
        let isConn = !!connected;
        if (!isConn && (Date.now() - root.lastBtPowerOffMs) < 2000) {
            return;
        }
        let cleanName = (deviceName || "").trim();
        let batt = (typeof battery === "number") ? battery : -1;
        root.osdType = "bluetooth";
        root.osdActive = isConn;
        root.osdGlyph = root.resolveBluetoothGlyph(iconName);
        let icLower = (iconName || "").toLowerCase();
        let isHeadset = icLower.indexOf("headset") !== -1 || icLower.indexOf("headphone") !== -1;
        root.osdIconKey = isHeadset ? "headset" : "bluetooth";
        root.osdTitle = cleanName.length > 0 ? cleanName : I18n.t("bluetooth");
        if (isConn) {
            root.osdSubtitle = (batt >= 0 && batt <= 100)
                ? (I18n.t("connected") + " • " + batt + "%")
                : I18n.t("connected");
        } else {
            root.osdSubtitle = I18n.t("disconnected");
        }
        root.requestPresentOsd();
    }

    function handleBluetoothEvent(raw): void {
        let trimmed = (raw || "").trim();
        if (trimmed.length === 0) return;
        try {
            let obj = JSON.parse(trimmed);
            if (obj.connected === undefined) return;
            let name = obj.name ? String(obj.name).trim() : "";
            let icon = obj.icon ? String(obj.icon).trim() : "bluetooth";
            let batt = (obj.battery !== undefined && obj.battery !== null) ? Number(obj.battery) : -1;
            root.showBluetoothDevice(obj.connected === true, name, icon, batt);
        } catch (e) {}
    }

    function showBluetooth(powered, deviceName): void {
        if (!powered) {
            root.lastBtPowerOffMs = Date.now();
        }
        root.osdType = "bluetooth";
        root.osdActive = !!powered;
        root.osdGlyph = "󰂯";
        root.osdIconKey = "bluetooth";
        root.osdTitle = I18n.t("bluetooth");
        root.osdSubtitle = powered ? (deviceName && deviceName.length > 0 ? deviceName : I18n.t("on")) : I18n.t("off");
        root.requestPresentOsd();
    }

    function showWifi(powered, ssid): void {
        root.osdType = "wifi";
        root.osdActive = !!powered;
        root.osdGlyph = "󰤨";
        root.osdIconKey = "wifi";
        root.osdTitle = I18n.t("wifi");
        root.osdSubtitle = powered ? (ssid && ssid.length > 0 ? ssid : I18n.t("on")) : I18n.t("off");
        root.requestPresentOsd();
    }

    function showTheme(isDark): void {
        root.osdType = "theme";
        root.osdActive = true;
        root.osdGlyph = isDark ? "󰖔" : "󰖙";
        root.osdIconKey = isDark ? "theme-dark" : "theme-light";
        root.osdTitle = I18n.t("theme");
        root.osdSubtitle = isDark ? I18n.t("darkMode") : I18n.t("lightMode");
        root.requestPresentOsd();
    }

    function showTranslucentMode(isGlass): void {
        root.osdType = "theme";
        root.osdActive = true;
        root.osdGlyph = isGlass ? "󰂵" : "󰝤";
        root.osdIconKey = isGlass ? "glass" : "solid";
        root.osdTitle = I18n.t("theme");
        root.osdSubtitle = isGlass ? I18n.t("glassMode") : I18n.t("solidMode");
        root.requestPresentOsd();
    }

    function showDisplayMode(mirrored): void {
        root.osdType = "display";
        root.osdActive = !!mirrored;
        root.osdGlyph = mirrored ? "󰍹" : "󰍺";
        root.osdIconKey = mirrored ? "display-clone" : "display-extended";
        root.osdTitle = mirrored ? I18n.t("displayCloneMode") : I18n.t("displayExtendedMode");
        root.osdSubtitle = mirrored ? "Clone" : "Extended";
        root.requestPresentOsd();
    }

    function showSpecialWorkspace(name): void {
        let clean = (name || "").replace("special:", "").trim();
        if (clean.toLowerCase() === "minimized") return;
        root.osdType = "workspace";
        root.osdActive = true;
        root.osdGlyph = ""; // Varinha mágica dentro do círculo (nf-fa-magic)
        root.osdIconKey = "magic";
        root.osdTitle = I18n.t("specialWorkspace");
        if (clean.length > 0) {
            clean = clean.charAt(0).toUpperCase() + clean.slice(1);
        } else {
            clean = "Magic";
        }
        root.osdSubtitle = clean;
        root.requestPresentOsd();
    }

    function showWorkspace(id, name): void {
        let n = (name && name.length > 0) ? name.trim() : (id ? id.toString() : "1");
        if (n.startsWith("special:") || (typeof id === "number" && id < 0)) {
            showSpecialWorkspace(n);
            return;
        }
        let numVal = (typeof id === "number" && id > 0) ? id : parseInt(n, 10);
        let isNumeric = (/^\d+$/.test(n) && numVal > 0);
        root.osdType = "workspace";
        root.osdActive = true;
        root.osdGlyph = (id && id > 0) ? id.toString() : (isNumeric ? String(numVal) : n);
        root.osdIconKey = "";
        root.osdTitle = I18n.t("workspace");
        root.osdSubtitle = isNumeric ? I18n.formatNumberWord(numVal) : n;
        root.requestPresentOsd();
    }

    // Monitoramento nativo de Workspaces do Hyprland (com suporte total a Special Workspace por monitor)
    Connections {
        target: Hyprland

        function onFocusedMonitorChanged() {
            if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
                root.focusedMonitorName = Hyprland.focusedMonitor.name;
            }
        }

        function onFocusedWorkspaceChanged() {
            if (!root.isInitialized) return;
            let ws = Hyprland.focusedWorkspace;
            if (ws && ws.monitor && ws.monitor.name && ws.monitor.name.length > 0) {
                root.focusedMonitorName = ws.monitor.name;
            }
            let monName = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name)
                ? Hyprland.focusedMonitor.name
                : root.focusedMonitorName;
            let openSpecial = (monName.length > 0 && root.activeSpecialByMonitor[monName]) ? root.activeSpecialByMonitor[monName] : "";
            if (openSpecial.length > 0) {
                if (root.lastReportedWorkspaceKey !== openSpecial) {
                    root.lastReportedWorkspaceKey = openSpecial;
                    root.showSpecialWorkspace(openSpecial);
                }
                return;
            }

            if (!ws) return;
            let key = root.workspaceKeyFor(ws.id, ws.name);
            if (root.lastReportedWorkspaceKey !== key) {
                root.lastReportedWorkspaceKey = key;
                root.showWorkspace(ws.id, ws.name);
            }
        }

        function onRawEvent(event) {
            if (!event) return;
            if (event.name === "activespecial") {
                let data = event.data || "";
                let parts = data.split(",");
                let specialName = (parts[0] || "").trim();
                let monName = (parts[1] || "").trim();
                root.setMonitorSpecialWorkspace(monName, specialName);

                if (!root.isInitialized) return;
                if (specialName.length > 0) {
                    root.lastReportedWorkspaceKey = specialName;
                    root.showSpecialWorkspace(specialName);
                } else {
                    let focusedMon = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) ? Hyprland.focusedMonitor.name : "";
                    if (monName.length === 0 || focusedMon.length === 0 || focusedMon === monName) {
                        let ws = Hyprland.focusedWorkspace;
                        if (ws) {
                            let key = root.workspaceKeyFor(ws.id, ws.name);
                            root.lastReportedWorkspaceKey = key;
                            root.showWorkspace(ws.id, ws.name);
                        }
                    }
                }
            } else if (event.name === "focusedmon") {
                let data = event.data || "";
                let parts = data.split(",");
                let monName = (parts[0] || "").trim();
                let wsName = (parts[1] || "").trim();
                if (monName.length > 0) {
                    root.focusedMonitorName = monName;
                }
                if (!root.isInitialized) return;
                let openSpecial = (monName.length > 0 && root.activeSpecialByMonitor[monName]) ? root.activeSpecialByMonitor[monName] : "";
                if (openSpecial.length > 0) {
                    if (root.lastReportedWorkspaceKey !== openSpecial) {
                        root.lastReportedWorkspaceKey = openSpecial;
                        root.showSpecialWorkspace(openSpecial);
                    }
                } else if (wsName.length > 0) {
                    let key = root.workspaceKeyFor(parseInt(wsName, 10) || 0, wsName);
                    if (root.lastReportedWorkspaceKey !== key) {
                        root.lastReportedWorkspaceKey = key;
                        root.showWorkspace(parseInt(wsName, 10) || 0, wsName);
                    }
                }
            }
        }
    }

    // Monitoramento nativo de alternância de Tema Claro / Escuro e Modo Vidro / Sólido (aguarda conclusão + 2s)
    Connections {
        target: Theme

        function onIsThemeSwitchingChanged() {
            if (Theme.isThemeSwitching) {
                if (root.isWarming) root.finishWarmup(true);
                root.isOsdClosing = false;
                root.isOsdVisible = false;
                hideTimer.stop();
                appearanceSettleTimer.stop();
                themeSwitchWatchdogTimer.restart();
            } else {
                themeSwitchWatchdogTimer.stop();
            }
        }

        function onIsBarPrefsLoadedChanged() {
            if (!root.isInitialized) {
                root.lastReportedBarTranslucent = Theme.isBarTranslucent;
            }
        }

        function onIsDarkChanged() {
            if (!root.isInitialized) {
                root.lastReportedThemeDark = Theme.isDark;
                return;
            }
            if (root.lastReportedThemeDark !== Theme.isDark) {
                root.lastReportedThemeDark = Theme.isDark;
                root.isOsdClosing = false;
                root.isOsdVisible = false;
                hideTimer.stop();
                root.hasPendingThemeOsd = true;
                root.pendingAppearanceKind = "theme";
                appearanceSettleTimer.stop();
                if (!Theme.isThemeSwitching) {
                    appearanceSettleTimer.restart();
                }
            }
        }

        function onIsBarTranslucentChanged() {
            if (!root.isInitialized || !Theme.isBarPrefsLoaded) {
                root.lastReportedBarTranslucent = Theme.isBarTranslucent;
                return;
            }
            if (root.lastReportedBarTranslucent !== Theme.isBarTranslucent) {
                root.lastReportedBarTranslucent = Theme.isBarTranslucent;
                root.isOsdClosing = false;
                root.isOsdVisible = false;
                hideTimer.stop();
                root.hasPendingTranslucentOsd = true;
                root.pendingAppearanceKind = "translucent";
                appearanceSettleTimer.stop();
                if (!Theme.isThemeSwitching) {
                    appearanceSettleTimer.restart();
                }
            }
        }

        function onOsdThemeCommitRequested() {
            themeSwitchWatchdogTimer.stop();
            if (root.isInitialized && (root.hasPendingThemeOsd || root.hasPendingTranslucentOsd)) {
                appearanceSettleTimer.restart();
            }
        }

        function onOsdTranslucentCommitRequested() {
            themeSwitchWatchdogTimer.stop();
            if (root.isInitialized && Theme.isBarPrefsLoaded && (root.hasPendingTranslucentOsd || root.hasPendingThemeOsd)) {
                appearanceSettleTimer.restart();
            }
        }
    }

    // IPC Handler para disparo do OSD de qualquer atalho ou processo
    IpcHandler {
        target: "osd"

        function volume(pct: int, muted: bool): void {
            root.showVolume(pct, muted);
        }

        function brightness(pct: int): void {
            root.showBrightness(pct);
        }

        function volumeSync(): void {
            if (!syncVolumeProc.running) syncVolumeProc.running = true;
        }

        function brightnessSync(): void {
            if (!syncBrightnessProc.running) syncBrightnessProc.running = true;
        }

        function mic(muted: bool): void {
            root.showMicrophone(muted);
        }

        function micSync(): void {
            if (!syncMicProc.running) syncMicProc.running = true;
        }

        function micVolume(pct: int, muted: bool): void {
            root.showMicVolume(pct, muted);
        }

        function micVolumeSync(): void {
            if (!syncMicVolumeProc.running) syncMicVolumeProc.running = true;
        }

        function bluetooth(state: string, deviceName: string): void {
            root.showBluetooth(state === "1" || state === "true" || state === "on", deviceName || "");
        }

        function bluetoothDevice(connected: bool, deviceName: string, iconName: string, battery: int): void {
            root.showBluetoothDevice(connected, deviceName || "", iconName || "bluetooth", battery);
        }

        function wifi(state: string, ssid: string): void {
            root.showWifi(state === "1" || state === "true" || state === "on", ssid || "");
        }

        function theme(mode: string): void {
            root.showTheme(mode === "dark" || mode === "1" || mode === "true");
        }

        function workspace(id: string): void {
            root.showWorkspace(parseInt(id, 10) || 1, id);
        }

        function specialWorkspace(name: string): void {
            root.showSpecialWorkspace(name || "magic");
        }

        function displayMode(mirrored: bool): void {
            root.showDisplayMode(mirrored);
        }

        function media(title: string, artist: string, artUrl: string): void {
            root.showMediaTrack(title || "", artist || "", artUrl || "");
        }

        function mediaAction(action: string): void {
            if (!WidgetManager.isScreenLocked) return;
            root.pendingMediaAction = (action === "next" || action === "prev") ? action : "toggle";
            mediaActionDelayTimer.restart();
        }
    }

    Component.onCompleted: {
        initialMonitorsSpecialProc.running = true;
    }

    // Uma superfície leve por monitor: exibe estritamente na tela em foco atual
    // (se o OSD já estiver aberto e o foco mudar de tela, transfere-se instantaneamente para a nova tela)
    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: osdWin
            required property var modelData

            readonly property bool isTargetScreen: (modelData && modelData.name === root.focusedMonitorName)
                || (Quickshell.screens.length === 1)
            readonly property bool isWarmingThisWindow: root.isWarming
                && osdWin.isTargetScreen
                && !WidgetManager.isScreenLocked
                && !Theme.isThemeSwitching
            readonly property bool isWarmingActive: root.isWarmingHold
                && osdWin.isWarmingThisWindow
            readonly property bool shouldShowContent: !WidgetManager.isScreenLocked
                && !Theme.isThemeSwitching
                && osdWin.isTargetScreen
                && root.isOsdVisible
            readonly property bool isWantingOpen: osdWin.shouldShowContent && !root.isOsdClosing
            readonly property bool isLevelMode: root.osdType === "volume" || root.osdType === "brightness" || root.osdType === "micVolume"
            readonly property bool isActiveBadgeReady: isLevelMode
                ? levelBadge.isVisualReady
                : (root.osdType === "media" ? mediaBadge.isVisualReady : statusBadge.isVisualReady)

            property bool hasLoadedOnGpu: false
            property int loadedSwapCount: 0
            property real loadingPulse: 0.002
            property bool hasEnteredFrame: false
            property bool hasPresentedFullFrame: false
            property bool widthAnimArmed: false
            property bool isExpanded: false
            property bool hasExpandedThisOpen: false
            property bool isCircleOut: false

            readonly property int targetWidth: root.osdType === "media"
                ? 292
                : (osdWin.isLevelMode ? 242 : 236)
            readonly property real detailsProgress: Math.max(
                0.0,
                Math.min(1.0, (osdContainer.width - (root.osdHeight + 28)) / 72.0)
            )
            readonly property bool isExpansionFinished: Math.abs(osdContainer.width - osdWin.targetWidth) <= 1.5
            readonly property bool isCollapseFinished: Math.abs(osdContainer.width - root.osdHeight) <= 1.5
            readonly property bool isVisualFrameComplete: osdWin.isWantingOpen
                && osdWin.hasLoadedOnGpu
                && osdWin.hasEnteredFrame
                && osdWin.isExpanded
                && !osdWin.isCircleOut
                && osdStage.opacity >= 0.99
                && osdWin.isExpansionFinished
                && osdWin.isActiveBadgeReady
            readonly property bool isActuallyOpen: osdWin.isVisualFrameComplete && osdWin.hasPresentedFullFrame

            function completeGpuPreload(): void {
                if (osdWin.hasLoadedOnGpu) return;
                loadFailsafeTimer.stop();
                osdWin.hasLoadedOnGpu = true;
                Qt.callLater(function() {
                    if (osdWin.isWantingOpen && osdWin.hasLoadedOnGpu) {
                        osdWin.hasEnteredFrame = true;
                        expandDelayTimer.restart();
                    }
                });
            }

            onIsActiveBadgeReadyChanged: {
                if (osdWin.isActiveBadgeReady && osdWin.isWantingOpen && !osdWin.hasLoadedOnGpu) {
                    osdWin.loadingPulse = (osdWin.loadingPulse === 0.002) ? 0.003 : 0.002;
                }
            }

            onIsExpansionFinishedChanged: {
                if (osdWin.isExpansionFinished && osdWin.isExpanded && osdWin.isWantingOpen) {
                    osdWin.hasExpandedThisOpen = true;
                }
            }

            onIsCollapseFinishedChanged: {
                if (osdWin.isCollapseFinished && root.isOsdClosing && osdWin.shouldShowContent) {
                    osdWin.isCircleOut = true;
                }
            }

            onIsWantingOpenChanged: {
                if (osdWin.isWantingOpen) {
                    osdWin.isCircleOut = false;
                    if (osdStage.opacity <= 0.01) {
                        osdWin.hasLoadedOnGpu = false;
                        osdWin.loadedSwapCount = 0;
                        osdWin.loadingPulse = 0.002;
                        osdWin.widthAnimArmed = false;
                        osdWin.isExpanded = false;
                        osdWin.hasExpandedThisOpen = false;
                        osdWin.hasEnteredFrame = false;
                        osdWin.hasPresentedFullFrame = false;
                        expandDelayTimer.stop();
                        loadFailsafeTimer.restart();
                    } else {
                        loadFailsafeTimer.stop();
                        expandDelayTimer.stop();
                        osdWin.hasLoadedOnGpu = true;
                        osdWin.hasEnteredFrame = true;
                        osdWin.widthAnimArmed = false;
                        osdWin.isExpanded = true;
                        osdWin.hasExpandedThisOpen = true;
                    }
                } else if (osdWin.shouldShowContent && root.isOsdClosing) {
                    loadFailsafeTimer.stop();
                    expandDelayTimer.stop();
                    osdWin.hasPresentedFullFrame = false;
                    osdWin.hasExpandedThisOpen = false;
                    presentConfirmFallbackTimer.stop();
                    if (!osdWin.hasLoadedOnGpu) {
                        osdWin.isCircleOut = true;
                        root.isOsdClosing = false;
                        root.isOsdVisible = false;
                        return;
                    }
                    osdWin.widthAnimArmed = true;
                    osdWin.isExpanded = false;
                    if (osdWin.isCollapseFinished) {
                        osdWin.isCircleOut = true;
                    }
                } else {
                    loadFailsafeTimer.stop();
                    expandDelayTimer.stop();
                    osdWin.hasLoadedOnGpu = false;
                    osdWin.loadedSwapCount = 0;
                    osdWin.loadingPulse = 0.002;
                    osdWin.widthAnimArmed = false;
                    osdWin.isExpanded = false;
                    osdWin.hasExpandedThisOpen = false;
                    osdWin.isCircleOut = false;
                    osdWin.hasEnteredFrame = false;
                    osdWin.hasPresentedFullFrame = false;
                    presentConfirmFallbackTimer.stop();
                }
            }

            Timer {
                id: loadFailsafeTimer
                interval: 1500
                repeat: false
                onTriggered: {
                    if (osdWin.isWantingOpen && !osdWin.hasLoadedOnGpu) {
                        osdWin.completeGpuPreload();
                    }
                }
            }

            Timer {
                id: expandDelayTimer
                interval: 200
                repeat: false
                onTriggered: {
                    if (osdWin.isWantingOpen && osdWin.hasLoadedOnGpu) {
                        osdWin.widthAnimArmed = true;
                        osdWin.isExpanded = true;
                    }
                }
            }

            onIsVisualFrameCompleteChanged: {
                if (osdWin.isVisualFrameComplete) {
                    if (!osdWin.hasPresentedFullFrame) {
                        presentConfirmFallbackTimer.restart();
                    }
                } else {
                    osdWin.hasPresentedFullFrame = false;
                    presentConfirmFallbackTimer.stop();
                }
            }

            onIsActuallyOpenChanged: {
                if (osdWin.isTargetScreen) {
                    root.notifyWindowActuallyOpen(osdWin.isActuallyOpen);
                }
            }

            onIsTargetScreenChanged: {
                if (osdWin.isTargetScreen) {
                    root.notifyWindowActuallyOpen(osdWin.isActuallyOpen);
                }
            }

            Timer {
                id: presentConfirmFallbackTimer
                interval: 55
                repeat: false
                onTriggered: {
                    if (osdWin.isVisualFrameComplete) {
                        osdWin.hasPresentedFullFrame = true;
                    }
                }
            }

            screen: modelData
            anchors.bottom: true
            color: "transparent"

            // Superfície enxuta centralizada no rodapé e mantida mapeada para 0 atraso em dual-monitor (commit 79c11759)
            margins.bottom: 40
            implicitWidth: 360
            implicitHeight: 102

            // Não empurra outras janelas e fica na camada Overlay por cima de tudo
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-osd"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            // Máscara vazia: 100% transparente a cliques (click-through absoluto)
            mask: Region {}

            // Mantém a camada Wayland pré-mapeada (0 latência ao abrir em qualquer monitor);
            // o estágio interno é totalmente desativado quando oculto (0 CPU/GPU em repouso)
            visible: true

            Item {
                id: osdStage
                anchors.fill: parent
                visible: osdWin.shouldShowContent || osdStage.opacity > 0.001 || osdWin.isWarmingThisWindow
                opacity: osdWin.isWarmingThisWindow
                    ? 0.002
                    : (osdWin.shouldShowContent && (!osdWin.hasLoadedOnGpu || (!osdWin.hasEnteredFrame && !osdWin.isCircleOut))
                        ? osdWin.loadingPulse
                        : ((osdWin.shouldShowContent && osdWin.hasLoadedOnGpu && osdWin.hasEnteredFrame && !osdWin.isCircleOut) ? 1.0 : 0.0))

                onOpacityChanged: {
                    if (osdStage.opacity <= 0.01 && !osdWin.isWantingOpen && !osdWin.isWarmingThisWindow) {
                        Qt.callLater(function() {
                            if (osdStage.opacity <= 0.01 && !osdWin.isWantingOpen && !osdWin.isWarmingThisWindow) {
                                osdWin.hasLoadedOnGpu = false;
                                osdWin.loadedSwapCount = 0;
                                osdWin.loadingPulse = 0.002;
                                osdWin.isExpanded = false;
                                osdWin.hasExpandedThisOpen = false;
                                osdWin.isCircleOut = false;
                                if (root.isOsdClosing && osdWin.isTargetScreen) {
                                    root.isOsdClosing = false;
                                    root.isOsdVisible = false;
                                }
                            }
                        });
                    }
                }

                Behavior on opacity {
                    enabled: !root.isWarming && osdWin.hasLoadedOnGpu
                    NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
                }

                Connections {
                    target: osdStage.Window.window
                    enabled: (osdWin.isWantingOpen && !osdWin.hasLoadedOnGpu)
                        || (osdWin.isVisualFrameComplete && !osdWin.hasPresentedFullFrame)

                    function onFrameSwapped() {
                        if (osdWin.isWantingOpen && !osdWin.hasLoadedOnGpu) {
                            if (!osdWin.isActiveBadgeReady) {
                                return;
                            }
                            osdWin.loadedSwapCount = osdWin.loadedSwapCount + 1;
                            if (osdWin.loadedSwapCount === 1) {
                                osdWin.loadingPulse = 0.003;
                                return;
                            }
                            if (osdWin.loadedSwapCount >= 2) {
                                osdWin.completeGpuPreload();
                                return;
                            }
                        }
                        if (osdWin.isVisualFrameComplete && !osdWin.hasPresentedFullFrame) {
                            presentConfirmFallbackTimer.stop();
                            osdWin.hasPresentedFullFrame = true;
                        }
                    }
                }

                // Sombra de Elevação Topo-Frontal Triangular Unificada (Sólido e Translucent — 0 FBOs)
                GlassOuterShadow {
                    anchors.fill: osdContainer
                    active: osdStage.visible
                    radius: osdContainer.radius
                    opacity: osdContainer.opacity
                    scale: osdContainer.scale
                    z: -1
                }

                // Cápsula do OSD (Estética iPhone Dynamic Island: círculo -> pílula em 600ms, permanece 2s e recolhe de volta para círculo antes de sumir)
                Item {
                    id: osdContainer
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.verticalCenter: parent.verticalCenter

                    width: (osdWin.isWarmingActive || (osdWin.isWantingOpen && osdWin.hasLoadedOnGpu && osdWin.isExpanded))
                        ? osdWin.targetWidth
                        : root.osdHeight
                    height: root.osdHeight
                    readonly property real radius: root.osdHeight / 2

                    Behavior on width {
                        enabled: !root.isWarming
                            && !root.suppressInnerAnim
                            && osdWin.widthAnimArmed
                            && osdWin.hasLoadedOnGpu
                            && (!osdWin.isWantingOpen || !osdWin.hasExpandedThisOpen)
                        NumberAnimation {
                            duration: 600
                            easing.type: Easing.OutCubic
                        }
                    }

                    SmoothRect {
                        anchors.fill: parent
                        radius: osdContainer.radius
                        color: Theme.isBarTranslucent ? "transparent" : Theme.bg
                        borderWidth: 0
                        z: -2

                        Behavior on color {
                            enabled: osdStage.visible && osdStage.opacity > 0.05
                            ColorAnimation { duration: 180 }
                        }
                    }

                    LiquidGlassOverlay {
                        active: Theme.isBarTranslucent
                        radius: osdContainer.radius
                        showRim: false
                        showGradient: true
                        z: -1
                    }

                    // Mantém opacidade interna em 1.0 para GlassOuterShadow pré-pintar durante o carregamento invisível (fade feito no osdStage)
                    opacity: 1.0
                    scale: (osdWin.isWarmingActive || (osdWin.shouldShowContent && osdWin.hasLoadedOnGpu && osdWin.hasEnteredFrame && !osdWin.isCircleOut)) ? 1.0 : 0.86

                    Behavior on scale {
                        enabled: !root.isWarming && osdWin.hasLoadedOnGpu
                        NumberAnimation {
                            duration: (osdWin.isCircleOut || !osdWin.shouldShowContent) ? 130 : 150
                            easing.type: (osdWin.isCircleOut || !osdWin.shouldShowContent) ? Easing.OutCubic : Easing.OutBack
                            easing.overshoot: 1.12
                        }
                    }

                    Item {
                        id: osdRevealClip
                        anchors.fill: parent
                        clip: true

                        // ==========================================================
                        // MODO 1: BARRA DE PROGRESSO (Volume, Brilho e Microfone estilo iOS HUD)
                        // ==========================================================
                        Row {
                            visible: osdWin.isLevelMode
                            anchors.left: parent.left
                            anchors.leftMargin: root.osdLeftPadding
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(0, osdWin.targetWidth - root.osdLeftPadding - root.osdRightPadding)
                            spacing: root.osdSpacing

                            OsdGlassBadge {
                                id: levelBadge
                                anchors.verticalCenter: parent.verticalCenter
                                badgeSize: root.osdCircleSize
                                iconSource: osdWin.isLevelMode ? root.osdIconSource : ""
                                fallbackGlyph: root.osdGlyph
                                isDimmed: root.osdMuted
                                animateState: !root.suppressInnerAnim
                            }

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.max(92, osdWin.targetWidth - root.osdLeftPadding - root.osdCircleSize - root.osdSpacing - root.osdSpacing - 36 - root.osdRightPadding)
                                height: 6
                                radius: 3
                                opacity: osdWin.detailsProgress
                                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.15 : 0.12)

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    radius: 3
                                    width: Math.max(0, Math.min(parent.width, (root.osdValue / 100.0) * parent.width))
                                    color: root.osdMuted ? Theme.muted : Theme.accent
                                    opacity: root.osdMuted ? 0.40 : 1.0

                                    Behavior on width {
                                        enabled: !root.suppressInnerAnim
                                        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                                    }
                                    Behavior on opacity {
                                        enabled: !root.suppressInnerAnim
                                        NumberAnimation { duration: 150 }
                                    }
                                }
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 36
                                horizontalAlignment: Text.AlignRight
                                text: root.osdMuted ? I18n.t("muted") : (root.osdValue + "%")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: Theme.fg
                                opacity: (root.osdMuted ? 0.55 : 0.92) * osdWin.detailsProgress

                                Behavior on opacity {
                                    enabled: !root.suppressInnerAnim
                                    NumberAnimation { duration: 150 }
                                }
                            }
                        }

                        // ==========================================================
                        // MODO 2: STATUS / ALTERNÂNCIA (Microfone, Bluetooth, Wi-Fi, Tema, Workspace)
                        // ==========================================================
                        Row {
                            visible: root.osdType !== "volume" && root.osdType !== "brightness" && root.osdType !== "micVolume" && root.osdType !== "media"
                            anchors.left: parent.left
                            anchors.leftMargin: root.osdLeftPadding
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(0, osdWin.targetWidth - root.osdLeftPadding - root.osdRightPadding)
                            spacing: root.osdSpacing

                            OsdGlassBadge {
                                id: statusBadge
                                anchors.verticalCenter: parent.verticalCenter
                                badgeSize: root.osdCircleSize
                                iconSource: (!osdWin.isLevelMode && root.osdType !== "media") ? root.osdIconSource : ""
                                fallbackGlyph: root.osdGlyph
                                isWorkspaceBadge: root.osdType === "workspace"
                                isDimmed: !root.osdActive
                                animateState: !root.suppressInnerAnim
                            }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1
                                width: Math.max(100, osdWin.targetWidth - root.osdLeftPadding - root.osdCircleSize - root.osdSpacing - root.osdSpacing - 6 - root.osdRightPadding)
                                opacity: osdWin.detailsProgress

                                Text {
                                    text: root.osdTitle
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.weight: Font.DemiBold
                                    font.pixelSize: 12
                                    color: Theme.fg
                                    elide: Text.ElideRight
                                    width: parent.width
                                }

                                Text {
                                    text: root.osdSubtitle
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.weight: Font.Medium
                                    font.pixelSize: 10
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                                    opacity: root.osdActive ? 1.0 : 0.65
                                    elide: Text.ElideRight
                                    width: parent.width
                                }
                            }

                            SmoothRect {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 6
                                height: 6
                                radius: 3
                                opacity: osdWin.detailsProgress
                                color: root.osdActive
                                    ? (Theme.isDark ? Qt.rgba(0.46, 0.78, 0.52, 0.82) : Qt.rgba(0.20, 0.58, 0.28, 0.82))
                                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.28)
                            }
                        }

                        // ==========================================================
                        // MODO 3: MUDANÇA DE FAIXA MUSICAL SPOTIFY (Capa circular + Waveform estilo Dynamic Island)
                        // ==========================================================
                        Row {
                            visible: root.osdType === "media"
                            anchors.left: parent.left
                            anchors.leftMargin: root.osdLeftPadding
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.max(0, osdWin.targetWidth - root.osdLeftPadding - root.osdRightPadding)
                            spacing: root.osdSpacing

                            OsdGlassBadge {
                                id: mediaBadge
                                anchors.verticalCenter: parent.verticalCenter
                                badgeSize: root.osdCircleSize
                                artSource: (root.osdType === "media" && root.osdArtUrl.length > 0) ? root.osdArtUrl : ""
                                iconSource: (root.osdType === "media") ? root.resolveOsdIconUrl("media") : ""
                                fallbackGlyph: "󰎈"
                                artRadius: root.osdCircleSize / 2
                            }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1
                                width: Math.max(120, osdWin.targetWidth - root.osdLeftPadding - root.osdCircleSize - root.osdSpacing - root.osdSpacing - 14 - root.osdRightPadding)
                                opacity: osdWin.detailsProgress

                                Text {
                                    text: root.osdTitle.length > 0 ? root.osdTitle : I18n.t("spotifyMedia")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.weight: Font.DemiBold
                                    font.pixelSize: 12
                                    color: Theme.fg
                                    elide: Text.ElideRight
                                    width: parent.width
                                }

                                Text {
                                    visible: root.osdSubtitle.length > 0
                                    text: root.osdSubtitle
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.weight: Font.Medium
                                    font.pixelSize: 10
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                                    elide: Text.ElideRight
                                    width: parent.width
                                }
                            }

                            Row {
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2
                                width: 14
                                height: 14
                                opacity: osdWin.detailsProgress

                                Rectangle {
                                    width: 3; height: 7; radius: 1.5
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: Theme.accent
                                }
                                Rectangle {
                                    width: 3; height: 13; radius: 1.5
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: Theme.accent
                                }
                                Rectangle {
                                    width: 3; height: 9; radius: 1.5
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: Theme.accent
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
