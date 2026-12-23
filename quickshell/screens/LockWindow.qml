import QtQuick
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import ".."
import "../components"

// Janela de Plano de Fundo de Bloqueio (Papel de Parede Nativo em Camada Overlay Multitela)
// Conforme especificado pelo usuário:
// 1. Exibe a imagem do papel de parede atual levemente escurecida em TODAS as telas conectadas.
// 2. Apaga a tela após 10 minutos inativo (DPMS off) e restaura o cursor ao religar.
Scope {
    id: root

    property bool isLocked: false
    property string wallpaperPath: ""
    property bool isScreenOff: false
    readonly property string activeCursorTheme: Theme.cursorTheme

    signal clicked()
    signal fullUnlockRequested()

    function resetIdle(): void {
        turnScreenOn();
        if (root.isLocked) {
            idleTimer.restart();
            if (NotificationHistory.isLockNotificationsUnlocked) {
                lockNotifIdleTimer.restart();
            }
        }
    }

    function turnScreenOff(): void {
        if (root.isScreenOff || !root.isLocked) return;

        root.isScreenOff = true;
        cursorRestoreTimer.stop();
        dpmsProc.running = false;
        dpmsProc.command = ["hyprctl", "eval", "hl.dispatch(hl.dsp.dpms({ action = 'off' }))"];
        dpmsProc.running = true;
    }

    function turnScreenOn(): void {
        if (!root.isScreenOff) return;

        root.isScreenOff = false;
        dpmsProc.running = false;
        dpmsProc.command = ["hyprctl", "eval", "hl.dispatch(hl.dsp.dpms({ action = 'on' }))"];
        dpmsProc.running = true;
        cursorRestoreTimer.restart();
    }

    function restoreCursor(): void {
        cursorRestoreProc.running = false;
        cursorRestoreProc.command = ["hyprctl", "setcursor", root.activeCursorTheme, "24"];
        cursorRestoreProc.running = true;
    }

    // Processo para controle de DPMS no Hyprland
    Process {
        id: dpmsProc
    }

    // Monitoramento DBus de mídia enquanto bloqueado para manter pseudo-notificação na tela de bloqueio
    Process {
        id: lockMediaWatchProc
        command: [Theme.binDir + "/qs-media", "watch"]
        running: root.isLocked
        stdout: SplitParser {
            onRead: data => {
                let trimmed = (data || "").trim();
                if (trimmed.length === 0) return;
                try {
                    let obj = JSON.parse(trimmed);
                    let avail = (obj.available === true);
                    let playing = avail && String(obj.status || "").toLowerCase() === "playing";
                    let title = obj.title ? String(obj.title) : "";
                    let artist = obj.artist ? String(obj.artist) : "";
                    let art = obj.artUrl ? String(obj.artUrl) : "";
                    WidgetManager.updateLockScreenMedia(avail, playing, title, artist, art);
                } catch (e) {}
            }
        }
    }

    // Processo para reassociar o tema/buffer do cursor após o retorno do DPMS
    Process {
        id: cursorRestoreProc
    }

    // Aguarda o modeset DPMS concluir (~250ms) antes de reforçar o cursor no compositor
    Timer {
        id: cursorRestoreTimer
        interval: 250
        repeat: false
        onTriggered: {
            root.restoreCursor();
        }
    }

    // Timer de 10 minutos (600.000 ms) para apagar a tela por inatividade
    Timer {
        id: idleTimer
        interval: 10 * 60 * 1000
        running: root.isLocked
        repeat: false
        onTriggered: {
            root.turnScreenOff();
        }
    }

    // Rebloqueia e oculta novamente as notificações após 1 minuto sem interação
    Timer {
        id: lockNotifIdleTimer
        interval: 60 * 1000
        running: root.isLocked && NotificationHistory.isLockNotificationsUnlocked
        repeat: false
        onTriggered: {
            if (root.isLocked && NotificationHistory.isLockNotificationsUnlocked) {
                NotificationHistory.relockLockNotifications();
            }
        }
    }

    Connections {
        target: WidgetManager
        function onLockMediaFeedbackRevisionChanged() {
            if (root.isLocked && WidgetManager.lockMediaFeedbackVisible) {
                root.resetIdle();
            }
        }
    }

    onIsLockedChanged: {
        if (isLocked) {
            root.resetIdle();
            if (root.wallpaperPath.length > 0) {
                DepthClockService.requestDepthMask(root.wallpaperPath);
            }
        } else {
            root.turnScreenOn();
            idleTimer.stop();
        }
    }

    // Replica o overlay de bloqueio em todas as telas conectadas (eDP-1, HDMI, etc.)
    Variants {
        model: Quickshell.screens
        delegate: Component {
            PanelWindow {
                id: lockWin
                property var modelData
                property bool hasEnteredFrame: false
                property bool isWallpaperReady: false
                property real touchSwipeAccum: 0
                readonly property bool isPrimaryLockScreen: (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name)
                    ? (modelData && modelData.name === Hyprland.focusedMonitor.name)
                    : (!Quickshell.screens || Quickshell.screens.length === 0 || modelData === Quickshell.screens[0])
                screen: modelData

                anchors {
                    top: true
                    bottom: true
                    left: true
                    right: true
                }

                color: "transparent"
                WlrLayershell.namespace: "qs-lockscreen"
                WlrLayershell.layer: WlrLayer.Overlay
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                exclusionMode: ExclusionMode.Ignore

                visible: root.isLocked || container.opacity > 0.01

                Timer {
                    id: wallpaperReadyTimeout
                    interval: 350
                    repeat: false
                    onTriggered: {
                        if (root.isLocked) lockWin.isWallpaperReady = true;
                    }
                }

                Timer {
                    id: revealFallbackTimer
                    interval: 120
                    repeat: false
                    onTriggered: {
                        if (root.isLocked && lockWin.isWallpaperReady) lockWin.hasEnteredFrame = true;
                    }
                }

                Connections {
                    target: root
                    function onIsLockedChanged() {
                        if (root.isLocked) {
                            let alreadyReady = root.wallpaperPath.length === 0
                                || bgWallpaper.status === Image.Ready
                                || bgWallpaper.status === Image.Error;
                            lockWin.isWallpaperReady = alreadyReady;
                            lockWin.hasEnteredFrame = lockWin.visible && alreadyReady;
                            if (!alreadyReady) {
                                wallpaperReadyTimeout.restart();
                            } else if (lockWin.visible && !lockWin.hasEnteredFrame) {
                                revealFallbackTimer.restart();
                            }
                        } else {
                            wallpaperReadyTimeout.stop();
                            revealFallbackTimer.stop();
                        }
                    }
                }

                onIsWallpaperReadyChanged: {
                    if (isWallpaperReady && visible && root.isLocked && !lockWin.hasEnteredFrame) {
                        Qt.callLater(function() {
                            if (lockWin.visible && root.isLocked && lockWin.isWallpaperReady) {
                                lockWin.hasEnteredFrame = true;
                            }
                        });
                    }
                }

                onVisibleChanged: {
                    if (visible && root.isLocked) {
                        revealFallbackTimer.restart();
                    } else if (!visible) {
                        wallpaperReadyTimeout.stop();
                        revealFallbackTimer.stop();
                        lockWin.hasEnteredFrame = false;
                        lockWin.isWallpaperReady = false;
                    }
                }

                Component.onCompleted: {
                    if (root.isLocked) {
                        let alreadyReady = root.wallpaperPath.length === 0
                            || bgWallpaper.status === Image.Ready
                            || bgWallpaper.status === Image.Error;
                        lockWin.isWallpaperReady = alreadyReady;
                        if (!alreadyReady) {
                            wallpaperReadyTimeout.restart();
                        }
                    }
                }

                Item {
                    id: emptyMask
                    width: 0
                    height: 0
                }

                mask: Region {
                    item: root.isLocked ? clickArea : emptyMask
                }

                Item {
                    id: container
                    anchors.fill: parent
                    visible: root.isLocked || container.opacity > 0.01
                    opacity: (root.isLocked && lockWin.isWallpaperReady && lockWin.hasEnteredFrame) ? 1.0 : 0.0

                    Connections {
                        target: container.Window.window
                        ignoreUnknownSignals: true
                        function onFrameSwapped() {
                            if (root.isLocked && lockWin.isWallpaperReady && !lockWin.hasEnteredFrame) {
                                revealFallbackTimer.stop();
                                lockWin.hasEnteredFrame = true;
                            }
                        }
                    }

                    Behavior on opacity {
                        NumberAnimation {
                            duration: 500
                            easing.type: Easing.InOutCubic
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        color: "#0a0a0f"
                    }

                    Image {
                        id: bgWallpaper
                        anchors.fill: parent
                        fillMode: Image.PreserveAspectCrop
                        source: (lockWin.visible && root.wallpaperPath.length > 0) ? ("file://" + root.wallpaperPath) : ""
                        sourceSize.width: Math.max(1, Math.round(parent.width))
                        sourceSize.height: Math.max(1, Math.round(parent.height))
                        asynchronous: true
                        cache: false
                        smooth: true
                        mipmap: false
                        onStatusChanged: {
                            if (root.isLocked && (status === Image.Ready || status === Image.Error)) {
                                wallpaperReadyTimeout.stop();
                                lockWin.isWallpaperReady = true;
                            }
                        }
                    }

                    // Fonte leve em escala reduzida (20%) com FastBlur para vidro fosco iPhone 17 nos cards
                    ShaderEffectSource {
                        id: lockBlurDownsample
                        anchors.fill: bgWallpaper
                        visible: false
                        sourceItem: bgWallpaper
                        textureSize: Qt.size(
                            Math.max(96, Math.round(bgWallpaper.width * 0.20)),
                            Math.max(54, Math.round(bgWallpaper.height * 0.20))
                        )
                        live: lockWin.visible
                            && lockWin.isWallpaperReady
                            && Theme.isBarTranslucent
                            && (lockNotificationsLoader.active || lockStatusCardLoader.active)
                        hideSource: false
                        smooth: true
                    }

                    Item {
                        id: lockBlurHost
                        anchors.fill: bgWallpaper
                        visible: false

                        FastBlur {
                            anchors.fill: parent
                            source: lockBlurDownsample
                            radius: 52
                            transparentBorder: false
                        }
                    }

                    // Relógio estilo iPhone com efeito de profundidade na tela de bloqueio
                    DepthClockOverlay {
                        wallpaperPath: root.wallpaperPath
                        showClock: lockWin.visible && DepthClockService.lockEnabled
                        isWallpaperReady: lockWin.isWallpaperReady
                    }

                    // Vinheta radial suave escurecendo apenas os cantos e preservando o centro normal
                    RadialGradient {
                        anchors.fill: parent
                        horizontalRadius: width * 0.72
                        verticalRadius: height * 0.72
                        gradient: Gradient {
                            GradientStop { position: 0.00; color: Qt.rgba(0, 0, 0, 0.00) }
                            GradientStop { position: 0.58; color: Qt.rgba(0, 0, 0, 0.00) }
                            GradientStop { position: 0.78; color: Qt.rgba(0, 0, 0, 0.10) }
                            GradientStop { position: 0.94; color: Qt.rgba(0, 0, 0, 0.34) }
                            GradientStop { position: 1.00; color: Qt.rgba(0, 0, 0, 0.44) }
                        }
                    }

                    // Captura de eventos do mouse e gestos (arraste com clique ou 2 dedos no touchpad para desbloquear)
                    function isPointInNotifPanel(px, py): bool {
                        if (!lockNotificationsLoader.active || !lockNotificationsLoader.item) return false;
                        let x0 = lockNotificationsLoader.x;
                        let y0 = lockNotificationsLoader.y;
                        return px >= x0 && px <= (x0 + lockNotificationsLoader.width)
                            && py >= y0 && py <= (y0 + lockNotificationsLoader.height);
                    }

                    Timer {
                        id: swipeResetTimer
                        interval: 350
                        repeat: false
                        onTriggered: lockWin.touchSwipeAccum = 0
                    }

                    WheelHandler {
                        id: touchSwipeHandler
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        enabled: root.isLocked && NotificationHistory.isLockNotificationsUnlocked
                        onWheel: event => {
                            root.resetIdle();
                            let inScrollableNotif = container.isPointInNotifPanel(event.x, event.y)
                                && lockNotificationsLoader.item
                                && Boolean(lockNotificationsLoader.item.isListScrollable);
                            if (inScrollableNotif) return;
                            let dy = (event.pixelDelta && Math.abs(event.pixelDelta.y) > 0)
                                ? event.pixelDelta.y
                                : event.angleDelta.y;
                            let dx = (event.pixelDelta && Math.abs(event.pixelDelta.x) > 0)
                                ? event.pixelDelta.x
                                : event.angleDelta.x;
                            lockWin.touchSwipeAccum += Math.max(Math.abs(dy), Math.abs(dx));
                            swipeResetTimer.restart();
                            if (lockWin.touchSwipeAccum >= 200) {
                                lockWin.touchSwipeAccum = 0;
                                swipeResetTimer.stop();
                                root.fullUnlockRequested();
                            }
                        }
                    }

                    MouseArea {
                        id: clickArea
                        property real pressX: 0
                        property real pressY: 0
                        property bool isDragUnlockTriggered: false
                        property bool canTrackDragUnlock: false

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.ArrowCursor
                        onEntered: root.resetIdle()
                        onPressed: mouse => {
                            root.resetIdle();
                            pressX = mouse.x;
                            pressY = mouse.y;
                            isDragUnlockTriggered = false;
                            canTrackDragUnlock = NotificationHistory.isLockNotificationsUnlocked
                                && !container.isPointInNotifPanel(mouse.x, mouse.y);
                        }
                        onPositionChanged: mouse => {
                            root.resetIdle();
                            if (!pressed || !canTrackDragUnlock || isDragUnlockTriggered) return;
                            let dist = Math.hypot(mouse.x - pressX, mouse.y - pressY);
                            if (dist >= 80) {
                                isDragUnlockTriggered = true;
                                root.fullUnlockRequested();
                            }
                        }
                        onClicked: {
                            root.resetIdle();
                            if (!isDragUnlockTriggered) {
                                root.clicked();
                            }
                        }
                    }

                    // Miniatura e lista estilo iPhone de notificações na base inferior central da tela de bloqueio
                    Loader {
                        id: lockNotificationsLoader
                        anchors.bottom: parent.bottom
                        anchors.horizontalCenter: parent.horizontalCenter
                        z: 25
                        active: root.isLocked
                            && lockWin.isPrimaryLockScreen
                            && (NotificationHistory.lockScreenNotifications.length > 0 || WidgetManager.hasLockMediaActive)
                        source: Qt.resolvedUrl("LockNotificationsPanel.qml")
                        onLoaded: {
                            if (item) item.backdropSource = lockBlurHost;
                        }
                    }

                    // Card estilo notificação para volume, brilho, microfone e mídia na tela de bloqueio
                    Loader {
                        id: lockStatusCardLoader
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: (lockNotificationsLoader.item && lockNotificationsLoader.item.isPanelShown)
                            ? (lockNotificationsLoader.item.height + 6)
                            : (lockNotificationsLoader.active ? 28 : 20)
                        anchors.horizontalCenter: parent.horizontalCenter
                        z: 27
                        active: root.isLocked
                            && lockWin.isPrimaryLockScreen
                            && WidgetManager.lockMediaFeedbackVisible
                        source: Qt.resolvedUrl("LockStatusCard.qml")
                        onLoaded: {
                            if (item) item.backdropSource = lockBlurHost;
                        }

                        Behavior on anchors.bottomMargin {
                            NumberAnimation {
                                duration: 180
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    Connections {
                        target: lockNotificationsLoader.item
                        ignoreUnknownSignals: true
                        function onInteractionDetected() {
                            root.resetIdle();
                        }
                    }
                }
            }
        }
    }
}
