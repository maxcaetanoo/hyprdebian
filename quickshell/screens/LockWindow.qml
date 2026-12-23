import QtQuick
import Qt5Compat.GraphicalEffects
import Quickshell
import Quickshell.Wayland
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

    function resetIdle(): void {
        turnScreenOn();
        if (root.isLocked) {
            idleTimer.restart();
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
                            lockWin.hasEnteredFrame = false;
                            let alreadyReady = root.wallpaperPath.length === 0
                                || bgWallpaper.status === Image.Ready
                                || bgWallpaper.status === Image.Error;
                            lockWin.isWallpaperReady = alreadyReady;
                            if (!alreadyReady) {
                                wallpaperReadyTimeout.restart();
                            }
                        } else {
                            wallpaperReadyTimeout.stop();
                            revealFallbackTimer.stop();
                            lockWin.hasEnteredFrame = false;
                            lockWin.isWallpaperReady = false;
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
                        revealFallbackTimer.stop();
                        lockWin.hasEnteredFrame = false;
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
                    transformOrigin: Item.Center
                    opacity: (root.isLocked && lockWin.isWallpaperReady && lockWin.hasEnteredFrame) ? 1.0 : 0.0
                    scale: (root.isLocked && lockWin.isWallpaperReady && lockWin.hasEnteredFrame) ? 1.0 : 1.04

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
                            duration: 240
                            easing.type: Easing.OutCubic
                        }
                    }

                    Behavior on scale {
                        NumberAnimation {
                            duration: 280
                            easing.type: Easing.OutCubic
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
                        source: (root.isLocked && root.wallpaperPath.length > 0) ? ("file://" + root.wallpaperPath) : ""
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

                    // Relógio estilo iPhone com efeito de profundidade na tela de bloqueio
                    DepthClockOverlay {
                        wallpaperPath: root.wallpaperPath
                        showClock: root.isLocked && DepthClockService.lockEnabled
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

                    // Captura de eventos do mouse em toda a tela para manter a tela acordada e devolver o foco
                    MouseArea {
                        id: clickArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.ArrowCursor
                        onEntered: root.resetIdle()
                        onPositionChanged: root.resetIdle()
                        onClicked: {
                            root.resetIdle();
                            root.clicked();
                        }
                    }
                }
            }
        }
    }
}
