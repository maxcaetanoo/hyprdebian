import QtQuick
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    // Cache persistente em ~/.cache/quickshell/bt_battery_state.json
    readonly property string cachePath: Theme.cacheDir + "/bt_battery_state.json"

    // Mapa de estados de alerta por MAC: { "MAC": { lastTier: 0, lastBattery: 100, name: "Nome" } }
    // lastTier:
    //   0 = Normal (> 20%), pronto para alertar em 20%
    //   1 = Alertado em 20% (não repete enquanto <= 20% e > 15%)
    //   2 = Alertado em 15% (não repete enquanto <= 15% e > 10%)
    //   3 = Alertado em 10% (crítico, não repete enquanto <= 10%)
    property var deviceStates: ({})

    // Processo assíncrono em C backend (~/.local/bin/qs-bluetooth battery)
    Process {
        id: btBatteryProc
        command: [Theme.binDir + "/qs-bluetooth", "battery"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
                    try {
                        let parsed = JSON.parse(trimmed);
                        root.processBatteryData(parsed);
                    } catch (e) {
                        // ignore malformed output
                    }
                }
            }
        }
    }

    // Processo para carregar o cache de estados ao inicializar
    Process {
        id: cacheLoader
        command: ["cat", root.cachePath]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length > 0) {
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
        }
        onExited: {
            root.checkNow();
        }
    }

    // Processo assíncrono para persistir o cache de estados
    Process {
        id: cacheSaver
    }

    function saveStateCache(): void {
        let jsonStr = JSON.stringify(root.deviceStates);
        // Usa escape seguro para shell
        let escaped = jsonStr.replace(/'/g, "'\\''");
        cacheSaver.command = ["sh", "-c", "mkdir -p '" + Theme.cacheDir + "' && printf '%s' '" + escaped + "' > " + root.cachePath];
        cacheSaver.running = true;
    }

    // Timer de monitoramento contínuo em segundo plano (pausa no Modo Jogo para economizar CPU/DBus)
    Timer {
        id: pollTimer
        interval: 10000
        repeat: true
        running: !WidgetManager.gameModeEnabled
        triggeredOnStart: false
        onTriggered: {
            root.checkNow();
        }
    }

    function checkNow(): void {
        if (!btBatteryProc.running) {
            btBatteryProc.running = true;
        }
    }

    function isAudioDevice(dev): bool {
        if (!dev) return false;
        let icon = (dev.icon || "").toLowerCase();
        let name = (dev.name || "").toLowerCase();
        return icon.includes("audio") || icon.includes("headset") || icon.includes("headphone")
            || name.includes("fone") || name.includes("earbud") || name.includes("headphone")
            || name.includes("headset") || name.includes("buds") || name.includes("bass")
            || name.includes("ep10") || name.includes("airpod");
    }

    function sendNotification(mac: string, name: string, level: int, isAudio: bool): void {
        let title = (name && name.length > 0) ? name : I18n.t("bluetooth");
        let msg = "";
        let urgency = "normal";
        let icon = "battery-caution";

        if (level === 20) {
            msg = isAudio ? I18n.t("btBatteryAlert20") : I18n.t("btBatteryAlert20Generic");
            urgency = "normal";
            icon = "battery-caution";
        } else if (level === 15) {
            msg = isAudio ? I18n.t("btBatteryAlert15") : I18n.t("btBatteryAlert15Generic");
            urgency = "normal";
            icon = "battery-low";
        } else if (level <= 10) {
            msg = isAudio ? I18n.t("btBatteryAlert10") : I18n.t("btBatteryAlert10Generic");
            urgency = "critical";
            icon = "battery-empty";
        }

        Quickshell.execDetached([
            "notify-send",
            "-u", urgency,
            "-a", "Bluetooth",
            "-i", icon,
            title,
            msg
        ]);
    }

    function processBatteryData(data): void {
        if (!data || !data.devices || !Array.isArray(data.devices)) return;

        let nextStates = Object.assign({}, root.deviceStates);
        let currentMacs = {};
        let stateChanged = false;

        for (let i = 0; i < data.devices.length; i++) {
            let dev = data.devices[i];
            if (!dev || !dev.mac || dev.connected !== true) continue;

            let mac = dev.mac;
            currentMacs[mac] = true;
            let battery = Number(dev.battery);
            if (isNaN(battery) || battery < 0 || battery > 100) continue;

            let isAudio = root.isAudioDevice(dev);
            let isNew = !nextStates[mac];
            if (isNew) stateChanged = true;
            let state = nextStates[mac] ? Object.assign({}, nextStates[mac]) : {
                lastTier: 0,
                lastBattery: battery,
                name: dev.name || mac
            };

            if (dev.name && dev.name.length > 0) {
                state.name = dev.name;
            }

            let prevBattery = (typeof state.lastBattery === "number") ? state.lastBattery : battery;

            // 1. CONDIÇÃO DE REARME IMEDIATO (TROCA DE FONE OU RECARGA):
            // Se a bateria estava em <= 20% (ou com alerta ativo) e passou a ficar acima de 20% (> 20%),
            // ou se subiu em relação à leitura anterior quando estava abaixo de 20% (ex.: de 15% para 20%),
            // reconhece imediatamente a troca de fone e rearma lastTier = 0 para alertar os 20% novamente no segundo fone.
            if (battery > 20 || (battery > prevBattery && prevBattery < 20)) {
                if (state.lastTier !== 0) {
                    state.lastTier = 0;
                    stateChanged = true;
                }
            } else if (battery > 15 && state.lastTier >= 2) {
                state.lastTier = 1; // Rearma alertas de 15% e 10%
                stateChanged = true;
            } else if (battery > 10 && state.lastTier >= 3) {
                state.lastTier = 2; // Rearma alerta crítico de 10%
                stateChanged = true;
            }

            // 2. DISPARO DOS NÍVEIS DE ALERTA (PROGRESSÃO ESTREITA SEM REPETIÇÃO):
            // Nível Crítico (Tier 3): <= 10%
            if (battery <= 10) {
                if (state.lastTier < 3) {
                    state.lastTier = 3;
                    stateChanged = true;
                    root.sendNotification(mac, state.name, 10, isAudio);
                }
            }
            // Nível Fraco (Tier 2): <= 15%
            else if (battery <= 15) {
                if (state.lastTier < 2) {
                    state.lastTier = 2;
                    stateChanged = true;
                    root.sendNotification(mac, state.name, 15, isAudio);
                }
            }
            // Nível Alerta Inicial (Tier 1): <= 20%
            else if (battery <= 20) {
                if (state.lastTier < 1) {
                    state.lastTier = 1;
                    stateChanged = true;
                    root.sendNotification(mac, state.name, 20, isAudio);
                }
            }

            if (state.lastBattery !== battery) {
                state.lastBattery = battery;
                stateChanged = true;
            }

            nextStates[mac] = state;
        }

        // Remove dispositivos desconectados do mapa ativo
        for (let m in nextStates) {
            if (!currentMacs[m]) {
                delete nextStates[m];
                stateChanged = true;
            }
        }

        root.deviceStates = nextStates;
        if (stateChanged) {
            root.saveStateCache();
        }
    }

    function getAlertStates(): var {
        return root.deviceStates;
    }

    function simulateBattery(mac: string, level: int): void {
        let fakeDev = {
            mac: mac,
            name: "Baseus Bass EP10 NC",
            battery: level,
            connected: true,
            icon: "audio-headset"
        };
        root.processBatteryData({ devices: [fakeDev] });
    }

    Component.onCompleted: {
        cacheLoader.running = true;
    }
}
