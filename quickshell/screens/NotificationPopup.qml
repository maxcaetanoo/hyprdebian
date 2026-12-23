import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import Quickshell.Services.Notifications
import ".."
import "../i18n"
import "../components"

Scope {
    id: notifWindow

    // Monitor em foco atual: notificações sempre abrem (e se movem) para a tela em foco
    property string focusedMonitorName: {
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
            return Hyprland.focusedMonitor.name;
        }
        return (Quickshell.screens && Quickshell.screens.length > 0 && Quickshell.screens[0])
            ? Quickshell.screens[0].name
            : "";
    }

    // Rastreamento de chegada por notificação (preserva tempo restante real ao mover entre telas)
    property var notifArrivalTimes: ({})
    property bool hasActiveCardDelegate: false

    // Regra Twingate: re-alerta atualizações da notificação de autenticação (botão Authenticate) como nova notificação urgente
    property var forcedUrgentKeys: ({})
    property var twingateLastState: ({})
    property var watchedTwingateKeys: ({})
    property var pendingTwingateQueue: []

    signal dismissAllAnimatedRequested()
    signal twingatePopupUpdated(string key)

    function registerNotifArrival(notif): void {
        if (!notif) return;
        let key = String(notif.id !== undefined ? notif.id : notif);
        let next = Object.assign({}, notifWindow.notifArrivalTimes || {});
        next[key] = Date.now();
        notifWindow.notifArrivalTimes = next;
    }

    function ensureNotifArrival(notif): void {
        if (!notif) return;
        let key = String(notif.id !== undefined ? notif.id : notif);
        if (notifWindow.notifArrivalTimes && notifWindow.notifArrivalTimes[key]) return;
        notifWindow.registerNotifArrival(notif);
    }

    function getRemainingTimeout(notif, totalMs): int {
        if (!notif || totalMs <= 0) return totalMs;
        let key = String(notif.id !== undefined ? notif.id : notif);
        let started = (notifWindow.notifArrivalTimes && notifWindow.notifArrivalTimes[key])
            ? notifWindow.notifArrivalTimes[key]
            : 0;
        if (started <= 0) return totalMs;
        let elapsed = Date.now() - started;
        return Math.max(500, totalMs - elapsed);
    }

    function wasAlreadyDisplayed(notif): bool {
        if (!notif) return false;
        let key = String(notif.id !== undefined ? notif.id : notif);
        let started = (notifWindow.notifArrivalTimes && notifWindow.notifArrivalTimes[key])
            ? notifWindow.notifArrivalTimes[key]
            : 0;
        return started > 0 && (Date.now() - started) > 350;
    }

    Connections {
        target: Hyprland

        function onFocusedMonitorChanged() {
            if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name) {
                notifWindow.focusedMonitorName = Hyprland.focusedMonitor.name;
            }
        }

        function onRawEvent(event) {
            if (!event || event.name !== "focusedmon") return;
            let data = event.data || "";
            let monName = (data.split(",")[0] || "").trim();
            if (monName.length > 0) {
                notifWindow.focusedMonitorName = monName;
            }
        }
    }

    // Processo PipeWire assíncrono para reprodução de sons de alerta
    Process {
        id: soundProc
    }

    function runTimerAction(args) {
        NotificationHistory.runTimerAction(args);
    }

    // Controle de visibilidade dos popups sem descartar notificações vivas usadas pelo NotificationMenuScreen
    property var hiddenPopupKeys: ({})

    function notifKey(notif): string {
        if (!notif) return "";
        return String(notif.id !== undefined ? notif.id : notif);
    }

    function hidePopup(notif): void {
        let key = notifWindow.notifKey(notif);
        if (!key) return;
        let next = Object.assign({}, notifWindow.hiddenPopupKeys || {});
        next[key] = true;
        notifWindow.hiddenPopupKeys = next;
    }

    function unhidePopup(notif): void {
        let key = notifWindow.notifKey(notif);
        if (!key || !notifWindow.hiddenPopupKeys || !notifWindow.hiddenPopupKeys[key]) return;
        let next = Object.assign({}, notifWindow.hiddenPopupKeys);
        delete next[key];
        notifWindow.hiddenPopupKeys = next;
    }

    function isEffectiveCritical(notif): bool {
        if (!notif) return false;
        if (notif.urgency === NotificationUrgency.Critical || notif.urgency === 2 || String(notif.urgency).toLowerCase() === "critical") {
            return true;
        }
        let key = notifWindow.notifKey(notif);
        return Boolean(key && notifWindow.forcedUrgentKeys && notifWindow.forcedUrgentKeys[key]);
    }

    function setForcedUrgent(notif, enabled): void {
        let key = notifWindow.notifKey(notif);
        if (!key) return;
        let next = Object.assign({}, notifWindow.forcedUrgentKeys || {});
        if (enabled) {
            next[key] = true;
        } else {
            delete next[key];
        }
        notifWindow.forcedUrgentKeys = next;
    }

    function buildNotifSnapshot(notif): var {
        if (!notif) return null;
        return {
            "summary": notif.summary ? String(notif.summary).trim() : "",
            "body": notif.body ? String(notif.body).trim() : "",
            "urgency": (notif.urgency !== undefined) ? Number(notif.urgency) : 1,
            "actionsJson": JSON.stringify(NotificationHistory.extractActionsMeta(notif))
        };
    }

    Timer {
        id: twingateCoalesceTimer
        interval: 40
        repeat: false
        onTriggered: {
            notifWindow.processPendingTwingateUpdates();
        }
    }

    function scheduleTwingateUpdate(notif): void {
        if (!notif || !NotificationHistory.isTwingateNotification(notif)) return;
        let queue = notifWindow.pendingTwingateQueue ? notifWindow.pendingTwingateQueue.slice() : [];
        if (queue.indexOf(notif) === -1) {
            queue.push(notif);
            notifWindow.pendingTwingateQueue = queue;
        }
        twingateCoalesceTimer.restart();
    }

    function processPendingTwingateUpdates(): void {
        let queue = notifWindow.pendingTwingateQueue || [];
        notifWindow.pendingTwingateQueue = [];
        for (let i = 0; i < queue.length; i++) {
            let n = queue[i];
            if (!n || !NotificationHistory.isTwingateNotification(n)) continue;
            let key = notifWindow.notifKey(n);
            if (!key) continue;
            let prev = notifWindow.twingateLastState ? notifWindow.twingateLastState[key] : null;
            let curr = notifWindow.buildNotifSnapshot(n);
            let contentChanged = !prev
                || prev.summary !== curr.summary
                || prev.body !== curr.body
                || prev.urgency !== curr.urgency
                || prev.actionsJson !== curr.actionsJson;

            let isAuth = NotificationHistory.isTwingateAuthNotification(n);
            let isHidden = Boolean(notifWindow.hiddenPopupKeys && notifWindow.hiddenPopupKeys[key]);

            let nextStates = Object.assign({}, notifWindow.twingateLastState || {});
            nextStates[key] = curr;
            notifWindow.twingateLastState = nextStates;

            if (!isAuth) {
                if (!NotificationHistory.isCriticalNotification(n)) {
                    notifWindow.setForcedUrgent(n, false);
                }
                continue;
            }
            if (!contentChanged && !isHidden) continue;

            notifWindow.alertTwingateUpdate(n);
        }
    }

    function recordNotifToHistory(notif, forceUrgent): void {
        if (!notif) return;
        let hints = notif.hints || {};
        let incomingTimerId = hints["timer-id"] ? String(hints["timer-id"]).trim() : "";
        let incomingTimerName = hints["timer-name"] ? String(hints["timer-name"]).trim() : "";
        let isFinalTimer = NotificationHistory.isFinalTimerNotification(notif);
        let isAlarm = NotificationHistory.isAlarmNotification(notif);
        let incomingAlarmId = hints["alarm-id"] ? String(hints["alarm-id"]).trim() : "";
        let rawUrgency = (notif.urgency !== undefined) ? Number(notif.urgency) : 1;
        let effectiveUrgency = forceUrgent ? 2 : rawUrgency;
        let rawTimeout = (notif.expireTimeout !== undefined) ? Number(notif.expireTimeout) : -1;
        let willShowAsPopup = !NotificationHistory.isDndEnabled && !NotificationHistory.isMenuOpen && !WidgetManager.isScreenLocked;

        NotificationHistory.addNotification({
            appName: notif.appName,
            appIcon: notifWindow.resolveAppIcon(notif),
            desktopEntry: notif.desktopEntry,
            summary: notif.summary,
            body: notif.body,
            image: notifWindow.resolveAttachedImage(notif),
            urgency: effectiveUrgency,
            expireTimeout: rawTimeout,
            pendingPopup: willShowAsPopup,
            timerId: incomingTimerId,
            timerName: incomingTimerName,
            isFinalTimer: isFinalTimer,
            isAlarm: isAlarm,
            alarmId: incomingAlarmId,
            actions: NotificationHistory.extractActionsMeta(notif)
        }, notif);
    }

    function alertTwingateUpdate(notif): void {
        if (!notif) return;
        let key = notifWindow.notifKey(notif);
        notifWindow.setForcedUrgent(notif, true);
        notifWindow.recordNotifToHistory(notif, true);

        if (NotificationHistory.isDndEnabled) {
            notifWindow.hidePopup(notif);
            notif.tracked = true;
            return;
        }

        if (NotificationHistory.isMenuOpen) {
            notifWindow.checkAndPlaySound(notif);
            notifWindow.hidePopup(notif);
            notif.tracked = true;
            return;
        }

        notifWindow.unhidePopup(notif);
        notifWindow.registerNotifArrival(notif);
        notif.tracked = true;
        notifWindow.checkAndPlaySound(notif);
        if (key) {
            notifWindow.twingatePopupUpdated(key);
        }
    }

    function watchTwingateUpdates(notif): void {
        if (!notif || !NotificationHistory.isTwingateNotification(notif)) return;
        let key = notifWindow.notifKey(notif);
        if (!key) return;

        let nextStates = Object.assign({}, notifWindow.twingateLastState || {});
        nextStates[key] = notifWindow.buildNotifSnapshot(notif);
        notifWindow.twingateLastState = nextStates;

        if (notifWindow.watchedTwingateKeys && notifWindow.watchedTwingateKeys[key] === notif) {
            return;
        }
        let nextWatched = Object.assign({}, notifWindow.watchedTwingateKeys || {});
        nextWatched[key] = notif;
        notifWindow.watchedTwingateKeys = nextWatched;

        try {
            notif.summaryChanged.connect(() => {
                notifWindow.scheduleTwingateUpdate(notif);
            });
            notif.bodyChanged.connect(() => {
                notifWindow.scheduleTwingateUpdate(notif);
            });
            notif.urgencyChanged.connect(() => {
                notifWindow.scheduleTwingateUpdate(notif);
            });
            notif.actionsChanged.connect(() => {
                notifWindow.scheduleTwingateUpdate(notif);
            });
            notif.hintsChanged.connect(() => {
                notifWindow.scheduleTwingateUpdate(notif);
            });
            notif.expireTimeoutChanged.connect(() => {
                notifWindow.scheduleTwingateUpdate(notif);
            });
        } catch (e) {}
    }

    function cleanupNotifTracking(notif): void {
        let key = notifWindow.notifKey(notif);
        if (!key) return;
        if (notifWindow.hiddenPopupKeys && notifWindow.hiddenPopupKeys[key]) {
            let nextHidden = Object.assign({}, notifWindow.hiddenPopupKeys);
            delete nextHidden[key];
            notifWindow.hiddenPopupKeys = nextHidden;
        }
        if (notifWindow.notifArrivalTimes && notifWindow.notifArrivalTimes[key]) {
            let nextTimes = Object.assign({}, notifWindow.notifArrivalTimes);
            delete nextTimes[key];
            notifWindow.notifArrivalTimes = nextTimes;
        }
        if (notifWindow.forcedUrgentKeys && notifWindow.forcedUrgentKeys[key]) {
            notifWindow.setForcedUrgent(notif, false);
        }
        if (notifWindow.twingateLastState && notifWindow.twingateLastState[key]) {
            let nextStates = Object.assign({}, notifWindow.twingateLastState);
            delete nextStates[key];
            notifWindow.twingateLastState = nextStates;
        }
        if (notifWindow.watchedTwingateKeys && notifWindow.watchedTwingateKeys[key]) {
            let nextWatched = Object.assign({}, notifWindow.watchedTwingateKeys);
            delete nextWatched[key];
            notifWindow.watchedTwingateKeys = nextWatched;
        }
    }

    function releaseNotif(notif): void {
        if (!notif) return;
        notifWindow.hidePopup(notif);
        if (typeof notif.dismiss === "function" && !NotificationHistory.shouldKeepNotifAlive(notif)) {
            try {
                notif.dismiss();
            } catch (e) {}
        }
    }

    ScriptModel {
        id: activePopupsModel
        objectProp: "id"
        values: {
            if (WidgetManager.isScreenLocked) return [];
            let _histLoaded = NotificationHistory.isLoaded;
            let _hist = NotificationHistory.history;
            let _liveMap = NotificationHistory.liveNotifs || {};
            let _liveRev = NotificationHistory.liveRevision;
            let hidden = notifWindow.hiddenPopupKeys || {};
            let tracked = (notifServer.trackedNotifications && notifServer.trackedNotifications.values)
                ? notifServer.trackedNotifications.values
                : notifServer.trackedNotifications;
            let res = [];
            let representedLiveNotifs = [];

            if (tracked && tracked.length > 0) {
                for (let i = 0; i < tracked.length; i++) {
                    let n = tracked[i];
                    if (!n) continue;
                    representedLiveNotifs.push(n);
                    if (!hidden[notifWindow.notifKey(n)]) {
                        res.push(n);
                    }
                }
            }

            // Notificações críticas e notificações comuns cujo tempo ainda não expirou reaparecem como popup após reinícios
            if (_histLoaded && Array.isArray(_hist) && !NotificationHistory.isDndEnabled && !NotificationHistory.isMenuOpen) {
                for (let j = 0; j < _hist.length; j++) {
                    let entry = _hist[j];
                    if (!entry || (entry.pendingCriticalPopup !== true && entry.pendingPopup !== true)) continue;
                    if (hidden[notifWindow.notifKey(entry)]) continue;

                    let liveObj = _liveMap[entry.id];
                    if (liveObj && representedLiveNotifs.indexOf(liveObj) !== -1) {
                        continue;
                    }
                    res.push(entry);
                }
            }
            return res;
        }
    }

    // Som padrão das notificações (o mesmo usado nos testes: message-new-instant.oga)
    readonly property string defaultSoundPath: "/usr/share/sounds/freedesktop/stereo/message-new-instant.oga"

    // Função para tocar o som de alerta (respeitando o som do programa ou aplicando o padrão do Quickshell)
    function checkAndPlaySound(notif) {
        if (!notif) return;
        let hints = notif.hints || {};

        // Se o programa pediu expressamente para suprimir som, respeita
        if (hints["suppress-sound"] === true || hints["suppress_sound"] === true) {
            return;
        }

        let soundPath = "";

        // 1. Arquivo de som direto passado pelo programa (sound-file)
        if (hints["sound-file"] && typeof hints["sound-file"] === "string" && hints["sound-file"].length > 0) {
            soundPath = hints["sound-file"];
        } else if (hints["sound_file"] && typeof hints["sound_file"] === "string" && hints["sound_file"].length > 0) {
            soundPath = hints["sound_file"];
        }

        // 2. Som de tema nomeado passado pelo programa (sound-name, ex: message-new-instant, bell)
        if (!soundPath && hints["sound-name"] && typeof hints["sound-name"] === "string" && hints["sound-name"].length > 0) {
            let name = hints["sound-name"];
            soundPath = "/usr/share/sounds/freedesktop/stereo/" + name + ".oga";
        } else if (!soundPath && hints["sound_name"] && typeof hints["sound_name"] === "string" && hints["sound_name"].length > 0) {
            let name = hints["sound_name"];
            soundPath = "/usr/share/sounds/freedesktop/stereo/" + name + ".oga";
        }

        // 3. Se o programa não especificou nenhum som próprio, usamos o som padrão do sistema
        if (!soundPath || soundPath.length === 0) {
            soundPath = notifWindow.defaultSoundPath;
        }

        // Toca o som de alerta com pw-play
        if (soundPath.length > 0) {
            soundProc.command = ["pw-play", soundPath];
            soundProc.running = true;
        }
    }

    function resolveAppIcon(notif) {
        return NotificationHistory.resolveAppIcon(notif);
    }

    function resolveAttachedImage(notif) {
        return NotificationHistory.resolveAttachedImage(notif);
    }

    // Mapa de notificações ativas por timer (garante substituição exclusiva do mesmo timer)
    property var activeTimerNotifs: ({})

    function syncTrackedWithHistory(): void {
        if (!NotificationHistory.isLoaded) return;
        let tracked = (notifServer.trackedNotifications && notifServer.trackedNotifications.values)
            ? notifServer.trackedNotifications.values
            : notifServer.trackedNotifications;
        if (!tracked || tracked.length === 0) return;
        for (let i = 0; i < tracked.length; i++) {
            let n = tracked[i];
            if (!n) continue;
            NotificationHistory.syncTrackedNotification(n);
            notifWindow.watchTwingateUpdates(n);
            try {
                n.closed.connect(() => {
                    notifWindow.cleanupNotifTracking(n);
                });
            } catch (e) {}
        }
    }

    Component.onCompleted: {
        notifWindow.syncTrackedWithHistory();
    }

    // Conexão com o histórico para fechar popups quando o menu de notificações for aberto
    Connections {
        target: NotificationHistory
        function onIsLoadedChanged() {
            if (NotificationHistory.isLoaded) {
                notifWindow.syncTrackedWithHistory();
            }
        }
        function onDismissAllPopupsRequested() {
            notifWindow.dismissAllPopups();
        }
        function onIsMenuOpenChanged() {
            if (NotificationHistory.isMenuOpen) {
                notifWindow.dismissAllPopups();
            }
        }
    }

    // Fecha todos os popups visíveis imediatamente com animação suave de saída
    function dismissAllPopups() {
        notifWindow.hasActiveCardDelegate = false;
        notifWindow.dismissAllAnimatedRequested();
        if (!notifWindow.hasActiveCardDelegate) {
            let visiblePopups = activePopupsModel.values || [];
            for (let j = 0; j < visiblePopups.length; j++) {
                notifWindow.releaseNotif(visiblePopups[j]);
            }
        }
    }

    // Fecha o card pai a partir de um botão de ação interno de forma segura
    function dismissActionCard(actBtnItem) {
        if (!actBtnItem) return;
        let p = actBtnItem.parent;
        while (p) {
            if (p.dismissWithAnimation && typeof p.dismissWithAnimation === "function") {
                p.dismissWithAnimation(true);
                return;
            }
            p = p.parent;
        }
    }

    // Servidor DBus de Notificações nativo do Quickshell
    NotificationServer {
        id: notifServer
        actionsSupported: true
        bodySupported: true
        imageSupported: true
        persistenceSupported: true
        keepOnReload: true

        onNotification: notif => {
            let isCrit = (notif.urgency === NotificationUrgency.Critical || notif.urgency === 2 || String(notif.urgency).toLowerCase() === "critical");
            let hints = notif.hints || {};
            let incomingTimerId = hints["timer-id"] ? String(hints["timer-id"]).trim() : "";
            let incomingTimerName = hints["timer-name"] ? String(hints["timer-name"]).trim() : "";

            // Substitui a notificação anterior APENAS do mesmo timer (ex.: Ogdem Alerta 3 substitui Ogdem Alerta 2,
            // enquanto Ogdem +1 Alerta 2 substitui Ogdem +1 Alerta 1 sem afetar Ogdem)
            if (incomingTimerId.length > 0 || incomingTimerName.length > 0) {
                NotificationHistory.removeByTimer(incomingTimerId, incomingTimerName);

                let toDismiss = [];
                let trackedList = (notifServer.trackedNotifications && notifServer.trackedNotifications.values)
                    ? notifServer.trackedNotifications.values
                    : notifServer.trackedNotifications;
                if (trackedList && trackedList.length > 0) {
                    for (let i = 0; i < trackedList.length; i++) {
                        let existing = trackedList[i];
                        if (!existing || existing === notif) continue;
                        let eh = existing.hints || {};
                        let exId = eh["timer-id"] ? String(eh["timer-id"]).trim() : "";
                        let exName = eh["timer-name"] ? String(eh["timer-name"]).trim() : "";
                        let sameTimer = false;
                        if (incomingTimerId.length > 0 && exId.length > 0) {
                            sameTimer = (exId === incomingTimerId);
                        } else if (incomingTimerName.length > 0 && exName.length > 0) {
                            sameTimer = (exName === incomingTimerName);
                        }
                        if (sameTimer) {
                            toDismiss.push(existing);
                        }
                    }
                }

                let map = notifWindow.activeTimerNotifs || {};
                if (incomingTimerId.length > 0 && map["id:" + incomingTimerId]) {
                    toDismiss.push(map["id:" + incomingTimerId]);
                }
                if (incomingTimerName.length > 0 && map["name:" + incomingTimerName]) {
                    toDismiss.push(map["name:" + incomingTimerName]);
                }

                for (let j = 0; j < toDismiss.length; j++) {
                    try {
                        if (toDismiss[j] && toDismiss[j] !== notif) {
                            toDismiss[j].dismiss();
                        }
                    } catch (e) {}
                }

                if (incomingTimerId.length > 0) {
                    map["id:" + incomingTimerId] = notif;
                }
                if (incomingTimerName.length > 0) {
                    map["name:" + incomingTimerName] = notif;
                }
                notifWindow.activeTimerNotifs = map;
            }

            try {
                notif.closed.connect(() => {
                    notifWindow.cleanupNotifTracking(notif);
                });
            } catch (e) {}

            // Regra do Usuário: Popup e NotificationMenuScreen recebem a notificação ao mesmo tempo!
            // Assim, mesmo se o popup expirar ou fechar, ela já está imediatamente salva no histórico.
            let isTwingate = NotificationHistory.isTwingateNotification(notif);
            let isTwingateAuth = NotificationHistory.isTwingateAuthNotification(notif);
            let forceUrgent = isCrit || isTwingateAuth;

            if (isTwingate) {
                notifWindow.watchTwingateUpdates(notif);
            }
            notifWindow.setForcedUrgent(notif, forceUrgent);
            notifWindow.recordNotifToHistory(notif, forceUrgent);

            // Na tela de bloqueio, nunca exibe popups normais no topo: as notificações vão para o rodapé discreto do LockWindow
            if (WidgetManager.isScreenLocked) {
                if (!NotificationHistory.isDndEnabled) {
                    notifWindow.checkAndPlaySound(notif);
                }
                if (isTwingate || NotificationHistory.shouldKeepNotifAlive(notif)) {
                    notifWindow.hidePopup(notif);
                    notif.tracked = true;
                } else {
                    notif.dismiss();
                }
                return;
            }

            // Se o modo Não Perturbe (DND) estiver ativo na Central de Controle:
            // NÃO exibe como popup na tela e NÃO toca som de alerta!
            if (NotificationHistory.isDndEnabled) {
                if (isTwingate || NotificationHistory.shouldKeepNotifAlive(notif)) {
                    notifWindow.hidePopup(notif);
                    notif.tracked = true;
                } else {
                    notif.dismiss();
                }
                return;
            }

            // Se o menu de notificações já estiver aberto no DynamicBar:
            // Não exibe como popup na tela, mantendo a notificação exclusivamente no NotificationMenuScreen!
            if (NotificationHistory.isMenuOpen) {
                notifWindow.checkAndPlaySound(notif);
                if (isTwingate || NotificationHistory.shouldKeepNotifAlive(notif)) {
                    notifWindow.hidePopup(notif);
                    notif.tracked = true;
                } else {
                    notif.dismiss();
                }
                return;
            }

            // Rastreia a notificação no modelo para exibição contínua na tela em foco
            notifWindow.unhidePopup(notif);
            notifWindow.registerNotifArrival(notif);
            notif.tracked = true;

            // Toca o som do programa caso ele tenha passado, ou o som padrão
            notifWindow.checkAndPlaySound(notif);
        }
    }

    // Uma superfície leve por monitor: exibe notificações estritamente na tela em foco
    // (se houver notificação aberta e o foco trocar de monitor, ela migra imediatamente para a tela em foco)
    Variants {
        model: Quickshell.screens

        delegate: PanelWindow {
            id: screenNotifWin
            required property var modelData

            readonly property bool isTargetScreen: (modelData && modelData.name === notifWindow.focusedMonitorName)
                || (Quickshell.screens.length === 1)

            screen: modelData
            anchors {
                top: true
                right: true
            }
            margins {
                top: 4
                right: 4
            }

            exclusiveZone: -1
            WlrLayershell.namespace: "qs-notification"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            color: "transparent"

            implicitWidth: 406
            implicitHeight: notifContainer.implicitHeight + 46
            visible: screenNotifWin.isTargetScreen && notifRepeater.count > 0

            // Máscara: Apenas a área útil das notificações recebe cliques/hover; o resto da tela passa livre
            mask: Region {
                item: notifContainer
            }

            Connections {
                target: notifWindow
                function onDismissAllAnimatedRequested() {
                    if (!screenNotifWin.isTargetScreen) return;
                    let count = notifRepeater.count;
                    if (count > 0) {
                        notifWindow.hasActiveCardDelegate = true;
                        for (let i = 0; i < count; i++) {
                            let item = notifRepeater.itemAt(i);
                            if (item && typeof item.dismissWithAnimation === "function") {
                                item.dismissWithAnimation(false);
                            }
                        }
                    }
                }
            }

            // Container vertical dos cartões de notificação
            Column {
                id: notifContainer
                anchors.top: parent.top
                anchors.topMargin: 10
                anchors.right: parent.right
                anchors.rightMargin: 10
                width: 360
                spacing: 14

                Repeater {
                    id: notifRepeater
                    model: screenNotifWin.isTargetScreen ? activePopupsModel : []

            delegate: Item {
                id: cardWrapper
                width: notifContainer.width
                implicitHeight: cardItem.implicitHeight

                function dismissWithAnimation(wasClicked) {
                    if (cardItem && typeof cardItem.dismissWithAnimation === "function") {
                        cardItem.dismissWithAnimation(wasClicked);
                    }
                }

                // Sombra de Elevação Topo-Frontal Triangular Unificada (Sólido e Translucent — 0 FBOs)
                GlassOuterShadow {
                    anchors.fill: cardItem
                    active: true
                    radius: cardItem.radius
                    opacity: cardItem.opacity
                    scale: cardItem.scale
                    z: -1
                }

                Rectangle {
                    id: cardItem
                    width: parent.width
                    implicitHeight: cardContent.implicitHeight + 28
                    radius: 18
                    clip: true

                readonly property var notifObj: modelData
                readonly property string cardTimerId: (modelData && modelData.hints && modelData.hints["timer-id"])
                    ? String(modelData.hints["timer-id"]).trim()
                    : ((modelData && modelData.timerId) ? String(modelData.timerId).trim() : "")
                readonly property string cardTimerName: (modelData && modelData.hints && modelData.hints["timer-name"])
                    ? String(modelData.hints["timer-name"]).trim()
                    : ((modelData && modelData.timerName) ? String(modelData.timerName).trim() : "")

                // Borda sutil estilo iOS Glass; destaque em Theme.powerOff para alertas críticos
                readonly property bool isCritical: notifWindow.isEffectiveCritical(modelData)

                color: Theme.isBarTranslucent ? Theme.notifGlassBg : Theme.bg
                border.width: isCritical ? 1.5 : 1
                border.color: isCritical
                    ? Theme.powerOff
                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.52))
                antialiasing: true

                Behavior on color { ColorAnimation { duration: 180 } }
                Behavior on border.color { ColorAnimation { duration: 180 } }

                LiquidGlassOverlay {
                    active: Theme.isBarTranslucent
                    radius: cardItem.radius
                    showRim: !cardItem.isCritical
                }

                // Nome real e limpo do aplicativo (ignora invólucros CLI como notify-send)
                readonly property string rawAppName: (modelData && modelData.appName) ? modelData.appName.trim() : ""
                readonly property bool hasRealApp: rawAppName.length > 0 && rawAppName.toLowerCase() !== "notify-send"
                readonly property string displayAppName: hasRealApp ? rawAppName : ""

                // ==============================================================
                // Resolução de Ícone e Imagem (delegados ao notifWindow)
                // ==============================================================
                function resolveAppIcon(notif) {
                    return notifWindow.resolveAppIcon(notif);
                }

                function resolveAttachedImage(notif) {
                    return notifWindow.resolveAttachedImage(notif);
                }

                function getAppGlyph(name, icon, summary) {
                    return NotificationHistory.getAppGlyph(name, icon, summary);
                }

                // ==============================================================
                // Regra de Tempo e Fechamento:
                // Se o programa passou seu próprio tempo (> 0), seguimos o padrão do programa!
                // Se o programa passou 0, significa que não expira automaticamente.
                // Se o programa não passou (< 0 ou indefinido), usamos o padrão de 10s (10000ms).
                // Notificações com botões interativos (além do de fechar) não fecham sozinhas.
                // ==============================================================
                readonly property int appTimeout: (modelData && modelData.expireTimeout !== undefined)
                    ? Math.round(modelData.expireTimeout)
                    : -1
                readonly property int effectiveTimeout: (appTimeout > 0) ? appTimeout : 10000
                readonly property int remainingTimeout: notifWindow.getRemainingTimeout(modelData, effectiveTimeout)
                readonly property bool isScreenTransfer: notifWindow.wasAlreadyDisplayed(modelData)
                readonly property bool appExplicitNeverExpire: (appTimeout === 0)

                readonly property bool hasInteractiveActions: {
                    if (!modelData || !modelData.actions) return false;
                    for (let i = 0; i < modelData.actions.length; i++) {
                        let act = modelData.actions[i];
                        if (!act) continue;
                        let id = (act.identifier || "").toLowerCase();
                        let txt = (act.text || "").toLowerCase();
                        // Ignora ação de corpo ("default") e botões de fechar/cancelar
                        if (id === "default") continue;
                        if (id === "close" || id === "dismiss" || id === "cancel" || txt === "fechar" || txt === "close" || txt === "cancelar") continue;
                        return true; // Encontrou botão interativo além do de fechar!
                    }
                    return false;
                }

                readonly property bool hasVisibleActionButtons: {
                    if (cardItem.isFinalTimerNotif || cardItem.isAlarmNotif || cardItem.hasInteractiveActions) return true;
                    if (!modelData || !modelData.actions) return false;
                    for (let i = 0; i < modelData.actions.length; i++) {
                        let act = modelData.actions[i];
                        if (!act) continue;
                        let id = String(act.identifier || "").trim();
                        let txt = String(act.text || "").trim();
                        if (txt.length > 0 || id.length > 0) {
                            return true;
                        }
                    }
                    return false;
                }

                readonly property bool isFinalTimerNotif: {
                    if (!modelData) return false;
                    if (modelData.isFinalTimer === true) return true;
                    let h = modelData.hints || {};
                    if (h["timer-final"] === "true" || h["timer-final"] === true || h["timer-final"] === 1) {
                        return true;
                    }
                    if (cardItem.isCritical && (rawAppName === "Timer de Tarefas" || rawAppName === "Task Timer" || rawAppName === "Timer Simples" || rawAppName === "Simple Timer")) {
                        return true;
                    }
                    return false;
                }

                readonly property bool isAlarmNotif: {
                    if (!modelData) return false;
                    if (modelData.isAlarm === true) return true;
                    let h = modelData.hints || {};
                    if (h["alarm-final"] === "true" || h["alarm-final"] === true || h["alarm-final"] === 1) {
                        return true;
                    }
                    if (rawAppName === "Alarme" || rawAppName === "Alarm") {
                        return true;
                    }
                    return false;
                }

                readonly property string finalTimerId: {
                    if (!modelData) return "";
                    let h = modelData.hints || {};
                    let tid = h["timer-id"] || modelData.timerId || "";
                    return String(tid).trim();
                }

                readonly property string alarmId: {
                    if (!modelData) return "";
                    let h = modelData.hints || {};
                    let aid = h["alarm-id"] || modelData.alarmId || "";
                    return String(aid).trim();
                }

                readonly property bool willAutoClose: !isCritical && !isFinalTimerNotif && !isAlarmNotif && !hasInteractiveActions && !appExplicitNeverExpire

                onWillAutoCloseChanged: {
                    if (!cardItem.willAutoClose) {
                        restoreCountdownDelayTimer.stop();
                        expireTimer.stop();
                        liquidDrainAnim.stop();
                        cardItem.fillRatio = 1.0;
                    }
                }

                Connections {
                    target: notifWindow
                    function onTwingatePopupUpdated(updatedKey) {
                        if (!modelData || updatedKey !== notifWindow.notifKey(modelData)) return;
                        restoreCountdownDelayTimer.stop();
                        expireTimer.stop();
                        liquidDrainAnim.stop();
                        exitAnim.stop();
                        cardItem.hasStartedCountdown = false;
                        cardItem.fillRatio = 1.0;
                        cardItem.opacity = 0.0;
                        cardItem.x = 60;
                        enterAnim.restart();
                    }
                }

                Connections {
                    target: screenNotifWin
                    function onVisibleChanged() { cardItem.tryPresentAndScheduleCountdown(); }
                    function onWidthChanged() { cardItem.tryPresentAndScheduleCountdown(); }
                    function onHeightChanged() { cardItem.tryPresentAndScheduleCountdown(); }
                }

                // Transições suaves de entrada e saída (ao migrar de tela, entra imediatamente sem deslize longo)
                opacity: isScreenTransfer ? 1.0 : 0.0
                x: isScreenTransfer ? 0 : 60

                // Estado estável da barra líquida regressiva (capturado 1x na criação para evitar saltos por re-binding)
                readonly property bool isRestoredPopup: Boolean(modelData && typeof modelData.dismiss !== "function")
                readonly property bool isSurfaceMapped: screenNotifWin.visible && screenNotifWin.width > 0 && screenNotifWin.height > 0
                property bool hasEnteredScreen: false
                property bool hasStartedCountdown: false
                property real initialFillRatio: 1.0
                property real fillRatio: 1.0
                property int activeRemainingMs: 10000

                function beginAutoCloseCountdown(): void {
                    if (!cardItem.willAutoClose || cardItem.hasStartedCountdown || exitAnim.running) return;
                    cardItem.hasStartedCountdown = true;
                    let rem = Math.max(150, cardItem.remainingTimeout);
                    let eff = Math.max(rem, cardItem.effectiveTimeout);
                    cardItem.activeRemainingMs = rem;
                    cardItem.initialFillRatio = Math.max(0.0, Math.min(1.0, rem / eff));
                    cardItem.fillRatio = cardItem.initialFillRatio;
                    liquidDrainAnim.from = cardItem.initialFillRatio;
                    liquidDrainAnim.duration = rem;
                    liquidDrainAnim.start();
                    expireTimer.interval = rem;
                    if (!cardHover.hovered) {
                        expireTimer.start();
                    } else {
                        liquidDrainAnim.pause();
                    }
                    notifWindow.ensureNotifArrival(modelData);
                }

                function tryPresentAndScheduleCountdown(): void {
                    if (!cardItem.isSurfaceMapped || exitAnim.running) return;
                    if (!cardItem.hasEnteredScreen) {
                        cardItem.hasEnteredScreen = true;
                        if (cardItem.isScreenTransfer) {
                            cardItem.opacity = 1.0;
                            cardItem.x = 0;
                        } else {
                            enterAnim.start();
                        }
                    }
                    if (!cardItem.willAutoClose || cardItem.hasStartedCountdown || cardHover.hovered) return;
                    if (cardItem.isRestoredPopup && !cardItem.isScreenTransfer) {
                        if (!enterAnim.running && cardItem.opacity >= 0.99 && !restoreCountdownDelayTimer.running) {
                            restoreCountdownDelayTimer.start();
                        }
                    } else {
                        cardItem.beginAutoCloseCountdown();
                    }
                }

                Component.onCompleted: {
                    cardItem.tryPresentAndScheduleCountdown();
                    if (!cardItem.isRestoredPopup || cardItem.isScreenTransfer) {
                        notifWindow.ensureNotifArrival(modelData);
                    }
                }

                Component.onDestruction: {
                    restoreCountdownDelayTimer.stop();
                    expireTimer.stop();
                    liquidDrainAnim.stop();
                    enterAnim.stop();
                    exitAnim.stop();
                }

                ParallelAnimation {
                    id: enterAnim
                    NumberAnimation {
                        target: cardItem
                        property: "opacity"
                        to: 1.0
                        duration: 220
                        easing.type: Easing.OutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "x"
                        to: 0
                        duration: 260
                        easing.type: Easing.OutBack
                        easing.overshoot: 1.15
                    }
                    onFinished: {
                        cardItem.tryPresentAndScheduleCountdown();
                    }
                }

                ParallelAnimation {
                    id: exitAnim
                    NumberAnimation {
                        target: cardItem
                        property: "opacity"
                        to: 0.0
                        duration: 180
                        easing.type: Easing.OutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "x"
                        to: 70
                        duration: 200
                        easing.type: Easing.InCubic
                    }
                    onFinished: {
                        if (modelData) {
                            notifWindow.releaseNotif(modelData);
                        }
                    }
                }

                // Rastreador de interação do usuário
                property bool wasClickedByUser: false
                property bool wasSentToHistory: true

                function dismissWithAnimation(wasClicked) {
                    if (wasClicked === true) {
                        cardItem.wasClickedByUser = true;
                        NotificationHistory.markCriticalInteracted(modelData);
                    }
                    if (!exitAnim.running) {
                        restoreCountdownDelayTimer.stop();
                        expireTimer.stop();
                        liquidDrainAnim.stop();
                        exitAnim.start();
                    }
                }

                // Aguarda 1s após o popup restaurado aparecer visivelmente na tela antes de reiniciar a contagem
                Timer {
                    id: restoreCountdownDelayTimer
                    interval: 1000
                    running: false
                    repeat: false
                    onTriggered: {
                        if (!cardHover.hovered && !exitAnim.running) {
                            cardItem.beginAutoCloseCountdown();
                        }
                    }
                }

                // Temporizador de expiração automática sincronizado com a barra líquida (pausa exatamente onde parou no hover)
                Timer {
                    id: expireTimer
                    interval: cardItem.activeRemainingMs
                    running: false
                    repeat: false
                    onTriggered: {
                        if (!cardItem || typeof cardItem.dismissWithAnimation !== "function") return;
                        NotificationHistory.markNormalPopupCompleted(modelData);
                        cardItem.dismissWithAnimation(false);
                    }
                }

                HoverHandler {
                    id: cardHover
                    onHoveredChanged: {
                        if (!cardItem.willAutoClose || exitAnim.running) {
                            return;
                        }
                        if (!cardItem.hasStartedCountdown) {
                            if (cardHover.hovered) {
                                restoreCountdownDelayTimer.stop();
                            } else {
                                cardItem.tryPresentAndScheduleCountdown();
                            }
                            return;
                        }
                        if (cardHover.hovered) {
                            expireTimer.stop();
                            if (liquidDrainAnim.running && !liquidDrainAnim.paused) {
                                liquidDrainAnim.pause();
                            }
                            cardItem.activeRemainingMs = Math.max(120, Math.round(cardItem.effectiveTimeout * cardItem.fillRatio));
                        } else {
                            let rem = Math.max(120, Math.round(cardItem.effectiveTimeout * cardItem.fillRatio));
                            cardItem.activeRemainingMs = rem;
                            expireTimer.interval = rem;
                            expireTimer.restart();
                            if (liquidDrainAnim.paused) {
                                liquidDrainAnim.resume();
                            } else if (!liquidDrainAnim.running && cardItem.fillRatio > 0.001) {
                                liquidDrainAnim.from = cardItem.fillRatio;
                                liquidDrainAnim.duration = rem;
                                liquidDrainAnim.start();
                            }
                        }
                    }
                }

                // Área de clique no corpo da notificação (aciona ação padrão ou fecha)
                MouseArea {
                    anchors.fill: parent
                    cursorShape: (cardItem.isFinalTimerNotif || cardItem.isAlarmNotif) ? Qt.ArrowCursor : Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onClicked: mouse => {
                        // A última notificação de conclusão do timer/tasktimer ou alarme permanece fixa na tela até clicar nos botões dedicados
                        if (cardItem.isFinalTimerNotif || cardItem.isAlarmNotif) {
                            return;
                        }

                        if (mouse.button === Qt.RightButton) {
                            cardItem.dismissWithAnimation(true);
                            return;
                        }

                        // Se houver uma ação padrão ("default"), invoca-a e marca interação
                        let invokedDefault = false;
                        if (modelData && modelData.actions) {
                            for (let i = 0; i < modelData.actions.length; i++) {
                                let act = modelData.actions[i];
                                if (act && act.identifier === "default") {
                                    if (typeof act.invoke === "function") {
                                        act.invoke();
                                        invokedDefault = true;
                                    } else if (modelData.id && NotificationHistory.invokeAction(modelData.id, "default")) {
                                        invokedDefault = true;
                                    }
                                    break;
                                }
                            }
                        }
                        NotificationHistory.markCriticalInteracted(modelData);
                        if (!invokedDefault) {
                            cardItem.dismissWithAnimation(true);
                        }
                    }
                }

                // Conteúdo Interno da Notificação (Estética Unificada Estilo iPhone)
                Column {
                    id: cardContent
                    anchors.top: parent.top
                    anchors.topMargin: 13
                    anchors.left: parent.left
                    anchors.leftMargin: 14
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    spacing: 9

                    // 1. Cabeçalho iOS: Squircle do App + Nome do Aplicativo + Badge Crítico / Agora
                    RowLayout {
                        width: parent.width
                        spacing: 8

                        Rectangle {
                            Layout.preferredWidth: 24
                            Layout.preferredHeight: 24
                            implicitWidth: 24
                            implicitHeight: 24
                            width: 24
                            height: 24
                            radius: 7
                            color: cardItem.isCritical
                                ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.09 : 0.07)
                            border.width: 1
                            border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0, 0, 0, 0.05)
                            Layout.alignment: Qt.AlignVCenter

                            Image {
                                id: appThemeIcon
                                anchors.centerIn: parent
                                width: 15
                                height: 15
                                source: cardItem.resolveAppIcon(modelData)
                                visible: status === Image.Ready
                                fillMode: Image.PreserveAspectFit
                                smooth: true
                                asynchronous: true
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: !appThemeIcon.visible
                                text: cardItem.getAppGlyph(modelData.appName, modelData.appIcon || modelData.desktopEntry, modelData.summary)
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                color: cardItem.isCritical ? Theme.powerOff : Theme.accent
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: cardItem.hasRealApp ? cardItem.displayAppName : I18n.t("notification")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            font.bold: true
                            color: cardItem.isCritical ? Theme.powerOff : Theme.accent
                            elide: Text.ElideRight
                            Layout.alignment: Qt.AlignVCenter
                        }

                        // Badge de Urgência Crítica / Alerta
                        Rectangle {
                            visible: cardItem.isCritical
                            Layout.preferredHeight: 18
                            Layout.preferredWidth: critRow.implicitWidth + 10
                            implicitHeight: 18
                            implicitWidth: critRow.implicitWidth + 10
                            height: 18
                            width: critRow.implicitWidth + 10
                            radius: 9
                            color: Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.22)
                            border.width: 1
                            border.color: Theme.powerOff
                            Layout.alignment: Qt.AlignVCenter

                            Row {
                                id: critRow
                                anchors.centerIn: parent
                                spacing: 3
                                Text {
                                    text: "󰀦"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.powerOff
                                }
                                Text {
                                    text: I18n.t("critical")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    font.bold: true
                                    color: Theme.powerOff
                                }
                            }
                        }

                        // Indicador de Tempo (quando não crítico)
                        Text {
                            visible: !cardItem.isCritical
                            text: I18n.t("now")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            color: Theme.muted
                            Layout.alignment: Qt.AlignVCenter
                        }
                    }

                    // 2. Barra de Progresso Líquida (escoa continuamente da direita para a esquerda via Translate GPU, 0 re-layout)
                    Rectangle {
                        id: progressTrack
                        width: parent.width
                        height: 3
                        radius: 1.5
                        visible: cardItem.willAutoClose
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                        antialiasing: true
                        clip: true

                        Rectangle {
                            id: progressFill
                            anchors.fill: parent
                            radius: 1.5
                            antialiasing: true

                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: Theme.accent }
                                GradientStop { position: 0.86; color: Theme.accent }
                                GradientStop { position: 1.0; color: Qt.lighter(Theme.accent, 1.18) }
                            }

                            transform: Translate {
                                x: -(1.0 - cardItem.fillRatio) * progressTrack.width
                            }
                        }
                    }

                    // 3. Conteúdo Principal: Imagem em quadrado preto à esquerda (se houver) + Textos à direita
                    RowLayout {
                        width: parent.width
                        spacing: 12

                        // Quadrado preto para a imagem anexa (espaço próprio no canto esquerdo)
                        Rectangle {
                            id: imageBox
                            visible: attachedImg.status === Image.Ready
                            Layout.preferredWidth: 66
                            Layout.preferredHeight: 66
                            Layout.minimumWidth: 66
                            Layout.minimumHeight: 66
                            implicitWidth: 66
                            implicitHeight: 66
                            width: 66
                            height: 66
                            radius: 12
                            color: "#000000"
                            border.width: 1
                            border.color: Qt.rgba(255, 255, 255, 0.10)
                            clip: true
                            Layout.alignment: Qt.AlignTop

                            Image {
                                id: attachedImg
                                anchors.fill: parent
                                anchors.margins: 3
                                fillMode: Image.PreserveAspectFit
                                source: cardItem.resolveAttachedImage(modelData)
                                sourceSize.width: 128
                                sourceSize.height: 128
                                cache: true
                                asynchronous: true
                                smooth: true
                            }
                        }

                        // Coluna de Título e Corpo da Notificação
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 4
                            Layout.alignment: Qt.AlignTop

                            // Título / Resumo da Notificação
                            Text {
                                Layout.fillWidth: true
                                text: (modelData && modelData.summary) ? modelData.summary : ""
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                font.bold: true
                                color: Theme.fg
                                wrapMode: Text.WrapAnywhere
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }

                            // Corpo da Notificação
                            Text {
                                Layout.fillWidth: true
                                text: (modelData && modelData.body) ? modelData.body : ""
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: Theme.muted
                                wrapMode: Text.WrapAnywhere
                                maximumLineCount: 4
                                elide: Text.ElideRight
                                lineHeight: 1.2
                                visible: text.length > 0
                            }

                            // 4. Botões Táteis Estilo iPhone (ao lado da imagem e abaixo do corpo, sem separador)
                            Flow {
                                Layout.fillWidth: true
                                Layout.topMargin: 3
                                spacing: 8
                                visible: cardItem.hasVisibleActionButtons

                                // Botão Repetir (Exclusivo para a última notificação fixa de conclusão do Timer Simples e Task Timer)
                                Rectangle {
                                    visible: cardItem.isFinalTimerNotif
                                    height: visible ? 32 : 0
                                    width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                    radius: 11
                                    color: repeatNotifMouse.containsMouse ? Theme.accent : Theme.accentSurface
                                    border.width: 0

                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰑐"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: repeatNotifMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                        Text {
                                            text: I18n.t("repeatTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: repeatNotifMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                    }

                                    MouseArea {
                                        id: repeatNotifMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            notifWindow.runTimerAction(cardItem.finalTimerId.length > 0 ? ["reset", cardItem.finalTimerId] : ["reset"]);
                                            cardItem.dismissWithAnimation(true);
                                        }
                                    }
                                }

                                // Botão Finalizar (Exclusivo para a última notificação fixa de conclusão do Timer Simples e Task Timer)
                                Rectangle {
                                    visible: cardItem.isFinalTimerNotif
                                    height: visible ? 32 : 0
                                    width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                    radius: 11
                                    color: finishNotifMouse.containsMouse
                                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.24)
                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0, 0, 0, 0.06))
                                    border.width: 0

                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰓛"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: finishNotifMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                        Text {
                                            text: I18n.t("finishTimer")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: finishNotifMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                    }

                                    MouseArea {
                                        id: finishNotifMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            notifWindow.runTimerAction(cardItem.finalTimerId.length > 0 ? ["stop", cardItem.finalTimerId] : ["stop"]);
                                            cardItem.dismissWithAnimation(true);
                                        }
                                    }
                                }

                                // Botão Soneca +5m (Exclusivo para alertas finais de Alarme)
                                Rectangle {
                                    visible: cardItem.isAlarmNotif
                                    height: visible ? 32 : 0
                                    width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                    radius: 11
                                    color: snoozeAlarmMouse.containsMouse ? Theme.accent : Theme.accentSurface
                                    border.width: 0

                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰒲"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: snoozeAlarmMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                        Text {
                                            text: I18n.t("snoozeAlarm")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: snoozeAlarmMouse.containsMouse ? Theme.bg : Theme.accent
                                        }
                                    }

                                    MouseArea {
                                        id: snoozeAlarmMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            notifWindow.runTimerAction(cardItem.alarmId.length > 0 ? ["alarm-snooze", cardItem.alarmId] : ["alarm-snooze"]);
                                            cardItem.dismissWithAnimation(true);
                                        }
                                    }
                                }

                                // Botão Encerrar (Exclusivo para alertas finais de Alarme)
                                Rectangle {
                                    visible: cardItem.isAlarmNotif
                                    height: visible ? 32 : 0
                                    width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                    radius: 11
                                    color: stopAlarmMouse.containsMouse
                                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.24)
                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0, 0, 0, 0.06))
                                    border.width: 0

                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Text {
                                            text: "󰓛"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: stopAlarmMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                        Text {
                                            text: I18n.t("dismissAlarm")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: stopAlarmMouse.containsMouse ? Theme.powerOff : Theme.fg
                                        }
                                    }

                                    MouseArea {
                                        id: stopAlarmMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            notifWindow.runTimerAction(cardItem.alarmId.length > 0 ? ["alarm-stop", cardItem.alarmId] : ["alarm-stop"]);
                                            cardItem.dismissWithAnimation(true);
                                        }
                                    }
                                }

                                Repeater {
                                    model: (!cardItem.isFinalTimerNotif && !cardItem.isAlarmNotif && modelData) ? modelData.actions : []

                                    delegate: Rectangle {
                                        id: actBtn
                                        readonly property string labelText: {
                                            let txt = (modelData && modelData.text) ? String(modelData.text).trim() : "";
                                            if (txt.length > 0) return txt;
                                            if (modelData && modelData.identifier === "default") return I18n.t("openAction");
                                            return (modelData && modelData.identifier) ? String(modelData.identifier) : "";
                                        }

                                        visible: labelText.length > 0
                                        height: visible ? 32 : 0
                                        width: visible ? Math.min(parent.width, actBtnRow.implicitWidth + 24) : 0
                                        radius: 11

                                        color: actMouse.containsMouse
                                            ? Theme.accentSurface
                                            : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.09) : Qt.rgba(0, 0, 0, 0.06))
                                        border.width: 0

                                        Behavior on color { ColorAnimation { duration: 120 } }

                                        Row {
                                            id: actBtnRow
                                            anchors.centerIn: parent
                                            spacing: 4
                                            Text {
                                                text: actBtn.labelText
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 11
                                                font.bold: true
                                                color: actMouse.containsMouse ? Theme.accent : Theme.fg
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                            }
                                        }

                                        MouseArea {
                                            id: actMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (modelData) {
                                                    if (typeof modelData.invoke === "function") {
                                                        modelData.invoke();
                                                    } else if (cardItem.notifObj && cardItem.notifObj.id) {
                                                        NotificationHistory.invokeAction(cardItem.notifObj.id, modelData.identifier || "");
                                                    }
                                                }
                                                cardItem.dismissWithAnimation(true);
                                            }
                                        }
                                    }
                                }

                                // Botão de Fechar Dedicado (Exibido nas notificações com botões para permitir fechamento sem escolher ação)
                                Rectangle {
                                    visible: cardItem.hasInteractiveActions && !cardItem.isFinalTimerNotif && !cardItem.isAlarmNotif
                                    height: 32
                                    width: Math.min(parent.width, closeBtnRow.implicitWidth + 24)
                                    radius: 11
                                    color: closeMouse.containsMouse
                                        ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18)
                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.09) : Qt.rgba(0, 0, 0, 0.06))
                                    border.width: 0

                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Row {
                                        id: closeBtnRow
                                        anchors.centerIn: parent
                                        spacing: 4
                                        Text {
                                            text: I18n.t("close")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: closeMouse.containsMouse ? Theme.dangerRed : Theme.muted
                                        }
                                    }

                                    MouseArea {
                                        id: closeMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: cardItem.dismissWithAnimation(true)
                                    }
                                }
                            }
                        }
                    }
                }

                // Animação líquida contínua em 60 FPS (linear, sem saltos, pausa real no hover sem reiniciar)
                NumberAnimation {
                    id: liquidDrainAnim
                    target: cardItem
                    property: "fillRatio"
                    from: 1.0
                    to: 0.0
                    duration: 10000
                    easing.type: Easing.Linear
                }
            }
        }
            }
        }
    }
}
}
