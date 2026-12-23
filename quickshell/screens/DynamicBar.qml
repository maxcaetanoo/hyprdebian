import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.SystemTray
import ".."
import "../components"

PanelWindow {
    id: window

    // Referência persistente para manter o StatusNotifierWatcher ativo mesmo com a bandeja fechada
    readonly property var persistentSystemTray: SystemTray.items

    anchors.top: true
    anchors.left: true
    anchors.right: true
    color: "transparent"

    // Margem superior fixa em 0px (a cápsula mantém topMargin fixo em 5px):
    // evita reposicionar a superfície Wayland inteira (1920x650) ao alternar o modo Auto-Ocultar
    margins.top: 0

    // Estado de revelação temporária da barra no modo Auto-Ocultar (ativado ao encostar o mouse no topo central)
    property bool isAutoHideRevealed: false

    // Em Modo Jogo, mantém a superfície Wayland estável porém 100% oculta/inativa (0 GPU/CPU/cliques) e libera os 49px superiores,
    // revelando instantaneamente sem tremor ou recarregamento ao abrir o WidgetGameBar (Super+D) ou telas críticas
    readonly property bool isHiddenByGameMode: WidgetManager.gameModeEnabled
        && !WidgetManager.overlayActive
        && !window.isLockActive
        && !window.hasAnyActiveScreen

    // No modo Auto-Ocultar, recolhe a cápsula suavemente quando o cursor não está no topo e nenhuma tela modal está aberta
    readonly property bool isHiddenByAutoHide: Theme.isBarAutoHide
        && !window.isAutoHideRevealed
        && !WidgetManager.overlayActive
        && !window.isLockActive
        && !window.hasAnyActiveScreen

    readonly property bool isBarEffectivelyHidden: !Theme.isBarPrefsLoaded || window.isHiddenByGameMode || window.isHiddenByAutoHide
    readonly property bool shouldFreeTopSpace: !Theme.isBarPrefsLoaded || WidgetManager.gameModeEnabled || Theme.isBarAutoHide

    // Deslocamento vertical suave para recolhimento/revelação da barra no modo Auto-Ocultar
    // (vinculado a targetHeight estável em vez de pill.height animada para evitar restart a 60Hz do Behavior)
    property real autoHideSlideY: (!Theme.isBarPrefsLoaded || window.isHiddenByAutoHide)
        ? -(Math.max(44, pill ? pill.targetHeight : 44) + 16)
        : 0
    Behavior on autoHideSlideY {
        enabled: Theme.isBarPrefsLoaded
        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
    }

    // ExclusiveZone estável (5px margem + 44px barra compacta = 49px no modo fixo; 0px no Modo Jogo ou Auto-Ocultar)
    // mantendo exclusionMode fixo em Normal para evitar duplo commit conflitante no layer-shell ao alternar Auto-Hide
    exclusionMode: ExclusionMode.Normal
    exclusiveZone: window.shouldFreeTopSpace ? 0 : 49
    WlrLayershell.namespace: "qs-dynamicbar"
    WlrLayershell.layer: (window.isLockActive || WidgetManager.overlayActive || WidgetManager.gameModeEnabled) ? WlrLayer.Overlay : WlrLayer.Top

    // Foco do teclado: exclusivo para telas modais críticas e OnDemand quando o menu de contexto da bandeja estiver aberto
    readonly property bool isTrayContextMenuOpen: window.isOverviewWorkspacesActive && overviewWorkspacesBoundary.item && overviewWorkspacesBoundary.item.activeMenuHandle !== null
    WlrLayershell.keyboardFocus: (window.hasAnyActiveScreen && !window.isTrayContextMenuOpen) ? WlrKeyboardFocus.Exclusive : (window.isTrayContextMenuOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None)

    // Altura do canvas estável para permitir expansão sem tremor ou jitter no Wayland (Regra 2)
    implicitHeight: 650

    // Largura e altura da cápsula expostas dinamicamente para os satélites do Game Bar
    readonly property real currentPillWidth: pill ? pill.width : 160
    readonly property real currentPillHeight: pill ? pill.height : 44
    onCurrentPillWidthChanged: if (currentPillWidth > 0) WidgetManager.dynamicBarWidth = currentPillWidth
    onCurrentPillHeightChanged: if (currentPillHeight > 0) WidgetManager.dynamicBarHeight = currentPillHeight

    // Determina dinamicamente a tela onde a barra deve residir (eDP-1 por padrão, ou tela externa/HDMI se a tampa estiver fechada)
    property bool isLidClosed: false
    property string primaryScreenOverride: (Quickshell.screens.length === 1 && Quickshell.screens[0])
        ? Quickshell.screens[0].name
        : WidgetManager.preferredMonitorName

    signal recreateRequested()

    screen: {
        let screens = Quickshell.screens;
        if (!screens || screens.length === 0) return null;
        if (screens.length === 1) return screens[0];

        if (window.primaryScreenOverride && window.primaryScreenOverride.length > 0) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i].name === window.primaryScreenOverride) {
                    return screens[i];
                }
            }
        }
        if (!window.isLidClosed) {
            for (let i = 0; i < screens.length; i++) {
                if (screens[i].name === "eDP-1") {
                    return screens[i];
                }
            }
        }
        for (let i = 0; i < screens.length; i++) {
            if (screens[i].name !== "eDP-1") {
                return screens[i];
            }
        }
        return screens[0];
    }

    onScreenChanged: {
        if (window.screen && window.screen.name && window.screen.name.length > 0) {
            if (WidgetManager.preferredMonitorName !== window.screen.name) {
                WidgetManager.preferredMonitorName = window.screen.name;
                WidgetManager.refreshHyprlandGaps();
            }
        }
    }

    // Leitor de inicialização do estado da tampa do laptop
    Process {
        id: lidStateProc
        command: ["sh", "-c", "grep -q 'closed' /proc/acpi/button/lid/*/state 2>/dev/null && echo 'closed' || echo 'open'"]
        stdout: SplitParser {
            onRead: data => {
                window.isLidClosed = (data.trim() === "closed");
            }
        }
        Component.onCompleted: running = true
    }

    function hasScreenNamed(name) {
        if (!name || name.length === 0) return false;
        let screens = Quickshell.screens;
        if (!screens) return false;
        for (let i = 0; i < screens.length; i++) {
            if (screens[i] && screens[i].name === name) return true;
        }
        return false;
    }

    // Leitor do monitor principal efetivo (resolve tela única, modo espelhado ou preferência salva)
    Process {
        id: primaryMonitorProc
        command: [Theme.binDir + "/qs-display", "get-effective-primary"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;

                let screens = Quickshell.screens;
                if (!screens || screens.length === 0) return;
                if (screens.length === 1 && screens[0] && screens[0].name) {
                    trimmed = screens[0].name;
                } else if (!window.hasScreenNamed(trimmed)) {
                    // Nunca solicita recriação para um output espelhado ou ausente de Quickshell.screens
                    return;
                }

                let currentName = (window.screen && window.screen.name) ? window.screen.name : "";
                let screenChanged = (currentName.length > 0 && currentName !== trimmed);
                window.primaryScreenOverride = trimmed;
                if (WidgetManager.preferredMonitorName !== trimmed) {
                    WidgetManager.preferredMonitorName = trimmed;
                    WidgetManager.refreshHyprlandGaps();
                }
                if (screenChanged) {
                    window.recreateRequested();
                }
            }
        }
        Component.onCompleted: {
            if (Quickshell.screens && Quickshell.screens.length > 1) {
                running = true;
            }
        }
    }

    // Reavalia imediatamente o monitor principal efetivo quando qualquer tela é conectada ou desconectada
    Connections {
        target: Quickshell
        function onScreensChanged() {
            if (Quickshell.screens.length === 1 && Quickshell.screens[0] && Quickshell.screens[0].name) {
                let onlyName = Quickshell.screens[0].name;
                window.primaryScreenOverride = onlyName;
                if (WidgetManager.preferredMonitorName !== onlyName) {
                    WidgetManager.preferredMonitorName = onlyName;
                    WidgetManager.refreshHyprlandGaps();
                }
            } else if (Quickshell.screens.length > 1 && !primaryMonitorProc.running) {
                primaryMonitorProc.running = true;
            }
        }
    }

    // IPC Handler para alternância de tela principal em tempo real
    IpcHandler {
        target: "bar"

        function setPrimaryScreen(name: string): void {
            if (!name || name.length === 0) return;
            if (!window.hasScreenNamed(name)) return;
            let currentName = (window.screen && window.screen.name) ? window.screen.name : "";
            let needsRecreate = (currentName.length > 0 && currentName !== name);
            window.primaryScreenOverride = name;
            if (WidgetManager.preferredMonitorName !== name) {
                WidgetManager.preferredMonitorName = name;
                WidgetManager.refreshHyprlandGaps();
            }
            if (needsRecreate) {
                window.recreateRequested();
            }
        }

        function getPrimaryScreen(): string {
            return (window.screen && window.screen.name) ? window.screen.name : (window.primaryScreenOverride || "eDP-1");
        }

        function setLidClosed(closed: bool): void {
            window.isLidClosed = closed;
        }

        function isLidClosed(): bool {
            return window.isLidClosed;
        }

        function toggleAutoHide(): void {
            Theme.toggleBarAutoHide();
        }

        function setAutoHide(enabled: bool): void {
            Theme.setBarAutoHide(enabled);
        }

        function isAutoHide(): bool {
            return Theme.isBarAutoHide;
        }
    }

    Item {
        id: emptyMaskItem
        width: 0
        height: 0
    }

    // Retângulo geométrico puro (sem transform Translate/Scale) para a máscara de entrada Wayland e hover da cápsula:
    // evita que Quickshell.Wayland.Region congele a região de input fora da tela durante a animação de autoHideSlideY
    Item {
        id: pillMaskRect
        x: (!window.isBarEffectivelyHidden && pill.visible) ? Math.max(0, Math.floor(pill.x) - 2) : 0
        y: 0
        width: (!window.isBarEffectivelyHidden && pill.visible) ? (Math.ceil(pill.width) + 4) : 0
        height: (!window.isBarEffectivelyHidden && pill.visible) ? (Math.ceil(pill.y + pill.height) + 2) : 0

        HoverHandler {
            id: pillMaskHover
            enabled: !window.isBarEffectivelyHidden && pill.visible
        }
    }

    // Faixa superior central invisível (6px) que revela a DynamicBar ao encostar o cursor no topo no modo Auto-Ocultar
    Item {
        id: autoHideHotZone
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.max(240, pill.width)
        height: 6
        visible: Theme.isBarAutoHide && !window.isHiddenByGameMode

        HoverHandler {
            id: autoHideZoneHover
            enabled: Theme.isBarAutoHide && !window.isHiddenByGameMode
        }
    }

    // Estado unificado de ponteiro sobre a barra (cápsula visível ou faixa superior de revelação no Auto-Hide)
    readonly property bool isPointerOverBar: (!window.isBarEffectivelyHidden && (pillHover.hovered || pillMaskHover.hovered))
        || (Theme.isBarAutoHide && !window.isHiddenByGameMode && autoHideZoneHover.hovered)

    onIsPointerOverBarChanged: {
        if (window.isPointerOverBar) {
            closeGraceTimer.stop();
            autoHideDelayTimer.stop();
            if (Theme.isBarAutoHide) {
                window.isAutoHideRevealed = true;
            }
            if (!window.hasAnyActiveScreen) {
                expandDelayTimer.restart();
            }
        } else {
            expandDelayTimer.stop();
            if (!window.isCaptureModeActive() && !(window.isCalendarActive && window.isCalendarPinnedByShortcut)) {
                closeGraceTimer.restart();
            }
            if (Theme.isBarAutoHide && !window.hasAnyActiveScreen) {
                autoHideDelayTimer.restart();
            }
        }
    }

    Timer {
        id: autoHideDelayTimer
        interval: 2000
        repeat: false
        onTriggered: {
            if (!Theme.isBarAutoHide) return;
            if (window.isPointerOverBar || window.hasAnyActiveScreen || window.isLockActive || WidgetManager.overlayActive) {
                return;
            }
            window.isBarHovered = false;
            window.isAutoHideRevealed = false;
        }
    }

    Connections {
        target: Theme
        function onIsBarAutoHideChanged() {
            autoHideDelayTimer.stop();
            expandDelayTimer.stop();
            if (Theme.isBarAutoHide) {
                if (window.hasAnyActiveScreen || pillHover.hovered || pillMaskHover.hovered || autoHideZoneHover.hovered) {
                    window.isAutoHideRevealed = true;
                    if (!window.hasAnyActiveScreen) {
                        if (window.isPointerOverBar) {
                            expandDelayTimer.restart();
                        } else {
                            autoHideDelayTimer.restart();
                        }
                    }
                } else {
                    window.isBarHovered = false;
                    window.isAutoHideRevealed = false;
                }
            } else {
                window.isAutoHideRevealed = false;
                if (!window.hasAnyActiveScreen) {
                    if (pillHover.hovered || pillMaskHover.hovered) {
                        closeGraceTimer.stop();
                        expandDelayTimer.restart();
                    } else {
                        window.isBarHovered = false;
                    }
                }
            }
        }
    }

    onHasAnyActiveScreenChanged: {
        if (!window.hasAnyActiveScreen) {
            if (window.isPointerOverBar) {
                closeGraceTimer.stop();
                autoHideDelayTimer.stop();
                expandDelayTimer.restart();
            } else if (Theme.isBarAutoHide) {
                autoHideDelayTimer.restart();
            }
        }
    }

    // Máscara: Apenas a área geométrica pura da cápsula, faixa de gatilho Auto-Hide e satélites recebem cliques/hover
    mask: Region {
        Region { item: (!window.isBarEffectivelyHidden && pill.visible) ? pillMaskRect : emptyMaskItem }
        Region { item: (Theme.isBarAutoHide && !window.isHiddenByGameMode) ? autoHideHotZone : emptyMaskItem }
        Region { item: (WidgetManager.overlayActive && shotMiniBar.visible) ? shotMiniBar : emptyMaskItem }
        Region { item: (WidgetManager.overlayActive && recMiniBar.visible) ? recMiniBar : emptyMaskItem }
        Region { item: (WidgetManager.overlayActive && gameModeMiniBar.visible) ? gameModeMiniBar : emptyMaskItem }
    }

    // Estado da barra: hover
    property bool isBarHovered: false

    // Estado da Tela de Bloqueio (acionado por IPC ou Super+L)
    property bool isLockActive: false
    property bool hasPreloadedOverview: false
    property bool isOverviewWorkspacesReady: false
    property bool hasNotifiedHyprAutostart: false
    signal activityDetected()

    Process {
        id: hyprAutostartNotifyProc
    }

    function tryNotifyHyprAutostartReady(): void {
        if (window.hasNotifiedHyprAutostart) return;
        if (!window.isInitialized || !window.visible || !window.isOverviewWorkspacesReady) return;
        window.hasNotifiedHyprAutostart = true;
        hyprAutostartNotifyProc.command = [
            "hyprctl",
            "eval",
            "_G.onQuickshellOverviewReady and _G.onQuickshellOverviewReady()"
        ];
        hyprAutostartNotifyProc.running = true;
    }

    function safeCall(targetItem, methodName): void {
        if (targetItem && typeof targetItem[methodName] === "function") {
            try {
                targetItem[methodName]();
            } catch (e) {
                console.warn("[DynamicBar] Safe call error on " + methodName + ":", e);
            }
        }
    }

    function snapEvenPixel(value): real {
        return Math.ceil(value / 2.0) * 2.0;
    }

    function boundaryWidth(boundary, fallbackW): real {
        if (!boundary) return window.snapEvenPixel(fallbackW);
        if (boundary.status === Loader.Error) {
            return window.snapEvenPixel(boundary.implicitWidth > 0 ? boundary.implicitWidth : 340);
        }
        let bw = boundary.implicitWidth;
        let iw = (boundary.item && boundary.item.implicitWidth > 0) ? boundary.item.implicitWidth : 0;
        let rawW = iw > 0 ? iw : (bw > 0 ? bw : fallbackW);
        return window.snapEvenPixel(rawW);
    }

    function boundaryHeight(boundary, fallbackH): real {
        if (!boundary) return window.snapEvenPixel(fallbackH);
        if (boundary.status === Loader.Error) {
            return window.snapEvenPixel(boundary.implicitHeight > 0 ? boundary.implicitHeight : 140);
        }
        let bh = boundary.implicitHeight;
        let ih = (boundary.item && boundary.item.implicitHeight > 0) ? boundary.item.implicitHeight : 0;
        let rawH = ih > 0 ? ih : (bh > 0 ? bh : fallbackH);
        return window.snapEvenPixel(rawH);
    }

    function hasErroredActiveScreen(): bool {
        if (window.isLockActive && lockBoundary.status === Loader.Error) return true;
        if (window.isPowerMenuActive && powerBoundary.status === Loader.Error) return true;
        if (window.isSearchActive && searchBoundary.status === Loader.Error) return true;
        if (window.isControlCenterActive && controlCenterBoundary.status === Loader.Error) return true;
        if (window.isWallpaperActive && wallpaperBoundary.status === Loader.Error) return true;
        if (window.isNotificationActive && notificationBoundary.status === Loader.Error) return true;
        if (window.isTimerActive && timerBoundary.status === Loader.Error) return true;
        if (window.isOverviewWorkspacesActive && overviewWorkspacesBoundary.status === Loader.Error) return true;
        if (window.isClipboardActive && clipboardBoundary.status === Loader.Error) return true;
        if (window.isMediaActive && mediaBoundary.status === Loader.Error) return true;
        if (window.isBrowserMediaActive && browserMediaBoundary.status === Loader.Error) return true;
        if (window.isWindowSwitcherActive && windowSwitcherBoundary.status === Loader.Error) return true;
        if (window.isGamesActive && gamesBoundary.status === Loader.Error) return true;
        if (window.isCalendarActive && calendarBoundary.status === Loader.Error) return true;
        return false;
    }

    function closeErroredScreens(): void {
        if (window.isLockActive && lockBoundary.status === Loader.Error) window.isLockActive = false;
        if (window.isPowerMenuActive && powerBoundary.status === Loader.Error) window.isPowerMenuActive = false;
        if (window.isSearchActive && searchBoundary.status === Loader.Error) window.isSearchActive = false;
        if (window.isControlCenterActive && controlCenterBoundary.status === Loader.Error) window.isControlCenterActive = false;
        if (window.isWallpaperActive && wallpaperBoundary.status === Loader.Error) window.isWallpaperActive = false;
        if (window.isNotificationActive && notificationBoundary.status === Loader.Error) window.isNotificationActive = false;
        if (window.isTimerActive && timerBoundary.status === Loader.Error) window.isTimerActive = false;
        if (window.isOverviewWorkspacesActive && overviewWorkspacesBoundary.status === Loader.Error) window.isOverviewWorkspacesActive = false;
        if (window.isClipboardActive && clipboardBoundary.status === Loader.Error) window.isClipboardActive = false;
        if (window.isMediaActive && mediaBoundary.status === Loader.Error) window.isMediaActive = false;
        if (window.isBrowserMediaActive && browserMediaBoundary.status === Loader.Error) window.isBrowserMediaActive = false;
        if (window.isWindowSwitcherActive && windowSwitcherBoundary.status === Loader.Error) window.isWindowSwitcherActive = false;
        if (window.isGamesActive && gamesBoundary.status === Loader.Error) window.isGamesActive = false;
        if (window.isCalendarActive && calendarBoundary.status === Loader.Error) window.isCalendarActive = false;
    }

    function focusLock(): void {
        window.safeCall(lockBoundary.item, "resetAndFocus");
    }

    property string pendingControlCenterView: ""

    // Estado do Menu Liga/Desliga (acionado por IPC via teclado Alt+F4 / Super+Backspace)
    property bool isPowerMenuActive: false

    // Estado da Busca do Sistema (acionado por IPC via teclado Super+A)
    property bool isSearchActive: false

    // Estado da Central de Controle (acionado pelo ícone de menu ou IPC)
    property bool isControlCenterActive: false

    // Estado do Menu de Papel de Parede (acionado por IPC via teclado Super+W)
    property bool isWallpaperActive: false

    // Estado do Menu de Notificações (acionado por IPC via teclado Super+N)
    property bool isNotificationActive: false

    // Estado do Menu de Timer/Tarefas/Cronômetro/Alarmes (acionado por IPC via teclado Super+T ou botão da barra)
    property bool isTimerActive: false

    // Estado da Visão Geral de Workspaces, Janelas e Bandeja Integrada (acionado via Super+Tab 400ms ou IPC)
    property bool isOverviewWorkspacesActive: false

    // Estado do Histórico do Clipboard (acionado por IPC via Super+V ou botão da barra)
    property bool isClipboardActive: false

    // Estado do Controlador de Mídia exclusivo do Spotify (acionado por IPC via Super+Space)
    property bool isMediaActive: false
    property bool isBrowserMediaActive: false

    // Estado do Seletor Horizontal de Janelas Global (acionado por IPC via Alt+Tab)
    property bool isWindowSwitcherActive: false
    property int pendingSwitcherStep: 1
    property bool pendingSwitcherCommit: false
    property bool switcherSessionInitialized: false

    // Estado do Menu de Abertura de Jogos (acionado por IPC via Super+G)
    property bool isGamesActive: false

    // Estado do Calendário & Agenda Integrada (acionado ao clicar na data da HomeScreen expandida ou via Super+Ctrl+C / IPC)
    property bool isCalendarActive: false
    property bool isCalendarPinnedByShortcut: false

    readonly property bool hasAnyActiveScreen: window.isPowerMenuActive || window.isSearchActive || window.isControlCenterActive || window.isWallpaperActive || window.isNotificationActive || window.isTimerActive || window.isLockActive || window.isOverviewWorkspacesActive || window.isClipboardActive || window.isMediaActive || window.isBrowserMediaActive || window.isWindowSwitcherActive || window.isGamesActive || window.isCalendarActive

    // Estado de inicialização (ignora o primeiro sinal de workspace no boot)
    property bool isInitialized: false

    // Amplitude adaptativa: intensificada nos modos expandidos
    readonly property real shakeAmpMultiplier: (window.isOverviewWorkspacesActive || window.isClipboardActive || window.isWindowSwitcherActive || window.isGamesActive || window.isCalendarActive) ? 1.6 : ((window.isMediaActive || window.isBrowserMediaActive) ? 1.5 : (window.isWallpaperActive ? 1.6 : (window.isControlCenterActive ? 1.6 : (window.isTimerActive ? 1.5 : (window.isSearchActive ? 1.4 : (window.isNotificationActive ? 1.4 : (window.isBarHovered ? 1.25 : 1.0)))))))

    // Deslocamento horizontal inercial e deformação Jelly sincronizados com o Hyprland
    property real shakeX: 0
    property real jellyScaleX: 1.0
    property real jellyScaleY: 1.0
    property int previousWorkspaceId: 1

    function triggerWorkspaceShake(): void {
        let newWs = (Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.id > 0) ? Hyprland.focusedWorkspace.id : 1;
        let dir = (newWs >= previousWorkspaceId) ? -1 : 1;
        previousWorkspaceId = newWs;
        barShakeAnim.shakeDir = dir;
        barShakeAnim.restart();
    }

    SequentialAnimation {
        id: barShakeAnim
        property real shakeDir: -1

        // Onda 1: Acompanha o deslizamento contínuo da esteira do Hyprland até o centro (0ms -> 160ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: barShakeAnim.shakeDir * 6.0 * window.shakeAmpMultiplier
                duration: 160
                easing.type: Easing.InQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 + 0.025 * window.shakeAmpMultiplier
                duration: 160
                easing.type: Easing.InQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 - 0.020 * window.shakeAmpMultiplier
                duration: 160
                easing.type: Easing.InQuad
            }
        }

        // Onda 2: Frenagem no centro e overshoot inercial máximo (160ms -> 280ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: barShakeAnim.shakeDir * 13.0 * window.shakeAmpMultiplier
                duration: 120
                easing.type: Easing.OutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 + 0.055 * window.shakeAmpMultiplier
                duration: 120
                easing.type: Easing.OutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 - 0.040 * window.shakeAmpMultiplier
                duration: 120
                easing.type: Easing.OutQuad
            }
        }

        // Onda 3: Primeiro ricochete elástico reverso (280ms -> 420ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: -barShakeAnim.shakeDir * 6.5 * window.shakeAmpMultiplier
                duration: 140
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 - 0.030 * window.shakeAmpMultiplier
                duration: 140
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 + 0.025 * window.shakeAmpMultiplier
                duration: 140
                easing.type: Easing.InOutQuad
            }
        }

        // Onda 4: Ressonância persistente pós-parada das janelas (420ms -> 560ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: barShakeAnim.shakeDir * 3.6 * window.shakeAmpMultiplier
                duration: 140
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 + 0.018 * window.shakeAmpMultiplier
                duration: 140
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 - 0.014 * window.shakeAmpMultiplier
                duration: 140
                easing.type: Easing.InOutQuad
            }
        }

        // Onda 5: Segunda oscilação residual (560ms -> 680ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: -barShakeAnim.shakeDir * 1.8 * window.shakeAmpMultiplier
                duration: 120
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 - 0.010 * window.shakeAmpMultiplier
                duration: 120
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 + 0.008 * window.shakeAmpMultiplier
                duration: 120
                easing.type: Easing.InOutQuad
            }
        }

        // Onda 6: Terceira oscilação sutil (680ms -> 780ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: barShakeAnim.shakeDir * 0.8 * window.shakeAmpMultiplier
                duration: 100
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 + 0.004 * window.shakeAmpMultiplier
                duration: 100
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 - 0.003 * window.shakeAmpMultiplier
                duration: 100
                easing.type: Easing.InOutQuad
            }
        }

        // Onda 7: Micro-recuo de amortecimento quase imperceptível (780ms -> 860ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: -barShakeAnim.shakeDir * 0.3 * window.shakeAmpMultiplier
                duration: 80
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0 - 0.0015 * window.shakeAmpMultiplier
                duration: 80
                easing.type: Easing.InOutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0 + 0.0015 * window.shakeAmpMultiplier
                duration: 80
                easing.type: Easing.InOutQuad
            }
        }

        // Onda 8: Assentamento final estável e repouso (860ms -> 940ms)
        ParallelAnimation {
            NumberAnimation {
                target: window
                property: "shakeX"
                to: 0.0
                duration: 80
                easing.type: Easing.OutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleX"
                to: 1.0
                duration: 80
                easing.type: Easing.OutQuad
            }
            NumberAnimation {
                target: window
                property: "jellyScaleY"
                to: 1.0
                duration: 80
                easing.type: Easing.OutQuad
            }
        }
    }

    Component.onCompleted: {
        Qt.callLater(() => {
            window.isInitialized = true;
            window.tryNotifyHyprAutostartReady();
        });
    }

    onVisibleChanged: {
        if (visible) {
            window.tryNotifyHyprAutostartReady();
        }
    }

    function handleHyprShortcutEvent(payload): void {
        if (payload === "qs:search_menu_toggle") {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isSearchActive = !window.isSearchActive;
        } else if (payload === "qs:power_menu_toggle") {
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isPowerMenuActive = !window.isPowerMenuActive;
        } else if (payload === "qs:games_menu_toggle") {
            if (window.isLockActive) return;
            window.isGamesActive = !window.isGamesActive;
        } else if (payload === "qs:notification_menu_toggle") {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            window.isNotificationActive = !window.isNotificationActive;
        } else if (payload === "qs:clipboard_menu_toggle") {
            window.isClipboardActive = !window.isClipboardActive;
        } else if (payload === "qs:control_center_toggle") {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isControlCenterActive = !window.isControlCenterActive;
        } else if (payload === "qs:wallpaper_menu_toggle") {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isWallpaperActive = !window.isWallpaperActive;
        } else if (payload === "qs:timer_menu_toggle") {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isTimerActive = !window.isTimerActive;
        } else if (payload === "qs:calendar_menu_toggle") {
            if (window.isCalendarActive) {
                window.isCalendarActive = false;
            } else {
                window.isCalendarPinnedByShortcut = true;
                window.isCalendarActive = true;
            }
        } else if (payload === "qs:media_menu_toggle") {
            window.isMediaActive = !window.isMediaActive;
        } else if (payload === "qs:browser_media_menu_toggle") {
            window.isBrowserMediaActive = !window.isBrowserMediaActive;
        } else if (payload === "qs:overview_workspaces_toggle" || payload === "qs:overview_toggle") {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            if (window.isTimerActive) window.isTimerActive = false;
            window.isOverviewWorkspacesActive = !window.isOverviewWorkspacesActive;
        } else if (payload === "qs:capture_open") {
            window.openControlCenterView("capture");
        } else if (payload === "qs:lock_screen") {
            window.isLockActive = true;
        } else if (payload === "qs:bar_translucent_toggle") {
            Theme.toggleBarTranslucent();
        } else if (payload === "qs:bar_autohide_toggle") {
            Theme.toggleBarAutoHide();
        } else if (payload === "qs:bar_peek") {
            if (window.isLockActive || window.isHiddenByGameMode) return;
            if (Theme.isBarAutoHide) {
                window.isAutoHideRevealed = true;
                if (!window.isPointerOverBar && !window.hasAnyActiveScreen) {
                    autoHideDelayTimer.restart();
                }
            }
        } else if (payload === "qs:game_mode_toggle") {
            if (window.isLockActive) return;
            let willEnable = !WidgetManager.gameModeEnabled;
            WidgetManager.setGameMode(willEnable);
            if (willEnable) {
                window.deactivateScreensExcept("");
            }
        } else if (payload.indexOf("qs:window_switcher_step:") === 0) {
            if (window.isLockActive) return;
            let rawDir = parseInt(payload.substring(24), 10);
            let dir = (rawDir < 0) ? -1 : 1;
            if (!window.isWindowSwitcherActive) {
                window.pendingSwitcherStep = dir;
                window.pendingSwitcherCommit = false;
                window.isWindowSwitcherActive = true;
            } else if (windowSwitcherBoundary.item && typeof windowSwitcherBoundary.item.stepSelection === "function") {
                windowSwitcherBoundary.item.stepSelection(dir);
            } else {
                window.pendingSwitcherStep += dir;
            }
        }
    }

    // Tremor elástico de gelatina na barra ao alternar workspaces do Hyprland + recepção direta de atalhos (< 0.5ms)
    Connections {
        target: Hyprland

        function onFocusedWorkspaceChanged() {
            if (!window.isInitialized) return;
            if (!window.isLockActive && window.hasAnyActiveScreen) {
                window.deactivateScreensExcept("");
            }
            window.triggerWorkspaceShake();
        }

        function onRawEvent(event) {
            if (!event || event.name !== "custom") return;
            let payload = (event.data || "").trim();
            if (payload.indexOf("qs:") === 0) {
                window.handleHyprShortcutEvent(payload);
            }
        }
    }

    // Processo para alternar submaps do Hyprland durante o bloqueio da tela
    Process {
        id: hyprSubmapProc
    }

    function deactivateScreensExcept(keepName): void {
        if (keepName !== "lock") window.isLockActive = false;
        if (keepName !== "power") window.isPowerMenuActive = false;
        if (keepName !== "search") window.isSearchActive = false;
        if (keepName !== "cc") window.isControlCenterActive = false;
        if (keepName !== "wallpaper") window.isWallpaperActive = false;
        if (keepName !== "notif") window.isNotificationActive = false;
        if (keepName !== "timer") window.isTimerActive = false;
        if (keepName !== "overviewWorkspaces") window.isOverviewWorkspacesActive = false;
        if (keepName !== "clipboard") window.isClipboardActive = false;
        if (keepName !== "media") window.isMediaActive = false;
        if (keepName !== "browserMedia") window.isBrowserMediaActive = false;
        if (keepName !== "switcher") window.isWindowSwitcherActive = false;
        if (keepName !== "games") window.isGamesActive = false;
        if (keepName !== "calendar") window.isCalendarActive = false;
        window.isBarHovered = false;
    }

    onIsLockActiveChanged: {
        if (isLockActive) {
            window.deactivateScreensExcept("lock");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            hyprSubmapProc.command = ["hyprctl", "dispatch", "hl.dsp.submap(\"lock\")"];
            hyprSubmapProc.running = true;
            Qt.callLater(() => {
                if (lockBoundary.status === Loader.Error) {
                    lockBoundary.forceActiveFocus();
                } else {
                    window.safeCall(lockBoundary.item, "resetAndFocus");
                }
            });
        } else {
            hyprSubmapProc.command = ["hyprctl", "dispatch", "hl.dsp.submap(\"reset\")"];
            hyprSubmapProc.running = true;
        }
    }

    onIsPowerMenuActiveChanged: {
        if (isPowerMenuActive) {
            window.deactivateScreensExcept("power");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (powerBoundary.status === Loader.Error) {
                    powerBoundary.forceActiveFocus();
                } else {
                    window.safeCall(powerBoundary.item, "resetAndFocus");
                }
            });
        }
    }

    onIsSearchActiveChanged: {
        if (isSearchActive) {
            window.deactivateScreensExcept("search");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (searchBoundary.status === Loader.Error) {
                    searchBoundary.forceActiveFocus();
                } else {
                    window.safeCall(searchBoundary.item, "resetAndFocus");
                }
            });
        }
    }

    function isCaptureModeActive(): bool {
        if (!window.isControlCenterActive) return false;
        let v = (controlCenterBoundary.item && controlCenterBoundary.item.activeView !== undefined)
            ? controlCenterBoundary.item.activeView
            : window.pendingControlCenterView;
        return (v === "capture" || v === "screenshot" || v === "record");
    }

    onIsControlCenterActiveChanged: {
        if (isControlCenterActive) {
            window.deactivateScreensExcept("cc");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            resetViewTimer.stop();
            Qt.callLater(() => {
                if (controlCenterBoundary.status === Loader.Error) {
                    controlCenterBoundary.forceActiveFocus();
                } else {
                    window.safeCall(controlCenterBoundary.item, "forceActiveFocus");
                }
            });
        } else {
            closeGraceTimer.stop();
            resetViewTimer.restart();
        }
    }

    onIsNotificationActiveChanged: {
        if (isNotificationActive) {
            window.deactivateScreensExcept("notif");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            NotificationHistory.openMenu();
            Qt.callLater(() => {
                if (notificationBoundary.status === Loader.Error) {
                    notificationBoundary.forceActiveFocus();
                } else {
                    window.safeCall(notificationBoundary.item, "resetAndFocus");
                }
            });
        } else {
            NotificationHistory.closeMenu();
        }
    }

    onIsTimerActiveChanged: {
        if (isTimerActive) {
            window.deactivateScreensExcept("timer");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (timerBoundary.status === Loader.Error) {
                    timerBoundary.forceActiveFocus();
                } else {
                    window.safeCall(timerBoundary.item, "resetAndFocus");
                }
            });
        } else {
            closeGraceTimer.stop();
        }
    }

    onIsCalendarActiveChanged: {
        if (isCalendarActive) {
            window.deactivateScreensExcept("calendar");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (calendarBoundary.status === Loader.Error) {
                    calendarBoundary.forceActiveFocus();
                } else {
                    window.safeCall(calendarBoundary.item, "resetAndFocus");
                }
            });
        } else {
            window.isCalendarPinnedByShortcut = false;
            closeGraceTimer.stop();
        }
    }

    onIsOverviewWorkspacesActiveChanged: {
        if (isOverviewWorkspacesActive) {
            window.deactivateScreensExcept("overviewWorkspaces");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (overviewWorkspacesBoundary.status === Loader.Error) {
                    overviewWorkspacesBoundary.forceActiveFocus();
                } else {
                    window.safeCall(overviewWorkspacesBoundary.item, "refresh");
                }
            });
        }
    }

    onIsClipboardActiveChanged: {
        if (isClipboardActive) {
            window.deactivateScreensExcept("clipboard");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (clipboardBoundary.status === Loader.Error) {
                    clipboardBoundary.forceActiveFocus();
                } else {
                    window.safeCall(clipboardBoundary.item, "resetAndFocus");
                }
            });
        }
    }

    onIsMediaActiveChanged: {
        if (isMediaActive) {
            window.deactivateScreensExcept("media");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (mediaBoundary.status === Loader.Error) {
                    mediaBoundary.forceActiveFocus();
                } else {
                    window.safeCall(mediaBoundary.item, "resetAndFocus");
                }
            });
        }
    }

    onIsBrowserMediaActiveChanged: {
        if (isBrowserMediaActive) {
            window.deactivateScreensExcept("browserMedia");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (browserMediaBoundary.status === Loader.Error) {
                    browserMediaBoundary.forceActiveFocus();
                } else {
                    window.safeCall(browserMediaBoundary.item, "resetAndFocus");
                }
            });
        }
    }

    function initWindowSwitcherSession(): void {
        if (!window.isWindowSwitcherActive || window.switcherSessionInitialized) return;
        if (windowSwitcherBoundary.status === Loader.Error) {
            window.switcherSessionInitialized = true;
            windowSwitcherBoundary.forceActiveFocus();
            return;
        }
        if (windowSwitcherBoundary.item && typeof windowSwitcherBoundary.item.openWithStep === "function") {
            window.switcherSessionInitialized = true;
            windowSwitcherBoundary.item.openWithStep(window.pendingSwitcherStep, window.pendingSwitcherCommit);
        }
    }

    // Sincroniza estado de abertura/fechamento do WindowSwitcher com o Hyprland Lua
    Process {
        id: hyprAltTabSyncProc
    }

    function syncHyprAltTabState(isOpen): void {
        hyprAltTabSyncProc.running = false;
        hyprAltTabSyncProc.command = [
            "hyprctl",
            "eval",
            "if _G.setAltTabMenuOpen then _G.setAltTabMenuOpen(" + (isOpen ? "true" : "false") + ") end"
        ];
        hyprAltTabSyncProc.running = true;
    }

    onIsWindowSwitcherActiveChanged: {
        window.syncHyprAltTabState(isWindowSwitcherActive);
        if (isWindowSwitcherActive) {
            window.deactivateScreensExcept("switcher");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => window.initWindowSwitcherSession());
        } else {
            window.pendingSwitcherStep = 1;
            window.pendingSwitcherCommit = false;
            window.switcherSessionInitialized = false;
        }
    }

    onIsGamesActiveChanged: {
        if (isGamesActive) {
            window.deactivateScreensExcept("games");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (gamesBoundary.status === Loader.Error) {
                    gamesBoundary.forceActiveFocus();
                } else {
                    window.safeCall(gamesBoundary.item, "resetAndFocus");
                }
            });
        }
    }

    // Timer para resetar a visualização da Central de Controle de volta para "main" após fechar
    Timer {
        id: resetViewTimer
        interval: 300
        repeat: false
        onTriggered: {
            if (!window.isControlCenterActive && controlCenterBoundary.item) {
                controlCenterBoundary.item.activeView = "main";
            }
        }
    }

    // IPC Handler para controle do Menu Liga/Desliga
    IpcHandler {
        target: "powerMenu"

        function toggle(): void {
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isPowerMenuActive = !window.isPowerMenuActive;
        }

        function open(): void {
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isPowerMenuActive = true;
        }

        function close(): void {
            window.isPowerMenuActive = false;
        }
    }

    // IPC Handler para controle da Busca do Sistema (Super + A)
    IpcHandler {
        target: "searchMenu"

        function toggle(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isSearchActive = !window.isSearchActive;
        }

        function open(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isSearchActive = true;
        }

        function close(): void {
            window.isSearchActive = false;
        }
    }

    function openControlCenterView(viewName): void {
        if (window.isPowerMenuActive) window.isPowerMenuActive = false;
        if (window.isSearchActive) window.isSearchActive = false;
        if (window.isWallpaperActive) window.isWallpaperActive = false;
        if (window.isNotificationActive) window.isNotificationActive = false;
        window.pendingControlCenterView = viewName;
        window.isControlCenterActive = true;
        if (viewName === "capture" || viewName === "screenshot" || viewName === "record") {
            closeGraceTimer.stop();
        }
        if (controlCenterBoundary.item && controlCenterBoundary.item.activeView !== undefined) {
            controlCenterBoundary.item.activeView = viewName;
            window.pendingControlCenterView = "";
        }
    }

    // IPC Handler para controle da Central de Controle (Estilo MacBook)
    IpcHandler {
        target: "controlCenter"

        function toggle(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isControlCenterActive = !window.isControlCenterActive;
        }

        function open(): void { window.openControlCenterView("main"); }
        function openWifi(): void { window.openControlCenterView("wifi"); }
        function openBluetooth(): void { window.openControlCenterView("bluetooth"); }
        function openTheme(): void { window.openControlCenterView("theme"); }
        function openAudio(): void { window.openControlCenterView("audio"); }
        function openDisplay(): void { window.openControlCenterView("display"); }
        function openWidgets(): void { window.openControlCenterView("widgets"); }
        function openDepthClock(): void { window.openControlCenterView("depthClock"); }
        function openScreenshot(): void { window.openControlCenterView("screenshot"); }
        function openRecord(): void { window.openControlCenterView("record"); }
        function openCapture(): void { window.openControlCenterView("capture"); }
        function openFingerprint(): void { window.openControlCenterView("fingerprint"); }

        function close(): void {
            window.isControlCenterActive = false;
        }
    }

    // IPC Handler para controle do Menu de Papel de Parede (Super + W)
    IpcHandler {
        target: "wallpaperMenu"

        function toggle(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isWallpaperActive = !window.isWallpaperActive;
        }

        function open(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isWallpaperActive = true;
        }

        function close(): void {
            window.isWallpaperActive = false;
        }
    }

    // IPC Handler para controle do Menu de Notificações (Super + N)
    IpcHandler {
        target: "notificationMenu"

        function toggle(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            window.isNotificationActive = !window.isNotificationActive;
        }

        function open(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            window.isNotificationActive = true;
        }

        function close(): void {
            window.isNotificationActive = false;
        }
    }

    // IPC Handler para controle do Menu de Timer de Tarefas / Cronômetro / Alarmes (Super + T)
    IpcHandler {
        target: "timerMenu"

        function toggle(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isTimerActive = !window.isTimerActive;
        }

        function open(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            window.isTimerActive = true;
        }

        function close(): void {
            window.isTimerActive = false;
        }
    }

    // IPC Handler para controle do Calendário e Agenda (Super + Ctrl + C)
    IpcHandler {
        target: "calendarMenu"

        function toggle(): void {
            if (window.isCalendarActive) {
                window.isCalendarActive = false;
            } else {
                window.isCalendarPinnedByShortcut = true;
                window.isCalendarActive = true;
            }
        }

        function open(): void {
            window.isCalendarPinnedByShortcut = true;
            window.isCalendarActive = true;
        }

        function close(): void {
            window.isCalendarActive = false;
        }
    }

    // IPC Handler para controle da Visão Geral de Workspaces, Janelas e Bandeja Integrada (Super + Tab 400ms)
    IpcHandler {
        target: "overviewWorkspaces"

        function toggle(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            if (window.isTimerActive) window.isTimerActive = false;
            window.isOverviewWorkspacesActive = !window.isOverviewWorkspacesActive;
        }

        function open(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            if (window.isTimerActive) window.isTimerActive = false;
            window.isOverviewWorkspacesActive = true;
        }

        function close(): void {
            window.isOverviewWorkspacesActive = false;
        }

        function focusWindow(addr: string): void {
            window.scheduleOverviewJump([Theme.binDir + "/qs-windows", "focus", addr]);
        }

        function focusWorkspace(wsName: string): void {
            window.scheduleOverviewJump([Theme.binDir + "/qs-windows", "focus-ws", wsName]);
        }
    }

    property var pendingJumpArgs: []

    function scheduleOverviewJump(cmdArgs): void {
        window.pendingJumpArgs = cmdArgs;
        window.isOverviewWorkspacesActive = false;
        window.isWindowSwitcherActive = false;
        overviewJumpTimer.restart();
    }

    Process {
        id: overviewJumpProc
    }

    // Aguarda a liberação do foco exclusivo Wayland antes de mover foco no compositor
    Timer {
        id: overviewJumpTimer
        interval: 60
        repeat: false
        onTriggered: {
            if (window.pendingJumpArgs && window.pendingJumpArgs.length > 0) {
                overviewJumpProc.running = false;
                overviewJumpProc.command = window.pendingJumpArgs;
                overviewJumpProc.running = true;
                window.pendingJumpArgs = [];
            }
        }
    }

    // IPC Handler para controle do Menu de Histórico do Clipboard (Super + V)
    IpcHandler {
        target: "clipboardMenu"

        function toggle(): void {
            window.isClipboardActive = !window.isClipboardActive;
        }

        function open(): void {
            window.isClipboardActive = true;
        }

        function close(): void {
            window.isClipboardActive = false;
        }
    }

    // IPC Handler para controle do Controlador de Mídia do Spotify (Super + Space)
    IpcHandler {
        target: "mediaMenu"

        function toggle(): void {
            window.isMediaActive = !window.isMediaActive;
        }

        function open(): void {
            window.isMediaActive = true;
        }

        function close(): void {
            window.isMediaActive = false;
        }
    }

    // IPC Handler para controle das Mídias de Navegadores (Super + Shift + Space)
    IpcHandler {
        target: "browserMediaMenu"

        function toggle(): void {
            window.isBrowserMediaActive = !window.isBrowserMediaActive;
        }

        function open(): void {
            window.isBrowserMediaActive = true;
        }

        function close(): void {
            window.isBrowserMediaActive = false;
        }
    }

    // IPC Handler para controle do Seletor Horizontal de Janelas Global (Alt + Tab)
    IpcHandler {
        target: "windowSwitcher"

        function step(direction: int): void {
            if (window.isLockActive) return;
            let dir = (direction < 0) ? -1 : 1;
            if (!window.isWindowSwitcherActive) {
                window.pendingSwitcherStep = dir;
                window.pendingSwitcherCommit = false;
                window.isWindowSwitcherActive = true;
            } else if (windowSwitcherBoundary.item && typeof windowSwitcherBoundary.item.stepSelection === "function") {
                windowSwitcherBoundary.item.stepSelection(dir);
            } else {
                window.pendingSwitcherStep += dir;
            }
        }

        function commit(): void {
            if (!window.isWindowSwitcherActive) return;
            if (windowSwitcherBoundary.item && typeof windowSwitcherBoundary.item.commitSelection === "function") {
                windowSwitcherBoundary.item.commitSelection();
            } else {
                window.pendingSwitcherCommit = true;
            }
        }

        function cancel(): void {
            window.pendingSwitcherCommit = false;
            window.isWindowSwitcherActive = false;
        }

        function toggle(): void {
            if (window.isLockActive) return;
            if (window.isWindowSwitcherActive) {
                window.isWindowSwitcherActive = false;
            } else {
                step(1);
            }
        }

        function open(): void {
            if (window.isLockActive) return;
            if (!window.isWindowSwitcherActive) {
                step(1);
            }
        }

        function close(): void {
            window.isWindowSwitcherActive = false;
        }

        function isOpen(): bool {
            return window.isWindowSwitcherActive;
        }
    }

    // IPC Handler para controle do Menu de Abertura de Jogos (Super + G)
    IpcHandler {
        target: "gamesMenu"

        function toggle(): void {
            if (window.isLockActive) return;
            window.isGamesActive = !window.isGamesActive;
        }

        function open(): void {
            if (window.isLockActive) return;
            window.isGamesActive = true;
        }

        function close(): void {
            window.isGamesActive = false;
        }

        function isOpen(): bool {
            return window.isGamesActive;
        }
    }

    Process {
        id: clipboardCopyProc
    }

    function scheduleClipboardCopy(itemId): void {
        if (!itemId || itemId.length === 0) return;
        clipboardCopyProc.running = false;
        clipboardCopyProc.command = [Theme.binDir + "/qs-clipboard", "copy", itemId];
        clipboardCopyProc.running = true;
    }

    function hasFocusedInput(): bool {
        if (window.isTimerActive && timerBoundary.item && timerBoundary.item.isInputFocused === true)
            return true;
        if (window.isWallpaperActive && wallpaperBoundary.item && wallpaperBoundary.item.isInputFocused === true)
            return true;
        if (window.isControlCenterActive && controlCenterBoundary.item && controlCenterBoundary.item.isInputFocused === true)
            return true;
        if (window.isSearchActive && searchBoundary.item && searchBoundary.item.isInputFocused === true)
            return true;
        if (window.isClipboardActive && clipboardBoundary.item && clipboardBoundary.item.isInputFocused === true)
            return true;
        if (window.isGamesActive && gamesBoundary.item && gamesBoundary.item.isInputFocused === true)
            return true;
        if (window.isCalendarActive && calendarBoundary.item && calendarBoundary.item.isInputFocused === true)
            return true;
        return false;
    }

    function shouldPreventAutoClose(): bool {
        if (window.isPointerOverBar)
            return true;
        if (hasFocusedInput())
            return true;
        if (window.isCaptureModeActive())
            return true;
        if (window.isCalendarActive && window.isCalendarPinnedByShortcut)
            return true;
        if (window.isOverviewWorkspacesActive && overviewWorkspacesBoundary.item && (overviewWorkspacesBoundary.item.moveMenuWin !== null || overviewWorkspacesBoundary.item.isDragging || overviewWorkspacesBoundary.item.activeMenuHandle !== null))
            return true;
        return false;
    }

    // Temporizador de delay antes de iniciar a expansão (200ms de tolerância intencional)
    Timer {
        id: expandDelayTimer
        interval: 200
        repeat: false
        onTriggered: {
            if (window.isPointerOverBar && !window.hasAnyActiveScreen) {
                window.isBarHovered = true;
            }
        }
    }

    // Temporizador de tolerância ao afastar o mouse (1500ms para Central/Papel de Parede/Jogos/Timer/Calendário / 1000ms para barra compacta)
    Timer {
        id: closeGraceTimer
        interval: (window.isControlCenterActive || window.isWallpaperActive || window.isGamesActive || window.isTimerActive || window.isCalendarActive) ? 1500 : 1000
        repeat: false
        onTriggered: {
            if (window.isPointerOverBar) {
                return;
            }
            if (window.shouldPreventAutoClose()) {
                closeGraceTimer.restart();
                return;
            }
            if (window.hasErroredActiveScreen()) {
                window.closeErroredScreens();
            } else if (window.isControlCenterActive) {
                if (window.isCaptureModeActive()) {
                    return;
                }
                window.isControlCenterActive = false;
            } else if (window.isWallpaperActive) {
                window.isWallpaperActive = false;
            } else if (window.isGamesActive) {
                window.isGamesActive = false;
            } else if (window.isTimerActive) {
                window.isTimerActive = false;
            } else if (window.isCalendarActive) {
                window.isCalendarActive = false;
            } else if (!window.hasAnyActiveScreen) {
                window.isBarHovered = false;
            }
        }
    }

    // Sombra de Elevação Topo-Frontal Triangular Unificada (Sólido e Translucent — 0 FBOs, 0 escurecimento interno)
    GlassOuterShadow {
        anchors.fill: pill
        active: pill.visible && pill.opacity > 0.05
        radius: pill.radius
        opacity: pill.opacity
        z: -1

        transform: [
            Translate {
                x: window.shakeX
                y: window.autoHideSlideY
            },
            Scale {
                origin.x: pill.width / 2
                origin.y: pill.height / 2
                xScale: window.jellyScaleX
                yScale: window.jellyScaleY
            }
        ]
    }

    // Cápsula com física líquida Jelly
    JellyPill {
        id: pill
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 5
        isTranslucent: Theme.isBarTranslucent
        opacity: window.isBarEffectivelyHidden ? 0.0 : 1.0
        visible: opacity > 0.01

        Behavior on opacity {
            enabled: Theme.isBarPrefsLoaded
            NumberAnimation { duration: 170; easing.type: Easing.OutCubic }
        }

        // Chacoalho inercial, recolhimento Auto-Hide e deformação Jelly sincronizados com a esteira do Hyprland
        transform: [
            Translate {
                x: window.shakeX
                y: window.autoHideSlideY
            },
            Scale {
                origin.x: pill.width / 2
                origin.y: pill.height / 2
                xScale: window.jellyScaleX
                yScale: window.jellyScaleY
            }
        ]

        isExpanded: false
        isHovered: window.hasAnyActiveScreen ? false : window.isBarHovered
        overrideRadius: (window.isLockActive && lockBoundary.item && lockBoundary.item.isBiometricExpanded) ? 28 : -1

        // Tamanho dinâmico adaptativo conforme a tela ativa (Regra 2 do GEMINI.md)
        targetWidth: window.isLockActive
            ? window.boundaryWidth(lockBoundary, 44)
            : (window.isWindowSwitcherActive
                ? window.boundaryWidth(windowSwitcherBoundary, 476)
                : (window.isCalendarActive
                    ? window.boundaryWidth(calendarBoundary, 632)
                    : (window.isGamesActive
                        ? window.boundaryWidth(gamesBoundary, 420)
                        : (window.isBrowserMediaActive
                            ? window.boundaryWidth(browserMediaBoundary, 410)
                            : (window.isMediaActive
                                ? window.boundaryWidth(mediaBoundary, 410)
                                : (window.isClipboardActive
                                    ? window.boundaryWidth(clipboardBoundary, 460)
                                    : (window.isOverviewWorkspacesActive
                                        ? window.boundaryWidth(overviewWorkspacesBoundary, 786)
                                        : (window.isWallpaperActive
                                            ? window.boundaryWidth(wallpaperBoundary, 880)
                                            : (window.isTimerActive
                                                ? window.boundaryWidth(timerBoundary, 420)
                                                : (window.isNotificationActive
                                                    ? window.boundaryWidth(notificationBoundary, 360)
                                                    : (window.isControlCenterActive
                                                        ? window.boundaryWidth(controlCenterBoundary, 360)
                                                        : (window.isSearchActive
                                                            ? window.boundaryWidth(searchBoundary, 460)
                                                            : (window.isPowerMenuActive
                                                                ? window.boundaryWidth(powerBoundary, 196)
                                                                : window.boundaryWidth(homeBoundary, window.isBarHovered ? 230 : 160))))))))))))))

        targetHeight: window.isLockActive
            ? window.boundaryHeight(lockBoundary, lockBoundary.status === Loader.Error ? 140 : 38)
            : (window.isWindowSwitcherActive
                ? window.boundaryHeight(windowSwitcherBoundary, 180)
                : (window.isCalendarActive
                    ? window.boundaryHeight(calendarBoundary, 428)
                    : (window.isGamesActive
                        ? window.boundaryHeight(gamesBoundary, 272)
                        : (window.isBrowserMediaActive
                            ? window.boundaryHeight(browserMediaBoundary, 160)
                            : (window.isMediaActive
                                ? window.boundaryHeight(mediaBoundary, 212)
                                : (window.isClipboardActive
                                    ? window.boundaryHeight(clipboardBoundary, 115)
                                    : (window.isOverviewWorkspacesActive
                                        ? window.boundaryHeight(overviewWorkspacesBoundary, 310)
                                        : (window.isWallpaperActive
                                            ? window.boundaryHeight(wallpaperBoundary, 220)
                                            : (window.isTimerActive
                                                ? window.boundaryHeight(timerBoundary, 380)
                                                : (window.isNotificationActive
                                                    ? window.boundaryHeight(notificationBoundary, 140)
                                                    : (window.isControlCenterActive
                                                        ? window.boundaryHeight(controlCenterBoundary, 430)
                                                        : (window.isSearchActive
                                                            ? window.boundaryHeight(searchBoundary, 46)
                                                            : (window.isPowerMenuActive
                                                                ? window.boundaryHeight(powerBoundary, 38)
                                                                : window.boundaryHeight(homeBoundary, window.isBarHovered ? 70 : 44))))))))))))))

        HoverHandler {
            id: pillHover
            enabled: !window.isBarEffectivelyHidden
        }

        // 1. Tela Padrão (HomeScreen) com transição fluida estilo Dynamic Island (timers pausam quando pill fica oculta no Modo Jogo)
        ErrorBoundary {
            id: homeBoundary
            anchors.fill: parent
            sourceFile: Qt.resolvedUrl("HomeScreen.qml")
            visible: opacity > 0.01
            opacity: window.hasAnyActiveScreen ? 0.0 : 1.0
            scale: window.hasAnyActiveScreen ? 0.90 : 1.0

            Behavior on opacity {
                NumberAnimation {
                    duration: (window.isPowerMenuActive || window.isSearchActive || window.isControlCenterActive || window.isWallpaperActive || window.isNotificationActive || window.isTimerActive || window.isLockActive) ? 140 : 260
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
            }
        }

        // 2. Tela Menu Liga/Desliga (PowerScreen) com transição fluida e carregamento sob demanda (Regra 1)
        ErrorBoundary {
            id: powerBoundary
            anchors.fill: parent
            sourceFile: Qt.resolvedUrl("PowerScreen.qml")
            active: window.isPowerMenuActive || opacity > 0.01
            visible: opacity > 0.01
            opacity: window.isPowerMenuActive ? 1.0 : 0.0
            scale: window.isPowerMenuActive ? 1.0 : 0.88
            onErrorCloseRequested: window.isPowerMenuActive = false

            Behavior on opacity {
                NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                NumberAnimation { duration: 320; easing.type: Easing.OutBack; easing.overshoot: 1.15 }
            }
        }

        // 3. Tela de Busca do Sistema (SearchScreen) com carregamento sob demanda assíncrono (Regra 1 - 0ms bloqueio no atalho)
        ErrorBoundary {
            id: searchBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(searchBoundary, 460)
            height: window.boundaryHeight(searchBoundary, 46)
            clip: true
            sourceFile: Qt.resolvedUrl("SearchScreen.qml")
            asyncLoad: true
            active: window.isSearchActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isSearchActive ? 1.0 : 0.0
            scale: window.isSearchActive ? 1.0 : 0.94
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isSearchActive = false

            Behavior on opacity {
                NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
            }
            Behavior on scale {
                NumberAnimation { duration: 210; easing.type: Easing.OutBack; easing.overshoot: 1.08 }
            }
        }

        // 4. Tela Central de Controle (ControlCenterScreen) estilo MacBook (síncrono evita 500ms+ de fatiamento do incubador)
        ErrorBoundary {
            id: controlCenterBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(controlCenterBoundary, 360)
            height: window.boundaryHeight(controlCenterBoundary, 430)
            clip: true
            sourceFile: Qt.resolvedUrl("ControlCenterScreen.qml")
            asyncLoad: false
            active: window.isControlCenterActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isControlCenterActive ? 1.0 : 0.0
            scale: window.isControlCenterActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isControlCenterActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isControlCenterActive ? 150 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isControlCenterActive ? 220 : 160
                    easing.type: window.isControlCenterActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.08
                }
            }
        }

        // 5. Menu de Papel de Parede (WallpaperMenuScreen — 2046 linhas: síncrono evita atraso do incubador)
        ErrorBoundary {
            id: wallpaperBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(wallpaperBoundary, 880)
            height: window.boundaryHeight(wallpaperBoundary, 220)
            clip: true
            sourceFile: Qt.resolvedUrl("WallpaperMenuScreen.qml")
            asyncLoad: false
            active: window.isWallpaperActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isWallpaperActive ? 1.0 : 0.0
            scale: window.isWallpaperActive ? 1.0 : 0.94
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isWallpaperActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isWallpaperActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isWallpaperActive ? 220 : 160
                    easing.type: window.isWallpaperActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.08
                }
            }
        }

        // 6. Menu de Histórico de Notificações (NotificationMenuScreen) com carregamento sob demanda (Regra 1)
        ErrorBoundary {
            id: notificationBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(notificationBoundary, 360)
            height: window.boundaryHeight(notificationBoundary, 140)
            clip: true
            sourceFile: Qt.resolvedUrl("NotificationMenuScreen.qml")
            asyncLoad: false
            active: window.isNotificationActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isNotificationActive ? 1.0 : 0.0
            scale: window.isNotificationActive ? 1.0 : 0.94
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isNotificationActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isNotificationActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isNotificationActive ? 220 : 160
                    easing.type: window.isNotificationActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.08
                }
            }
        }

        // 7. Menu de Timer de Tarefas / Cronômetro / Alarmes (TimerScreen) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: timerBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(timerBoundary, 420)
            height: window.boundaryHeight(timerBoundary, 380)
            clip: true
            sourceFile: Qt.resolvedUrl("TimerScreen.qml")
            asyncLoad: true
            active: window.isTimerActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isTimerActive ? 1.0 : 0.0
            scale: window.isTimerActive ? 1.0 : 0.94
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isTimerActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isTimerActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isTimerActive ? 220 : 160
                    easing.type: window.isTimerActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.08
                }
            }
        }

        // 8. Tela de Bloqueio do Sistema (LockScreen) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: lockBoundary
            anchors.fill: parent
            sourceFile: Qt.resolvedUrl("LockScreen.qml")
            asyncLoad: true
            active: window.isLockActive || opacity > 0.01
            visible: opacity > 0.01
            opacity: (window.isLockActive && lockBoundary.status === Loader.Ready) ? 1.0 : 0.0
            onErrorCloseRequested: window.isLockActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: 500
                    easing.type: Easing.InOutCubic
                }
            }
        }

        // 9. Visão Geral de Workspaces, Janelas e Bandeja Integrada (OverviewWorkspacesScreen) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: overviewWorkspacesBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(overviewWorkspacesBoundary, 786)
            height: window.boundaryHeight(overviewWorkspacesBoundary, 310)
            clip: true
            sourceFile: Qt.resolvedUrl("OverviewWorkspacesScreen.qml")
            asyncLoad: true
            active: window.isOverviewWorkspacesActive || opacity > 0.01 || !window.hasPreloadedOverview
            visible: opacity > 0.01
            opacity: window.isOverviewWorkspacesActive ? 1.0 : 0.0
            scale: window.isOverviewWorkspacesActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isOverviewWorkspacesActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isOverviewWorkspacesActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isOverviewWorkspacesActive ? 220 : 160
                    easing.type: window.isOverviewWorkspacesActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.06
                }
            }
        }

        // 11. Menu de Histórico do Clipboard (ClipboardScreen) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: clipboardBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(clipboardBoundary, 460)
            height: window.boundaryHeight(clipboardBoundary, 115)
            clip: true
            sourceFile: Qt.resolvedUrl("ClipboardScreen.qml")
            asyncLoad: true
            active: window.isClipboardActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isClipboardActive ? 1.0 : 0.0
            scale: window.isClipboardActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isClipboardActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isClipboardActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isClipboardActive ? 220 : 160
                    easing.type: window.isClipboardActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.06
                }
            }
        }

        // 12. Controlador de Mídia Exclusivo do Spotify (MediaScreen) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: mediaBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(mediaBoundary, 410)
            height: window.boundaryHeight(mediaBoundary, 212)
            clip: true
            sourceFile: Qt.resolvedUrl("MediaScreen.qml")
            asyncLoad: true
            active: window.isMediaActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isMediaActive ? 1.0 : 0.0
            scale: window.isMediaActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isMediaActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isMediaActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isMediaActive ? 220 : 160
                    easing.type: window.isMediaActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.06
                }
            }
        }

        // 12b. Controlador de Mídias de Navegadores (BrowserMediaScreen / Super + Shift + Space) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: browserMediaBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(browserMediaBoundary, 410)
            height: window.boundaryHeight(browserMediaBoundary, 212)
            clip: true
            sourceFile: Qt.resolvedUrl("BrowserMediaScreen.qml")
            asyncLoad: true
            active: window.isBrowserMediaActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isBrowserMediaActive ? 1.0 : 0.0
            scale: window.isBrowserMediaActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isBrowserMediaActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isBrowserMediaActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isBrowserMediaActive ? 220 : 160
                    easing.type: window.isBrowserMediaActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.06
                }
            }
        }

        // 13. Seletor Horizontal de Janelas Global (WindowSwitcherScreen / Alt + Tab) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: windowSwitcherBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(windowSwitcherBoundary, 476)
            height: window.boundaryHeight(windowSwitcherBoundary, 180)
            clip: true
            sourceFile: Qt.resolvedUrl("WindowSwitcherScreen.qml")
            asyncLoad: true
            active: window.isWindowSwitcherActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isWindowSwitcherActive ? 1.0 : 0.0
            scale: window.isWindowSwitcherActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isWindowSwitcherActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isWindowSwitcherActive ? 140 : 110
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isWindowSwitcherActive ? 190 : 140
                    easing.type: window.isWindowSwitcherActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.06
                }
            }
        }

        // 14. Menu de Abertura de Jogos (GamesMenuScreen / Super + G) com carregamento sob demanda assíncrono (Regra 1)
        ErrorBoundary {
            id: gamesBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(gamesBoundary, 420)
            height: window.boundaryHeight(gamesBoundary, 272)
            clip: true
            sourceFile: Qt.resolvedUrl("GamesMenuScreen.qml")
            asyncLoad: true
            active: window.isGamesActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isGamesActive ? 1.0 : 0.0
            scale: window.isGamesActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isGamesActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isGamesActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isGamesActive ? 320 : 220
                    easing.type: window.isGamesActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.08
                }
            }
        }

        // 15. Calendário e Agenda Integrada ao Google Calendar (CalendarScreen) com carregamento sob demanda (Regra 1)
        ErrorBoundary {
            id: calendarBoundary
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: window.boundaryWidth(calendarBoundary, 632)
            height: window.boundaryHeight(calendarBoundary, 428)
            clip: true
            sourceFile: Qt.resolvedUrl("CalendarScreen.qml")
            asyncLoad: true
            active: window.isCalendarActive || opacity > 0.01
            visible: active || opacity > 0.01
            opacity: window.isCalendarActive ? 1.0 : 0.0
            scale: window.isCalendarActive ? 1.0 : 0.95
            transformOrigin: Item.Top
            onErrorCloseRequested: window.isCalendarActive = false

            Behavior on opacity {
                NumberAnimation {
                    duration: window.isCalendarActive ? 160 : 130
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: window.isCalendarActive ? 320 : 220
                    easing.type: window.isCalendarActive ? Easing.OutBack : Easing.OutCubic
                    easing.overshoot: 1.08
                }
            }
        }
    }

    // -------------------------------------------------------------
    // MINI DYNAMIC BARS SATÉLITES DO GAME BAR (Super + D)
    // Aparecem EXCLUSIVAMENTE quando WidgetManager.overlayActive for verdadeiro
    // Flutuam ao lado da DynamicBar real, acompanhando seu tamanho e posição
    // Ícones do screens/CaptureSelectScreen.qml:
    // Captura de tela inteira: nf-fa-camera ("")
    // Gravação de tela inteira: nf-fa-video_camera ("") / nf-fa-stop ("")
    // Zero bordas coloridas, formato pílula circular idêntico à DynamicBar
    // -------------------------------------------------------------
    readonly property real miniBarSize: Math.max(38, Math.min(44, pill.height))
    readonly property real miniBarGap: 8

    Process {
        id: screenRecActionProc
    }

    Process {
        id: screenRecStatusProc
        command: [Theme.binDir + "/qs-screen", "record", "status"]
        stdout: SplitParser {
            onRead: line => {
                try {
                    let d = JSON.parse(line.trim());
                    window.isRecordActive = Boolean(d.recording);
                } catch (e) {}
            }
        }
    }

    property bool isRecordActive: false
    readonly property bool isScreenRecording: isRecordActive || (homeBoundary.item && Boolean(homeBoundary.item.isRecording))

    Timer {
        id: screenRecPollTimer
        interval: 1000
        repeat: true
        running: (WidgetManager.overlayActive || window.isScreenRecording) && !window.isHiddenByGameMode
        onTriggered: {
            if (!screenRecStatusProc.running) screenRecStatusProc.running = true;
        }
    }

    function runScreenCmd(args) {
        screenRecActionProc.running = false;
        screenRecActionProc.command = args;
        screenRecActionProc.running = true;
        Qt.callLater(() => {
            if (!screenRecStatusProc.running) screenRecStatusProc.running = true;
        });
    }

    function takeFullScreenShot() {
        WidgetManager.closeOverlay();
        runScreenCmd([Theme.binDir + "/qs-screen", "screenshot", "full"]);
    }

    function toggleFullScreenRecord() {
        if (window.isScreenRecording) {
            runScreenCmd([Theme.binDir + "/qs-screen", "record", "stop"]);
        } else {
            WidgetManager.closeOverlay();
            runScreenCmd([Theme.binDir + "/qs-screen", "record", "full", "audio"]);
        }
    }

    // Sombra da Mini DynamicBar Esquerda (Captura)
    GlassOuterShadow {
        anchors.fill: shotMiniBar
        active: shotMiniBar.visible && shotMiniBar.opacity > 0.05
        radius: shotMiniBar.radius
        opacity: shotMiniBar.opacity
        scale: shotMiniBar.scale
        z: -1
    }

    // Mini DynamicBar 1 (Esquerda): Captura de Tela Inteira
    Item {
        id: shotMiniBar

        readonly property real radius: width / 2

        width: window.miniBarSize
        height: window.miniBarSize
        x: pill.x - width - window.miniBarGap
        y: pill.y + (pill.height - height) / 2
        opacity: WidgetManager.overlayActive ? 1.0 : 0.0
        scale: (!WidgetManager.overlayActive) ? 0.75 : (shotMouse.pressed ? 0.92 : 1.0)
        visible: opacity > 0.01

        Behavior on x { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

        SmoothRect {
            anchors.fill: parent
            color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.bg
            radius: shotMiniBar.radius
        }

        LiquidGlassOverlay {
            active: Theme.isBarTranslucent
            radius: shotMiniBar.radius
        }

        Text {
            anchors.centerIn: parent
            text: "" // nf-fa-camera (U+F030) conforme CaptureSelectScreen.qml
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 17
            color: shotMouse.containsMouse ? Theme.accent : Theme.fg
            Behavior on color { ColorAnimation { duration: 150 } }
        }

        MouseArea {
            id: shotMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton
            onClicked: window.takeFullScreenShot()
        }
    }

    // Sombra da Mini DynamicBar Direita (Gravação)
    GlassOuterShadow {
        anchors.fill: recMiniBar
        active: recMiniBar.visible && recMiniBar.opacity > 0.05
        radius: recMiniBar.radius
        opacity: recMiniBar.opacity
        scale: recMiniBar.scale
        z: -1
    }

    // Mini DynamicBar 2 (Direita): Gravação de Tela Inteira
    Item {
        id: recMiniBar

        readonly property real radius: width / 2

        width: window.miniBarSize
        height: window.miniBarSize
        x: pill.x + pill.width + window.miniBarGap
        y: pill.y + (pill.height - height) / 2
        opacity: WidgetManager.overlayActive ? 1.0 : 0.0
        scale: (!WidgetManager.overlayActive) ? 0.75 : (recMouse.pressed ? 0.92 : 1.0)
        visible: opacity > 0.01

        Behavior on x { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

        SmoothRect {
            anchors.fill: parent
            color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.bg
            radius: recMiniBar.radius
        }

        LiquidGlassOverlay {
            active: Theme.isBarTranslucent
            radius: recMiniBar.radius
        }

        Text {
            anchors.centerIn: parent
            text: window.isScreenRecording ? "" : "" // nf-fa-stop (U+F04D) ou nf-fa-video_camera (U+F03D) conforme CaptureSelectScreen.qml
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 17
            color: window.isScreenRecording ? Theme.powerOff : (recMouse.containsMouse ? Theme.accent : Theme.fg)
            Behavior on color { ColorAnimation { duration: 150 } }

            SequentialAnimation on opacity {
                running: window.isScreenRecording
                loops: Animation.Infinite
                NumberAnimation { from: 1.0; to: 0.30; duration: 500 }
                NumberAnimation { from: 0.30; to: 1.0; duration: 500 }
            }
        }

        MouseArea {
            id: recMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton
            onClicked: window.toggleFullScreenRecord()
        }
    }

    // Sombra da Mini DynamicBar Switch (Modo Jogo / Game Mode)
    GlassOuterShadow {
        anchors.fill: gameModeMiniBar
        active: gameModeMiniBar.visible && gameModeMiniBar.opacity > 0.05
        radius: gameModeMiniBar.radius
        opacity: gameModeMiniBar.opacity
        scale: gameModeMiniBar.scale
        z: -1
    }

    // Mini DynamicBar 3 (Direita de Gravação): Botão Circular do Modo Jogo (Game Mode) idêntico aos satélites de Captura e Gravação
    Item {
        id: gameModeMiniBar

        readonly property real radius: width / 2

        width: window.miniBarSize
        height: window.miniBarSize
        x: recMiniBar.x + recMiniBar.width + window.miniBarGap
        y: pill.y + (pill.height - height) / 2
        opacity: WidgetManager.overlayActive ? 1.0 : 0.0
        scale: (!WidgetManager.overlayActive) ? 0.75 : (gameModeSatelliteMouse.pressed ? 0.92 : 1.0)
        visible: opacity > 0.01

        Behavior on x { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

        SmoothRect {
            anchors.fill: parent
            color: Theme.isBarTranslucent ? Theme.barGlassBg : Theme.bg
            radius: gameModeMiniBar.radius
        }

        LiquidGlassOverlay {
            active: Theme.isBarTranslucent
            radius: gameModeMiniBar.radius
        }

        Text {
            anchors.centerIn: parent
            text: "󰊗" // nf-md-gamepad_variant (Regra 9: mantém ícone e atenua opacidade quando desligado)
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 17
            color: (WidgetManager.gameModeEnabled || gameModeSatelliteMouse.containsMouse) ? Theme.accent : Theme.fg
            opacity: WidgetManager.gameModeEnabled ? 1.0 : (gameModeSatelliteMouse.containsMouse ? 0.85 : 0.40)

            Behavior on color { ColorAnimation { duration: 150 } }
            Behavior on opacity { NumberAnimation { duration: 150 } }
        }

        MouseArea {
            id: gameModeSatelliteMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            acceptedButtons: Qt.LeftButton
            onClicked: WidgetManager.toggleGameMode()
        }
    }

    // Comunicação do Controlador de Mídia Spotify
    Connections {
        target: mediaBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isMediaActive = false;
        }
    }

    Connections {
        target: mediaBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isMediaActive) {
                if (mediaBoundary.status === Loader.Error) {
                    mediaBoundary.forceActiveFocus();
                } else {
                    window.safeCall(mediaBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação do Controlador de Mídias de Navegadores
    Connections {
        target: browserMediaBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isBrowserMediaActive = false;
        }
    }

    Connections {
        target: browserMediaBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isBrowserMediaActive) {
                if (browserMediaBoundary.status === Loader.Error) {
                    browserMediaBoundary.forceActiveFocus();
                } else {
                    window.safeCall(browserMediaBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação do Seletor Horizontal de Janelas (Alt + Tab)
    Connections {
        target: windowSwitcherBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isWindowSwitcherActive = false;
        }
        function onJumpRequested(cmdArgs) {
            window.scheduleOverviewJump(cmdArgs);
        }
    }

    Connections {
        target: windowSwitcherBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            window.initWindowSwitcherSession();
        }
    }

    // Comunicação do Menu de Abertura de Jogos (Super + G)
    Connections {
        target: gamesBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isGamesActive = false;
        }
    }

    Connections {
        target: gamesBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isGamesActive) {
                if (gamesBoundary.status === Loader.Error) {
                    gamesBoundary.forceActiveFocus();
                } else {
                    window.safeCall(gamesBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação do Menu de Clipboard
    Connections {
        target: clipboardBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isClipboardActive = false;
        }
        function onCopyRequested(itemId) {
            window.scheduleClipboardCopy(itemId);
        }
    }

    Connections {
        target: clipboardBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isClipboardActive) {
                if (clipboardBoundary.status === Loader.Error) {
                    clipboardBoundary.forceActiveFocus();
                } else {
                    window.safeCall(clipboardBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação da Visão Geral de Workspaces, Janelas e Bandeja Integrada
    Connections {
        target: overviewWorkspacesBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isOverviewWorkspacesActive = false;
        }
        function onJumpRequested(cmdArgs) {
            window.scheduleOverviewJump(cmdArgs);
        }
        function onInitialLoadCompleted() {
            window.isOverviewWorkspacesReady = true;
            window.hasPreloadedOverview = true;
            window.tryNotifyHyprAutostartReady();
        }
    }

    Connections {
        target: overviewWorkspacesBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (overviewWorkspacesBoundary.item) {
                overviewWorkspacesBoundary.item.parentWindow = window;
                if (overviewWorkspacesBoundary.item.isInitialLoadComplete) {
                    window.isOverviewWorkspacesReady = true;
                    window.hasPreloadedOverview = true;
                    window.tryNotifyHyprAutostartReady();
                }
            }
            if (window.isOverviewWorkspacesActive) {
                if (overviewWorkspacesBoundary.status === Loader.Error) {
                    overviewWorkspacesBoundary.forceActiveFocus();
                } else {
                    window.safeCall(overviewWorkspacesBoundary.item, "refresh");
                }
            }
        }
    }

    Binding {
        target: overviewWorkspacesBoundary.item
        property: "parentWindow"
        value: window
        when: overviewWorkspacesBoundary.item !== null
    }

    // Comunicação de saída do Menu Liga/Desliga
    Connections {
        target: powerBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isPowerMenuActive = false;
        }
    }

    // Inicialização do foco do Menu Liga/Desliga quando o Loader instanciar o item
    Connections {
        target: powerBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isPowerMenuActive) {
                if (powerBoundary.status === Loader.Error) {
                    powerBoundary.forceActiveFocus();
                } else {
                    window.safeCall(powerBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação de saída da Busca do Sistema
    Connections {
        target: searchBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isSearchActive = false;
        }
    }

    // Inicialização do foco da Busca quando o Loader instanciar o item
    Connections {
        target: searchBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isSearchActive) {
                if (searchBoundary.status === Loader.Error) {
                    searchBoundary.forceActiveFocus();
                } else {
                    window.safeCall(searchBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação com a HomeScreen para acionamento da Central de Controle, Timer, Calendário e Gravação
    Connections {
        target: homeBoundary.item
        ignoreUnknownSignals: true
        function onToggleControlCenterRequested() {
            window.isControlCenterActive = !window.isControlCenterActive;
        }
        function onToggleTimerRequested() {
            window.isTimerActive = !window.isTimerActive;
        }
        function onToggleCalendarRequested() {
            window.isCalendarPinnedByShortcut = false;
            window.isCalendarActive = !window.isCalendarActive;
        }
        function onOpenRecordMenuRequested() {
            window.openControlCenterView("record");
        }
    }

    // Comunicação de saída e foco do Calendário / Agenda
    Connections {
        target: calendarBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isCalendarActive = false;
        }
    }

    Connections {
        target: calendarBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isCalendarActive) {
                if (calendarBoundary.status === Loader.Error) {
                    calendarBoundary.forceActiveFocus();
                } else {
                    window.safeCall(calendarBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação de saída do Menu de Timer
    Connections {
        target: timerBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isTimerActive = false;
        }
    }

    // Inicialização do foco do Menu de Timer quando o Loader instanciar o item
    Connections {
        target: timerBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isTimerActive) {
                if (timerBoundary.status === Loader.Error) {
                    timerBoundary.forceActiveFocus();
                } else {
                    window.safeCall(timerBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação de saída da Central de Controle
    Connections {
        target: controlCenterBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isControlCenterActive = false;
        }
        function onActiveViewChanged() {
            if (window.isCaptureModeActive()) {
                closeGraceTimer.stop();
            }
        }
    }

    Connections {
        target: controlCenterBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (controlCenterBoundary.item && window.pendingControlCenterView.length > 0 && controlCenterBoundary.item.activeView !== undefined) {
                controlCenterBoundary.item.activeView = window.pendingControlCenterView;
                window.pendingControlCenterView = "";
            }
            if (window.isControlCenterActive) {
                if (controlCenterBoundary.status === Loader.Error) {
                    controlCenterBoundary.forceActiveFocus();
                } else {
                    window.safeCall(controlCenterBoundary.item, "forceActiveFocus");
                }
            }
        }
    }

    // Comunicação de saída do Menu de Papel de Parede
    Connections {
        target: wallpaperBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isWallpaperActive = false;
        }
    }

    // Inicialização do foco do Menu de Papel de Parede quando o Loader instanciar o item
    Connections {
        target: wallpaperBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isWallpaperActive) {
                if (wallpaperBoundary.status === Loader.Error) {
                    wallpaperBoundary.forceActiveFocus();
                } else {
                    window.safeCall(wallpaperBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Comunicação de saída do Menu de Notificações
    Connections {
        target: notificationBoundary.item
        ignoreUnknownSignals: true
        function onCloseRequested() {
            window.isNotificationActive = false;
        }
    }

    // Inicialização do foco do Menu de Notificações quando o Loader instanciar o item
    Connections {
        target: notificationBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isNotificationActive) {
                if (notificationBoundary.status === Loader.Error) {
                    notificationBoundary.forceActiveFocus();
                } else {
                    window.safeCall(notificationBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    onIsWallpaperActiveChanged: {
        if (isWallpaperActive) {
            window.deactivateScreensExcept("wallpaper");
            closeGraceTimer.stop();
            expandDelayTimer.stop();
            Qt.callLater(() => {
                if (wallpaperBoundary.status === Loader.Error) {
                    wallpaperBoundary.forceActiveFocus();
                } else {
                    window.safeCall(wallpaperBoundary.item, "resetAndFocus");
                }
            });
        } else {
            closeGraceTimer.stop();
        }
    }

    // Comunicação de saída e haptic feedback da Tela de Bloqueio
    Connections {
        target: lockBoundary.item
        ignoreUnknownSignals: true
        function onUnlockRequested() {
            window.isLockActive = false;
        }
        function onShakeRequested() {
            lockShakeAnim.restart();
        }
        function onActivityDetected() {
            window.activityDetected();
        }
    }

    // Inicialização do foco da Tela de Bloqueio quando o Loader instanciar o item
    Connections {
        target: lockBoundary
        ignoreUnknownSignals: true
        function onItemChanged() {
            if (window.isLockActive) {
                if (lockBoundary.status === Loader.Error) {
                    lockBoundary.forceActiveFocus();
                } else {
                    window.safeCall(lockBoundary.item, "resetAndFocus");
                }
            }
        }
    }

    // Chacoalho háptico rápido de recusa ao errar a senha (estilo macOS / iOS)
    SequentialAnimation {
        id: lockShakeAnim
        NumberAnimation { target: window; property: "shakeX"; to: -10; duration: 50; easing.type: Easing.InOutQuad }
        NumberAnimation { target: window; property: "shakeX"; to: 10; duration: 50; easing.type: Easing.InOutQuad }
        NumberAnimation { target: window; property: "shakeX"; to: -7; duration: 45; easing.type: Easing.InOutQuad }
        NumberAnimation { target: window; property: "shakeX"; to: 7; duration: 45; easing.type: Easing.InOutQuad }
        NumberAnimation { target: window; property: "shakeX"; to: -3; duration: 40; easing.type: Easing.InOutQuad }
        NumberAnimation { target: window; property: "shakeX"; to: 3; duration: 40; easing.type: Easing.InOutQuad }
        NumberAnimation { target: window; property: "shakeX"; to: 0; duration: 35; easing.type: Easing.InOutQuad }
    }

    // IPC Handler para controle da Tela de Bloqueio (Super + L)
    IpcHandler {
        target: "lockScreen"

        function lock(): void {
            if (window.isPowerMenuActive) window.isPowerMenuActive = false;
            if (window.isSearchActive) window.isSearchActive = false;
            if (window.isControlCenterActive) window.isControlCenterActive = false;
            if (window.isWallpaperActive) window.isWallpaperActive = false;
            if (window.isNotificationActive) window.isNotificationActive = false;
            if (window.isClipboardActive) window.isClipboardActive = false;
            if (window.isMediaActive) window.isMediaActive = false;
            if (window.isBrowserMediaActive) window.isBrowserMediaActive = false;
            window.isLockActive = true;
        }

        function unlock(): void {
            window.isLockActive = false;
        }

        function toggle(): void {
            if (window.isLockActive) {
                window.isLockActive = false;
            } else {
                lock();
            }
        }

        function isLocked(): bool {
            return window.isLockActive;
        }
    }

    // Propaga o estado de barra expandida (hover) para a HomeScreen de forma contínua (sem oscilar when/restoreMode)
    Binding {
        target: homeBoundary.item
        property: "isBarExpanded"
        value: !window.hasAnyActiveScreen && window.isBarHovered
        when: homeBoundary.item !== null
        restoreMode: Binding.RestoreNone
    }

    // Backdrop transparente sob demanda: quando o Calendário é aberto via Super+Ctrl+C,
    // captura cliques em qualquer ponto fora da cápsula (em todos os monitores) sem interferir nos cliques internos
    Variants {
        id: calendarOutsideBackdrop
        model: (window.isCalendarActive && window.isCalendarPinnedByShortcut) ? Quickshell.screens : []

        delegate: PanelWindow {
            id: backdropWin
            required property var modelData

            readonly property bool isPrimaryBarScreen: Boolean(window.screen && modelData && modelData.name === window.screen.name)
            readonly property real holeX: Math.max(0, Math.floor(pill.x + window.shakeX))
            readonly property real holeY: Math.max(0, Math.floor(window.margins.top + pill.y + window.autoHideSlideY))
            readonly property real holeW: Math.max(0, Math.ceil(pill.width))
            readonly property real holeH: Math.max(0, Math.ceil(pill.height))

            screen: modelData
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "qs-calendar-backdrop"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            mask: Region {
                Region { item: backdropWin.isPrimaryBarScreen ? topStrip : fullStrip }
                Region { item: backdropWin.isPrimaryBarScreen ? bottomStrip : emptyStrip }
                Region { item: backdropWin.isPrimaryBarScreen ? leftStrip : emptyStrip }
                Region { item: backdropWin.isPrimaryBarScreen ? rightStrip : emptyStrip }
            }

            Item { id: emptyStrip; width: 0; height: 0 }
            Item { id: fullStrip; anchors.fill: parent }

            Item {
                id: topStrip
                x: 0
                y: 0
                width: backdropWin.width
                height: Math.max(0, backdropWin.holeY)
            }

            Item {
                id: bottomStrip
                x: 0
                y: backdropWin.holeY + backdropWin.holeH
                width: backdropWin.width
                height: Math.max(0, backdropWin.height - y)
            }

            Item {
                id: leftStrip
                x: 0
                y: backdropWin.holeY
                width: Math.max(0, backdropWin.holeX)
                height: backdropWin.holeH
            }

            Item {
                id: rightStrip
                x: backdropWin.holeX + backdropWin.holeW
                y: backdropWin.holeY
                width: Math.max(0, backdropWin.width - x)
                height: backdropWin.holeH
            }

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                onPressed: window.isCalendarActive = false
            }
        }
    }

    // Pré-carregamento silencioso em segundo plano de wallpapers salvos, capas de jogos, mídia e miniaturas do clipboard
    AssetPreloader {
        id: assetPreloader
    }
}
