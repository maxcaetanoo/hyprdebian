//@ pragma UseQApplication
import QtQuick
import Quickshell
import Quickshell.Io
import "components"
import "i18n"

ShellRoot {
    id: root

    // Controle de prontidão inicial do tema: impede a DynamicBar de abrir com cores de fallback antes do Pywal carregar
    property bool isThemeLoaded: false
    property bool isAccentLoaded: false
    property bool themeFallbackTimedOut: false
    readonly property bool isThemeReady: (root.isThemeLoaded && root.isAccentLoaded) || root.themeFallbackTimedOut

    Timer {
        id: themeReadyFallbackTimer
        interval: 800
        running: !root.isThemeReady
        repeat: false
        onTriggered: root.themeFallbackTimedOut = true
    }

    // Processo para carregar as cores do Pywal dinamicamente via C backend (~/.local/bin/qs-theme)
    Process {
        id: themeLoader
        command: ["qs-theme"]
        stdout: SplitParser {
            onRead: data => {
                Theme.loadFromJson(data);
            }
        }
        onExited: {
            root.isThemeLoaded = true;
        }
    }

    // Processo para carregar o idioma salvo no cache (~/.cache/quickshell/locale)
    Process {
        id: localeLoader
        command: ["cat", Theme.cacheDir + "/locale"]
        stdout: SplitParser {
            onRead: data => {
                let loc = data.trim();
                if (loc === "pt-BR" || loc === "en-US") {
                    I18n.locale = loc;
                }
            }
        }
    }

    // Processo para carregar a cor de destaque salva no cache (~/.cache/quickshell/accent)
    Process {
        id: accentLoader
        command: ["cat", Theme.cacheDir + "/accent"]
        stdout: SplitParser {
            onRead: data => {
                let key = data.trim();
                if (key.length > 0) {
                    Theme.setAccentKey(key);
                }
            }
        }
        onExited: {
            root.isAccentLoaded = true;
        }
    }

    // Processo leve para sincronizar família/tema ativo de ícones e cursor (~/.local/bin/qs-theme appearance)
    Process {
        id: appearanceLoader
        command: ["qs-theme", "appearance"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.icon_family || parsed.active_icon_theme) {
                        Theme.setIconState(parsed.icon_family || "", parsed.active_icon_theme || "");
                    }
                    if (parsed.cursor_family || parsed.active_cursor_theme) {
                        Theme.setCursorState(parsed.cursor_family || "", parsed.active_cursor_theme || "");
                    }
                } catch (e) {}
            }
        }
    }

    // Processo assíncrono para persistir alterações de idioma no cache
    Process {
        id: localeSaver
    }

    // Processo assíncrono para persistir alterações de cor de destaque no cache
    Process {
        id: accentSaver
    }

    // Processo para carregar e persistir o modo Translucent global + estado de Economia de Energia (Quickshell + hyprbars)
    property bool hasLoadedBarTranslucent: false
    property bool suppressNextTranslucentReload: false

    Process {
        id: barTranslucentLoader
        command: [
            "sh",
            "-c",
            "p=$(cat '" + Theme.cacheDir + "/power_profile' 2>/dev/null | tr -d ' \\r\\n'); [ -z \"$p\" ] && p=1; t=$(cat '" + Theme.cacheDir + "/bar_translucent' 2>/dev/null | tr -d ' \\r\\n'); [ -z \"$t\" ] && t=1; h=$(cat '" + Theme.cacheDir + "/bar_autohide' 2>/dev/null | tr -d ' \\r\\n'); [ -z \"$h\" ] && h=0; g=$(cat '" + Theme.cacheDir + "/game_mode' 2>/dev/null | tr -d ' \\r\\n'); [ -z \"$g\" ] && g=0; b=$(cat '" + Theme.cacheDir + "/autostart_pending' 2>/dev/null | tr -d ' \\r\\n'); [ -z \"$b\" ] && b=0; bm=$(cat '" + Theme.cacheDir + "/bar_battery_mode' 2>/dev/null | tr -d ' \\r\\n'); [ -z \"$bm\" ] && bm=inside; printf '%s %s %s %s %s %s\\n' \"$p\" \"$t\" \"$h\" \"$g\" \"$b\" \"$bm\""
        ]
        stdout: SplitParser {
            onRead: data => {
                let parts = data.trim().split(/\s+/);
                let isEco = (parts.length > 0 && parts[0] === "0");
                let isTrans = (parts.length > 1) ? (parts[1] === "1" || parts[1] === "true") : true;
                let isAutoHide = (parts.length > 2) ? (parts[2] === "1" || parts[2] === "true") : false;
                let isGameMode = (parts.length > 3) ? (parts[3] === "1" || parts[3] === "true") : false;
                let isBootPending = (parts.length > 4) ? (parts[4] === "1" || parts[4] === "true") : false;
                let batMode = (parts.length > 5) ? parts[5] : "inside";
                Theme.syncPowerSaverState(isEco, isTrans);
                Theme.setBarAutoHide(isAutoHide);
                Theme.setBarBatteryMode(batMode);
                WidgetManager.gameModeEnabled = isGameMode;
                if (isBootPending) {
                    WidgetManager.isBootTransitionPending = true;
                }
            }
        }
        onExited: {
            root.hasLoadedBarTranslucent = true;
            Theme.isBarPrefsLoaded = true;
        }
    }

    // Resiliência: garante liberação das preferências caso o loader inicial falhe por qualquer motivo
    Timer {
        id: barPrefsFallbackTimer
        interval: 600
        repeat: false
        running: !Theme.isBarPrefsLoaded
        onTriggered: {
            root.hasLoadedBarTranslucent = true;
            Theme.isBarPrefsLoaded = true;
        }
    }

    Process {
        id: barTranslucentSaver
        onExited: {
            Theme.isThemeSwitching = false;
            Theme.osdTranslucentCommitRequested();
        }
    }

    property bool pendingBarAutoHideSave: false

    Process {
        id: barAutoHideSaver
        onExited: {
            if (root.pendingBarAutoHideSave) {
                root.pendingBarAutoHideSave = false;
                root.flushBarAutoHideSave();
            }
        }
    }

    function flushBarAutoHideSave(): void {
        if (barAutoHideSaver.running) {
            root.pendingBarAutoHideSave = true;
            return;
        }
        let val = Theme.isBarAutoHide ? "1" : "0";
        barAutoHideSaver.command = [
            "/bin/sh",
            "-c",
            "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + val + "' > '" + Theme.cacheDir + "/bar_autohide.tmp' && mv -f '" + Theme.cacheDir + "/bar_autohide.tmp' '" + Theme.cacheDir + "/bar_autohide'"
        ];
        barAutoHideSaver.running = true;
    }

    property bool pendingBarBatteryModeSave: false

    Process {
        id: barBatteryModeSaver
        onExited: {
            if (root.pendingBarBatteryModeSave) {
                root.pendingBarBatteryModeSave = false;
                root.flushBarBatteryModeSave();
            }
        }
    }

    function flushBarBatteryModeSave(): void {
        if (barBatteryModeSaver.running) {
            root.pendingBarBatteryModeSave = true;
            return;
        }
        let val = Theme.barBatteryMode;
        barBatteryModeSaver.command = [
            "/bin/sh",
            "-c",
            "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + val + "' > '" + Theme.cacheDir + "/bar_battery_mode.tmp' && mv -f '" + Theme.cacheDir + "/bar_battery_mode.tmp' '" + Theme.cacheDir + "/bar_battery_mode'"
        ];
        barBatteryModeSaver.running = true;
    }

    Connections {
        target: Theme
        function onAccentKeyChanged() {
            accentSaver.running = false;
            accentSaver.command = ["sh", "-c", "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + Theme.accentKey + "' > '" + Theme.cacheDir + "/accent'"];
            accentSaver.running = true;
        }
        function onIsBarTranslucentChanged() {
            if (!root.hasLoadedBarTranslucent) {
                return;
            }
            if (root.suppressNextTranslucentReload) {
                root.suppressNextTranslucentReload = false;
                Theme.osdTranslucentCommitRequested();
                return;
            }
            Theme.isThemeSwitching = true;
            barTranslucentSaver.running = false;
            barTranslucentSaver.command = [
                "sh",
                "-c",
                "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + (Theme.isBarTranslucent ? "1" : "0") + "' > '" + Theme.cacheDir + "/bar_translucent' && hyprctl reload >/dev/null 2>&1 || true; if command -v qs-sddm >/dev/null 2>&1; then (qs-sddm sync >/dev/null 2>&1 || true) & fi"
            ];
            barTranslucentSaver.running = true;
        }
        function onIsBarAutoHideChanged() {
            if (!root.hasLoadedBarTranslucent) {
                return;
            }
            root.flushBarAutoHideSave();
        }
        function onBarBatteryModeChanged() {
            if (!root.hasLoadedBarTranslucent) {
                return;
            }
            root.flushBarBatteryModeSave();
        }
    }

    // Processo para restaurar o perfil de energia salvo no cache (~/.cache/quickshell/power_profile)
    Process {
        id: powerProfileLoader
        command: [Theme.binDir + "/qs-control", "apply-power-profile"]
    }

    // Processo para restaurar estado do Modo Jogo salvo no cache (~/.cache/quickshell/game_mode)
    Process {
        id: gameModeLoader
        command: [Theme.binDir + "/qs-control", "apply-game-mode"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.game_mode !== undefined) {
                        WidgetManager.gameModeEnabled = (parsed.game_mode === 1);
                    }
                } catch (e) {}
            }
        }
    }

    // Processo para iniciar o daemon de Timers/Alarmes e recuperar timers interrompidos (~/.local/bin/qs-timer daemon)
    Process {
        id: timerDaemonStarter
        command: [Theme.binDir + "/qs-timer", "daemon"]
    }

    // Processo para iniciar o daemon nativo de Clipboard Wayland (~/.local/bin/qs-clipboard daemon)
    Process {
        id: clipboardDaemonStarter
        command: [Theme.binDir + "/qs-clipboard", "daemon"]
    }

    // Provisionamento idempotente automático de templates Pywal, Kvantum e Dolphin na inicialização
    Process {
        id: ecosystemProvisioner
        command: ["/bin/sh", "-c", "\"$HOME/.config/quickshell/install.sh\" --ensure-user-config"]
    }

    // Processo para auto-conectar dispositivos Bluetooth pareados por perto na inicialização
    Process {
        id: btAutoConnectLoader
        command: [Theme.binDir + "/qs-bluetooth", "auto-connect"]
    }

    // Serviço em segundo plano para monitoramento e alertas de bateria Bluetooth (20%, 15%, 10%)
    BluetoothBatteryService {
        id: btBatteryService
    }

    Connections {
        target: I18n
        function onLocaleChanged() {
            localeSaver.command = ["sh", "-c", "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + I18n.locale + "' > '" + Theme.cacheDir + "/locale'"];
            localeSaver.running = true;
        }
    }

    // IPC Handler para Hot Reload das Cores, Ícones e Cursor (sem reiniciar o Quickshell)
    IpcHandler {
        target: "theme"

        function reload(): void {
            themeLoader.running = true;
            appearanceLoader.running = true;
        }

        function beginSwitch(): void {
            Theme.isThemeSwitching = true;
        }

        function endSwitch(): void {
            Theme.isThemeSwitching = false;
            Theme.osdThemeCommitRequested();
        }

        function getBg(): string {
            return Theme.bg.toString();
        }

        function getFg(): string {
            return Theme.fg.toString();
        }

        function getAccent(): string {
            return Theme.accentKey;
        }

        function getAccentColor(): string {
            return Theme.accent.toString();
        }

        function setAccent(key: string): void {
            Theme.setAccentKey(key);
        }

        function setIcons(family: string, themeName: string): void {
            Theme.setIconState(family, themeName);
        }

        function setCursor(family: string, themeName: string): void {
            Theme.setCursorState(family, themeName);
        }

        function toggleBarTranslucent(): void {
            Theme.toggleBarTranslucent();
        }

        function setBarTranslucent(enabled: bool): void {
            Theme.setBarTranslucent(enabled);
        }

        function isBarTranslucent(): bool {
            return Theme.isBarTranslucent;
        }

        function toggleBarAutoHide(): void {
            Theme.toggleBarAutoHide();
        }

        function setBarAutoHide(enabled: bool): void {
            Theme.setBarAutoHide(enabled);
        }

        function isBarAutoHide(): bool {
            return Theme.isBarAutoHide;
        }

        function syncPowerSaverState(powerSaver: bool, translucent: bool): void {
            let nextTrans = powerSaver ? false : translucent;
            if (Theme.isBarTranslucent !== nextTrans) {
                root.suppressNextTranslucentReload = true;
            }
            Theme.syncPowerSaverState(powerSaver, translucent);
        }
    }

    // IPC Handler para controle dinâmico do Idioma (padrão en-US, com suporte a pt-BR)
    IpcHandler {
        target: "locale"

        function set(lang: string): void {
            I18n.setLocale(lang);
        }

        function toggle(): void {
            I18n.toggleLocale();
        }

        function get(): string {
            return I18n.locale;
        }
    }

    // IPC Handler para telemetria e testes do monitor de bateria unificado (Sistema + Bluetooth + USB/HID)
    IpcHandler {
        target: "btBattery"

        function check(): void {
            btBatteryService.checkNow();
        }

        function status(): string {
            return JSON.stringify(btBatteryService.getAlertStates());
        }

        function devices(): string {
            return JSON.stringify(btBatteryService.getDevicesSnapshot());
        }

        function testAlert(mac: string, level: int): void {
            btBatteryService.simulateBattery(mac, level);
        }
    }

    IpcHandler {
        target: "batteryMonitor"

        function check(): void {
            btBatteryService.checkNow();
        }

        function status(): string {
            return JSON.stringify(btBatteryService.getAlertStates());
        }

        function devices(): string {
            return JSON.stringify(btBatteryService.getDevicesSnapshot());
        }

        function test(devId: string, name: string, kind: string, percent: int, charging: bool, full: bool): void {
            btBatteryService.simulateDeviceEvent(devId, name, kind, percent, charging, full);
        }

        function setBarMode(mode: string): void {
            Theme.setBarBatteryMode(mode);
        }

        function getBarMode(): string {
            return Theme.barBatteryMode;
        }
    }

    // IPC Handler para controle direto do Modo Jogo (Game Mode)
    IpcHandler {
        target: "gameMode"

        function toggle(): void {
            WidgetManager.toggleGameMode();
        }

        function set(enabled: bool): void {
            WidgetManager.setGameMode(enabled);
        }

        function status(): bool {
            return WidgetManager.gameModeEnabled;
        }
    }

    Component.onCompleted: {
        // Captura monitores iniciais para detecção precisa de desconexões futuras
        root.knownScreenNames = root.captureScreenNames();
        // Carrega cores ativas, idioma, perfil de energia, modo jogo, daemon de timers e layout da Central em cache na inicialização
        themeLoader.running = true;
        localeLoader.running = true;
        accentLoader.running = true;
        barTranslucentLoader.running = true;
        appearanceLoader.running = true;
        powerProfileLoader.running = true;
        gameModeLoader.running = true;
        timerDaemonStarter.running = true;
        clipboardDaemonStarter.running = true;
        ecosystemProvisioner.running = true;
        btAutoConnectLoader.running = true;
        if (!CCLayout.isLoaded) {
            CCLayout.loaderProc.running = true;
        }
    }

    // Janela de Plano de Fundo (Papel de Parede Nativo - Isolada por ShellModuleBoundary)
    ShellModuleBoundary {
        id: wallpaperBoundary
        moduleName: "WallpaperWindow.qml"
        sourceFile: Qt.resolvedUrl("screens/WallpaperWindow.qml")
        errorIndex: 0
    }

    // Cortina de transição suave do SDDM para a área de trabalho (carregada apenas no boot até o shell ficar pronto)
    ShellModuleBoundary {
        id: startupTransitionBoundary
        moduleName: "StartupTransitionWindow.qml"
        sourceFile: Qt.resolvedUrl("screens/StartupTransitionWindow.qml")
        active: WidgetManager.isBootTransitionPending
        errorIndex: 17
    }

    // Janela de Bloqueio em Camada Overlay (Isolada por ShellModuleBoundary)
    ShellModuleBoundary {
        id: lockBoundary
        moduleName: "LockWindow.qml"
        sourceFile: Qt.resolvedUrl("screens/LockWindow.qml")
        errorIndex: 1
    }

    // Barra Flutuante estilo iPhone com Modo Jelly Liquid (Isolada por ShellModuleBoundary)
    // Só é instanciada/exibida após o tema Pywal e o accent salvos serem carregados (evita flash de cores padrão)
    ShellModuleBoundary {
        id: dynamicBarBoundary
        moduleName: "DynamicBar.qml"
        sourceFile: Qt.resolvedUrl("screens/DynamicBar.qml")
        active: root.isThemeReady
        errorIndex: 2
    }

    // Gestor de Notificações com Suporte a Botões Interativos (Isolado por ShellModuleBoundary)
    ShellModuleBoundary {
        id: notificationBoundary
        moduleName: "NotificationPopup.qml"
        sourceFile: Qt.resolvedUrl("screens/NotificationPopup.qml")
        errorIndex: 3
    }

    // Recria as superfícies Wayland (zwlr_layer_surface_v1) de DynamicBar e NotificationPopup
    // sempre que um monitor é desconectado ou o monitor principal é trocado em tempo real
    property var knownScreenNames: []

    function captureScreenNames() {
        let list = [];
        let screens = Quickshell.screens;
        if (!screens) return list;
        for (let i = 0; i < screens.length; i++) {
            if (screens[i] && screens[i].name) {
                list.push(screens[i].name);
            }
        }
        return list;
    }

    property double lastBarRecreateMs: 0

    Timer {
        id: barSurfaceRecreateTimer
        interval: 180
        repeat: false
        onTriggered: {
            let screens = Quickshell.screens;
            if (!screens || screens.length === 0) return;
            if (screens.length === 1 && screens[0] && screens[0].name) {
                WidgetManager.preferredMonitorName = screens[0].name;
                WidgetManager.refreshHyprlandGaps();
            }
            let nowMs = Date.now();
            if (nowMs - root.lastBarRecreateMs < 650) {
                return;
            }
            root.lastBarRecreateMs = nowMs;
            if (root.isThemeReady) {
                dynamicBarBoundary.recreate();
            }
        }
    }

    Connections {
        target: dynamicBarBoundary.item
        ignoreUnknownSignals: true
        function onRecreateRequested() {
            barSurfaceRecreateTimer.restart();
        }
    }

    Connections {
        target: Quickshell
        function onScreensChanged() {
            let prev = root.knownScreenNames || [];
            let curr = root.captureScreenNames();
            let removedNames = [];
            for (let i = 0; i < prev.length; i++) {
                if (curr.indexOf(prev[i]) === -1) {
                    removedNames.push(prev[i]);
                }
            }
            root.knownScreenNames = curr;

            if (removedNames.length > 0 && curr.length > 0) {
                let barScreenName = (dynamicBarBoundary.item && dynamicBarBoundary.item.screen && dynamicBarBoundary.item.screen.name)
                    ? dynamicBarBoundary.item.screen.name
                    : "";
                if (curr.length === 1) {
                    WidgetManager.preferredMonitorName = curr[0];
                    WidgetManager.refreshHyprlandGaps();
                }
                if (barScreenName.length === 0 || removedNames.indexOf(barScreenName) !== -1) {
                    barSurfaceRecreateTimer.restart();
                }
            }
        }
    }

    // OSD Estilo GNOME no centro inferior da tela (Isolado por ShellModuleBoundary)
    ShellModuleBoundary {
        id: osdBoundary
        moduleName: "OsdWindow.qml"
        sourceFile: Qt.resolvedUrl("screens/OsdWindow.qml")
        errorIndex: 4
    }

    // Mantém o Widget Game Bar ativo apenas durante a exibição e sua animação de saída antes de descarregar da RAM (Regra 1.2)
    property bool overlaySessionActive: WidgetManager.overlayActive

    Timer {
        id: overlayUnloadTimer
        interval: 260
        repeat: false
        onTriggered: {
            if (!WidgetManager.overlayActive) {
                root.overlaySessionActive = false;
            }
        }
    }

    Connections {
        target: WidgetManager
        function onOverlayActiveChanged() {
            if (WidgetManager.overlayActive) {
                overlayUnloadTimer.stop();
                root.overlaySessionActive = true;
            } else {
                overlayUnloadTimer.restart();
            }
        }
    }

    // Botão Flutuante AssistiveTouch e Overlay do Game Bar (seletor de apps carregado sob demanda via Loader)
    ShellModuleBoundary {
        id: widgetGameBarBoundary
        moduleName: "WidgetGameBar.qml"
        sourceFile: Qt.resolvedUrl("screens/WidgetGameBar.qml")
        asyncLoad: false
        active: true
        errorIndex: 5
    }

    // Camada de Páginas Adesivas Destacadas no Desktop (Espelhada em todas as telas)
    ShellModuleBoundary {
        id: stickyNotesDetachedBoundary
        moduleName: "StickyNotesDetachedLayer.qml"
        sourceFile: Qt.resolvedUrl("widgets/StickyNotesDetachedLayer.qml")
        errorIndex: 9
    }

    // Captura de clique fora dos widgets fixados revelados pelo duplo Ctrl (carregado só durante a revelação)
    ShellModuleBoundary {
        id: pinnedRevealBackdropBoundary
        moduleName: "PinnedRevealBackdrop.qml"
        sourceFile: Qt.resolvedUrl("widgets/PinnedRevealBackdrop.qml")
        active: WidgetManager.pinnedRevealed && !WidgetManager.overlayActive
        errorIndex: 16
    }

    // Espelhamento em tempo real de todos os widgets e overlays em TODAS as telas conectadas
    // (Tela imutável por instância evita recriação Wayland/LayerShell ao trocar o monitor principal)
    Variants {
        id: multiScreenWidgets
        model: Quickshell.screens

        delegate: Scope {
            id: screenWidgetScope
            required property var modelData

            ShellModuleBoundary {
                id: sSysmonBoundary
                moduleName: "SystemMonitorWidget.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/SystemMonitorWidget.qml")
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 6
            }

            ShellModuleBoundary {
                id: sMediaWidgetBoundary
                moduleName: "MediaWidget.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/MediaWidget.qml")
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 7
            }

            ShellModuleBoundary {
                id: sStickyNotesBoundary
                moduleName: "StickyNotesWidget.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/StickyNotesWidget.qml")
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 8
            }

            ShellModuleBoundary {
                id: sBatteryWidgetBoundary
                moduleName: "BatteryWidget.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/BatteryWidget.qml")
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 18
            }

            ShellModuleBoundary {
                id: sSysmonOverlayBoundary
                moduleName: "SystemMonitorOverlay.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/SystemMonitorOverlay.qml")
                asyncLoad: true
                active: WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled("sysmon") && (root.overlaySessionActive || WidgetManager.pinnedRevealed)
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 12
            }

            ShellModuleBoundary {
                id: sMediaOverlayBoundary
                moduleName: "MediaWidgetOverlay.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/MediaWidgetOverlay.qml")
                asyncLoad: true
                active: WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled("media") && (root.overlaySessionActive || WidgetManager.pinnedRevealed)
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 13
            }

            ShellModuleBoundary {
                id: sStickyNotesOverlayBoundary
                moduleName: "StickyNotesOverlay.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/StickyNotesOverlay.qml")
                asyncLoad: true
                active: WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled("notes") && (root.overlaySessionActive || WidgetManager.pinnedRevealed)
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 14
            }

            ShellModuleBoundary {
                id: sBatteryOverlayBoundary
                moduleName: "BatteryWidgetOverlay.qml (" + screenWidgetScope.modelData.name + ")"
                sourceFile: Qt.resolvedUrl("widgets/BatteryWidgetOverlay.qml")
                asyncLoad: true
                active: WidgetManager.widgetsEnabled && WidgetManager.isWidgetEnabled("battery") && (root.overlaySessionActive || WidgetManager.pinnedRevealed)
                initialProperties: ({ targetScreen: screenWidgetScope.modelData })
                errorIndex: 19
            }
        }
    }

    // Overlay Modal de Conta-Gotas (Extração de Cor em Tela Cheia - Isolado por ShellModuleBoundary)
    ShellModuleBoundary {
        id: colorPickerOverlayBoundary
        moduleName: "ColorPickerOverlay.qml"
        sourceFile: Qt.resolvedUrl("screens/ColorPickerOverlay.qml")
        errorIndex: 15
    }

    // Agente Polkit Nativo (aceita digital e senha em paralelo no modo dual-mode)
    property bool polkitActive: false
    property string polkitCookie: ""
    property string polkitUser: ""
    property string polkitActionId: ""
    property string polkitMessage: ""
    property bool polkitDualMode: false
    property bool polkitFingerprintActive: false
    property bool polkitAuthBusy: false
    property string polkitStatusInfo: ""
    property string polkitErrorText: ""
    property int polkitShakeToken: 0
    property string polkitBiometricOutcome: "none"
    property int polkitBiometricToken: 0
    property int polkitRestartCount: 0

    function resetPolkitState(): void {
        root.polkitActive = false;
        root.polkitCookie = "";
        root.polkitUser = "";
        root.polkitActionId = "";
        root.polkitMessage = "";
        root.polkitFingerprintActive = false;
        root.polkitAuthBusy = false;
        root.polkitStatusInfo = "";
        root.polkitErrorText = "";
        root.polkitBiometricOutcome = "none";
        root.polkitBiometricToken = 0;
    }

    Timer {
        id: polkitRestartTimer
        interval: 1500
        repeat: false
        onTriggered: {
            if (!polkitAgentProc.running && root.polkitRestartCount < 5) {
                root.polkitRestartCount += 1;
                polkitAgentProc.running = true;
            }
        }
    }

    Process {
        id: polkitAgentProc
        command: [
            "sh",
            "-c",
            "pkill -f '[p]olkit-kde-authentication-agent-1' 2>/dev/null || true; exec '" + Theme.binDir + "/qs-polkit'"
        ]
        stdinEnabled: true
        running: true

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let ev = JSON.parse(trimmed);
                    if (ev.type === "ready") {
                        root.polkitRestartCount = 0;
                        root.polkitDualMode = Boolean(ev.dualMode);
                    } else if (ev.type === "begin") {
                        root.polkitCookie = ev.cookie || "";
                        root.polkitUser = ev.user || "";
                        root.polkitActionId = ev.actionId || "";
                        root.polkitMessage = ev.message || "";
                        root.polkitDualMode = Boolean(ev.dualMode);
                        root.polkitFingerprintActive = Boolean(ev.dualMode);
                        root.polkitAuthBusy = false;
                        root.polkitStatusInfo = "";
                        root.polkitErrorText = "";
                        root.polkitActive = true;
                    } else if (ev.type === "info") {
                        if (ev.cookie === root.polkitCookie) {
                            let infoTxt = ev.text || "";
                            if (infoTxt.indexOf("ouvindo") === -1 && infoTxt.indexOf("listening") === -1) {
                                root.polkitStatusInfo = infoTxt;
                            }
                        }
                    } else if (ev.type === "fp_match") {
                        if (ev.cookie === root.polkitCookie) {
                            root.polkitAuthBusy = true;
                            root.polkitFingerprintActive = false;
                            root.polkitStatusInfo = "";
                            root.polkitErrorText = "";
                            root.polkitBiometricOutcome = "success";
                            root.polkitBiometricToken += 1;
                        }
                    } else if (ev.type === "fp_retry") {
                        if (ev.cookie === root.polkitCookie) {
                            root.polkitBiometricOutcome = "retry";
                            root.polkitBiometricToken += 1;
                        }
                    } else if (ev.type === "fp_error") {
                        if (ev.cookie === root.polkitCookie) {
                            root.polkitFingerprintActive = false;
                            root.polkitBiometricOutcome = "error";
                            root.polkitBiometricToken += 1;
                        }
                    } else if (ev.type === "fp_stopped") {
                        if (ev.cookie === root.polkitCookie) {
                            root.polkitFingerprintActive = false;
                        }
                    } else if (ev.type === "error") {
                        if (ev.cookie === root.polkitCookie) {
                            root.polkitAuthBusy = false;
                            root.polkitErrorText = I18n.t("polkitVerifyError");
                            root.polkitShakeToken += 1;
                        }
                    } else if (ev.type === "done" || ev.type === "cancel") {
                        if (!ev.cookie || ev.cookie === root.polkitCookie) {
                            root.resetPolkitState();
                        }
                    }
                } catch (e) {}
            }
        }

        onExited: {
            root.resetPolkitState();
            polkitRestartTimer.restart();
        }
    }

    ShellModuleBoundary {
        id: polkitBoundary
        moduleName: "PolkitScreen.qml"
        sourceFile: Qt.resolvedUrl("screens/PolkitScreen.qml")
        active: root.polkitActive
        errorIndex: 17
    }

    Binding {
        target: polkitBoundary.item
        property: "actionId"
        value: root.polkitActionId
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "messageText"
        value: root.polkitMessage
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "targetUser"
        value: root.polkitUser
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "dualMode"
        value: root.polkitDualMode
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "fingerprintActive"
        value: root.polkitFingerprintActive
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "authBusy"
        value: root.polkitAuthBusy
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "statusInfoText"
        value: root.polkitStatusInfo
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "errorText"
        value: root.polkitErrorText
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "shakeToken"
        value: root.polkitShakeToken
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "biometricOutcome"
        value: root.polkitBiometricOutcome
        when: polkitBoundary.item !== null
    }
    Binding {
        target: polkitBoundary.item
        property: "biometricToken"
        value: root.polkitBiometricToken
        when: polkitBoundary.item !== null
    }

    Connections {
        target: polkitBoundary.item
        ignoreUnknownSignals: true
        function onBiometricFinishRequested() {
            if (!polkitAgentProc.running || root.polkitCookie.length === 0) return;
            polkitAgentProc.write(JSON.stringify({
                cmd: "finish_fp",
                cookie: root.polkitCookie
            }) + "\n");
        }
        function onPasswordSubmitted(password) {
            if (!polkitAgentProc.running || root.polkitCookie.length === 0) return;
            root.polkitErrorText = "";
            root.polkitStatusInfo = "";
            root.polkitAuthBusy = true;
            polkitAgentProc.write(JSON.stringify({
                cmd: "submit",
                cookie: root.polkitCookie,
                password: password
            }) + "\n");
        }
        function onRetryFingerprintRequested() {
            if (!polkitAgentProc.running || root.polkitCookie.length === 0) return;
            root.polkitErrorText = "";
            root.polkitStatusInfo = "";
            root.polkitFingerprintActive = true;
            polkitAgentProc.write(JSON.stringify({
                cmd: "retry_fp",
                cookie: root.polkitCookie
            }) + "\n");
        }
        function onCancelRequested() {
            if (polkitAgentProc.running && root.polkitCookie.length > 0) {
                polkitAgentProc.write(JSON.stringify({
                    cmd: "cancel",
                    cookie: root.polkitCookie
                }) + "\n");
            }
            root.resetPolkitState();
        }
    }

    // IPC central para Widget Game Bar sobre as janelas (Super + D)
    IpcHandler {
        target: "widgetOverlay"

        function toggle(): void {
            WidgetManager.toggleOverlay();
        }

        function open(): void {
            WidgetManager.openOverlay();
        }

        function close(): void {
            WidgetManager.closeOverlay();
        }

        function toggleQuickAccess(): void {
            if (!WidgetManager.isScreenLocked) {
                WidgetManager.quickAccessExpanded = !WidgetManager.quickAccessExpanded;
            }
        }

        function revealPinned(): void {
            WidgetManager.revealPinned();
        }

        function hidePinned(): void {
            WidgetManager.hidePinned();
        }

        function onCtrlPressed(): void {
            WidgetManager.onCtrlPressed();
        }

        function togglePin(widgetId: string): bool {
            return WidgetManager.toggleWidgetPin(widgetId);
        }

        function status(): string {
            return JSON.stringify({
                overlayActive: WidgetManager.overlayActive,
                quickAccessExpanded: WidgetManager.quickAccessExpanded,
                pinnedRevealed: WidgetManager.pinnedRevealed,
                activeChosenWidgetId: WidgetManager.activeChosenWidgetId,
                activeWorkspaceHasWindows: WidgetManager.activeWorkspaceHasWindows,
                dynamicBarWidth: WidgetManager.dynamicBarWidth,
                dynamicBarHeight: WidgetManager.dynamicBarHeight,
                widgets: WidgetManager.widgetStates,
                boundaries: {
                    dynamicBar: { status: dynamicBarBoundary.status, error: dynamicBarBoundary.errorString },
                    widgetGameBar: { status: widgetGameBarBoundary.status, error: widgetGameBarBoundary.errorString },
                    stickyNotesDetached: { status: stickyNotesDetachedBoundary.status, error: stickyNotesDetachedBoundary.errorString },
                    colorPickerOverlay: { status: colorPickerOverlayBoundary.status, error: colorPickerOverlayBoundary.errorString },
                    mirroredScreens: Quickshell.screens.length
                }
            });
        }
    }

    // IPC central do gerenciador de widgets (interruptor global, catálogo e limites do Hyprland)
    IpcHandler {
        target: "widgets"

        function toggle(): void { WidgetManager.toggleGlobalEnabled(); }
        function open(): void { WidgetManager.setWidgetsEnabled(true); }
        function close(): void { WidgetManager.setWidgetsEnabled(false); }
        function insert(id: string): bool { return WidgetManager.insertWidget(id); }
        function remove(id: string): void { WidgetManager.removeWidget(id); }
        function setSize(id: string, w: int, h: int): bool { return WidgetManager.setWidgetSize(id, w, h, true); }
        function refreshGaps(): void { WidgetManager.refreshHyprlandGaps(); }
        function gaps(): string {
            return JSON.stringify({
                reservedTop: WidgetManager.reservedTop,
                gapsOutTop: WidgetManager.gapsOutTop,
                gapsOutRight: WidgetManager.gapsOutRight,
                gapsOutBottom: WidgetManager.gapsOutBottom,
                gapsOutLeft: WidgetManager.gapsOutLeft,
                gapsIn: WidgetManager.gapsIn,
                interWidgetGap: WidgetManager.interWidgetGap,
                minY: Math.max(49, WidgetManager.reservedTop) + WidgetManager.gapsOutTop
            });
        }
        function status(): string {
            return JSON.stringify({
                widgetsEnabled: WidgetManager.widgetsEnabled,
                activeCount: WidgetManager.activeCount,
                widgets: WidgetManager.widgetStates
            });
        }
    }

    Binding {
        target: WidgetManager
        property: "isScreenLocked"
        value: Boolean(dynamicBarBoundary.item && dynamicBarBoundary.item.isLockActive)
        when: dynamicBarBoundary.item !== null
    }

    // Bindings e conexões seguros entre módulos independentes (sem acoplamento direto em erro)
    Binding {
        target: lockBoundary.item
        property: "isLocked"
        value: Boolean(dynamicBarBoundary.item && dynamicBarBoundary.item.isLockActive)
        when: lockBoundary.item !== null
    }

    Binding {
        target: lockBoundary.item
        property: "wallpaperPath"
        value: (wallpaperBoundary.item && wallpaperBoundary.item.currentWallpaper) ? wallpaperBoundary.item.currentWallpaper : ""
        when: lockBoundary.item !== null
    }

    Connections {
        target: lockBoundary.item
        ignoreUnknownSignals: true
        function onClicked() {
            if (dynamicBarBoundary.item && dynamicBarBoundary.item.isLockActive && typeof dynamicBarBoundary.item.focusLock === "function") {
                dynamicBarBoundary.item.focusLock();
            }
        }
        function onFullUnlockRequested() {
            if (dynamicBarBoundary.item && dynamicBarBoundary.item.isLockActive && typeof dynamicBarBoundary.item.unlockLockScreen === "function") {
                dynamicBarBoundary.item.unlockLockScreen();
            }
        }
    }

    Connections {
        target: dynamicBarBoundary.item
        ignoreUnknownSignals: true
        function onActivityDetected() {
            if (lockBoundary.item && typeof lockBoundary.item.resetIdle === "function") {
                lockBoundary.item.resetIdle();
            }
        }
    }

    // Propaga as dimensões atuais da DynamicBar para o WidgetManager e Game Bar
    Binding {
        target: WidgetManager
        property: "dynamicBarWidth"
        value: (dynamicBarBoundary.item && typeof dynamicBarBoundary.item.currentPillWidth === "number")
            ? dynamicBarBoundary.item.currentPillWidth
            : 160
        when: dynamicBarBoundary.item !== null
    }

    Binding {
        target: WidgetManager
        property: "dynamicBarHeight"
        value: (dynamicBarBoundary.item && typeof dynamicBarBoundary.item.currentPillHeight === "number")
            ? dynamicBarBoundary.item.currentPillHeight
            : 44
        when: dynamicBarBoundary.item !== null
    }
}
