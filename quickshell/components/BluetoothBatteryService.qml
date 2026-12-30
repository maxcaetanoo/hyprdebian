import QtQuick
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    // Cache persistente centralizado (Regra 6)
    readonly property string cachePath: Theme.cacheDir + "/battery_monitor_state.json"

    // Mapa de estados por dispositivo:
    // { "<id>": { lastTier, lastBattery, lastCharging, lastFull, name, kind } }
    // lastTier: 0 (>20%), 1 (<=20%), 2 (<=15%), 3 (<=10%)
    property var deviceStates: ({})
    property var lastSnapshot: ({ system: null, devices: [], count: 0 })
    property bool initialPollDone: false

    // Processo nativo em C (~/.local/bin/qs-battery devices)
    Process {
        id: allBatteryProc
        command: [Theme.binDir + "/qs-battery", "devices"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.processUnifiedData(parsed);
                } catch (e) {
                    // ignore malformed output
                }
            }
        }
    }

    // Carrega o cache salvo ao iniciar
    Process {
        id: cacheLoader
        command: ["cat", root.cachePath]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed && typeof parsed === "object") {
                        root.deviceStates = parsed;
                    }
                } catch (e) {
                    // ignore malformed cache
                }
            }
        }
        onExited: {
            root.checkNow();
        }
    }

    Process {
        id: cacheSaver
    }

    function saveStateCache(): void {
        let jsonStr = JSON.stringify(root.deviceStates);
        let escaped = jsonStr.replace(/'/g, "'\\''");
        cacheSaver.command = [
            "sh", "-c",
            "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + escaped + "' > '" + root.cachePath + "'"
        ];
        cacheSaver.running = true;
    }

    // Timer de monitoramento em segundo plano (pausa no Modo Jogo)
    Timer {
        id: pollTimer
        interval: 5000
        repeat: true
        running: !WidgetManager.gameModeEnabled
        triggeredOnStart: false
        onTriggered: {
            root.checkNow();
        }
    }

    function checkNow(): void {
        if (!allBatteryProc.running) {
            allBatteryProc.running = true;
        }
    }

    function isAudioDevice(dev): bool {
        if (!dev) return false;
        let kind = (dev.kind || "").toLowerCase();
        if (kind === "audio") return true;
        let icon = (dev.icon || "").toLowerCase();
        let name = (dev.name || "").toLowerCase();
        return icon.includes("audio") || icon.includes("headset") || icon.includes("headphone")
            || name.includes("fone") || name.includes("earbud") || name.includes("headphone")
            || name.includes("headset") || name.includes("buds") || name.includes("bass")
            || name.includes("ep10") || name.includes("airpod");
    }

    function sendChargingNotification(dev, isFull: bool): void {
        let isSystem = (dev.id === "system");
        let title = isSystem
            ? I18n.t("notebookBattery")
            : ((dev.name && dev.name.length > 0) ? dev.name : I18n.t("battery"));
        let pct = Math.max(0, Math.min(100, parseInt(dev.percent, 10) || 0));
        let msg = isFull
            ? (pct >= 100 ? I18n.t("batteryFullyCharged") : I18n.t("batteryChargedPct").replace("%1", String(pct)))
            : I18n.t("batteryChargingNow").replace("%1", String(pct));
        let appTag = isSystem ? "Battery" : (dev.source === "bluetooth" ? "Bluetooth" : "Battery");

        Quickshell.execDetached([
            "notify-send",
            "-u", "normal",
            "-a", appTag,
            "-i", "battery-good",
            title,
            msg
        ]);
    }

    function sendLowBatteryNotification(dev, level: int): void {
        let isSystem = (dev.id === "system");
        let isAudio = !isSystem && root.isAudioDevice(dev);
        let title = isSystem
            ? I18n.t("notebookBattery")
            : ((dev.name && dev.name.length > 0) ? dev.name : I18n.t("bluetooth"));
        let msg = "";
        let urgency = "normal";
        let icon = "battery-caution";

        if (level === 20) {
            msg = isSystem
                ? I18n.t("batteryAlert20System")
                : (isAudio ? I18n.t("btBatteryAlert20") : I18n.t("btBatteryAlert20Generic"));
            urgency = "normal";
            icon = "battery-caution";
        } else if (level === 15) {
            msg = isSystem
                ? I18n.t("batteryAlert15System")
                : (isAudio ? I18n.t("btBatteryAlert15") : I18n.t("btBatteryAlert15Generic"));
            urgency = "normal";
            icon = "battery-low";
        } else if (level <= 10) {
            msg = isSystem
                ? I18n.t("batteryAlert10System")
                : (isAudio ? I18n.t("btBatteryAlert10") : I18n.t("btBatteryAlert10Generic"));
            urgency = "critical";
            icon = "battery-empty";
        }

        let appTag = isSystem ? "Battery" : (dev.source === "bluetooth" ? "Bluetooth" : "Battery");

        Quickshell.execDetached([
            "notify-send",
            "-u", urgency,
            "-a", appTag,
            "-i", icon,
            title,
            msg
        ]);
    }

    function normalizeEntries(data): var {
        let list = [];
        if (!data || typeof data !== "object") return list;

        if (data.system && data.system.hasBattery !== false) {
            list.push({
                id: "system",
                source: "system",
                kind: "laptop",
                icon: "computer",
                name: I18n.t("notebookBattery"),
                percent: Number(data.system.percent),
                charging: Boolean(data.system.charging),
                full: Boolean(data.system.full),
                ac: Boolean(data.system.ac),
                connected: true
            });
        }

        if (Array.isArray(data.devices)) {
            for (let i = 0; i < data.devices.length; i++) {
                let d = data.devices[i];
                if (!d || d.connected === false) continue;
                let devId = d.id || (d.mac ? ("bt:" + d.mac) : "");
                if (!devId) continue;
                let pct = (d.percent !== undefined) ? Number(d.percent) : Number(d.battery);
                list.push({
                    id: devId,
                    mac: d.mac || "",
                    source: d.source || "bluetooth",
                    kind: d.kind || "peripheral",
                    icon: d.icon || "battery",
                    name: d.name || devId,
                    percent: pct,
                    charging: Boolean(d.charging),
                    full: Boolean(d.full),
                    connected: true
                });
            }
        }
        return list;
    }

    function processUnifiedData(data): void {
        root.lastSnapshot = data;
        let entries = root.normalizeEntries(data);
        if (entries.length === 0 && !root.initialPollDone) {
            root.initialPollDone = true;
            return;
        }

        let nextStates = Object.assign({}, root.deviceStates);
        let activeIds = {};
        let stateChanged = false;

        for (let i = 0; i < entries.length; i++) {
            let dev = entries[i];
            let battery = dev.percent;
            if (isNaN(battery) || battery < 0 || battery > 100) continue;

            activeIds[dev.id] = true;
            let isCharging = Boolean(dev.charging);
            let isFull = Boolean(dev.full);

            let prevEntry = nextStates[dev.id];
            // Migração suave de chaves antigas por MAC puro (compatibilidade com bt_battery_state)
            if (!prevEntry && dev.mac && nextStates[dev.mac]) {
                prevEntry = nextStates[dev.mac];
                delete nextStates[dev.mac];
                stateChanged = true;
            }

            let isNew = !prevEntry;
            if (isNew) stateChanged = true;

            let state = prevEntry ? Object.assign({}, prevEntry) : {
                lastTier: 0,
                lastBattery: battery,
                lastCharging: root.initialPollDone ? false : isCharging,
                lastFull: root.initialPollDone ? false : isFull,
                name: dev.name,
                kind: dev.kind
            };

            if (dev.name && state.name !== dev.name) {
                state.name = dev.name;
                stateChanged = true;
            }
            if (dev.kind && state.kind !== dev.kind) {
                state.kind = dev.kind;
                stateChanged = true;
            }

            let prevBattery = (typeof state.lastBattery === "number") ? state.lastBattery : battery;
            let prevCharging = Boolean(state.lastCharging);
            let prevFull = Boolean(state.lastFull);

            // 1. Notificação de início de carregamento e de carga completa (todos os dispositivos)
            if (!prevCharging && isCharging) {
                root.sendChargingNotification(dev, false);
                state.lastCharging = true;
                state.lastFull = false;
                stateChanged = true;
            } else if (!prevFull && isFull && (prevCharging || (!isNew && prevBattery < 100))) {
                root.sendChargingNotification(dev, true);
                state.lastCharging = isCharging;
                state.lastFull = true;
                stateChanged = true;
            } else if (state.lastCharging !== isCharging || state.lastFull !== isFull) {
                state.lastCharging = isCharging;
                state.lastFull = isFull;
                stateChanged = true;
            }

            // 2. Condição de rearme imediato (recarga acima dos limiares ou troca de fone Bluetooth)
            if (battery > 20 || (!isSystemId(dev.id) && battery > prevBattery && prevBattery < 20)) {
                if (state.lastTier !== 0) {
                    state.lastTier = 0;
                    stateChanged = true;
                }
            } else if (battery > 15 && state.lastTier >= 2) {
                state.lastTier = 1;
                stateChanged = true;
            } else if (battery > 10 && state.lastTier >= 3) {
                state.lastTier = 2;
                stateChanged = true;
            }

            // 3. Alertas de descarregamento (20%, 15%, 10%) apenas quando não está carregando
            if (!isCharging && !isFull) {
                if (battery <= 10) {
                    if (state.lastTier < 3) {
                        state.lastTier = 3;
                        stateChanged = true;
                        root.sendLowBatteryNotification(dev, 10);
                    }
                } else if (battery <= 15) {
                    if (state.lastTier < 2) {
                        state.lastTier = 2;
                        stateChanged = true;
                        root.sendLowBatteryNotification(dev, 15);
                    }
                } else if (battery <= 20) {
                    if (state.lastTier < 1) {
                        state.lastTier = 1;
                        stateChanged = true;
                        root.sendLowBatteryNotification(dev, 20);
                    }
                }
            }

            if (state.lastBattery !== battery) {
                state.lastBattery = battery;
                stateChanged = true;
            }

            nextStates[dev.id] = state;
        }

        for (let key in nextStates) {
            if (!activeIds[key]) {
                delete nextStates[key];
                stateChanged = true;
            }
        }

        root.initialPollDone = true;
        root.deviceStates = nextStates;
        if (stateChanged) {
            root.saveStateCache();
        }
    }

    function isSystemId(id: string): bool {
        return id === "system";
    }

    function getAlertStates(): var {
        return root.deviceStates;
    }

    function getDevicesSnapshot(): var {
        return root.lastSnapshot;
    }

    function simulateBattery(mac: string, level: int): void {
        root.initialPollDone = true;
        root.processUnifiedData({
            devices: [{
                id: "bt:" + mac,
                mac: mac,
                source: "bluetooth",
                kind: "audio",
                name: "Baseus Bass EP10 NC",
                icon: "audio-headset",
                percent: level,
                charging: false,
                full: false,
                connected: true
            }]
        });
    }

    function simulateDeviceEvent(devId: string, name: string, kind: string, percent: int, charging: bool, full: bool): void {
        root.initialPollDone = true;
        if (devId === "system") {
            root.processUnifiedData({
                system: {
                    id: "system",
                    hasBattery: true,
                    percent: percent,
                    charging: charging,
                    full: full,
                    ac: charging || full
                },
                devices: Array.isArray(root.lastSnapshot.devices) ? root.lastSnapshot.devices : []
            });
            return;
        }

        root.processUnifiedData({
            system: root.lastSnapshot.system || null,
            devices: [{
                id: devId,
                mac: devId.startsWith("bt:") ? devId.slice(3) : "",
                source: devId.startsWith("bt:") ? "bluetooth" : "hid",
                kind: kind || "peripheral",
                name: name || devId,
                icon: "battery",
                percent: percent,
                charging: charging,
                full: full,
                connected: true
            }]
        });
    }

    Component.onCompleted: {
        cacheLoader.running = true;
    }
}
