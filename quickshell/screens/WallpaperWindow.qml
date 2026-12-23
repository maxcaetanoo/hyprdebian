import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import ".."
import "../components"

// Janela de Plano de Fundo (Papel de Parede Nativo Multitela)
// Conforme especificado pelo usuário: Zero interação, não clicável, puramente visual no background em todas as telas conectadas
Scope {
    id: root

    property string currentWallpaper: ""
    property string pendingWallpaper: ""
    property string primarySource: ""
    property string secondarySource: ""
    property bool showingPrimary: true
    property bool isRecoveringMissingTemp: false
    readonly property string activeWallpaperPath: pendingWallpaper.length > 0 ? pendingWallpaper : currentWallpaper

    onActiveWallpaperPathChanged: {
        WidgetManager.activeWallpaperPath = root.activeWallpaperPath;
    }

    function applyWallpaper(path) {
        if (!path || path.length === 0 || path === activeWallpaperPath) return;

        sddmSyncProc.command = [Theme.binDir + "/qs-sddm", "sync-wallpaper", path];
        sddmSyncProc.running = false;
        sddmSyncProc.running = true;

        DepthClockService.requestDepthMask(path);

        pendingWallpaper = path;
        if (showingPrimary) {
            fadeAnimationToPrimary.stop();
            secondarySource = "file://" + path;
            fadeAnimationToSecondary.restart();
        } else {
            fadeAnimationToSecondary.stop();
            primarySource = "file://" + path;
            fadeAnimationToPrimary.restart();
        }
    }

    // Sincronização em segundo plano do papel de parede com o SDDM
    Process {
        id: sddmSyncProc
        command: [Theme.binDir + "/qs-sddm", "sync-wallpaper", ""]
    }

    // Leitor de inicialização e sincronização do papel de parede ativo
    Process {
        id: readerProc
        command: [Theme.binDir + "/qs-wallpaper", "get-current"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.path && parsed.path.length > 0) {
                            if (root.currentWallpaper.length === 0) {
                                root.currentWallpaper = parsed.path;
                                root.primarySource = "file://" + parsed.path;
                                root.showingPrimary = true;
                                DepthClockService.requestDepthMask(parsed.path);
                            } else {
                                root.applyWallpaper(parsed.path);
                            }
                        }
                    } catch (e) {}
                }
            }
        }
        onExited: {
            root.isRecoveringMissingTemp = false;
        }
    }

    // IPC Handler para recarga e atualização instantânea sem reiniciar o Quickshell
    IpcHandler {
        target: "wallpaper"

        function reload(): void {
            readerProc.running = false;
            readerProc.running = true;
        }

        function set(path: string): void {
            root.applyWallpaper(path);
        }

        function get(): string {
            return root.currentWallpaper;
        }
    }

    SequentialAnimation {
        id: fadeAnimationToSecondary
        ScriptAction { script: root.showingPrimary = false; }
        PauseAnimation { duration: 700 }
        ScriptAction {
            script: {
                root.currentWallpaper = root.pendingWallpaper;
                root.primarySource = "";
            }
        }
    }

    SequentialAnimation {
        id: fadeAnimationToPrimary
        ScriptAction { script: root.showingPrimary = true; }
        PauseAnimation { duration: 700 }
        ScriptAction {
            script: {
                root.currentWallpaper = root.pendingWallpaper;
                root.secondarySource = "";
            }
        }
    }

    Component.onCompleted: {
        readerProc.running = true;
    }

    // Replica o papel de parede nativamente em todas as telas conectadas (eDP-1, HDMI, etc.)
    Variants {
        model: Quickshell.screens
        delegate: Component {
            PanelWindow {
                id: wallpaperWin
                property var modelData
                property bool hasLoadedInitialWallpaper: false
                screen: modelData

                anchors {
                    top: true
                    bottom: true
                    left: true
                    right: true
                }

                color: "#0a0a0f"
                WlrLayershell.namespace: "qs-wallpaper"
                WlrLayershell.layer: WlrLayer.Background
                WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
                exclusionMode: ExclusionMode.Ignore

                // Máscara dinâmica: captura apenas a área do relógio no desktop (ou tela cheia durante arraste/edição)
                Item {
                    id: emptyMaskItem
                    width: 0
                    height: 0
                }

                Item {
                    id: dragStage
                    anchors.fill: parent
                }

                mask: Region {
                    item: (!DepthClockService.desktopEnabled || !DepthClockService.isLoaded || !wallpaperWin.hasLoadedInitialWallpaper)
                        ? emptyMaskItem
                        : ((DepthClockService.isEditMode || depthClockOverlay.isDragging)
                            ? dragStage
                            : depthClockOverlay.clockHitItem)
                }

                // Imagem Primária (sourceSize limitado à resolução real do monitor para poupar RAM/VRAM na Intel UHD 620)
                Image {
                    id: imgPrimary
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                    smooth: true
                    mipmap: false
                    sourceSize.width: Math.max(1, Math.round(parent.width))
                    sourceSize.height: Math.max(1, Math.round(parent.height))
                    source: root.primarySource
                    opacity: (root.showingPrimary && status === Image.Ready) ? 1.0 : 0.0
                    visible: opacity > 0.01

                    onStatusChanged: {
                        if (status === Image.Ready) {
                            wallpaperWin.hasLoadedInitialWallpaper = true;
                            WidgetManager.isWallpaperReady = true;
                        } else if (status === Image.Error && root.currentWallpaper.startsWith("/tmp/") && !root.isRecoveringMissingTemp) {
                            root.isRecoveringMissingTemp = true;
                            readerProc.running = false;
                            readerProc.running = true;
                        }
                    }

                    Behavior on opacity {
                        NumberAnimation { duration: 650; easing.type: Easing.InOutQuad }
                    }
                }

                // Imagem Secundária (Permite Crossfade orgânico sem tela preta entre transições)
                Image {
                    id: imgSecondary
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                    smooth: true
                    mipmap: false
                    sourceSize.width: Math.max(1, Math.round(parent.width))
                    sourceSize.height: Math.max(1, Math.round(parent.height))
                    source: root.secondarySource
                    opacity: root.showingPrimary ? 0.0 : 1.0
                    visible: opacity > 0.01

                    onStatusChanged: {
                        if (status === Image.Ready) {
                            wallpaperWin.hasLoadedInitialWallpaper = true;
                            WidgetManager.isWallpaperReady = true;
                        } else if (status === Image.Error && root.currentWallpaper.startsWith("/tmp/") && !root.isRecoveringMissingTemp) {
                            root.isRecoveringMissingTemp = true;
                            readerProc.running = false;
                            readerProc.running = true;
                        }
                    }

                    Behavior on opacity {
                        NumberAnimation { duration: 650; easing.type: Easing.InOutQuad }
                    }
                }

                // Relógio estilo iPhone com efeito de profundidade atrás do primeiro plano do wallpaper
                DepthClockOverlay {
                    id: depthClockOverlay
                    wallpaperPath: root.activeWallpaperPath
                    showClock: DepthClockService.desktopEnabled
                    isWallpaperReady: wallpaperWin.hasLoadedInitialWallpaper
                    maskOpacity: root.showingPrimary ? imgPrimary.opacity : imgSecondary.opacity
                    interactive: true
                }
            }
        }
    }
}
