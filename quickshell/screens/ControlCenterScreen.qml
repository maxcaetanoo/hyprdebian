import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    signal closeRequested()
    signal submenuRequested(string optionName)

    // Visão ativa: "main" (grade de opções da central) ou submenus modulares
    property string activeView: "main"
    readonly property bool isInputFocused: (wifiLoader.item && wifiLoader.item.isInputFocused === true)
        || (themeLoader.item && themeLoader.item.isInputFocused === true)
        || (fingerprintLoader.item && fingerprintLoader.item.isInputFocused === true)

    // Modo de personalização da Central (Estilo iOS 18: mover módulos e alterar tamanhos)
    property bool isEditMode: false
    property string previousView: "main"

    onIsEditModeChanged: {
        if (isEditMode && root.isQuickSettingsExpanded) {
            root.isQuickSettingsExpanded = false;
        }
    }

    // Ordem, tamanhos e larguras sincronizados com o Singleton CCLayout (Regra 6)
    readonly property var moduleOrder: CCLayout.moduleOrder
    readonly property var moduleSizes: CCLayout.moduleSizes
    readonly property var moduleWidths: CCLayout.moduleWidths

    // Módulo atualmente sendo arrastado via mouse
    property string activeDragModule: ""

    // Espaçamento vertical e horizontal entre módulos
    readonly property int moduleSpacing: 8

    // Retorna a altura intrínseca para cada módulo conforme seu tamanho ativo (Regra 2)
    function getModuleHeight(id) {
        let size = (moduleSizes && moduleSizes[id]) ? moduleSizes[id] : "standard";
        switch (id) {
            case "quick_settings":
                return (size === "compact") ? 46 : (root.isQuickSettingsExpanded ? 374 : 140);
            case "display":
                if (size === "expanded") return 96;
                if (size === "compact") return 38;
                return 60;
            case "sound":
                if (size === "expanded") return 96;
                if (size === "compact") return 38;
                return 60;
            case "system_status":
                if (size === "expanded") return 96;
                if (size === "compact") return 46;
                return 52;
            case "power_buttons":
                return (size === "expanded") ? 124 : 46;
            default:
                return 50;
        }
    }

    // Calcula o layout dinâmico responsivo permitindo itens de meia largura (162px) ou largura total (332px)
    // Quando Ajustes Rápidos está expandido, ocupa exclusivamente a área de módulos (substituindo os demais sem cortar a base)
    readonly property var layoutInfo: {
        let info = {};
        if (root.isQuickSettingsExpanded && !root.isEditMode) {
            let expandedH = getModuleHeight("quick_settings");
            info["quick_settings"] = { x: 0, y: 0, width: 332, height: expandedH };
            return { map: info, totalH: expandedH };
        }
        let currentY = 0;
        let i = 0;
        while (i < moduleOrder.length) {
            let id1 = moduleOrder[i];
            let w1 = (moduleWidths && moduleWidths[id1] === "half") ? 162 : 332;
            // system_status só pode ser meia largura na maior altura (expanded)
            if (id1 === "system_status" && (moduleSizes && moduleSizes[id1] !== "expanded")) {
                w1 = 332;
            }
            let h1 = getModuleHeight(id1);

            // Se dois itens consecutivos forem de meia largura, organiza-os lado a lado na mesma linha!
            let id2 = (i + 1 < moduleOrder.length) ? moduleOrder[i + 1] : null;
            let w2 = (id2 && moduleWidths && moduleWidths[id2] === "half") ? 162 : 332;
            if (id2 === "system_status" && (moduleSizes && moduleSizes[id2] !== "expanded")) {
                w2 = 332;
            }

            if (w1 === 162 && w2 === 162) {
                let h2 = getModuleHeight(id2);
                let rowH = Math.max(h1, h2);

                info[id1] = { x: 0, y: currentY, width: 162, height: rowH };
                info[id2] = { x: 170, y: currentY, width: 162, height: rowH };

                currentY += rowH + moduleSpacing;
                i += 2;
            } else {
                let posX = (w1 === 162) ? 85 : 0; // Se único com meia largura, centraliza horizontalmente
                info[id1] = { x: posX, y: currentY, width: w1, height: h1 };
                currentY += h1 + moduleSpacing;
                i += 1;
            }
        }
        return { map: info, totalH: Math.max(0, currentY - moduleSpacing) };
    }

    function getComputedX(id) {
        return (layoutInfo.map && layoutInfo.map[id]) ? layoutInfo.map[id].x : 0;
    }

    function getComputedY(id) {
        return (layoutInfo.map && layoutInfo.map[id]) ? layoutInfo.map[id].y : 0;
    }

    function getComputedWidth(id) {
        return (layoutInfo.map && layoutInfo.map[id]) ? layoutInfo.map[id].width : 332;
    }

    function getComputedHeight(id) {
        return (layoutInfo.map && layoutInfo.map[id]) ? layoutInfo.map[id].height : getModuleHeight(id);
    }

    function subViewHeight(boundary): real {
        if (!boundary) return -1;
        if (boundary.status === Loader.Error && boundary.implicitHeight > 0) {
            return boundary.implicitHeight;
        }
        return (boundary.item && boundary.item.implicitHeight > 0) ? boundary.item.implicitHeight : -1;
    }

    // Dimensões intrínsecas reativas (Regra 2 do GEMINI.md)
    implicitWidth: 360
    implicitHeight: {
        if (activeView === "wifi") {
            let h = subViewHeight(wifiLoader);
            if (h > 0) return h;
        } else if (activeView === "bluetooth") {
            let h = subViewHeight(btLoader);
            if (h > 0) return h;
        } else if (activeView === "theme") {
            let h = subViewHeight(themeLoader);
            if (h > 0) return h;
        } else if (activeView === "audio") {
            let h = subViewHeight(audioLoader);
            if (h > 0) return h;
        } else if (activeView === "display") {
            let h = subViewHeight(displayLoader);
            if (h > 0) return h;
        } else if (activeView === "widgets") {
            let h = subViewHeight(widgetsLoader);
            if (h > 0) return h;
        } else if (activeView === "depthClock") {
            let h = subViewHeight(depthClockLoader);
            if (h > 0) return h;
        } else if (activeView === "screenshot") {
            let h = subViewHeight(screenshotLoader);
            if (h > 0) return h;
        } else if (activeView === "record") {
            let h = subViewHeight(recordLoader);
            if (h > 0) return h;
        } else if (activeView === "capture") {
            let h = subViewHeight(captureLoader);
            if (h > 0) return h;
        } else if (activeView === "fingerprint") {
            let h = subViewHeight(fingerprintLoader);
            if (h > 0) return h;
        } else if (activeView === "battery") {
            let h = subViewHeight(batteryLoader);
            if (h > 0) return h;
        } else if (activeView === "batteryTelemetry") {
            let h = subViewHeight(batteryTelemetryLoader);
            if (h > 0) return h;
        }
        return headerItem.height + layoutInfo.totalH + (showNotice ? 34 : 0) + 34;
    }

    focus: true

    Keys.onEscapePressed: {
        if (root.isEditMode) {
            root.isEditMode = false;
        } else if (root.activeView === "main" && root.isQuickSettingsExpanded) {
            root.isQuickSettingsExpanded = false;
        } else if (root.activeView === "wifi") {
            root.activeView = "main";
        } else if (root.activeView === "bluetooth") {
            root.activeView = "main";
        } else if (root.activeView === "theme") {
            root.activeView = "main";
        } else if (root.activeView === "audio") {
            root.activeView = "main";
        } else if (root.activeView === "display") {
            root.activeView = "main";
        } else if (root.activeView === "widgets") {
            root.activeView = "main";
        } else if (root.activeView === "depthClock") {
            root.activeView = "widgets";
        } else if (root.activeView === "record") {
            root.activeView = (root.previousView === "capture" ? "capture" : "main");
        } else if (root.activeView === "screenshot") {
            root.activeView = (root.previousView === "capture" ? "capture" : "main");
        } else if (root.activeView === "capture") {
            root.activeView = "main";
        } else if (root.activeView === "fingerprint") {
            root.activeView = "main";
        } else if (root.activeView === "battery") {
            root.activeView = "main";
        } else if (root.activeView === "batteryTelemetry") {
            root.activeView = "battery";
        } else {
            root.closeRequested();
        }
    }

    function focusActiveSubmenu(): void {
        if (activeView === "theme" && themeLoader.item) {
            themeLoader.item.forceActiveFocus();
        } else if (activeView === "wifi" && wifiLoader.item) {
            wifiLoader.item.forceActiveFocus();
        } else if (activeView === "bluetooth" && btLoader.item) {
            btLoader.item.forceActiveFocus();
        } else if (activeView === "audio" && audioLoader.item) {
            audioLoader.item.forceActiveFocus();
        } else if (activeView === "display" && displayLoader.item) {
            displayLoader.item.forceActiveFocus();
        } else if (activeView === "widgets" && widgetsLoader.item) {
            widgetsLoader.item.forceActiveFocus();
        } else if (activeView === "depthClock" && depthClockLoader.item) {
            depthClockLoader.item.forceActiveFocus();
        } else if (activeView === "capture" && captureLoader.item) {
            captureLoader.item.forceActiveFocus();
        } else if (activeView === "screenshot" && screenshotLoader.item) {
            screenshotLoader.item.forceActiveFocus();
        } else if (activeView === "record" && recordLoader.item) {
            recordLoader.item.forceActiveFocus();
        } else if (activeView === "fingerprint" && fingerprintLoader.item) {
            fingerprintLoader.item.forceActiveFocus();
        } else if (activeView === "battery" && batteryLoader.item) {
            batteryLoader.item.forceActiveFocus();
        } else if (activeView === "batteryTelemetry" && batteryTelemetryLoader.item) {
            batteryTelemetryLoader.item.forceActiveFocus();
        } else if (activeView === "main") {
            root.forceActiveFocus();
        }
    }

    onActiveViewChanged: {
        Qt.callLater(() => root.focusActiveSubmenu());
    }

    // Redimensionamento bidirecional por arraste (largura e altura) na semi-borda superior direita
    function handleResizeDrag(id, deltaX, deltaY) {
        let currW = (moduleWidths && moduleWidths[id]) ? moduleWidths[id] : "full";
        let currH = (moduleSizes && moduleSizes[id]) ? moduleSizes[id] : "standard";

        // Redimensionamento horizontal de largura: arrastar para esquerda diminui, para direita aumenta
        if (id === "system_status") {
            // Permite reduzir na horizontal APENAS quando estiver na maior altura (expanded)
            if (deltaX < -28 && currW !== "half") {
                if (currH === "expanded") {
                    CCLayout.setModuleWidth(id, "half");
                }
            } else if (deltaX > 28 && currW !== "full") {
                CCLayout.setModuleWidth(id, "full");
            }
        } else {
            if (deltaX < -28 && currW !== "half") {
                CCLayout.setModuleWidth(id, "half");
            } else if (deltaX > 28 && currW !== "full") {
                CCLayout.setModuleWidth(id, "full");
            }
        }

        // Redimensionamento vertical de altura
        if (id === "display" || id === "sound" || id === "system_status") {
            if (deltaY > 16 && currH !== "expanded") {
                CCLayout.setModuleSize(id, "expanded");
            } else if (deltaY < -16 && currH !== "compact") {
                CCLayout.setModuleSize(id, "compact");
                if (id === "system_status" && currW === "half") {
                    CCLayout.setModuleWidth(id, "full");
                }
            } else if (Math.abs(deltaY) <= 12 && currH !== "standard") {
                CCLayout.setModuleSize(id, "standard");
                if (id === "system_status" && currW === "half") {
                    CCLayout.setModuleWidth(id, "full");
                }
            }
        } else if (id === "quick_settings") {
            if (deltaY > 20 && currH !== "standard") {
                CCLayout.setModuleSize(id, "standard");
            } else if (deltaY < -20 && currH !== "compact") {
                CCLayout.setModuleSize(id, "compact");
            }
        } else if (id === "power_buttons") {
            if (deltaY > 14 && currH !== "expanded") {
                CCLayout.setModuleSize(id, "expanded");
            } else if (deltaY < -14 && currH !== "standard") {
                CCLayout.setModuleSize(id, "standard");
            }
        }
    }

    // Alterna tamanho vertical
    function toggleModuleSize(id) {
        let curr = (moduleSizes && moduleSizes[id]) ? moduleSizes[id] : "standard";
        let next = "standard";

        if (id === "display" || id === "sound" || id === "system_status") {
            if (curr === "standard") next = "expanded";
            else if (curr === "expanded") next = "compact";
            else next = "standard";
        } else if (id === "quick_settings") {
            next = (curr === "standard") ? "compact" : "standard";
        } else {
            next = (curr === "standard") ? "expanded" : "standard";
        }

        CCLayout.setModuleSize(id, next);

        if (id === "system_status" && next !== "expanded" && (moduleWidths && moduleWidths[id] === "half")) {
            CCLayout.setModuleWidth(id, "full");
        }
    }

    // Alterna largura (Cheia / Meia)
    function toggleModuleWidth(id) {
        if (id === "system_status") {
            let currH = (moduleSizes && moduleSizes[id]) ? moduleSizes[id] : "standard";
            if (currH !== "expanded") {
                return; // Bloqueia redução horizontal nas menores alturas
            }
        }
        CCLayout.toggleModuleWidth(id);
    }

    property real lastReorderTime: 0
    property real dragGrabOffsetX: 0
    property real dragGrabOffsetY: 0
    property real dragLastWidth: 0

    function handleDragStart(modId, wrapItem, mouse) {
        root.activeDragModule = modId;
        wrapItem.dragX = wrapItem.x;
        wrapItem.dragY = wrapItem.y;
        root.dragGrabOffsetX = mouse.x;
        root.dragGrabOffsetY = mouse.y;
        root.dragLastWidth = wrapItem.width;
    }

    function handleDragMove(modId, wrapItem, mouse) {
        if (root.activeDragModule !== modId) return;
        let pt = wrapItem.mapToItem(modulesContainer, mouse.x, mouse.y);
        // Se a largura do item mudou após substituição, ajusta dragGrabOffsetX proporcionalmente
        if (wrapItem.width !== root.dragLastWidth && root.dragLastWidth > 0) {
            root.dragGrabOffsetX = (root.dragGrabOffsetX / root.dragLastWidth) * wrapItem.width;
            root.dragLastWidth = wrapItem.width;
        }
        let targetX = pt.x - root.dragGrabOffsetX;
        let targetY = pt.y - root.dragGrabOffsetY;
        let minX = -15;
        let maxX = Math.max(0, modulesContainer.width - wrapItem.width) + 15;
        let minY = -15;
        let maxY = Math.max(0, modulesContainer.height - wrapItem.height / 3);
        wrapItem.dragX = Math.max(minX, Math.min(maxX, targetX));
        wrapItem.dragY = Math.max(minY, Math.min(maxY, targetY));
        root.checkAndReorder(modId, wrapItem.dragY + wrapItem.height / 2, wrapItem.dragX + wrapItem.width / 2, pt.x, pt.y);
    }

    function handleDragEnd() {
        root.activeDragModule = "";
        CCLayout.save();
    }

    // Substituição direta de posição ao arrastar para outro item, com reajuste automático de dimensões horizontais
    function checkAndReorder(draggedId, currentCenterY, currentCenterX, cursorX, cursorY) {
        let now = Date.now();
        if (now - root.lastReorderTime < 200) return;

        let order = CCLayout.moduleOrder.slice();
        let idxA = order.indexOf(draggedId);
        if (idxA === -1) return;

        let bestTargetId = null;
        let bestDist = 999999;

        for (let i = 0; i < order.length; i++) {
            let targetId = order[i];
            if (targetId === draggedId) continue;

            let tx = getComputedX(targetId);
            let ty = getComputedY(targetId);
            let tw = getComputedWidth(targetId);
            let th = getComputedHeight(targetId);

            // Verifica se o cursor ou o centro do item arrastado entrou no slot do item alvo
            let inSlotByCursor = (cursorX !== undefined && cursorX >= tx - 4 && cursorX <= tx + tw + 4 &&
                                  cursorY !== undefined && cursorY >= ty - 4 && cursorY <= ty + th + 4);
            let inSlotByCenter = (currentCenterX >= tx - 10 && currentCenterX <= tx + tw + 10 &&
                                  currentCenterY >= ty - 10 && currentCenterY <= ty + th + 10);

            if (inSlotByCursor || inSlotByCenter) {
                let targetCenterX = tx + tw / 2;
                let targetCenterY = ty + th / 2;
                let dist = Math.hypot(currentCenterX - targetCenterX, currentCenterY - targetCenterY);
                if (dist < bestDist) {
                    bestDist = dist;
                    bestTargetId = targetId;
                }
            }
        }

        if (bestTargetId) {
            root.lastReorderTime = now;
            root.swapModules(draggedId, bestTargetId);
        }
    }

    function swapModules(draggedId, targetId) {
        let order = CCLayout.moduleOrder.slice();
        let idxA = order.indexOf(draggedId);
        let idxB = order.indexOf(targetId);
        if (idxA === -1 || idxB === -1) return;

        // 1. Substitui a posição na lista de ordem
        order[idxA] = targetId;
        order[idxB] = draggedId;

        // 2. Reajuste das dimensões horizontais: o item arrastado assume a largura do slot substituído
        let widthA = (moduleWidths && moduleWidths[draggedId]) ? moduleWidths[draggedId] : "full";
        let widthB = (moduleWidths && moduleWidths[targetId]) ? moduleWidths[targetId] : "full";

        let newWidths = Object.assign({}, CCLayout.moduleWidths);
        let widthsChanged = false;

        if (widthA !== widthB) {
            newWidths[draggedId] = widthB;
            newWidths[targetId] = widthA;
            widthsChanged = true;
        }

        // Regra de segurança do system_status: se assumir meia largura, deve estar na maior altura (expanded)
        let newSizes = Object.assign({}, CCLayout.moduleSizes);
        let sizesChanged = false;

        if (draggedId === "system_status" && widthB === "half") {
            newSizes["system_status"] = "expanded";
            sizesChanged = true;
        }
        if (targetId === "system_status" && widthA === "half") {
            newSizes["system_status"] = "expanded";
            sizesChanged = true;
        }

        if (sizesChanged) {
            CCLayout.moduleSizes = newSizes;
        }
        if (widthsChanged) {
            CCLayout.moduleWidths = newWidths;
        }
        CCLayout.moduleOrder = order;
        CCLayout.save();
    }

    // Estados locais reativos dos ajustes rápidos
    property bool isQuickSettingsExpanded: false
    property bool isMirrored: false
    property string primaryMonitor: "eDP-1"
    property int connectedMonitorsCount: 1

    function toggleDisplayMirror(): void {
        if (root.connectedMonitorsCount < 2) {
            root.triggerSubmenuNotice(I18n.t("dualDisplayRequired"));
            return;
        }
        actionProc.command = [Theme.binDir + "/qs-display", "toggle-mirror"];
        actionProc.running = true;
        root.isMirrored = !root.isMirrored;
        displayRefreshTimer.restart();
    }

    Timer {
        id: displayRefreshTimer
        interval: 350
        repeat: false
        onTriggered: root.refreshDisplayStatus()
    }

    function refreshDisplayStatus(): void {
        if (!displayStatusProc.running) {
            displayStatusProc.running = true;
        }
    }

    Process {
        id: displayStatusProc
        command: [Theme.binDir + "/qs-display", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.mirrored !== undefined) {
                            root.isMirrored = parsed.mirrored;
                        }
                        if (parsed.primary !== undefined && parsed.primary.length > 0) {
                            root.primaryMonitor = parsed.primary;
                        }
                        if (parsed.raw_monitors && Array.isArray(parsed.raw_monitors)) {
                            root.connectedMonitorsCount = parsed.raw_monitors.length;
                        }
                    } catch (e) {}
                }
            }
        }
    }

    property int brightnessPct: 50
    property int volumePct: 80
    property bool volumeMuted: false
    property string audioSinkName: ""
    property bool isBtSink: false
    property bool wifiOn: true
    property bool wifiConnected: true
    property bool btOn: true
    property var btConnectedDevice: null

    onBtOnChanged: {
        if (btLoader.item && btLoader.item.btPowered !== root.btOn) {
            btLoader.item.btPowered = root.btOn;
        }
    }
    property bool dndOn: false
    property bool touchpadOn: true
    readonly property bool darkMode: Theme.isDark
    property bool hasBattery: false
    property int extBatteryCount: 0
    property int batteryPct: 0
    property bool isCharging: false
    property int powerProfile: 1 // 0: Economia, 1: Balanceado, 2: Desempenho

    // Animação de carregamento da bateria estilo FontAwesome
    property int animBatteryOffset: 0

    onIsChargingChanged: {
        animBatteryOffset = 0;
    }

    Timer {
        id: batteryAnimTimer
        interval: 550
        running: root.isCharging
        repeat: true
        onTriggered: {
            let base = root.baseBatteryLevel;
            if (base >= 4) {
                root.animBatteryOffset = 0;
            } else {
                let maxOffset = 4 - base;
                root.animBatteryOffset = (root.animBatteryOffset + 1) % (maxOffset + 1);
            }
        }
    }

    readonly property int baseBatteryLevel: {
        if (batteryPct < 15) return 0;
        if (batteryPct < 40) return 1;
        if (batteryPct < 65) return 2;
        if (batteryPct < 90) return 3;
        return 4;
    }

    readonly property int displayBatteryLevel: root.isCharging
        ? (root.baseBatteryLevel + root.animBatteryOffset)
        : root.baseBatteryLevel

    readonly property string batteryIcon: {
        switch (displayBatteryLevel) {
            case 0: return "\uf244"; // nf-fa-battery_empty ()
            case 1: return "\uf243"; // nf-fa-battery_quarter ()
            case 2: return "\uf242"; // nf-fa-battery_half ()
            case 3: return "\uf241"; // nf-fa-battery_three_quarters ()
            case 4: return "\uf240"; // nf-fa-battery_full ()
            default: return "\uf240";
        }
    }

    readonly property color batteryColor: {
        if (root.isCharging) return Theme.reboot;
        if (batteryPct < 20) return Theme.powerOff;
        if (batteryPct <= 30) return Theme.lock;
        return Theme.fg;
    }

    // Feedback de clique com botão direito
    property string activeSubmenuNotice: ""
    property bool showNotice: false

    Timer {
        id: noticeTimer
        interval: 2400
        repeat: false
        onTriggered: {
            root.showNotice = false;
        }
    }

    function triggerSubmenuNotice(name) {
        root.submenuRequested(name);
        root.activeSubmenuNotice = name;
        root.showNotice = true;
        noticeTimer.restart();
    }

    // Processo de telemetria nativa em C (~/.local/bin/qs-control)
    Process {
        id: controlProc
        command: [Theme.binDir + "/qs-control", "status"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.brightness !== undefined && !brightnessSliderMouse.pressed && !expBrightnessSliderMouse.pressed) {
                            root.brightnessPct = parsed.brightness;
                        }
                        if (parsed.volume !== undefined && !volumeSliderMouse.pressed && !expVolumeSliderMouse.pressed) {
                            root.volumePct = parsed.volume;
                        }
                        if (parsed.muted !== undefined) {
                            root.volumeMuted = (parsed.muted === 1);
                        }
                        if (parsed.sink_name !== undefined) {
                            root.audioSinkName = parsed.sink_name;
                        }
                        if (parsed.is_bt_sink !== undefined) {
                            root.isBtSink = (parsed.is_bt_sink === 1);
                        }
                        if (parsed.wifi !== undefined) {
                            root.wifiOn = (parsed.wifi === 1);
                        }
                        if (parsed.wifi_connected !== undefined) {
                            root.wifiConnected = (parsed.wifi_connected === 1);
                        }
                        if (parsed.bluetooth !== undefined) {
                            root.btOn = (parsed.bluetooth === 1);
                        }
                        if (parsed.dnd !== undefined) {
                            root.dndOn = (parsed.dnd === 1);
                            NotificationHistory.isDndEnabled = root.dndOn;
                        }
                        if (parsed.power_profile !== undefined) {
                            root.powerProfile = parsed.power_profile;
                        }
                        if (parsed.touchpad !== undefined) {
                            root.touchpadOn = (parsed.touchpad === 1);
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Processo para executar ações assíncronas do backend em C
    Process {
        id: actionProc
    }

    // Processo para disparar notificações no Quickshell OSD
    Process {
        id: osdProc
    }

    function triggerOsd(type, val1, val2) {
        osdProc.command = ["quickshell", "ipc", "call", "osd", type, val1 !== undefined ? val1.toString() : "", val2 !== undefined ? val2.toString() : ""];
        osdProc.running = true;
    }

    // Timer de atualização da telemetria (a cada 2.5s)
    Timer {
        id: telemetryTimer
        interval: 2500
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!controlProc.running) {
                controlProc.running = true;
            }
            if (!batProc.running && root.visible) {
                batProc.running = true;
            }
        }
    }

    // Telemetria unificada de bateria via backend qs-battery devices (oculta bateria inexistente em desktop)
    Process {
        id: batProc
        command: [Theme.binDir + "/qs-battery", "devices"]
        running: true
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        if (parsed.system) {
                            root.hasBattery = Boolean(parsed.system.hasBattery === true);
                            let p = parsed.system.percent;
                            if (p !== undefined) {
                                root.batteryPct = parseInt(p, 10) || 0;
                            }
                            root.isCharging = root.hasBattery && Boolean(parsed.system.charging);
                        } else {
                            let hb = (parsed.hasBattery === true || parsed.has_battery === 1);
                            root.hasBattery = hb;
                            let p = (parsed.percent !== undefined) ? parsed.percent : parsed.percentage;
                            if (p !== undefined) {
                                root.batteryPct = parseInt(p, 10) || 0;
                            }
                            root.isCharging = hb && (parsed.charging === 1 || parsed.status === "Charging");
                        }
                        if (Array.isArray(parsed.devices)) {
                            root.extBatteryCount = parsed.devices.length;
                        }
                    } catch (e) {
                        // ignora payload incompleto
                    }
                }
            }
        }
    }

    // Estado de Gravação de Tela
    property bool isRecording: false
    property bool isRecordPaused: false
    property string formattedRecordDuration: "00:00"

    // Estado do Leitor de Impressão Digital
    property bool fingerprintAvailable: true
    property int fingerprintCount: 0

    function refreshFingerprintStatus(): void {
        if (!fprintStatusProc.running) {
            fprintStatusProc.running = true;
        }
    }

    Process {
        id: fprintStatusProc
        command: [Theme.binDir + "/qs-auth", "fingerprint-status"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.fingerprintAvailable = (parsed.available === true);
                    root.fingerprintCount = (parsed.count !== undefined) ? parseInt(parsed.count, 10) : 0;
                } catch (e) {}
            }
        }
    }

    Process {
        id: screenRecStatusProc
        command: [Theme.binDir + "/qs-screen", "record", "status"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.isRecording = !!parsed.recording;
                        root.isRecordPaused = !!parsed.paused;
                        if (parsed.formatted) root.formattedRecordDuration = parsed.formatted;
                    } catch (e) {}
                }
            }
        }
    }

    Timer {
        id: batteryTimer
        interval: 2500
        running: true
        repeat: true
        triggeredOnStart: false
        onTriggered: {
            if (!batProc.running) {
                batProc.running = true;
            }
            if (!screenRecStatusProc.running) {
                screenRecStatusProc.running = true;
            }
        }
    }

    // Timer de tolerância (60ms) para despacho limpo do processo C antes de fechar a UI
    Timer {
        id: closeDelayTimer
        interval: 60
        repeat: false
        onTriggered: root.closeRequested()
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        controlProc.running = true;
        batProc.running = true;
        displayStatusProc.running = true;
        screenRecStatusProc.running = true;
        fprintStatusProc.running = true;
    }

    // ==============================================================
    // LAYOUT PRINCIPAL DA CENTRAL DE CONTROLE (MacBook & iOS Aesthetic)
    // ==============================================================
    Item {
        id: mainViewItem
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        height: headerItem.height + modulesContainer.height + (root.showNotice ? 34 : 0) + 14
        visible: opacity > 0.01
        opacity: root.activeView === "main" ? 1.0 : 0.0

        Behavior on opacity {
            NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
        }

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Título + Modo Edição + Reset + Fechar)
        // ----------------------------------------------------------
        Item {
            id: headerItem
            width: parent.width
            height: 26
            anchors.top: parent.top

            Row {
                anchors.left: parent.left
                spacing: 7
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    text: root.isEditMode ? "󰏫" : "󰒓"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: root.isEditMode ? Theme.accent : Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: root.isEditMode ? I18n.t("editControlCenter") : I18n.t("controlCenter")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 13
                    color: root.isEditMode ? Theme.accent : Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // Ações do Cabeçalho no canto direito
            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6

                // Botão de Redefinir Layout (Apenas visível em Modo Edição)
                Item {
                    width: 24
                    height: 24
                    visible: root.isEditMode

                    Rectangle {
                        anchors.fill: parent
                        radius: 12
                        color: resetMouse.containsMouse ? Theme.surfaceHover : "transparent"
                    }

                    Text {
                        anchors.centerIn: parent
                        text: "󰑐"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: resetMouse.containsMouse ? Theme.accent : Theme.muted
                    }

                    MouseArea {
                        id: resetMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: CCLayout.reset()
                    }
                }

                // Botão de Alternar Modo de Edição (iOS 18 Customize) - Invisível até posicionar o cursor
                Item {
                    id: editBtnItem
                    width: 24
                    height: 24
                    opacity: (root.isEditMode || editMouse.containsMouse) ? 1.0 : 0.0

                    Behavior on opacity {
                        NumberAnimation { duration: 150 }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: 12
                        color: root.isEditMode
                            ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.22)
                            : (editMouse.containsMouse ? Theme.surfaceHover : "transparent")
                    }

                    Text {
                        anchors.centerIn: parent
                        text: root.isEditMode ? "󰄬" : "󰏫"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: root.isEditMode ? Theme.accent : (editMouse.containsMouse ? Theme.fg : Theme.muted)
                    }

                    MouseArea {
                        id: editMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.isEditMode = !root.isEditMode
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 2. CONTAINER DOS MÓDULOS REORDENÁVEIS E REDIMENSIONÁVEIS
        // ----------------------------------------------------------
        Item {
            id: modulesContainer
            width: parent.width
            height: root.layoutInfo.totalH
            clip: true
            anchors.top: headerItem.bottom
            anchors.topMargin: 10

            Behavior on height {
                NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
            }

            // ==============================================================
            // MÓDULO 1: QUICK SETTINGS (Wi-Fi, Bluetooth, Tema, DND)
            // ==============================================================
            Item {
                id: wrapQuickSettings
                readonly property string modId: "quick_settings"
                width: root.getComputedWidth(modId)
                height: root.getComputedHeight(modId)
                x: root.activeDragModule === modId ? dragX : root.getComputedX(modId)
                y: root.activeDragModule === modId ? dragY : root.getComputedY(modId)
                z: root.activeDragModule === modId ? 30 : 1
                scale: root.activeDragModule === modId ? 1.02 : 1.0

                property real dragX: 0
                property real dragY: 0
                property real dragStartX: 0
                property real dragStartY: 0

                Behavior on x { enabled: root.activeDragModule !== wrapQuickSettings.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on y { enabled: root.activeDragModule !== wrapQuickSettings.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                // Arraste total em Modo de Edição
                MouseArea {
                    anchors.fill: parent
                    enabled: root.isEditMode
                    visible: root.isEditMode
                    cursorShape: Qt.SizeAllCursor
                    z: 20
                    onPressed: mouse => root.handleDragStart(wrapQuickSettings.modId, wrapQuickSettings, mouse)
                    onPositionChanged: mouse => root.handleDragMove(wrapQuickSettings.modId, wrapQuickSettings, mouse)
                    onReleased: root.handleDragEnd()
                }

                // Semi-borda arredondada no canto superior direito (sem círculo interno)
                Item {
                    id: quickResizeCorner
                    width: 30; height: 30
                    anchors.top: parent.top; anchors.right: parent.right
                    z: 25
                    visible: root.isEditMode || quickCornerHover.hovered

                    Canvas {
                        id: quickCornerCanvas
                        anchors.fill: parent
                        renderTarget: Canvas.Image
                        antialiasing: true
                        onPaint: {
                            if (!visible) return;
                            let ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            ctx.strokeStyle = Theme.accent;
                            ctx.lineWidth = 3.5;
                            ctx.lineCap = "round";
                            ctx.lineJoin = "round";
                            ctx.beginPath();
                            ctx.moveTo(width - 20, 2.5);
                            ctx.arcTo(width - 2.5, 2.5, width - 2.5, 20, 11);
                            ctx.lineTo(width - 2.5, 20);
                            ctx.stroke();
                        }
                        Connections {
                            target: Theme
                            function onAccentChanged() { quickCornerCanvas.requestPaint(); }
                        }
                    }

                    HoverHandler { id: quickCornerHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.SizeFDiagCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        property real startX: 0
                        property real startY: 0
                        property real accX: 0
                        property real accY: 0
                        property bool isDraggingResize: false
                        onPressed: mouse => { startX = mouse.x; startY = mouse.y; accX = 0; accY = 0; isDraggingResize = true; }
                        onPositionChanged: mouse => {
                            if (isDraggingResize) {
                                accX = mouse.x - startX;
                                accY = mouse.y - startY;
                                root.handleResizeDrag(wrapQuickSettings.modId, accX, accY);
                            }
                        }
                        onReleased: {
                            isDraggingResize = false;
                            if (Math.abs(accX) >= 6 || Math.abs(accY) >= 6) {
                                CCLayout.save();
                            }
                        }
                        onClicked: mouse => {
                            if (Math.abs(accX) < 6 && Math.abs(accY) < 6) {
                                if (mouse.button === Qt.RightButton) {
                                    root.toggleModuleWidth(wrapQuickSettings.modId);
                                } else {
                                    root.toggleModuleSize(wrapQuickSettings.modId);
                                }
                            }
                        }
                    }
                }

                // Caixa única envolvente para todas as opções de Ajustes Rápidos (Regra: contorna tudo junto)
                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                    border.width: root.isEditMode ? 1.5 : 0
                    border.color: root.isEditMode ? Theme.accent : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on border.color { ColorAnimation { duration: 150 } }

                    // VISÃO STANDARD: Grade 2x2 sem bordas individuais (caixa única)
                    Grid {
                        id: quickGrid
                        visible: root.moduleSizes["quick_settings"] !== "compact"
                        columns: 2
                        spacing: 4
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 6
                        height: 112

                        // 1. Wi-Fi
                        Rectangle {
                            id: wifiCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: wifiMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            readonly property bool isRightEdgeHovered: wifiMouse.containsMouse && wifiMouse.mouseX >= (width - 32)

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: wifiIconRect
                                    width: 32; height: 32; radius: 16
                                    color: root.wifiOn ? Theme.accent : Theme.surfaceHover
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰤨"
                                        font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 15
                                        color: root.wifiOn ? Theme.bg : Theme.fg
                                        opacity: root.wifiOn ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.left: wifiIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: wifiCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("wifi")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                    Text {
                                        text: root.wifiOn ? (root.wifiConnected ? I18n.t("connected") : I18n.t("on")) : I18n.t("off")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) que aparece apenas ao posicionar o cursor no canto direito (Regra 8)
                                Item {
                                    id: wifiCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: wifiCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "" // nf-fa-caret_right (U+F0DA)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: root.wifiOn ? Theme.accent : Theme.surfaceHover
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰤨"
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: root.wifiOn ? Theme.bg : Theme.fg
                                    opacity: root.wifiOn ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: wifiMouse
                                anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                enabled: !root.isEditMode
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton || mouse.x >= (width - 32)) {
                                        root.activeView = "wifi";
                                    } else {
                                        root.wifiOn = !root.wifiOn;
                                        actionProc.command = ["qs-wifi", "toggle"];
                                        actionProc.running = true;
                                        root.triggerOsd("wifi", root.wifiOn ? "1" : "0");
                                    }
                                }
                            }
                        }

                        // 2. Bluetooth
                        Rectangle {
                            id: btCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: btMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            readonly property bool isRightEdgeHovered: btMouse.containsMouse && btMouse.mouseX >= (width - 32)

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: btIconRect
                                    width: 32; height: 32; radius: 16
                                    color: root.btOn ? Theme.accent : Theme.surfaceHover
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰂯"
                                        font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 15
                                        color: root.btOn ? Theme.bg : Theme.fg
                                        opacity: root.btOn ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.left: btIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: btCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("bluetooth")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                    Text {
                                        text: {
                                            if (!root.btOn) return I18n.t("off");
                                            if (root.btConnectedDevice && root.btConnectedDevice.name) {
                                                return root.btConnectedDevice.name;
                                            }
                                            if (root.isBtSink && root.audioSinkName && root.audioSinkName.length > 0 && root.audioSinkName !== "Built-in Audio") {
                                                return root.audioSinkName;
                                            }
                                            return I18n.t("on");
                                        }
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) que aparece apenas ao posicionar o cursor no canto direito (Regra 8)
                                Item {
                                    id: btCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: btCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "" // nf-fa-caret_right (U+F0DA)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: root.btOn ? Theme.accent : Theme.surfaceHover
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰂯"
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: root.btOn ? Theme.bg : Theme.fg
                                    opacity: root.btOn ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: btMouse
                                anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                enabled: !root.isEditMode
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton || mouse.x >= (width - 32)) {
                                        root.activeView = "bluetooth";
                                    } else {
                                        root.btOn = !root.btOn;
                                        if (btLoader.item && typeof btLoader.item.setPower === "function") {
                                            btLoader.item.setPower(root.btOn);
                                        }
                                        actionProc.command = [Theme.binDir + "/qs-bluetooth", root.btOn ? "on" : "off"];
                                        actionProc.running = true;
                                        root.triggerOsd("bluetooth", root.btOn ? "1" : "0", root.btConnectedDevice ? root.btConnectedDevice.name : "");
                                    }
                                }
                            }
                        }

                        // 3. Tema
                        Rectangle {
                            id: themeCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: themeMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            property bool isRightEdgeHovered: themeMouse.containsMouse && themeMouse.mouseX >= (width - 32)

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: themeIconRect
                                    width: 32
                                    height: 32
                                    radius: 16
                                    color: Theme.accentSurface
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        anchors.centerIn: parent
                                        text: root.darkMode ? "󰖔" : "󰖙"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: Theme.fg
                                    }
                                }

                                Column {
                                    anchors.left: themeIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: themeCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("theme")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                    Text {
                                        text: root.darkMode ? I18n.t("darkMode") : I18n.t("lightMode")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) que aparece apenas ao posicionar o cursor no canto direito (Regra 8)
                                Item {
                                    id: themeCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: themeCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "" // nf-fa-caret_right (U+F0DA)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: Theme.accentSurface
                                Text { anchors.centerIn: parent; text: root.darkMode ? "󰖔" : "󰖙"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16; color: Theme.fg }
                            }

                            MouseArea {
                                id: themeMouse
                                anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                enabled: !root.isEditMode
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton || mouse.x >= (width - 32)) {
                                        root.activeView = "theme";
                                    } else {
                                        actionProc.command = ["qs-theme", "toggle"];
                                        actionProc.running = true;
                                    }
                                }
                            }
                        }

                        // 4. DND
                        Rectangle {
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: dndMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            // Visão Completa (Largura Cheia >= 250)
                            Row {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent; anchors.margins: 6; spacing: 8
                                Rectangle {
                                    width: 32; height: 32; radius: 16
                                    color: root.dndOn ? Theme.accent : Theme.surfaceHover
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰂛"
                                        font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 15
                                        color: root.dndOn ? Theme.bg : Theme.fg
                                        opacity: root.dndOn ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                    }
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter; width: parent.width - 44; spacing: 2
                                    Text { text: I18n.t("dnd"); font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11; color: Theme.fg; elide: Text.ElideRight; width: parent.width }
                                    Text { text: root.dndOn ? I18n.t("on") : I18n.t("off"); font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 9; color: Theme.muted; elide: Text.ElideRight; width: parent.width }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: root.dndOn ? Theme.accent : Theme.surfaceHover
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰂛"
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: root.dndOn ? Theme.bg : Theme.fg
                                    opacity: root.dndOn ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: dndMouse
                                anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                enabled: !root.isEditMode
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton) root.triggerSubmenuNotice(I18n.t("dnd"));
                                    else { root.dndOn = !root.dndOn; NotificationHistory.isDndEnabled = root.dndOn; actionProc.command = ["qs-control", "toggle-dnd"]; actionProc.running = true; }
                                }
                            }
                        }
                    }

                    // LINHA EXPANDIDA (Row 3): Monitores e Opção Futura
                    Row {
                        id: quickExpandedRow
                        visible: root.moduleSizes["quick_settings"] !== "compact" && opacity > 0.01
                        opacity: root.isQuickSettingsExpanded ? 1.0 : 0.0
                        anchors.top: quickGrid.bottom
                        anchors.topMargin: 4
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 6
                        anchors.rightMargin: 6
                        height: 54
                        spacing: 4

                        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        // 5. Monitores (Displays)
                        Rectangle {
                            id: displayCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: displayMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            readonly property bool isRightEdgeHovered: displayMouse.containsMouse && displayMouse.mouseX >= (width - 32)

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: displayIconRect
                                    width: 32; height: 32; radius: 16
                                    color: root.isMirrored ? Theme.accent : Theme.surfaceHover
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    Text {
                                        anchors.centerIn: parent
                                        text: root.isMirrored ? "󰍹" : "󰍺"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: root.isMirrored ? Theme.bg : Theme.fg
                                    }
                                }

                                Column {
                                    anchors.left: displayIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: displayCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("monitors")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                    Text {
                                        text: root.isMirrored ? I18n.t("displayCloneMode") : (I18n.t("displayExtendedMode") + " • " + root.primaryMonitor)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) que aparece apenas ao posicionar o cursor no canto direito (Regra 8)
                                Item {
                                    id: displayCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: displayCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "" // nf-fa-caret_right (U+F0DA)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: root.isMirrored ? Theme.accent : Theme.surfaceHover
                                Text {
                                    anchors.centerIn: parent
                                    text: root.isMirrored ? "󰍹" : "󰍺"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: root.isMirrored ? Theme.bg : Theme.fg
                                }
                            }

                            MouseArea {
                                id: displayMouse
                                anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                enabled: !root.isEditMode
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton || (wrapQuickSettings.width >= 250 && mouse.x >= (width - 32))) {
                                        root.activeView = "display";
                                    } else {
                                        root.toggleDisplayMirror();
                                    }
                                }
                            }
                        }

                        // 6. Widgets do Desktop (Chave Liga/Desliga + Submenu de Widgets)
                        Rectangle {
                            id: widgetsCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: widgetsMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            readonly property bool isRightEdgeHovered: widgetsMouse.containsMouse && widgetsMouse.mouseX >= (width - 32)
                            readonly property bool isOn: WidgetManager.widgetsEnabled
                            readonly property string subtitleLabel: !isOn
                                ? I18n.t("widgetsOff")
                                : (WidgetManager.activeCount > 0
                                    ? (WidgetManager.activeCount + " " + (WidgetManager.activeCount === 1 ? I18n.t("widgetsActiveSingle") : I18n.t("widgetsActiveCount")))
                                    : I18n.t("widgetsNoneActive"))

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: widgetsIconRect
                                    width: 32; height: 32; radius: 16
                                    color: widgetsCard.isOn ? Theme.accent : Theme.surfaceHover
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰕮"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: widgetsCard.isOn ? Theme.bg : Theme.fg
                                        opacity: widgetsCard.isOn ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.left: widgetsIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: widgetsCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("widgets")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                    Text {
                                        text: widgetsCard.subtitleLabel
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) sem contorno (Regra 8)
                                Item {
                                    id: widgetsCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: widgetsCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: widgetsCard.isOn ? Theme.accent : Theme.surfaceHover

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰕮"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: widgetsCard.isOn ? Theme.bg : Theme.fg
                                    opacity: widgetsCard.isOn ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: widgetsMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                enabled: !root.isEditMode
                                onClicked: mouse => {
                                    if (mouse.button === Qt.RightButton || (wrapQuickSettings.width >= 250 && mouse.x >= (width - 32))) {
                                        root.activeView = "widgets";
                                    } else {
                                        WidgetManager.toggleGlobalEnabled();
                                    }
                                }
                            }
                        }
                    }

                    // LINHA EXPANDIDA (Row 4): Captura/Gravação Unificada e Modo Jogo (Game Mode)
                    Row {
                        id: quickCaptureRow
                        visible: root.moduleSizes["quick_settings"] !== "compact" && opacity > 0.01
                        opacity: root.isQuickSettingsExpanded ? 1.0 : 0.0
                        anchors.top: quickExpandedRow.bottom
                        anchors.topMargin: 4
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 6
                        anchors.rightMargin: 6
                        height: 54
                        spacing: 4

                        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        // 7. Capturar & Gravar (Abre CaptureSelectScreen.qml)
                        Rectangle {
                            id: captureCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: captureMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            readonly property bool isRightEdgeHovered: captureMouse.containsMouse && captureMouse.mouseX >= (width - 32)

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: captureIconRect
                                    width: 32; height: 32; radius: 16
                                    color: root.isRecording ? "#e06c75" : (captureMouse.containsMouse ? Theme.accent : Theme.surfaceHover)
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: root.isRecording ? "" : ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: root.isRecording ? "#ffffff" : (captureMouse.containsMouse ? Theme.bg : Theme.fg)
                                    }
                                }

                                Column {
                                    anchors.left: captureIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: captureCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("captureShort")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: root.isRecording
                                            ? (root.formattedRecordDuration + " • " + (root.isRecordPaused ? I18n.t("recordPausedTag") : I18n.t("recordActiveTag")))
                                            : I18n.t("captureSubtitle")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: root.isRecording
                                            ? (root.isRecordPaused ? Theme.fg : "#e06c75")
                                            : Theme.muted
                                        opacity: (root.isRecording && root.isRecordPaused) ? 0.40 : 1.0
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) sem contorno (Regra 8)
                                Item {
                                    id: captureCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: captureCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "" // nf-fa-caret_right (U+F0DA)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: root.isRecording ? "#e06c75" : (captureMouse.containsMouse ? Theme.accent : Theme.surfaceHover)

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: root.isRecording ? "󰕧" : "󰹑"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: root.isRecording ? "#ffffff" : (captureMouse.containsMouse ? Theme.bg : Theme.fg)
                                }
                            }

                            MouseArea {
                                id: captureMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                onClicked: root.activeView = "capture"
                            }
                        }

                        // 8. Modo Jogo (Game Mode - Regra 9)
                        Rectangle {
                            id: gameModeCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: gameModeMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            // Visão Completa (Largura Cheia >= 250)
                            Row {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6
                                spacing: 8

                                Rectangle {
                                    width: 32; height: 32; radius: 16
                                    color: WidgetManager.gameModeEnabled ? Theme.accent : Theme.surfaceHover
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰊗" // nf-md-gamepad_variant (Regra 9)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: WidgetManager.gameModeEnabled ? Theme.bg : Theme.fg
                                        opacity: WidgetManager.gameModeEnabled ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 44
                                    spacing: 2

                                    Text {
                                        text: I18n.t("gameMode")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: WidgetManager.gameModeEnabled ? I18n.t("on") : I18n.t("off")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: WidgetManager.gameModeEnabled ? Theme.accent : Theme.surfaceHover

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰊗"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: WidgetManager.gameModeEnabled ? Theme.bg : Theme.fg
                                    opacity: WidgetManager.gameModeEnabled ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: gameModeMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                onClicked: {
                                    let willEnable = !WidgetManager.gameModeEnabled;
                                    WidgetManager.setGameMode(willEnable);
                                    if (willEnable) {
                                        root.closeRequested();
                                    }
                                }
                            }
                        }
                    }

                    // LINHA EXPANDIDA (Row 5): Modo Translúcido da DynamicBar (estética hyprbars - Regra 9)
                    Row {
                        id: quickGlassRow
                        visible: root.moduleSizes["quick_settings"] !== "compact" && opacity > 0.01
                        opacity: root.isQuickSettingsExpanded ? 1.0 : 0.0
                        anchors.top: quickCaptureRow.bottom
                        anchors.topMargin: 4
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 6
                        anchors.rightMargin: 6
                        height: 54
                        spacing: 4

                        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        // 9. Barra Translúcida (DynamicBar com estética translúcida + blur da hyprbars)
                        Rectangle {
                            id: translucentBarCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: translucentBarMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            // Visão Completa (Largura Cheia >= 250)
                            Row {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6
                                spacing: 8

                                Rectangle {
                                    width: 32; height: 32; radius: 16
                                    color: Theme.isBarTranslucent ? Theme.accent : Theme.surfaceHover
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰂵" // nf-md-blur (Regra 9)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        color: Theme.isBarTranslucent ? Theme.bg : Theme.fg
                                        opacity: Theme.isBarTranslucent ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 44
                                    spacing: 2

                                    Text {
                                        text: I18n.t("translucentBar")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.isPowerSaverActive ? Theme.muted : Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                    }

                                    Text {
                                        text: Theme.isPowerSaverActive
                                            ? (I18n.t("off") + " · " + I18n.t("eco"))
                                            : (Theme.isBarTranslucent ? I18n.t("on") : I18n.t("off"))
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: Theme.isBarTranslucent ? Theme.accent : Theme.surfaceHover

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰂵"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: Theme.isBarTranslucent ? Theme.bg : Theme.fg
                                    opacity: Theme.isBarTranslucent ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: translucentBarMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Theme.isPowerSaverActive ? Qt.ForbiddenCursor : Qt.PointingHandCursor
                                enabled: !root.isEditMode && !Theme.isPowerSaverActive
                                onClicked: Theme.toggleBarTranslucent()
                            }
                        }

                        // 10. Auto-Ocultar DynamicBar (Regra 9 - opacidade atenuada em OFF, ativo em Theme.accent)
                        Rectangle {
                            id: autoHideBarCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: autoHideBarMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            // Visão Completa (Largura Cheia >= 250)
                            Row {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6
                                spacing: 8

                                Rectangle {
                                    width: 32; height: 32; radius: 16
                                    color: Theme.isBarAutoHide ? Theme.accent : Theme.surfaceHover
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰘔" // nf-md-dock_top (Regra 9)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        color: Theme.isBarAutoHide ? Theme.bg : Theme.fg
                                        opacity: Theme.isBarAutoHide ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 44
                                    spacing: 2

                                    Text {
                                        text: I18n.t("autoHideBar")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: Theme.isBarAutoHide ? I18n.t("on") : I18n.t("off")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: Theme.isBarAutoHide ? Theme.accent : Theme.surfaceHover

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰘔"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: Theme.isBarAutoHide ? Theme.bg : Theme.fg
                                    opacity: Theme.isBarAutoHide ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: autoHideBarMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                onClicked: Theme.toggleBarAutoHide()
                            }
                        }
                    }

                    // LINHA EXPANDIDA (Row 6): Touchpad Interno (Regra 9 - opacidade atenuada em OFF, ativo em Theme.accent)
                    Row {
                        id: quickInputRow
                        visible: root.moduleSizes["quick_settings"] !== "compact" && opacity > 0.01
                        opacity: root.isQuickSettingsExpanded ? 1.0 : 0.0
                        anchors.top: quickGlassRow.bottom
                        anchors.topMargin: 4
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 6
                        anchors.rightMargin: 6
                        height: 54
                        spacing: 4

                        Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        // 11. Touchpad Interno (Ativar / Desativar via qs-control)
                        Rectangle {
                            id: touchpadCard
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: touchpadMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            // Visão Completa (Largura Cheia >= 250)
                            Row {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6
                                spacing: 8

                                Rectangle {
                                    width: 32; height: 32; radius: 16
                                    color: root.touchpadOn ? Theme.accent : Theme.surfaceHover
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰍽" // nf-md-mouse (Regra 9 - ícone contínuo)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 15
                                        color: root.touchpadOn ? Theme.bg : Theme.fg
                                        opacity: root.touchpadOn ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 44
                                    spacing: 2

                                    Text {
                                        text: I18n.t("touchpad")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: root.touchpadOn ? I18n.t("on") : I18n.t("off")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: root.touchpadOn ? Theme.accent : Theme.surfaceHover

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰍽"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: root.touchpadOn ? Theme.bg : Theme.fg
                                    opacity: root.touchpadOn ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: touchpadMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                onClicked: {
                                    root.touchpadOn = !root.touchpadOn;
                                    actionProc.running = false;
                                    actionProc.command = [Theme.binDir + "/qs-control", "set-touchpad", root.touchpadOn ? "1" : "0"];
                                    actionProc.running = true;
                                }
                            }
                        }

                        // 12. Impressão Digital / Biometria (Abre FingerprintScreen.qml - Regras 8 e 9)
                        Rectangle {
                            id: fingerprintCard
                            visible: root.fingerprintAvailable
                            width: (parent.width - 4) / 2
                            height: 54
                            radius: 10
                            color: fingerprintMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            readonly property bool hasEnrolled: root.fingerprintCount > 0
                            readonly property bool isRightEdgeHovered: fingerprintMouse.containsMouse && fingerprintMouse.mouseX >= (width - 32)

                            // Visão Completa (Largura Cheia >= 250)
                            Item {
                                visible: wrapQuickSettings.width >= 250
                                anchors.fill: parent
                                anchors.margins: 6

                                Rectangle {
                                    id: fprintIconRect
                                    width: 32; height: 32; radius: 16
                                    color: fingerprintCard.hasEnrolled ? Theme.accent : Theme.surfaceHover
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰈷"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        color: fingerprintCard.hasEnrolled ? Theme.bg : Theme.fg
                                        opacity: fingerprintCard.hasEnrolled ? 1.0 : 0.35

                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                }

                                Column {
                                    anchors.left: fprintIconRect.right
                                    anchors.leftMargin: 8
                                    anchors.right: fprintCaret.left
                                    anchors.rightMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        text: I18n.t("fingerprint")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }

                                    Text {
                                        text: root.fingerprintCount === 0
                                            ? I18n.t("fingerprintSubtitleNone")
                                            : (root.fingerprintCount === 1
                                                ? I18n.t("fingerprintEnrolledSingle")
                                                : (root.fingerprintCount + " " + I18n.t("fingerprintEnrolledPlural")))
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                        elide: Text.ElideRight
                                        width: parent.width
                                    }
                                }

                                // Seta no canto direito (nf-fa-caret_right: ) sem contorno (Regra 8)
                                Item {
                                    id: fprintCaret
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 20
                                    height: 20
                                    opacity: fingerprintCard.isRightEdgeHovered ? 1.0 : 0.0

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 13
                                        color: Theme.accent
                                    }
                                }
                            }

                            // Visão Ícone Estilo iOS (Meia Largura < 250)
                            Rectangle {
                                visible: wrapQuickSettings.width < 250
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: fingerprintCard.hasEnrolled ? Theme.accent : Theme.surfaceHover

                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰈷"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: fingerprintCard.hasEnrolled ? Theme.bg : Theme.fg
                                    opacity: fingerprintCard.hasEnrolled ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: fingerprintMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                onClicked: root.activeView = "fingerprint"
                            }
                        }
                    }

                    // Botão Seta para Baixo (Expansão de Mais Opções)
                    Item {
                        id: quickArrowHandle
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 2
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 50
                        height: 18
                        visible: root.moduleSizes["quick_settings"] !== "compact"

                        Text {
                            anchors.centerIn: parent
                            text: "" // nf-fa-angle_down (U+F107)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 15
                            color: quickArrowMouse.containsMouse ? Theme.accent : Theme.muted
                            rotation: root.isQuickSettingsExpanded ? 180 : 0

                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on rotation { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                        }

                        MouseArea {
                            id: quickArrowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            enabled: !root.isEditMode
                            onClicked: {
                                root.isQuickSettingsExpanded = !root.isQuickSettingsExpanded;
                                if (root.isQuickSettingsExpanded) {
                                    root.refreshDisplayStatus();
                                    root.refreshFingerprintStatus();
                                }
                            }
                        }
                    }

                    // VISÃO COMPACT: Linha horizontal compacta
                    Row {
                        visible: root.moduleSizes["quick_settings"] === "compact"
                        anchors.centerIn: parent
                        spacing: (wrapQuickSettings.width < 250) ? 8 : 24

                        Rectangle {
                            width: 32; height: 32; radius: 16
                            color: root.wifiOn ? Theme.accent : Theme.surfaceHover
                            Text {
                                anchors.centerIn: parent
                                text: "󰤨"
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 14
                                color: root.wifiOn ? Theme.bg : Theme.fg
                                opacity: root.wifiOn ? 1.0 : 0.35

                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }
                            MouseArea {
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor; enabled: !root.isEditMode
                                onClicked: {
                                    root.wifiOn = !root.wifiOn;
                                    actionProc.command = ["qs-wifi", "toggle"];
                                    actionProc.running = true;
                                    root.triggerOsd("wifi", root.wifiOn ? "1" : "0");
                                }
                            }
                        }
                        Rectangle {
                            width: 32; height: 32; radius: 16
                            color: root.btOn ? Theme.accent : Theme.surfaceHover
                            Text {
                                anchors.centerIn: parent
                                text: "󰂯"
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 14
                                color: root.btOn ? Theme.bg : Theme.fg
                                opacity: root.btOn ? 1.0 : 0.35

                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }
                            MouseArea {
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor; enabled: !root.isEditMode
                                onClicked: {
                                    root.btOn = !root.btOn;
                                    if (btLoader.item && typeof btLoader.item.setPower === "function") {
                                        btLoader.item.setPower(root.btOn);
                                    }
                                    actionProc.command = [Theme.binDir + "/qs-bluetooth", root.btOn ? "on" : "off"];
                                    actionProc.running = true;
                                    root.triggerOsd("bluetooth", root.btOn ? "1" : "0", root.btConnectedDevice ? root.btConnectedDevice.name : "");
                                }
                            }
                        }
                        Rectangle {
                            width: 32; height: 32; radius: 16
                            color: Theme.accentSurface
                            Text { anchors.centerIn: parent; text: root.darkMode ? "󰖔" : "󰖙"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 14; color: Theme.fg }
                            MouseArea {
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor; enabled: !root.isEditMode
                                onClicked: { root.darkMode = !root.darkMode; actionProc.command = ["qs-control", "toggle-theme"]; actionProc.running = true; }
                            }
                        }
                        Rectangle {
                            width: 32; height: 32; radius: 16
                            color: root.dndOn ? Theme.accent : Theme.surfaceHover
                            Text {
                                anchors.centerIn: parent
                                text: "󰂛"
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 14
                                color: root.dndOn ? Theme.bg : Theme.fg
                                opacity: root.dndOn ? 1.0 : 0.35

                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }
                            MouseArea {
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor; enabled: !root.isEditMode
                                onClicked: { root.dndOn = !root.dndOn; NotificationHistory.isDndEnabled = root.dndOn; actionProc.command = ["qs-control", "toggle-dnd"]; actionProc.running = true; }
                            }
                        }
                    }
                }
            }

            // ==============================================================
            // MÓDULO 2: BRILHO DA TELA (Display Slider)
            // ==============================================================
            Item {
                id: wrapDisplay
                readonly property string modId: "display"
                visible: !root.isQuickSettingsExpanded || root.isEditMode
                width: root.getComputedWidth(modId)
                height: root.getComputedHeight(modId)
                x: root.activeDragModule === modId ? dragX : root.getComputedX(modId)
                y: root.activeDragModule === modId ? dragY : root.getComputedY(modId)
                z: root.activeDragModule === modId ? 30 : 1
                scale: root.activeDragModule === modId ? 1.02 : 1.0

                property real dragX: 0
                property real dragY: 0
                property real dragStartX: 0
                property real dragStartY: 0

                Behavior on x { enabled: root.activeDragModule !== wrapDisplay.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on y { enabled: root.activeDragModule !== wrapDisplay.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                MouseArea {
                    anchors.fill: parent
                    enabled: root.isEditMode
                    visible: root.isEditMode
                    cursorShape: Qt.SizeAllCursor
                    z: 20
                    onPressed: mouse => root.handleDragStart(wrapDisplay.modId, wrapDisplay, mouse)
                    onPositionChanged: mouse => root.handleDragMove(wrapDisplay.modId, wrapDisplay, mouse)
                    onReleased: root.handleDragEnd()
                }

                // Semi-borda arredondada no canto superior direito
                Item {
                    id: dispResizeCorner
                    width: 30; height: 30
                    anchors.top: parent.top; anchors.right: parent.right
                    z: 25
                    visible: root.isEditMode || dispCornerHover.hovered

                    Canvas {
                        id: dispCornerCanvas
                        anchors.fill: parent
                        renderTarget: Canvas.Image
                        antialiasing: true
                        onPaint: {
                            if (!visible) return;
                            let ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            ctx.strokeStyle = Theme.accent;
                            ctx.lineWidth = 3.5;
                            ctx.lineCap = "round";
                            ctx.lineJoin = "round";
                            ctx.beginPath();
                            ctx.moveTo(width - 20, 2.5);
                            ctx.arcTo(width - 2.5, 2.5, width - 2.5, 20, 11);
                            ctx.lineTo(width - 2.5, 20);
                            ctx.stroke();
                        }
                        Connections {
                            target: Theme
                            function onAccentChanged() { dispCornerCanvas.requestPaint(); }
                        }
                    }

                    HoverHandler { id: dispCornerHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.SizeFDiagCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        property real startX: 0
                        property real startY: 0
                        property real accX: 0
                        property real accY: 0
                        property bool isDraggingResize: false
                        onPressed: mouse => { startX = mouse.x; startY = mouse.y; accX = 0; accY = 0; isDraggingResize = true; }
                        onPositionChanged: mouse => {
                            if (isDraggingResize) {
                                accX = mouse.x - startX;
                                accY = mouse.y - startY;
                                root.handleResizeDrag(wrapDisplay.modId, accX, accY);
                            }
                        }
                        onReleased: {
                            isDraggingResize = false;
                            if (Math.abs(accX) >= 6 || Math.abs(accY) >= 6) {
                                CCLayout.save();
                            }
                        }
                        onClicked: mouse => {
                            if (Math.abs(accX) < 6 && Math.abs(accY) < 6) {
                                if (mouse.button === Qt.RightButton) {
                                    root.toggleModuleWidth(wrapDisplay.modId);
                                } else {
                                    root.toggleModuleSize(wrapDisplay.modId);
                                }
                            }
                        }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: displayCardMouse.containsMouse ? Theme.surfaceHover : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)
                    border.width: root.isEditMode ? 1.5 : 0
                    border.color: root.isEditMode ? Theme.accent : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }

                    MouseArea {
                        id: displayCardMouse
                        anchors.fill: parent; hoverEnabled: true
                        acceptedButtons: Qt.RightButton
                        enabled: !root.isEditMode
                        onClicked: root.triggerSubmenuNotice(I18n.t("display"))
                        onWheel: wheel => {
                            let cur = root.brightnessPct;
                            let next = (wheel.angleDelta.y > 0)
                                ? ((cur % 5 === 0) ? (cur + 5) : (Math.floor(cur / 5) + 1) * 5)
                                : ((cur % 5 === 0) ? (cur - 5) : Math.floor(cur / 5) * 5);
                            root.brightnessPct = Math.max(0, Math.min(100, next));
                            actionProc.command = ["qs-control", "set-brightness", String(root.brightnessPct)];
                            actionProc.running = true;
                        }
                    }

                    // Layout Standard (Altura 60)
                    Column {
                        visible: root.moduleSizes["display"] === "standard" || !root.moduleSizes["display"]
                        anchors.fill: parent; anchors.margins: 9; spacing: 6

                        Item {
                            width: parent.width; height: 16
                            Row {
                                anchors.left: parent.left; spacing: 6; anchors.verticalCenter: parent.verticalCenter
                                Text { text: "󰃠"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 12; color: Theme.fg; anchors.verticalCenter: parent.verticalCenter }
                                Text { text: I18n.t("display"); font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11; color: Theme.fg; anchors.verticalCenter: parent.verticalCenter }
                            }
                            Text { anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; text: root.brightnessPct + "%"; font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11; color: Theme.fg }
                        }

                        Item {
                            id: brightnessTrack
                            width: parent.width; height: 20
                            Rectangle { anchors.fill: parent; radius: 10; color: Theme.surfaceHover }
                            Rectangle {
                                width: Math.max(20, Math.min(parent.width, parent.width * (root.brightnessPct / 100)))
                                height: parent.height; radius: 10; color: Theme.accent
                                Behavior on width { enabled: !brightnessSliderMouse.pressed; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            }
                            MouseArea {
                                id: brightnessSliderMouse
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                function updateFromMouse(mouseX) {
                                    let ratio = Math.max(0.0, Math.min(1.0, mouseX / width));
                                    let pct = Math.round((ratio * 100) / 5) * 5;
                                    root.brightnessPct = pct;
                                    actionProc.command = ["qs-control", "set-brightness", String(pct)];
                                    actionProc.running = true;
                                }
                                onWheel: wheel => displayCardMouse.onWheel(wheel)
                                onPressed: mouse => updateFromMouse(mouse.x)
                                onPositionChanged: mouse => { if (pressed && (mouse.buttons & Qt.LeftButton)) updateFromMouse(mouse.x); }
                            }
                        }
                    }

                    // Layout Expanded Estilo iPhone (Altura 96)
                    Column {
                        visible: root.moduleSizes["display"] === "expanded"
                        anchors.fill: parent; anchors.margins: 10; spacing: 8

                        Item {
                            width: parent.width; height: 22
                            Row {
                                anchors.left: parent.left; spacing: 8; anchors.verticalCenter: parent.verticalCenter
                                Text { text: "󰃠"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 15; color: Theme.accent; anchors.verticalCenter: parent.verticalCenter }
                                Text { text: I18n.t("display"); font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 13; color: Theme.fg; anchors.verticalCenter: parent.verticalCenter }
                            }
                            Rectangle {
                                anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter
                                width: 44; height: 20; radius: 6; color: Theme.surfaceHover
                                Text { anchors.centerIn: parent; text: root.brightnessPct + "%"; font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11; color: Theme.fg }
                            }
                        }

                        Item {
                            width: parent.width; height: 38
                            Rectangle { anchors.fill: parent; radius: 14; color: Theme.surfaceHover }
                            Rectangle {
                                width: Math.max(38, Math.min(parent.width, parent.width * (root.brightnessPct / 100)))
                                height: parent.height; radius: 14; color: Theme.accent
                                Behavior on width { enabled: !expBrightnessSliderMouse.pressed; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                Text {
                                    anchors.left: parent.left; anchors.leftMargin: 12; anchors.verticalCenter: parent.verticalCenter
                                    text: "󰃠"; font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 14; color: Theme.bg
                                }
                            }
                            MouseArea {
                                id: expBrightnessSliderMouse
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                function updateFromMouse(mouseX) {
                                    let ratio = Math.max(0.0, Math.min(1.0, mouseX / width));
                                    let pct = Math.round((ratio * 100) / 5) * 5;
                                    root.brightnessPct = pct;
                                    actionProc.command = ["qs-control", "set-brightness", String(pct)];
                                    actionProc.running = true;
                                }
                                onWheel: wheel => displayCardMouse.onWheel(wheel)
                                onPressed: mouse => updateFromMouse(mouse.x)
                                onPositionChanged: mouse => { if (pressed && (mouse.buttons & Qt.LeftButton)) updateFromMouse(mouse.x); }
                            }
                        }
                    }

                    // Layout Compact Minimalista (Altura 38)
                    Item {
                        visible: root.moduleSizes["display"] === "compact"
                        anchors.fill: parent; anchors.margins: 9

                        Text {
                            id: dispCmpIcon
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: "󰃠"
                            font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 12; color: Theme.fg
                        }

                        Text {
                            id: dispCmpPct
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.brightnessPct + "%"
                            font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 10; color: Theme.fg
                        }

                        Item {
                            id: dispCmpTrack
                            anchors.left: dispCmpIcon.right
                            anchors.leftMargin: 8
                            anchors.right: dispCmpPct.left
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            height: 14

                            Rectangle { anchors.fill: parent; radius: 7; color: Theme.surfaceHover }
                            Rectangle {
                                width: Math.max(14, Math.min(parent.width, parent.width * (root.brightnessPct / 100)))
                                height: parent.height; radius: 7; color: Theme.accent
                                Behavior on width { enabled: !cmpBrightnessSliderMouse.pressed; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            }
                            MouseArea {
                                id: cmpBrightnessSliderMouse
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                function updateFromMouse(mouseX) {
                                    let ratio = Math.max(0.0, Math.min(1.0, mouseX / width));
                                    let pct = Math.round((ratio * 100) / 5) * 5;
                                    root.brightnessPct = pct;
                                    actionProc.command = ["qs-control", "set-brightness", String(pct)];
                                    actionProc.running = true;
                                }
                                onWheel: wheel => displayCardMouse.onWheel(wheel)
                                onPressed: mouse => updateFromMouse(mouse.x)
                                onPositionChanged: mouse => { if (pressed && (mouse.buttons & Qt.LeftButton)) updateFromMouse(mouse.x); }
                            }
                        }
                    }
                }
            }

            // ==============================================================
            // MÓDULO 3: VOLUME DO SOM (Sound Slider)
            // ==============================================================
            Item {
                id: wrapSound
                readonly property string modId: "sound"
                visible: !root.isQuickSettingsExpanded || root.isEditMode
                width: root.getComputedWidth(modId)
                height: root.getComputedHeight(modId)
                x: root.activeDragModule === modId ? dragX : root.getComputedX(modId)
                y: root.activeDragModule === modId ? dragY : root.getComputedY(modId)
                z: root.activeDragModule === modId ? 30 : 1
                scale: root.activeDragModule === modId ? 1.02 : 1.0

                property real dragX: 0
                property real dragY: 0
                property real dragStartX: 0
                property real dragStartY: 0

                Behavior on x { enabled: root.activeDragModule !== wrapSound.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on y { enabled: root.activeDragModule !== wrapSound.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                MouseArea {
                    anchors.fill: parent
                    enabled: root.isEditMode
                    visible: root.isEditMode
                    cursorShape: Qt.SizeAllCursor
                    z: 20
                    onPressed: mouse => root.handleDragStart(wrapSound.modId, wrapSound, mouse)
                    onPositionChanged: mouse => root.handleDragMove(wrapSound.modId, wrapSound, mouse)
                    onReleased: root.handleDragEnd()
                }

                // Semi-borda arredondada no canto superior direito
                Item {
                    id: soundResizeCorner
                    width: 30; height: 30
                    anchors.top: parent.top; anchors.right: parent.right
                    z: 25
                    visible: root.isEditMode || soundCornerHover.hovered

                    Canvas {
                        id: soundCornerCanvas
                        anchors.fill: parent
                        renderTarget: Canvas.Image
                        antialiasing: true
                        onPaint: {
                            if (!visible) return;
                            let ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            ctx.strokeStyle = Theme.accent;
                            ctx.lineWidth = 3.5;
                            ctx.lineCap = "round";
                            ctx.lineJoin = "round";
                            ctx.beginPath();
                            ctx.moveTo(width - 20, 2.5);
                            ctx.arcTo(width - 2.5, 2.5, width - 2.5, 20, 11);
                            ctx.lineTo(width - 2.5, 20);
                            ctx.stroke();
                        }
                        Connections {
                            target: Theme
                            function onAccentChanged() { soundCornerCanvas.requestPaint(); }
                        }
                    }

                    HoverHandler { id: soundCornerHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.SizeFDiagCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        property real startX: 0
                        property real startY: 0
                        property real accX: 0
                        property real accY: 0
                        property bool isDraggingResize: false
                        onPressed: mouse => { startX = mouse.x; startY = mouse.y; accX = 0; accY = 0; isDraggingResize = true; }
                        onPositionChanged: mouse => {
                            if (isDraggingResize) {
                                accX = mouse.x - startX;
                                accY = mouse.y - startY;
                                root.handleResizeDrag(wrapSound.modId, accX, accY);
                            }
                        }
                        onReleased: {
                            isDraggingResize = false;
                            if (Math.abs(accX) >= 6 || Math.abs(accY) >= 6) {
                                CCLayout.save();
                            }
                        }
                        onClicked: mouse => {
                            if (Math.abs(accX) < 6 && Math.abs(accY) < 6) {
                                if (mouse.button === Qt.RightButton) {
                                    root.toggleModuleWidth(wrapSound.modId);
                                } else {
                                    root.toggleModuleSize(wrapSound.modId);
                                }
                            }
                        }
                    }
                }

                Rectangle {
                    id: soundCard
                    anchors.fill: parent
                    radius: 14
                    color: (soundCardMouse.containsMouse || soundEdgeMouse.containsMouse) ? Theme.surfaceHover : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)
                    border.width: root.isEditMode ? 1.5 : 0
                    border.color: root.isEditMode ? Theme.accent : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }

                    readonly property bool isRightEdgeHovered: soundEdgeMouse.containsMouse

                    MouseArea {
                        id: soundCardMouse
                        anchors.fill: parent; hoverEnabled: true
                        acceptedButtons: Qt.RightButton
                        enabled: !root.isEditMode
                        onClicked: root.activeView = "audio"
                        onWheel: wheel => {
                            let cur = root.volumePct;
                            let next = (wheel.angleDelta.y > 0)
                                ? ((cur % 5 === 0) ? (cur + 5) : (Math.floor(cur / 5) + 1) * 5)
                                : ((cur % 5 === 0) ? (cur - 5) : Math.floor(cur / 5) * 5);
                            root.volumePct = Math.max(0, Math.min(100, next));
                            if (root.volumeMuted && wheel.angleDelta.y > 0 && root.volumePct > 0) root.volumeMuted = false;
                            actionProc.command = ["qs-control", "set-volume", String(root.volumePct)];
                            actionProc.running = true;
                        }
                    }

                    // Área sensível na borda direita para revelar o caret e esmagar o conteúdo apenas no hover
                    MouseArea {
                        id: soundEdgeMouse
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 32
                        z: 15
                        hoverEnabled: true
                        cursorShape: soundCard.isRightEdgeHovered ? Qt.PointingHandCursor : Qt.ArrowCursor
                        enabled: !root.isEditMode
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        onClicked: root.activeView = "audio"
                        onWheel: wheel => soundCardMouse.onWheel(wheel)
                    }

                    // Layout Standard (Altura 60)
                    Column {
                        visible: root.moduleSizes["sound"] === "standard" || !root.moduleSizes["sound"]
                        anchors.fill: parent; anchors.margins: 9; spacing: 6

                        Item {
                            width: parent.width; height: 16
                            Row {
                                anchors.left: parent.left; spacing: 6; anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    text: "󰋍" // nf-md-headset
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 12
                                    color: Theme.fg
                                    opacity: root.volumeMuted ? 0.35 : 1.0
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    MouseArea {
                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.volumeMuted = !root.volumeMuted;
                                            actionProc.command = ["qs-control", "toggle-mute"];
                                            actionProc.running = true;
                                        }
                                    }
                                }
                                Text {
                                    text: I18n.t("sound")
                                    font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11
                                    color: Theme.fg; anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            // Caret de entrada ()
                            Item {
                                id: soundStdCaret
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                width: 14; height: 16
                                opacity: soundCard.isRightEdgeHovered ? 1.0 : 0.0
                                scale: soundCard.isRightEdgeHovered ? 1.0 : 0.4

                                Behavior on opacity { NumberAnimation { duration: 160 } }
                                Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "" // nf-fa-caret_right (U+F0DA)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: Theme.accent
                                }
                            }

                            // Texto de porcentagem: ancorado à direita
                            // Quando hover na borda direita, esmaga suavemente para a esquerda!
                            Text {
                                id: soundStdPct
                                anchors.right: parent.right
                                anchors.rightMargin: soundCard.isRightEdgeHovered ? 18 : 0
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.volumeMuted ? I18n.t("mute") : (root.volumePct + "%")
                                font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11
                                color: root.volumeMuted ? Theme.muted : Theme.fg

                                Behavior on anchors.rightMargin {
                                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                                }
                            }
                        }

                        Item {
                            id: volumeTrack
                            width: parent.width; height: 20
                            Rectangle { anchors.fill: parent; radius: 10; color: Theme.surfaceHover }
                            Rectangle {
                                width: root.volumeMuted ? 0 : Math.max(20, Math.min(parent.width, parent.width * (root.volumePct / 100)))
                                height: parent.height; radius: 10; color: root.volumeMuted ? Theme.muted : Theme.accent
                                Behavior on width { enabled: !volumeSliderMouse.pressed; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            }
                            MouseArea {
                                id: volumeSliderMouse
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                function updateFromMouse(mouseX) {
                                    let ratio = Math.max(0.0, Math.min(1.0, mouseX / width));
                                    let pct = Math.round((ratio * 100) / 5) * 5;
                                    root.volumePct = pct;
                                    if (root.volumeMuted && pct > 0) root.volumeMuted = false;
                                    actionProc.command = ["qs-control", "set-volume", String(pct)];
                                    actionProc.running = true;
                                }
                                onWheel: wheel => soundCardMouse.onWheel(wheel)
                                onPressed: mouse => updateFromMouse(mouse.x)
                                onPositionChanged: mouse => { if (pressed && (mouse.buttons & Qt.LeftButton)) updateFromMouse(mouse.x); }
                            }
                        }
                    }

                    // Layout Expanded Estilo iPhone (Altura 96)
                    Column {
                        visible: root.moduleSizes["sound"] === "expanded"
                        anchors.fill: parent; anchors.margins: 10; spacing: 8

                        Item {
                            width: parent.width; height: 22
                            Row {
                                anchors.left: parent.left; spacing: 8; anchors.verticalCenter: parent.verticalCenter
                                Text {
                                    text: "󰋍" // nf-md-headset
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 15
                                    color: Theme.accent
                                    opacity: root.volumeMuted ? 0.35 : 1.0
                                    anchors.verticalCenter: parent.verticalCenter

                                    Behavior on opacity { NumberAnimation { duration: 150 } }

                                    MouseArea {
                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.volumeMuted = !root.volumeMuted;
                                            actionProc.command = ["qs-control", "toggle-mute"];
                                            actionProc.running = true;
                                        }
                                    }
                                }
                                Text {
                                    text: I18n.t("sound")
                                    font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 13
                                    color: Theme.fg; anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            // Caret de entrada ()
                            Item {
                                id: soundExpCaret
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                width: 16; height: 20
                                opacity: soundCard.isRightEdgeHovered ? 1.0 : 0.0
                                scale: soundCard.isRightEdgeHovered ? 1.0 : 0.4

                                Behavior on opacity { NumberAnimation { duration: 160 } }
                                Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                                Text {
                                    anchors.centerIn: parent
                                    text: "" // nf-fa-caret_right (U+F0DA)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: Theme.accent
                                }
                            }

                            // Badge de porcentagem: idêntico ao display (ancorado à direita)
                            // Quando hover na borda direita, esmaga suavemente para a esquerda!
                            Rectangle {
                                id: soundExpBadge
                                anchors.right: parent.right
                                anchors.rightMargin: soundCard.isRightEdgeHovered ? 20 : 0
                                anchors.verticalCenter: parent.verticalCenter
                                width: root.volumeMuted ? 52 : 44
                                height: 20; radius: 6; color: Theme.surfaceHover

                                Behavior on anchors.rightMargin {
                                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                                }

                                Text {
                                    anchors.centerIn: parent
                                    text: root.volumeMuted ? I18n.t("mute") : (root.volumePct + "%")
                                    font.family: "JetBrainsMono Nerd Font"; font.bold: true; font.pixelSize: 11
                                    color: root.volumeMuted ? Theme.muted : Theme.fg
                                }
                            }
                        }

                        Item {
                            width: parent.width; height: 38
                            Rectangle { anchors.fill: parent; radius: 14; color: Theme.surfaceHover }
                            Rectangle {
                                width: root.volumeMuted ? 0 : Math.max(38, Math.min(parent.width, parent.width * (root.volumePct / 100)))
                                height: parent.height; radius: 14; color: root.volumeMuted ? Theme.muted : Theme.accent
                                Behavior on width { enabled: !expVolumeSliderMouse.pressed; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                Text {
                                    anchors.left: parent.left; anchors.leftMargin: 12; anchors.verticalCenter: parent.verticalCenter
                                    text: "󰋍" // nf-md-headset
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 14; color: Theme.bg
                                    opacity: root.volumeMuted ? 0.35 : 1.0
                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }
                            }
                            MouseArea {
                                id: expVolumeSliderMouse
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                function updateFromMouse(mouseX) {
                                    let ratio = Math.max(0.0, Math.min(1.0, mouseX / width));
                                    let pct = Math.round((ratio * 100) / 5) * 5;
                                    root.volumePct = pct;
                                    if (root.volumeMuted && pct > 0) root.volumeMuted = false;
                                    actionProc.command = ["qs-control", "set-volume", String(pct)];
                                    actionProc.running = true;
                                }
                                onWheel: wheel => soundCardMouse.onWheel(wheel)
                                onPressed: mouse => updateFromMouse(mouse.x)
                                onPositionChanged: mouse => { if (pressed && (mouse.buttons & Qt.LeftButton)) updateFromMouse(mouse.x); }
                            }
                        }
                    }

                    // Layout Compact Minimalista (Altura 38)
                    Item {
                        visible: root.moduleSizes["sound"] === "compact"
                        anchors.fill: parent
                        anchors.margins: 9

                        Text {
                            id: soundCmpIcon
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: "󰋍" // nf-md-headset
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: Theme.fg
                            opacity: root.volumeMuted ? 0.35 : 1.0

                            Behavior on opacity { NumberAnimation { duration: 150 } }

                            MouseArea {
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                onClicked: {
                                    root.volumeMuted = !root.volumeMuted;
                                    actionProc.command = ["qs-control", "toggle-mute"];
                                    actionProc.running = true;
                                }
                            }
                        }

                        // Caret de entrada ()
                        Item {
                            id: soundCmpCaret
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: 14
                            height: 14
                            opacity: soundCard.isRightEdgeHovered ? 1.0 : 0.0
                            scale: soundCard.isRightEdgeHovered ? 1.0 : 0.4

                            Behavior on opacity { NumberAnimation { duration: 160 } }
                            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                            Text {
                                anchors.centerIn: parent
                                text: "" // nf-fa-caret_right (U+F0DA)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: Theme.accent
                            }
                        }

                        // Texto de porcentagem: ancorado à direita
                        // Quando hover na borda direita, esmaga suavemente para a esquerda!
                        Text {
                            id: soundCmpPct
                            anchors.right: parent.right
                            anchors.rightMargin: soundCard.isRightEdgeHovered ? 18 : 0
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.volumeMuted ? I18n.t("mute") : (root.volumePct + "%")
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 10
                            color: root.volumeMuted ? Theme.muted : Theme.fg

                            Behavior on anchors.rightMargin {
                                NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                            }
                        }

                        // Barra deslizante (slider track): preenche exatamente entre ícone e texto de porcentagem
                        Item {
                            id: soundCmpTrack
                            anchors.left: soundCmpIcon.right
                            anchors.leftMargin: 8
                            anchors.right: soundCmpPct.left
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            height: 14

                            Rectangle { anchors.fill: parent; radius: 7; color: Theme.surfaceHover }
                            Rectangle {
                                width: root.volumeMuted ? 0 : Math.max(14, Math.min(parent.width, parent.width * (root.volumePct / 100)))
                                height: parent.height; radius: 7; color: root.volumeMuted ? Theme.muted : Theme.accent
                                Behavior on width { enabled: !cmpVolumeSliderMouse.pressed; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            }
                            MouseArea {
                                id: cmpVolumeSliderMouse
                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                enabled: !root.isEditMode
                                function updateFromMouse(mouseX) {
                                    let ratio = Math.max(0.0, Math.min(1.0, mouseX / width));
                                    let pct = Math.round((ratio * 100) / 5) * 5;
                                    root.volumePct = pct;
                                    if (root.volumeMuted && pct > 0) root.volumeMuted = false;
                                    actionProc.command = ["qs-control", "set-volume", String(pct)];
                                    actionProc.running = true;
                                }
                                onWheel: wheel => soundCardMouse.onWheel(wheel)
                                onPressed: mouse => updateFromMouse(mouse.x)
                                onPositionChanged: mouse => { if (pressed && (mouse.buttons & Qt.LeftButton)) updateFromMouse(mouse.x); }
                            }
                        }
                    }
                }
            }

            // ==============================================================
            // MÓDULO 4: STATUS DO SISTEMA (Bateria + Modos de Energia + Idioma)
            // ==============================================================
            Item {
                id: wrapSystemStatus
                readonly property string modId: "system_status"
                visible: !root.isQuickSettingsExpanded || root.isEditMode
                width: root.getComputedWidth(modId)
                height: root.getComputedHeight(modId)
                x: root.activeDragModule === modId ? dragX : root.getComputedX(modId)
                y: root.activeDragModule === modId ? dragY : root.getComputedY(modId)
                z: root.activeDragModule === modId ? 30 : 1
                scale: root.activeDragModule === modId ? 1.02 : 1.0

                property real dragX: 0
                property real dragY: 0
                property real dragStartX: 0
                property real dragStartY: 0

                Behavior on x { enabled: root.activeDragModule !== wrapSystemStatus.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on y { enabled: root.activeDragModule !== wrapSystemStatus.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                MouseArea {
                    anchors.fill: parent
                    enabled: root.isEditMode
                    visible: root.isEditMode
                    cursorShape: Qt.SizeAllCursor
                    z: 20
                    onPressed: mouse => root.handleDragStart(wrapSystemStatus.modId, wrapSystemStatus, mouse)
                    onPositionChanged: mouse => root.handleDragMove(wrapSystemStatus.modId, wrapSystemStatus, mouse)
                    onReleased: root.handleDragEnd()
                }

                // Semi-borda arredondada no canto superior direito
                Item {
                    id: sysResizeCorner
                    width: 30; height: 30
                    anchors.top: parent.top; anchors.right: parent.right
                    z: 25
                    visible: root.isEditMode || sysCornerHover.hovered

                    Canvas {
                        id: sysCornerCanvas
                        anchors.fill: parent
                        renderTarget: Canvas.Image
                        antialiasing: true
                        onPaint: {
                            if (!visible) return;
                            let ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            ctx.strokeStyle = Theme.accent;
                            ctx.lineWidth = 3.5;
                            ctx.lineCap = "round";
                            ctx.lineJoin = "round";
                            ctx.beginPath();
                            ctx.moveTo(width - 20, 2.5);
                            ctx.arcTo(width - 2.5, 2.5, width - 2.5, 20, 11);
                            ctx.lineTo(width - 2.5, 20);
                            ctx.stroke();
                        }
                        Connections {
                            target: Theme
                            function onAccentChanged() { sysCornerCanvas.requestPaint(); }
                        }
                    }

                    HoverHandler { id: sysCornerHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.SizeFDiagCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        property real startX: 0
                        property real startY: 0
                        property real accX: 0
                        property real accY: 0
                        property bool isDraggingResize: false
                        onPressed: mouse => { startX = mouse.x; startY = mouse.y; accX = 0; accY = 0; isDraggingResize = true; }
                        onPositionChanged: mouse => {
                            if (isDraggingResize) {
                                accX = mouse.x - startX;
                                accY = mouse.y - startY;
                                root.handleResizeDrag(wrapSystemStatus.modId, accX, accY);
                            }
                        }
                        onReleased: {
                            isDraggingResize = false;
                            if (Math.abs(accX) >= 6 || Math.abs(accY) >= 6) {
                                CCLayout.save();
                            }
                        }
                        onClicked: mouse => {
                            if (Math.abs(accX) < 6 && Math.abs(accY) < 6) {
                                if (mouse.button === Qt.RightButton) {
                                    root.toggleModuleWidth(wrapSystemStatus.modId);
                                } else {
                                    root.toggleModuleSize(wrapSystemStatus.modId);
                                }
                            }
                        }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: sysCardHover.hovered ? Theme.surfaceHover : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)
                    border.width: root.isEditMode ? 1.5 : 0
                    border.color: root.isEditMode ? Theme.accent : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }
                    HoverHandler { id: sysCardHover }

                    // ==========================================================
                    // CASO 1: LARGURA CHEIA (wrapSystemStatus.width >= 250)
                    // ==========================================================
                    Item {
                        visible: wrapSystemStatus.width >= 250
                        anchors.fill: parent
                        anchors.margins: 6

                        // SUB-VISÃO A: Altura Compacta ou Padrão (wrapSystemStatus.height < 75)
                        // Disposição em linha única horizontal: Bateria à esquerda, Modos no centro, Idioma à direita
                        Item {
                            visible: wrapSystemStatus.height < 75
                            anchors.fill: parent

                            // Bateria (esquerda - visível somente se houver bateria interna ou dispositivos conectados)
                            Item {
                                visible: root.hasBattery || root.extBatteryCount > 0
                                anchors.left: parent.left
                                anchors.leftMargin: 4
                                anchors.verticalCenter: parent.verticalCenter
                                width: visible ? (batRowFullShort.implicitWidth + 18) : 0
                                height: 24

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 7
                                    color: (!root.isEditMode && batMouseFullShort.containsMouse) ? Theme.surfaceHover : "transparent"
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }

                                Row {
                                    id: batRowFullShort
                                    anchors.left: parent.left
                                    anchors.leftMargin: 4
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 6
                                    Text {
                                        text: root.hasBattery ? root.batteryIcon : "\udb80\udcaf"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 14
                                        color: root.hasBattery ? root.batteryColor : Theme.accent
                                        anchors.verticalCenter: parent.verticalCenter
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                    Text {
                                        text: root.hasBattery ? (root.batteryPct + "%") : String(root.extBatteryCount)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                Text {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 3
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\uf0da"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: Theme.accent
                                    opacity: (!root.isEditMode && batMouseFullShort.containsMouse) ? 1.0 : 0.0
                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }

                                MouseArea {
                                    id: batMouseFullShort
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !root.isEditMode
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.previousView = "main";
                                        root.activeView = "battery";
                                    }
                                }
                            }

                            // Modos de Energia (Centro): 3 botões circulares com ícones autoexplicativos sem texto
                            Row {
                                anchors.centerIn: parent
                                spacing: 12

                                // Eco
                                Rectangle {
                                    width: (wrapSystemStatus.height <= 48) ? 28 : 34
                                    height: width
                                    radius: width / 2
                                    color: (root.powerProfile === 0)
                                        ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.25)
                                        : (ecoFullShortMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                    border.width: (root.powerProfile === 0) ? 1.5 : 0
                                    border.color: Theme.reboot
                                    scale: ecoFullShortMouse.containsMouse ? 1.08 : 1.0
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰌪"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: (wrapSystemStatus.height <= 48) ? 13 : 15
                                        color: (root.powerProfile === 0) ? Theme.reboot : (ecoFullShortMouse.containsMouse ? Theme.fg : Theme.muted)
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: ecoFullShortMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.powerProfile = 0;
                                            actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "0"];
                                            actionProc.startDetached();
                                        }
                                    }
                                }

                                // Balanced
                                Rectangle {
                                    width: (wrapSystemStatus.height <= 48) ? 28 : 34
                                    height: width
                                    radius: width / 2
                                    color: (root.powerProfile === 1)
                                        ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.25)
                                        : (balFullShortMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                    border.width: (root.powerProfile === 1) ? 1.5 : 0
                                    border.color: Theme.lock
                                    scale: balFullShortMouse.containsMouse ? 1.08 : 1.0
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "\uf24e"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: (wrapSystemStatus.height <= 48) ? 13 : 15
                                        color: (root.powerProfile === 1) ? Theme.lock : (balFullShortMouse.containsMouse ? Theme.fg : Theme.muted)
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: balFullShortMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.powerProfile = 1;
                                            actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "1"];
                                            actionProc.startDetached();
                                        }
                                    }
                                }

                                // Performance
                                Rectangle {
                                    width: (wrapSystemStatus.height <= 48) ? 28 : 34
                                    height: width
                                    radius: width / 2
                                    color: (root.powerProfile === 2)
                                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.25)
                                        : (perfFullShortMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                    border.width: (root.powerProfile === 2) ? 1.5 : 0
                                    border.color: Theme.powerOff
                                    scale: perfFullShortMouse.containsMouse ? 1.08 : 1.0
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰓅"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: (wrapSystemStatus.height <= 48) ? 13 : 15
                                        color: (root.powerProfile === 2) ? Theme.powerOff : (perfFullShortMouse.containsMouse ? Theme.fg : Theme.muted)
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: perfFullShortMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.powerProfile = 2;
                                            actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "2"];
                                            actionProc.startDetached();
                                        }
                                    }
                                }
                            }

                            // Idioma (direita)
                            Rectangle {
                                anchors.right: parent.right
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                width: 50
                                height: 26
                                radius: 7
                                color: langFullShortMouse.containsMouse ? Theme.surfaceHover : "transparent"
                                Behavior on color { ColorAnimation { duration: 150 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 4
                                    Text {
                                        text: "\uf1ab"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Text {
                                        text: I18n.locale
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 10
                                        color: Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: langFullShortMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    enabled: !root.isEditMode
                                    onClicked: I18n.toggleLocale()
                                }
                            }
                        }

                        // SUB-VISÃO B: Altura Expandida (wrapSystemStatus.height >= 75)
                        // Barra superior com Bateria + Idioma, botões maiores centralizados abaixo
                        Item {
                            visible: wrapSystemStatus.height >= 75
                            anchors.fill: parent

                            Item {
                                id: fullTallTopBar
                                width: parent.width
                                height: 22
                                anchors.top: parent.top

                                Item {
                                    visible: root.hasBattery || root.extBatteryCount > 0
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: visible ? (batRowFullTall.implicitWidth + 18) : 0
                                    height: 22

                                    Rectangle {
                                        anchors.fill: parent
                                        radius: 6
                                        color: (!root.isEditMode && batMouseFullTall.containsMouse) ? Theme.surfaceHover : "transparent"
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    Row {
                                        id: batRowFullTall
                                        anchors.left: parent.left
                                        anchors.leftMargin: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 6
                                        Text {
                                            text: root.hasBattery ? root.batteryIcon : "\udb80\udcaf"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            color: root.hasBattery ? root.batteryColor : Theme.accent
                                            anchors.verticalCenter: parent.verticalCenter
                                            Behavior on color { ColorAnimation { duration: 150 } }
                                        }
                                        Text {
                                            text: root.hasBattery
                                                ? (root.batteryPct + "%" + (root.isCharging ? (" (" + I18n.t("charging") + ")") : ""))
                                                : String(root.extBatteryCount)
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: true
                                            font.pixelSize: 10
                                            color: Theme.fg
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    Text {
                                        anchors.right: parent.right
                                        anchors.rightMargin: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "\uf0da"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: Theme.accent
                                        opacity: (!root.isEditMode && batMouseFullTall.containsMouse) ? 1.0 : 0.0
                                        Behavior on opacity { NumberAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: batMouseFullTall
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        enabled: !root.isEditMode
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.previousView = "main";
                                            root.activeView = "battery";
                                        }
                                    }
                                }

                                Rectangle {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 2
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 52
                                    height: 20
                                    radius: 6
                                    color: langFullTallMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)
                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 3
                                        Text {
                                            text: "\uf1ab"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 10
                                            color: Theme.fg
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Text {
                                            text: I18n.locale
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: true
                                            font.pixelSize: 9
                                            color: Theme.fg
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    MouseArea {
                                        id: langFullTallMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: I18n.toggleLocale()
                                    }
                                }
                            }

                            Item {
                                anchors.top: fullTallTopBar.bottom
                                anchors.bottom: parent.bottom
                                anchors.left: parent.left
                                anchors.right: parent.right

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 16

                                    // Eco
                                    Rectangle {
                                        width: 44
                                        height: width
                                        radius: width / 2
                                        color: (root.powerProfile === 0)
                                            ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.25)
                                            : (ecoFullTallMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: (root.powerProfile === 0) ? 1.5 : 0
                                        border.color: Theme.reboot
                                        scale: ecoFullTallMouse.containsMouse ? 1.08 : 1.0
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰌪"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 18
                                            color: (root.powerProfile === 0) ? Theme.reboot : (ecoFullTallMouse.containsMouse ? Theme.fg : Theme.muted)
                                            Behavior on color { ColorAnimation { duration: 150 } }
                                        }

                                        MouseArea {
                                            id: ecoFullTallMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            enabled: !root.isEditMode
                                            onClicked: {
                                                root.powerProfile = 0;
                                                actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "0"];
                                                actionProc.startDetached();
                                            }
                                        }
                                    }

                                    // Balanced
                                    Rectangle {
                                        width: 44
                                        height: width
                                        radius: width / 2
                                        color: (root.powerProfile === 1)
                                            ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.25)
                                            : (balFullTallMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: (root.powerProfile === 1) ? 1.5 : 0
                                        border.color: Theme.lock
                                        scale: balFullTallMouse.containsMouse ? 1.08 : 1.0
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "\uf24e"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 18
                                            color: (root.powerProfile === 1) ? Theme.lock : (balFullTallMouse.containsMouse ? Theme.fg : Theme.muted)
                                            Behavior on color { ColorAnimation { duration: 150 } }
                                        }

                                        MouseArea {
                                            id: balFullTallMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            enabled: !root.isEditMode
                                            onClicked: {
                                                root.powerProfile = 1;
                                                actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "1"];
                                                actionProc.startDetached();
                                            }
                                        }
                                    }

                                    // Performance
                                    Rectangle {
                                        width: 44
                                        height: width
                                        radius: width / 2
                                        color: (root.powerProfile === 2)
                                            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.25)
                                            : (perfFullTallMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: (root.powerProfile === 2) ? 1.5 : 0
                                        border.color: Theme.powerOff
                                        scale: perfFullTallMouse.containsMouse ? 1.08 : 1.0
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                        Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰓅"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 18
                                            color: (root.powerProfile === 2) ? Theme.powerOff : (perfFullTallMouse.containsMouse ? Theme.fg : Theme.muted)
                                            Behavior on color { ColorAnimation { duration: 150 } }
                                        }

                                        MouseArea {
                                            id: perfFullTallMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            enabled: !root.isEditMode
                                            onClicked: {
                                                root.powerProfile = 2;
                                                actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "2"];
                                                actionProc.startDetached();
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ==========================================================
                    // CASO 2: MEIA LARGURA (wrapSystemStatus.width < 250)
                    // ==========================================================
                    // Topo com Bateria + Idioma, e os 3 Modos de Energia sempre visíveis no centro!
                    Item {
                        visible: wrapSystemStatus.width < 250
                        anchors.fill: parent
                        anchors.margins: 6

                        // Barra Superior: Bateria (esquerda) e Idioma (direita)
                        Item {
                            id: halfTopBar
                            width: parent.width
                            height: (wrapSystemStatus.height < 75) ? 15 : 20
                            anchors.top: parent.top

                            Item {
                                visible: root.hasBattery || root.extBatteryCount > 0
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                width: visible ? (batRowHalf.implicitWidth + 14) : 0
                                height: halfTopBar.height

                                Rectangle {
                                    anchors.fill: parent
                                    radius: 5
                                    color: (!root.isEditMode && batMouseHalf.containsMouse) ? Theme.surfaceHover : "transparent"
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }

                                Row {
                                    id: batRowHalf
                                    anchors.left: parent.left
                                    anchors.leftMargin: 2
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 4
                                    Text {
                                        text: root.hasBattery ? root.batteryIcon : "\udb80\udcaf"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: (wrapSystemStatus.height < 75) ? 11 : 13
                                        color: root.hasBattery ? root.batteryColor : Theme.accent
                                        anchors.verticalCenter: parent.verticalCenter
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                    Text {
                                        text: root.hasBattery ? (root.batteryPct + "%") : String(root.extBatteryCount)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: (wrapSystemStatus.height < 75) ? 9 : 10
                                        color: Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                Text {
                                    anchors.right: parent.right
                                    anchors.rightMargin: 2
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\uf0da"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.accent
                                    opacity: (!root.isEditMode && batMouseHalf.containsMouse) ? 1.0 : 0.0
                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }

                                MouseArea {
                                    id: batMouseHalf
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: !root.isEditMode
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.previousView = "main";
                                        root.activeView = "battery";
                                    }
                                }
                            }

                            Rectangle {
                                anchors.right: parent.right
                                anchors.rightMargin: 2
                                anchors.verticalCenter: parent.verticalCenter
                                width: (wrapSystemStatus.height < 75) ? 36 : 42
                                height: (wrapSystemStatus.height < 75) ? 15 : 19
                                radius: 5
                                color: langHalfMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07)
                                Behavior on color { ColorAnimation { duration: 150 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 2
                                    Text {
                                        text: "\uf1ab"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: (wrapSystemStatus.height < 75) ? 9 : 10
                                        color: Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                    Text {
                                        text: I18n.locale
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: (wrapSystemStatus.height < 75) ? 8 : 9
                                        color: Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: langHalfMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    enabled: !root.isEditMode
                                    onClicked: I18n.toggleLocale()
                                }
                            }
                        }

                        // Área Inferior: Modos de Energia sempre visíveis no centro!
                        Item {
                            anchors.top: halfTopBar.bottom
                            anchors.bottom: parent.bottom
                            anchors.left: parent.left
                            anchors.right: parent.right

                            Row {
                                anchors.centerIn: parent
                                spacing: 8

                                // Eco
                                Rectangle {
                                    width: 36
                                    height: width
                                    radius: width / 2
                                    color: (root.powerProfile === 0)
                                        ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.25)
                                        : (ecoHalfMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                    border.width: (root.powerProfile === 0) ? 1.5 : 0
                                    border.color: Theme.reboot
                                    scale: ecoHalfMouse.containsMouse ? 1.08 : 1.0
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰌪"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        color: (root.powerProfile === 0) ? Theme.reboot : (ecoHalfMouse.containsMouse ? Theme.fg : Theme.muted)
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: ecoHalfMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.powerProfile = 0;
                                            actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "0"];
                                            actionProc.startDetached();
                                        }
                                    }
                                }

                                // Balanced
                                Rectangle {
                                    width: 36
                                    height: width
                                    radius: width / 2
                                    color: (root.powerProfile === 1)
                                        ? Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.25)
                                        : (balHalfMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                    border.width: (root.powerProfile === 1) ? 1.5 : 0
                                    border.color: Theme.lock
                                    scale: balHalfMouse.containsMouse ? 1.08 : 1.0
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "\uf24e"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        color: (root.powerProfile === 1) ? Theme.lock : (balHalfMouse.containsMouse ? Theme.fg : Theme.muted)
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: balHalfMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.powerProfile = 1;
                                            actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "1"];
                                            actionProc.startDetached();
                                        }
                                    }
                                }

                                // Performance
                                Rectangle {
                                    width: 36
                                    height: width
                                    radius: width / 2
                                    color: (root.powerProfile === 2)
                                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.25)
                                        : (perfHalfMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                    border.width: (root.powerProfile === 2) ? 1.5 : 0
                                    border.color: Theme.powerOff
                                    scale: perfHalfMouse.containsMouse ? 1.08 : 1.0
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                    Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰓅"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 16
                                        color: (root.powerProfile === 2) ? Theme.powerOff : (perfHalfMouse.containsMouse ? Theme.fg : Theme.muted)
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }

                                    MouseArea {
                                        id: perfHalfMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        enabled: !root.isEditMode
                                        onClicked: {
                                            root.powerProfile = 2;
                                            actionProc.command = [Theme.binDir + "/qs-control", "set-power-profile", "2"];
                                            actionProc.startDetached();
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ==============================================================
            // MÓDULO 5: CONTROLE DE ENERGIA (Desligar, Reiniciar, Sair)
            // ==============================================================
            Item {
                id: wrapPowerButtons
                readonly property string modId: "power_buttons"
                visible: !root.isQuickSettingsExpanded || root.isEditMode
                width: root.getComputedWidth(modId)
                height: root.getComputedHeight(modId)
                x: root.activeDragModule === modId ? dragX : root.getComputedX(modId)
                y: root.activeDragModule === modId ? dragY : root.getComputedY(modId)
                z: root.activeDragModule === modId ? 30 : 1
                scale: root.activeDragModule === modId ? 1.02 : 1.0

                property real dragX: 0
                property real dragY: 0
                property real dragStartX: 0
                property real dragStartY: 0

                Behavior on x { enabled: root.activeDragModule !== wrapPowerButtons.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on y { enabled: root.activeDragModule !== wrapPowerButtons.modId; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                Behavior on scale { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                MouseArea {
                    anchors.fill: parent
                    enabled: root.isEditMode
                    visible: root.isEditMode
                    cursorShape: Qt.SizeAllCursor
                    z: 20
                    onPressed: mouse => root.handleDragStart(wrapPowerButtons.modId, wrapPowerButtons, mouse)
                    onPositionChanged: mouse => root.handleDragMove(wrapPowerButtons.modId, wrapPowerButtons, mouse)
                    onReleased: root.handleDragEnd()
                }

                // Semi-borda arredondada no canto superior direito
                Item {
                    id: pwrResizeCorner
                    width: 30; height: 30
                    anchors.top: parent.top; anchors.right: parent.right
                    z: 25
                    visible: root.isEditMode || pwrCornerHover.hovered

                    Canvas {
                        id: pwrCornerCanvas
                        anchors.fill: parent
                        renderTarget: Canvas.Image
                        antialiasing: true
                        onPaint: {
                            if (!visible) return;
                            let ctx = getContext("2d");
                            ctx.clearRect(0, 0, width, height);
                            ctx.strokeStyle = Theme.accent;
                            ctx.lineWidth = 3.5;
                            ctx.lineCap = "round";
                            ctx.lineJoin = "round";
                            ctx.beginPath();
                            ctx.moveTo(width - 20, 2.5);
                            ctx.arcTo(width - 2.5, 2.5, width - 2.5, 20, 11);
                            ctx.lineTo(width - 2.5, 20);
                            ctx.stroke();
                        }
                        Connections {
                            target: Theme
                            function onAccentChanged() { pwrCornerCanvas.requestPaint(); }
                        }
                    }

                    HoverHandler { id: pwrCornerHover }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.SizeFDiagCursor
                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                        property real startX: 0
                        property real startY: 0
                        property real accX: 0
                        property real accY: 0
                        property bool isDraggingResize: false
                        onPressed: mouse => { startX = mouse.x; startY = mouse.y; accX = 0; accY = 0; isDraggingResize = true; }
                        onPositionChanged: mouse => {
                            if (isDraggingResize) {
                                accX = mouse.x - startX;
                                accY = mouse.y - startY;
                                root.handleResizeDrag(wrapPowerButtons.modId, accX, accY);
                            }
                        }
                        onReleased: {
                            isDraggingResize = false;
                            if (Math.abs(accX) >= 6 || Math.abs(accY) >= 6) {
                                CCLayout.save();
                            }
                        }
                        onClicked: mouse => {
                            if (Math.abs(accX) < 6 && Math.abs(accY) < 6) {
                                if (mouse.button === Qt.RightButton) {
                                    root.toggleModuleWidth(wrapPowerButtons.modId);
                                } else {
                                    root.toggleModuleSize(wrapPowerButtons.modId);
                                }
                            }
                        }
                    }
                }

                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: pwrCardHover.hovered ? Theme.surfaceHover : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)
                    border.width: root.isEditMode ? 1.5 : 0
                    border.color: root.isEditMode ? Theme.accent : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }
                    HoverHandler { id: pwrCardHover }

                    // VISÃO 1: Grade 2x2 (Quando a altura for >= 90, ex.: ao lado dos controladores de Wi-Fi ou expandido)
                    // Visual 100% idêntico aos controladores de Wi-Fi: 4 botões circulares elegantes sem textos descritivos
                    Grid {
                        visible: wrapPowerButtons.height >= 90
                        columns: (wrapPowerButtons.width < 250) ? 2 : 4
                        spacing: 4
                        anchors.fill: parent
                        anchors.margins: 6

                        // 1. Desligar
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? ((parent.width - 4) / 2) : ((parent.width - 12) / 4)
                            height: (wrapPowerButtons.width < 250) ? 54 : parent.height
                            radius: 10
                            color: offHover.hovered ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            Rectangle {
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: offHover.hovered ? Theme.powerOff : Theme.surfaceHover
                                scale: offHover.hovered ? 1.08 : 1.0
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                                Text {
                                    anchors.centerIn: parent
                                    text: ""
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: offHover.hovered ? Theme.bg : Theme.fg
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }
                            HoverHandler { id: offHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "shutdown"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }

                        // 2. Reiniciar
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? ((parent.width - 4) / 2) : ((parent.width - 12) / 4)
                            height: (wrapPowerButtons.width < 250) ? 54 : parent.height
                            radius: 10
                            color: rebHover.hovered ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            Rectangle {
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: rebHover.hovered ? Theme.reboot : Theme.surfaceHover
                                scale: rebHover.hovered ? 1.08 : 1.0
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                                Text {
                                    anchors.centerIn: parent
                                    text: ""
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: rebHover.hovered ? Theme.bg : Theme.fg
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }
                            HoverHandler { id: rebHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "reboot"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }

                        // 3. Bloquear Tela
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? ((parent.width - 4) / 2) : ((parent.width - 12) / 4)
                            height: (wrapPowerButtons.width < 250) ? 54 : parent.height
                            radius: 10
                            color: lockHover.hovered ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            Rectangle {
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: lockHover.hovered ? Theme.lock : Theme.surfaceHover
                                scale: lockHover.hovered ? 1.08 : 1.0
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                                Text {
                                    anchors.centerIn: parent
                                    text: ""
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: lockHover.hovered ? Theme.bg : Theme.fg
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }
                            HoverHandler { id: lockHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "lock"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }

                        // 4. Sair da Sessão
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? ((parent.width - 4) / 2) : ((parent.width - 12) / 4)
                            height: (wrapPowerButtons.width < 250) ? 54 : parent.height
                            radius: 10
                            color: logHover.hovered ? Theme.surfaceHover : "transparent"
                            border.width: 0

                            Rectangle {
                                anchors.centerIn: parent
                                width: 36; height: 36; radius: 18
                                color: logHover.hovered ? Theme.logout : Theme.surfaceHover
                                scale: logHover.hovered ? 1.08 : 1.0
                                Behavior on color { ColorAnimation { duration: 150 } }
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                                Text {
                                    anchors.centerIn: parent
                                    text: ""
                                    font.family: "JetBrainsMono Nerd Font"; font.pixelSize: 16
                                    color: logHover.hovered ? Theme.bg : Theme.fg
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }
                            HoverHandler { id: logHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "logout"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }
                    }

                    // VISÃO 2: Linha Compacta / Padrão (Altura 46: 4 botões circulares elegantes, sem textos)
                    Row {
                        visible: wrapPowerButtons.height < 90
                        anchors.centerIn: parent
                        spacing: (wrapPowerButtons.width < 250) ? 8 : 20

                        // 1. Desligar
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? 32 : 36
                            height: width
                            radius: width / 2
                            color: btnOffHover.hovered ? Theme.powerOff : Theme.surfaceHover
                            scale: btnOffHover.hovered ? 1.08 : 1.0
                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                            Text {
                                anchors.centerIn: parent
                                text: ""
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: (wrapPowerButtons.width < 250) ? 14 : 16
                                color: btnOffHover.hovered ? Theme.bg : Theme.fg
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                            HoverHandler { id: btnOffHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "shutdown"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }

                        // 2. Reiniciar
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? 32 : 36
                            height: width
                            radius: width / 2
                            color: btnRebHover.hovered ? Theme.reboot : Theme.surfaceHover
                            scale: btnRebHover.hovered ? 1.08 : 1.0
                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                            Text {
                                anchors.centerIn: parent
                                text: ""
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: (wrapPowerButtons.width < 250) ? 14 : 16
                                color: btnRebHover.hovered ? Theme.bg : Theme.fg
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                            HoverHandler { id: btnRebHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "reboot"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }

                        // 3. Bloquear Tela
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? 32 : 36
                            height: width
                            radius: width / 2
                            color: btnLockHover.hovered ? Theme.lock : Theme.surfaceHover
                            scale: btnLockHover.hovered ? 1.08 : 1.0
                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                            Text {
                                anchors.centerIn: parent
                                text: ""
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: (wrapPowerButtons.width < 250) ? 14 : 16
                                color: btnLockHover.hovered ? Theme.bg : Theme.fg
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                            HoverHandler { id: btnLockHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "lock"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }

                        // 4. Sair da Sessão
                        Rectangle {
                            width: (wrapPowerButtons.width < 250) ? 32 : 36
                            height: width
                            radius: width / 2
                            color: btnLogHover.hovered ? Theme.logout : Theme.surfaceHover
                            scale: btnLogHover.hovered ? 1.08 : 1.0
                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutBack } }
                            Text {
                                anchors.centerIn: parent
                                text: ""
                                font.family: "JetBrainsMono Nerd Font"; font.pixelSize: (wrapPowerButtons.width < 250) ? 14 : 16
                                color: btnLogHover.hovered ? Theme.bg : Theme.fg
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }
                            HoverHandler { id: btnLogHover }
                            TapHandler {
                                enabled: !root.isEditMode
                                onTapped: {
                                    actionProc.command = [Theme.binDir + "/qs-session", "logout"];
                                    actionProc.running = true;
                                    root.closeDelayTimer.restart();
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 3. AVISO DE CLIQUE COM BOTÃO DIREITO (Feedback Não-Intrusivo)
        // ----------------------------------------------------------
        Rectangle {
            anchors.top: modulesContainer.bottom
            anchors.topMargin: 8
            width: parent.width
            height: root.showNotice ? 26 : 0
            radius: 8
            color: Theme.surfaceHover
            clip: true
            opacity: root.showNotice ? 1.0 : 0.0

            Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

            Row {
                anchors.centerIn: parent
                spacing: 6

                Text {
                    text: "󰌨"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: root.activeSubmenuNotice + ": " + I18n.t("submenuPending")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    color: Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }

    // ----------------------------------------------------------
    // 4. SUBMENU MODULAR DE WI-FI (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: wifiLoader
        anchors.fill: parent
        active: root.activeView === "wifi" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "wifi" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("WifiScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: wifiLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 5. SUBMENU MODULAR DE BLUETOOTH (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: btLoader
        anchors.fill: parent
        active: root.activeView === "bluetooth" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "bluetooth" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("BluetoothScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && item.btPowered !== undefined) {
                item.btPowered = root.btOn;
            }
            if (item && root.activeView === "bluetooth") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: btLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
        function onBtPoweredChanged() {
            if (btLoader.item && root.btOn !== btLoader.item.btPowered) {
                root.btOn = btLoader.item.btPowered;
            }
        }
        function onConnectedDeviceChanged() {
            if (btLoader.item) {
                root.btConnectedDevice = btLoader.item.connectedDevice;
            }
        }
    }

    // ----------------------------------------------------------
    // 6. SUBMENU MODULAR DE TEMA (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: themeLoader
        anchors.fill: parent
        active: root.activeView === "theme" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "theme" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("ThemeScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: themeLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 7. SUBMENU MODULAR DE ÁUDIO (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: audioLoader
        anchors.fill: parent
        active: root.activeView === "audio" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "audio" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("AudioScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: audioLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 8. SUBMENU MODULAR DE MONITORES / DISPLAYS (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: displayLoader
        anchors.fill: parent
        active: root.activeView === "display" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "display" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("DisplayScreen.qml")
        showBackButton: true
        onBackRequested: {
            root.activeView = "main";
            root.refreshDisplayStatus();
        }
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: displayLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() {
            root.activeView = "main";
            root.refreshDisplayStatus();
        }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 9. SUBMENU MODULAR DE WIDGETS DO DESKTOP (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: widgetsLoader
        anchors.fill: parent
        active: root.activeView === "widgets" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "widgets" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("WidgetsScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: widgetsLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
        function onDepthClockRequested() { root.activeView = "depthClock"; }
    }

    // ----------------------------------------------------------
    // 9.1. SUBMENU MODULAR DE RELÓGIO COM PROFUNDIDADE (Regra 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: depthClockLoader
        anchors.fill: parent
        active: root.activeView === "depthClock" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "depthClock" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("DepthClockScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "widgets"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView === "depthClock") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: depthClockLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "widgets"; }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 10. SUBMENU MODULAR DE CAPTURA DE TELA (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: screenshotLoader
        anchors.fill: parent
        active: root.activeView === "screenshot" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "screenshot" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("ScreenshotScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = (root.previousView === "capture" ? "capture" : "main")
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: screenshotLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = (root.previousView === "capture" ? "capture" : "main"); }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 11. SUBMENU MODULAR DE GRAVAÇÃO DE TELA (Isolado via ErrorBoundary - Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: recordLoader
        anchors.fill: parent
        active: root.activeView === "record" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "record" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("RecordScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = (root.previousView === "capture" ? "capture" : "main")
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: recordLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = (root.previousView === "capture" ? "capture" : "main"); }
        function onCloseRequested() { root.closeRequested(); }
    }

    // ----------------------------------------------------------
    // 12. SUBMENU MODULAR DE SELEÇÃO DE CAPTURA (PrintScreen: Foto vs Vídeo)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: captureLoader
        anchors.fill: parent
        active: root.activeView === "capture" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "capture" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("CaptureSelectScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: captureLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
        function onScreenshotSelected() {
            root.previousView = "capture";
            root.activeView = "screenshot";
        }
        function onRecordSelected() {
            root.previousView = "capture";
            root.activeView = "record";
        }
    }

    // ----------------------------------------------------------
    // 13. SUBMENU MODULAR DE BIOMETRIA / IMPRESSÃO DIGITAL (Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: fingerprintLoader
        anchors.fill: parent
        active: root.activeView === "fingerprint" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "fingerprint" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("FingerprintScreen.qml")
        showBackButton: true
        onBackRequested: {
            root.activeView = "main";
            root.refreshFingerprintStatus();
        }
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: fingerprintLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() {
            root.activeView = "main";
            root.refreshFingerprintStatus();
        }
        function onCloseRequested() { root.closeRequested(); }
        function onEnrolledChanged(cnt) { root.fingerprintCount = cnt; }
    }

    // ----------------------------------------------------------
    // 14. SUBMENU MODULAR DE MONITOR DE BATERIA DE DISPOSITIVOS (Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: batteryLoader
        anchors.fill: parent
        active: root.activeView === "battery" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "battery" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("BatteryMonitorScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "main"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: batteryLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "main"; }
        function onCloseRequested() { root.closeRequested(); }
        function onOpenTelemetryRequested() { root.activeView = "batteryTelemetry"; }
    }

    // ----------------------------------------------------------
    // 15. SUBMENU DE TELEMETRIA AO VIVO DA BATERIA DO LAPTOP (Regras 1 e 4)
    // ----------------------------------------------------------
    ErrorBoundary {
        id: batteryTelemetryLoader
        anchors.fill: parent
        active: root.activeView === "batteryTelemetry" || opacity > 0.01
        visible: opacity > 0.01
        opacity: root.activeView === "batteryTelemetry" ? 1.0 : 0.0
        sourceFile: Qt.resolvedUrl("BatteryTelemetryScreen.qml")
        showBackButton: true
        onBackRequested: root.activeView = "battery"
        onErrorCloseRequested: root.closeRequested()

        Behavior on opacity {
            NumberAnimation { duration: 200; easing.type: Easing.OutCubic }
        }

        onItemChanged: {
            if (item && root.activeView !== "main") {
                Qt.callLater(() => root.focusActiveSubmenu());
            }
        }
    }

    Connections {
        target: batteryTelemetryLoader.item
        ignoreUnknownSignals: true
        function onBackRequested() { root.activeView = "battery"; }
        function onCloseRequested() { root.closeRequested(); }
    }
}
