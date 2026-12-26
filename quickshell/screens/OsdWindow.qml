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

    // Padrão geométrico unificado em todos os modos (padding em todas as direções e respiro esquerdo maior)
    readonly property int osdHeight: 56
    readonly property int osdCircleSize: 42
    readonly property int osdLeftPadding: 9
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
    property string osdType: "volume" // "volume", "brightness", "microphone", "bluetooth", "wifi", "theme", "workspace", "media"
    property int osdValue: 50
    property bool osdMuted: false
    property string pendingMediaAction: "toggle"
    property bool osdActive: true
    property string osdTitle: ""
    property string osdSubtitle: ""
    property string osdGlyph: "󰕾"
    property string osdArtUrl: ""
    property bool isInitialized: false
    property bool hasSeenMediaBaseline: false
    property string lastMediaTrackKey: ""
    property var activeSpecialByMonitor: ({})
    property string lastReportedWorkspaceKey: ""
    property bool lastReportedThemeDark: Theme.isDark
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
            let monName = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) ? Hyprland.focusedMonitor.name : "";
            if (monName.length > 0 && root.activeSpecialByMonitor[monName]) {
                root.lastReportedWorkspaceKey = root.activeSpecialByMonitor[monName];
            } else if (Hyprland.focusedWorkspace) {
                root.lastReportedWorkspaceKey = root.workspaceKeyFor(Hyprland.focusedWorkspace.id, Hyprland.focusedWorkspace.name);
            }
            root.isInitialized = true;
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

    // Timer de auto-ocultação do OSD (2400ms para música e conexão Bluetooth, 1800ms padrão)
    Timer {
        id: hideTimer
        interval: (root.osdType === "media" || root.osdType === "bluetooth") ? 2400 : 1800
        repeat: false
        onTriggered: {
            root.isOsdVisible = false;
        }
    }

    // Garante que o OSD normal permaneça oculto sempre que a tela estiver bloqueada
    Connections {
        target: WidgetManager
        function onIsScreenLockedChanged() {
            if (WidgetManager.isScreenLocked) {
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
        root.osdTitle = title || "";
        root.osdSubtitle = artist || "";
        root.osdArtUrl = artUrl || "";
        root.isOsdVisible = true;
        hideTimer.restart();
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
        if (root.osdMuted) {
            root.osdGlyph = "󰝟";
        } else if (root.osdValue === 0) {
            root.osdGlyph = "󰕿";
        } else if (root.osdValue < 50) {
            root.osdGlyph = "󰖀";
        } else {
            root.osdGlyph = "󰕾";
        }
        root.isOsdVisible = true;
        hideTimer.restart();
    }

    function showBrightness(pct): void {
        let clampedPct = Math.max(1, Math.min(100, pct));
        let glyph = (clampedPct < 33) ? "󰃞" : ((clampedPct < 66) ? "󰃟" : "󰃠");
        if (WidgetManager.isScreenLocked) {
            WidgetManager.triggerLockFeedback("brightness", glyph, "", "", "", clampedPct, false, true);
            return;
        }
        root.osdType = "brightness";
        root.osdValue = clampedPct;
        root.osdMuted = false;
        root.osdGlyph = glyph;
        root.isOsdVisible = true;
        hideTimer.restart();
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
        root.osdTitle = I18n.t("microphone");
        root.osdSubtitle = isMuted ? I18n.t("muted") : I18n.t("active");
        root.isOsdVisible = true;
        hideTimer.restart();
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
        root.osdTitle = cleanName.length > 0 ? cleanName : I18n.t("bluetooth");
        if (isConn) {
            root.osdSubtitle = (batt >= 0 && batt <= 100)
                ? (I18n.t("connected") + " • " + batt + "%")
                : I18n.t("connected");
        } else {
            root.osdSubtitle = I18n.t("disconnected");
        }
        root.isOsdVisible = true;
        hideTimer.restart();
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
        root.osdTitle = I18n.t("bluetooth");
        root.osdSubtitle = powered ? (deviceName && deviceName.length > 0 ? deviceName : I18n.t("on")) : I18n.t("off");
        root.isOsdVisible = true;
        hideTimer.restart();
    }

    function showWifi(powered, ssid): void {
        root.osdType = "wifi";
        root.osdActive = !!powered;
        root.osdGlyph = "󰤨";
        root.osdTitle = I18n.t("wifi");
        root.osdSubtitle = powered ? (ssid && ssid.length > 0 ? ssid : I18n.t("on")) : I18n.t("off");
        root.isOsdVisible = true;
        hideTimer.restart();
    }

    function showTheme(isDark): void {
        root.osdType = "theme";
        root.osdActive = true;
        root.osdGlyph = isDark ? "󰖔" : "󰖙";
        root.osdTitle = I18n.t("theme");
        root.osdSubtitle = isDark ? I18n.t("darkMode") : I18n.t("lightMode");
        root.isOsdVisible = true;
        hideTimer.restart();
    }

    function showDisplayMode(mirrored): void {
        root.osdType = "display";
        root.osdActive = !!mirrored;
        root.osdGlyph = mirrored ? "󰍹" : "󰍺";
        root.osdTitle = mirrored ? I18n.t("displayCloneMode") : I18n.t("displayExtendedMode");
        root.osdSubtitle = mirrored ? "Clone" : "Extended";
        root.isOsdVisible = true;
        hideTimer.restart();
    }

    function showSpecialWorkspace(name): void {
        let clean = (name || "").replace("special:", "").trim();
        if (clean.toLowerCase() === "minimized") return;
        root.osdType = "workspace";
        root.osdActive = true;
        root.osdGlyph = ""; // Varinha mágica dentro do círculo (nf-fa-magic)
        root.osdTitle = I18n.t("specialWorkspace");
        if (clean.length > 0) {
            clean = clean.charAt(0).toUpperCase() + clean.slice(1);
        } else {
            clean = "Magic";
        }
        root.osdSubtitle = clean;
        root.isOsdVisible = true;
        hideTimer.restart();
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
        root.osdTitle = I18n.t("workspace");
        root.osdSubtitle = isNumeric ? I18n.formatNumberWord(numVal) : n;
        root.isOsdVisible = true;
        hideTimer.restart();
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
            let monName = (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) ? Hyprland.focusedMonitor.name : "";
            let openSpecial = (monName.length > 0 && root.activeSpecialByMonitor[monName]) ? root.activeSpecialByMonitor[monName] : "";
            if (openSpecial.length > 0) {
                if (root.lastReportedWorkspaceKey !== openSpecial) {
                    root.lastReportedWorkspaceKey = openSpecial;
                    root.showSpecialWorkspace(openSpecial);
                }
                return;
            }

            let ws = Hyprland.focusedWorkspace;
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

    // Monitoramento nativo de alternância de Tema Claro / Escuro (ignora carga inicial de boot/reload)
    Connections {
        target: Theme

        function onIsDarkChanged() {
            if (!root.isInitialized) {
                root.lastReportedThemeDark = Theme.isDark;
                return;
            }
            if (root.lastReportedThemeDark !== Theme.isDark) {
                root.lastReportedThemeDark = Theme.isDark;
                root.showTheme(Theme.isDark);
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

            screen: modelData
            anchors.bottom: true
            anchors.left: true
            anchors.right: true
            color: "transparent"

            // Margem inferior: 42px acima do rodapé da tela (respiro amplo para cápsula de 56px + sombra a 45º)
            margins.bottom: 42
            implicitHeight: 112

            // Não empurra outras janelas e fica na camada Overlay por cima de tudo
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-osd"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            // Máscara vazia: 100% transparente a cliques (click-through absoluto)
            mask: Region {}

            // Desativa renderização quando não está na tela em foco, está bloqueado ou totalmente invisível (economia de GPU Intel UHD 620)
            visible: !WidgetManager.isScreenLocked && osdWin.isTargetScreen && (root.isOsdVisible || osdContainer.opacity > 0.001)

            // Sombra de Elevação Topo-Frontal Triangular Unificada (Sólido e Translucent — 0 FBOs)
            GlassOuterShadow {
                anchors.fill: osdContainer
                active: osdWin.visible
                radius: osdContainer.radius
                opacity: osdContainer.opacity
                scale: osdContainer.scale
                z: -1
            }

            // Cápsula do OSD (Estilo DynamicBar adaptada para métricas e mudança de faixa)
            Rectangle {
                id: osdContainer
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: parent.verticalCenter

                // Dimensões unificadas para todos os modos: 296x56 para música, 256x56 para métricas/status
                width: root.osdType === "media" ? 296 : 256
                height: root.osdHeight
                radius: root.osdHeight / 2

                Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                // Estética limpa sem bordas: sólido Theme.bg ou vidro fosco com degradê em LiquidGlassOverlay
                color: Theme.isBarTranslucent ? "transparent" : Theme.bg
                border.width: 0
                border.color: "transparent"
                antialiasing: true

                Behavior on color { ColorAnimation { duration: 180 } }

                LiquidGlassOverlay {
                    active: Theme.isBarTranslucent
                    radius: osdContainer.radius
                    showRim: false
                    showGradient: true
                    z: -1
                }

                // Transição suave de opacidade e escala elástica (física Jelly da DynamicBar)
                opacity: (root.isOsdVisible && osdWin.isTargetScreen) ? 1.0 : 0.0
                scale: (root.isOsdVisible && osdWin.isTargetScreen) ? 1.0 : 0.85

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }

        Behavior on scale {
            NumberAnimation { duration: 220; easing.type: Easing.OutBack; easing.overshoot: 1.15 }
        }

        // ==========================================================
        // MODO 1: BARRA DE PROGRESSO (Volume e Brilho)
        // ==========================================================
        Row {
            visible: root.osdType === "volume" || root.osdType === "brightness"
            anchors.left: parent.left
            anchors.leftMargin: root.osdLeftPadding
            anchors.right: parent.right
            anchors.rightMargin: root.osdRightPadding
            anchors.verticalCenter: parent.verticalCenter
            spacing: root.osdSpacing

            // Ícone circular em destaque padronizado (zero bordas)
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: root.osdCircleSize
                height: root.osdCircleSize
                radius: root.osdCircleSize / 2
                color: root.osdMuted ? Theme.surfaceHover : Theme.accentSurface
                border.width: 0
                border.color: "transparent"

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    anchors.centerIn: parent
                    text: root.osdGlyph
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 18
                    color: root.osdMuted ? Theme.muted : Theme.accent
                    opacity: root.osdMuted ? 0.40 : 1.0

                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }
            }

            // Barra de Progresso Horizontal
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(100, osdContainer.width - root.osdLeftPadding - root.osdCircleSize - root.osdSpacing - root.osdSpacing - 38 - root.osdRightPadding)
                height: 6
                radius: 3
                color: Theme.surfaceHover

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    radius: 3
                    width: Math.max(0, Math.min(parent.width, (root.osdValue / 100.0) * parent.width))
                    color: root.osdMuted ? Theme.muted : Theme.accent
                    opacity: root.osdMuted ? 0.35 : 1.0

                    Behavior on width {
                        NumberAnimation { duration: 120; easing.type: Easing.OutCubic }
                    }
                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }
            }

            // Percentual
            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: 38
                horizontalAlignment: Text.AlignRight
                text: root.osdMuted ? I18n.t("muted") : (root.osdValue + "%")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                font.bold: true
                color: root.osdMuted ? Theme.muted : Theme.fg
                opacity: root.osdMuted ? 0.5 : 1.0

                Behavior on color { ColorAnimation { duration: 150 } }
                Behavior on opacity { NumberAnimation { duration: 150 } }
            }
        }

        // ==========================================================
        // MODO 2: STATUS / ALTERNÂNCIA (Microfone, Bluetooth, Wi-Fi, Tema, Workspace)
        // ==========================================================
        Row {
            visible: root.osdType !== "volume" && root.osdType !== "brightness" && root.osdType !== "media"
            anchors.left: parent.left
            anchors.leftMargin: root.osdLeftPadding
            anchors.right: parent.right
            anchors.rightMargin: root.osdRightPadding
            anchors.verticalCenter: parent.verticalCenter
            spacing: root.osdSpacing

            // Ícone circular em destaque padronizado (zero bordas)
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: root.osdCircleSize
                height: root.osdCircleSize
                radius: root.osdCircleSize / 2
                color: root.osdActive ? Theme.accentSurface : Theme.surfaceHover
                border.width: 0
                border.color: "transparent"

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    anchors.centerIn: parent
                    text: root.osdGlyph
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: root.osdType === "workspace"
                    font.pixelSize: root.osdType === "workspace" ? (root.osdGlyph === "" ? 18 : (root.osdGlyph.length > 1 ? 14 : 17)) : 18
                    color: root.osdActive ? Theme.accent : Theme.muted
                    opacity: root.osdActive ? 1.0 : 0.40

                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on opacity { NumberAnimation { duration: 150 } }
                }
            }

            // Textos de Título e Subtítulo
            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: 1
                width: Math.max(120, osdContainer.width - root.osdLeftPadding - root.osdCircleSize - root.osdSpacing - root.osdRightPadding)

                Text {
                    text: root.osdTitle
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 12
                    color: Theme.fg
                    elide: Text.ElideRight
                    width: parent.width
                }

                Text {
                    text: root.osdSubtitle
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: root.osdActive ? Theme.accent : Theme.muted
                    elide: Text.ElideRight
                    width: parent.width
                }
            }
        }

        // ==========================================================
        // MODO 3: MUDANÇA DE FAIXA MUSICAL SPOTIFY (Mesmo círculo 42x42 e padding uniforme)
        // ==========================================================
        Row {
            visible: root.osdType === "media"
            anchors.left: parent.left
            anchors.leftMargin: root.osdLeftPadding
            anchors.right: parent.right
            anchors.rightMargin: root.osdRightPadding
            anchors.verticalCenter: parent.verticalCenter
            spacing: root.osdSpacing

            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: root.osdCircleSize
                height: root.osdCircleSize
                radius: root.osdCircleSize / 2
                color: Theme.surfaceHover
                border.width: 0
                border.color: "transparent"

                RoundedImage {
                    id: osdArtImg
                    anchors.fill: parent
                    radius: root.osdCircleSize / 2
                    source: (root.osdType === "media" && root.osdArtUrl.length > 0) ? root.osdArtUrl : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: true
                    sourceSize: Qt.size(128, 128)
                }

                Text {
                    anchors.centerIn: parent
                    visible: osdArtImg.status !== Image.Ready
                    text: "󰎈"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 18
                    color: Theme.accent
                }
            }

            Column {
                anchors.verticalCenter: parent.verticalCenter
                spacing: 1
                width: Math.max(120, osdContainer.width - root.osdLeftPadding - root.osdCircleSize - root.osdSpacing - root.osdRightPadding)

                Text {
                    text: root.osdTitle.length > 0 ? root.osdTitle : I18n.t("spotifyMedia")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 12
                    color: Theme.fg
                    elide: Text.ElideRight
                    width: parent.width
                }

                Text {
                    visible: root.osdSubtitle.length > 0
                    text: root.osdSubtitle
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.muted
                    elide: Text.ElideRight
                    width: parent.width
                }
            }
        }
            }
        }
    }
}
