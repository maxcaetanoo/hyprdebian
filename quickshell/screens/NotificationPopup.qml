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
    property var exitingPopupKeys: ({})

    function notifKey(notif): string {
        if (!notif) return "";
        return String(notif.id !== undefined ? notif.id : notif);
    }

    function beginExitingPopup(notif): void {
        let key = notifWindow.notifKey(notif);
        if (!key) return;
        let next = Object.assign({}, notifWindow.exitingPopupKeys || {});
        next[key] = true;
        notifWindow.exitingPopupKeys = next;
    }

    function finishExitingPopup(notif): void {
        let key = notifWindow.notifKey(notif);
        if (key && notifWindow.exitingPopupKeys && notifWindow.exitingPopupKeys[key]) {
            let nextEx = Object.assign({}, notifWindow.exitingPopupKeys);
            delete nextEx[key];
            notifWindow.exitingPopupKeys = nextEx;
        }
        notifWindow.releaseNotif(notif);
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
        if (notif.urgency === NotificationUrgency.Critical
                || notif.urgency === 2
                || String(notif.urgency).toLowerCase() === "critical"
                || NotificationHistory.isTwingateAuthNotification(notif)) {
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

    function permanentlyDeleteNotif(notif): void {
        if (!notif) return;
        let key = notifWindow.notifKey(notif);
        let isLiveNotif = (typeof notif.dismiss === "function");
        notifWindow.hidePopup(notif);
        if (key && notifWindow.exitingPopupKeys && notifWindow.exitingPopupKeys[key]) {
            let nextEx = Object.assign({}, notifWindow.exitingPopupKeys);
            delete nextEx[key];
            notifWindow.exitingPopupKeys = nextEx;
        }
        NotificationHistory.removeNotificationTarget(notif);
        if (isLiveNotif) {
            try {
                notif.dismiss();
            } catch (e) {}
        } else {
            notifWindow.cleanupNotifTracking(notif);
        }
    }

    ScriptModel {
        id: activePopupsModel
        objectProp: "id"
        values: {
            if (WidgetManager.isScreenLocked || !NotificationHistory.isLoaded) return [];
            let _hist = NotificationHistory.history;
            let _liveMap = NotificationHistory.liveNotifs || {};
            let _liveRev = NotificationHistory.liveRevision;
            let hidden = notifWindow.hiddenPopupKeys || {};
            let exiting = notifWindow.exitingPopupKeys || {};
            let tracked = (notifServer.trackedNotifications && notifServer.trackedNotifications.values)
                ? notifServer.trackedNotifications.values
                : notifServer.trackedNotifications;
            let res = [];
            let seenEntryIds = {};
            let seenKeys = {};

            if (tracked && tracked.length > 0) {
                for (let i = 0; i < tracked.length; i++) {
                    let n = tracked[i];
                    if (!n) continue;
                    let nKey = notifWindow.notifKey(n);
                    let isExiting = Boolean(nKey && exiting[nKey]);
                    let eid = NotificationHistory.entryIdForLiveNotif(n);
                    if (eid.length > 0) {
                        if (seenEntryIds[eid]) continue;
                        seenEntryIds[eid] = true;
                    }
                    if (nKey) {
                        if (seenKeys[nKey]) continue;
                        seenKeys[nKey] = true;
                    }
                    if (!isExiting && hidden[nKey]) continue;
                    if (!isExiting && !NotificationHistory.shouldShowLivePopup(n)) continue;
                    res.push(n);
                }
            }

            // Notificações críticas e notificações comuns cujo tempo ainda não expirou reaparecem como popup após reinícios (sem duplicar)
            if (Array.isArray(_hist) && !NotificationHistory.isDndEnabled && !NotificationHistory.isMenuOpen) {
                for (let j = 0; j < _hist.length; j++) {
                    let entry = _hist[j];
                    if (!entry || (entry.pendingCriticalPopup !== true && entry.pendingPopup !== true)) continue;
                    if (entry.id && seenEntryIds[entry.id]) continue;

                    let eKey = notifWindow.notifKey(entry);
                    let isExitingEntry = Boolean(eKey && exiting[eKey]);
                    if (!isExitingEntry && hidden[eKey]) continue;

                    if (entry.id) seenEntryIds[entry.id] = true;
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

            // Se um replay D-Bus reenviou uma notificação cujo popup já foi fechado/clicado, não exibe nem toca som
            if (NotificationHistory.isLoaded && NotificationHistory.isLiveNotifDismissedPopup(notif)) {
                notifWindow.hidePopup(notif);
                if (isTwingate || NotificationHistory.shouldKeepNotifAlive(notif)) {
                    notif.tracked = true;
                } else {
                    try { notif.dismiss(); } catch (e) {}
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
                top: 0
                right: 0
            }

            exclusiveZone: -1
            WlrLayershell.namespace: "qs-notification"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            color: "transparent"

            implicitWidth: 620
            implicitHeight: notifContainer.implicitHeight + 52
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

            // Container vertical dos cartões de notificação (margem >= 26px em ambos os lados para não cortar a sombra externa)
            Column {
                id: notifContainer
                anchors.top: parent.top
                anchors.topMargin: 14
                anchors.right: parent.right
                anchors.rightMargin: 28
                width: 360
                spacing: 14

                Repeater {
                    id: notifRepeater
                    model: screenNotifWin.isTargetScreen ? activePopupsModel : []

            delegate: Item {
                id: cardWrapper
                required property var modelData
                required property int index

                width: notifContainer.width
                implicitHeight: cardItem.implicitHeight
                opacity: (cardItem.isScreenTransfer || cardItem.hasFinishedPreload)
                    ? cardItem.revealOpacity
                    : cardItem.loadingPulse

                function dismissWithAnimation(wasClicked) {
                    if (cardItem && typeof cardItem.dismissWithAnimation === "function") {
                        cardItem.dismissWithAnimation(wasClicked);
                    }
                }

                // Indicador circular canônico de exclusão revelado atrás do cartão ao arrastar horizontalmente
                Item {
                    id: dragDeleteCue
                    visible: Math.abs(cardItem.x) > 4 || snapBackAnim.running || swipeExitAnim.running
                    readonly property bool isDraggingRight: cardItem.x >= 0
                    anchors.verticalCenter: cardItem.verticalCenter
                    anchors.left: isDraggingRight ? cardWrapper.left : undefined
                    anchors.right: isDraggingRight ? undefined : cardWrapper.right
                    anchors.leftMargin: isDraggingRight ? Math.max(8, Math.min(26, (Math.abs(cardItem.x) - 32) * 0.45)) : 0
                    anchors.rightMargin: isDraggingRight ? 0 : Math.max(8, Math.min(26, (Math.abs(cardItem.x) - 32) * 0.45))
                    width: 38
                    height: 38
                    opacity: Math.max(0.0, Math.min(1.0, (Math.abs(cardItem.x) - 16) / 48.0))
                    scale: cardItem.isSwipeReady ? 1.08 : (0.72 + 0.28 * cardItem.swipeProgress)
                    z: -2

                    Behavior on scale {
                        NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
                    }

                    SmoothRect {
                        anchors.fill: parent
                        radius: 19
                        color: cardItem.isSwipeReady
                            ? Theme.dangerRed
                            : Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.24)
                        borderWidth: cardItem.isSwipeReady ? 0 : 1
                        borderColor: Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.55)

                        Behavior on color { ColorAnimation { duration: 120 } }
                    }

                    Text {
                        anchors.centerIn: parent
                        text: "󰆴"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 16
                        color: cardItem.isSwipeReady ? Theme.dangerRedInk : Theme.dangerRed

                        Behavior on color { ColorAnimation { duration: 120 } }
                    }
                }

                // Sombra de Elevação Topo-Frontal Triangular Unificada (Sólido e Translucent — 0 FBOs)
                GlassOuterShadow {
                    anchors.fill: cardItem
                    active: true
                    radius: cardItem.radius
                    opacity: cardItem.opacity
                    scale: cardItem.scale
                    transformOrigin: Item.Top
                    z: -1
                }

                Item {
                    id: cardItem
                    width: parent.width
                    implicitHeight: Math.ceil((cardContent.implicitHeight + 24) / 2.0) * 2.0
                    opacity: cardItem.dragOpacity
                    x: 0
                    y: 0
                    scale: 1.0
                    transformOrigin: Item.Top
                    readonly property real radius: 18
                    readonly property real slideTravelY: (index === 0) ? -(cardItem.implicitHeight + 24) : -48
                    readonly property real swipeDeleteThreshold: 112
                    property bool isDraggingX: false
                    property bool isSwipeDeleting: false
                    property bool justDragged: false
                    property real dragStartParentX: 0
                    property real dragLastParentX: 0
                    property real dragLastTimeMs: 0
                    property real swipeVelocityX: 0
                    readonly property real dragOpacity: cardItem.isSwipeDeleting
                        ? 1.0
                        : Math.max(0.28, 1.0 - Math.abs(cardItem.x) / (cardItem.width * 0.95))
                    readonly property real swipeProgress: Math.min(1.0, Math.abs(cardItem.x) / cardItem.swipeDeleteThreshold)
                    readonly property bool isSwipeReady: Math.abs(cardItem.x) >= cardItem.swipeDeleteThreshold
                        || (Math.abs(cardItem.x) >= 48 && Math.abs(cardItem.swipeVelocityX) >= 0.45 && (cardItem.x * cardItem.swipeVelocityX) > 0)

                readonly property var notifObj: modelData
                readonly property string cardTimerId: (modelData && modelData.hints && modelData.hints["timer-id"])
                    ? String(modelData.hints["timer-id"]).trim()
                    : ((modelData && modelData.timerId) ? String(modelData.timerId).trim() : "")
                readonly property string cardTimerName: (modelData && modelData.hints && modelData.hints["timer-name"])
                    ? String(modelData.hints["timer-name"]).trim()
                    : ((modelData && modelData.timerName) ? String(modelData.timerName).trim() : "")

                // Cartões padrão sem traço redundante sobreposto (mantêm exata largura/altura externa das críticas 1.5px via CurveRenderer)
                readonly property bool isCritical: notifWindow.isEffectiveCritical(modelData)

                SmoothRect {
                    anchors.fill: parent
                    radius: cardItem.radius
                    color: Theme.isBarTranslucent ? "transparent" : Theme.bg
                    borderWidth: cardItem.isCritical ? 1.5 : 0
                    borderColor: cardItem.isCritical ? Theme.powerOff : "transparent"
                    z: -2

                    Behavior on color { ColorAnimation { duration: 180 } }
                    Behavior on borderColor { ColorAnimation { duration: 180 } }
                }

                LiquidGlassOverlay {
                    active: Theme.isBarTranslucent
                    radius: cardItem.radius
                    showRim: false
                    showGradient: true
                    z: -1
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
                        preloadImageFailsafeTimer.stop();
                        preloadSwapFailsafeTimer.stop();
                        expireTimer.stop();
                        liquidDrainAnim.stop();
                        exitAnim.stop();
                        cardItem.hasFinishedPreload = true;
                        cardItem.hasStartedEnter = true;
                        cardItem.hasStartedCountdown = false;
                        cardItem.fillRatio = 1.0;
                        cardItem.revealOpacity = 0.0;
                        cardItem.scale = 0.94;
                        cardItem.y = cardItem.slideTravelY;
                        enterAnim.restart();
                    }
                }

                Connections {
                    target: screenNotifWin
                    function onVisibleChanged() { cardItem.tryPresentAndScheduleCountdown(); }
                    function onWidthChanged() { cardItem.tryPresentAndScheduleCountdown(); }
                    function onHeightChanged() { cardItem.tryPresentAndScheduleCountdown(); }
                }

                Connections {
                    target: cardItem.Window.window
                    enabled: !cardItem.hasFinishedPreload && !exitAnim.running

                    function onFrameSwapped() {
                        if (cardItem.hasFinishedPreload || exitAnim.running) return;
                        if (!cardItem.isPreloadDepsReady) return;
                        cardItem.loadedSwapCount = cardItem.loadedSwapCount + 1;
                        if (cardItem.loadedSwapCount === 1) {
                            cardItem.loadingPulse = 0.003;
                            return;
                        }
                        if (cardItem.loadedSwapCount >= 2) {
                            cardItem.completeCardPreload();
                        }
                    }
                }

                // Pré-montagem silenciosa do card completo antes de deslizar do topo
                readonly property bool isRestoredPopup: Boolean(modelData && typeof modelData.dismiss !== "function")
                readonly property bool isSurfaceMapped: screenNotifWin.visible && screenNotifWin.width > 0 && screenNotifWin.height > 0
                readonly property bool isPreloadDepsReady: cardItem.isSurfaceMapped
                    && cardItem.implicitHeight > 24
                    && (leftMediaBox.isVisualReady || cardItem.isImageWaitTimedOut)

                property bool hasFinishedPreload: isScreenTransfer
                property bool hasStartedEnter: isScreenTransfer
                property bool isImageWaitTimedOut: false
                property int loadedSwapCount: 0
                property real loadingPulse: 0.002
                property real revealOpacity: isScreenTransfer ? 1.0 : 0.0

                property bool hasEnteredScreen: isScreenTransfer
                property bool hasStartedCountdown: false
                property real initialFillRatio: 1.0
                property real fillRatio: 1.0
                property int activeRemainingMs: 10000

                onIsPreloadDepsReadyChanged: {
                    if (cardItem.isPreloadDepsReady && !cardItem.hasFinishedPreload && !exitAnim.running) {
                        cardItem.loadingPulse = (cardItem.loadingPulse === 0.002) ? 0.003 : 0.002;
                    }
                }

                function completeCardPreload(): void {
                    if (cardItem.hasFinishedPreload || exitAnim.running) return;
                    preloadImageFailsafeTimer.stop();
                    preloadSwapFailsafeTimer.stop();
                    cardItem.hasFinishedPreload = true;
                    cardItem.revealOpacity = 0.0;
                    cardItem.scale = 0.94;
                    cardItem.y = cardItem.slideTravelY;
                    Qt.callLater(function() {
                        if (exitAnim.running || cardItem.hasStartedEnter) return;
                        cardItem.hasStartedEnter = true;
                        cardItem.hasEnteredScreen = true;
                        enterAnim.start();
                    });
                }

                Timer {
                    id: preloadImageFailsafeTimer
                    interval: 300
                    running: !cardItem.isScreenTransfer && !cardItem.hasFinishedPreload
                    repeat: false
                    onTriggered: {
                        cardItem.isImageWaitTimedOut = true;
                    }
                }

                Timer {
                    id: preloadSwapFailsafeTimer
                    interval: 600
                    running: !cardItem.isScreenTransfer && !cardItem.hasFinishedPreload
                    repeat: false
                    onTriggered: {
                        cardItem.completeCardPreload();
                    }
                }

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
                    if (cardItem.isScreenTransfer) {
                        if (!cardItem.hasFinishedPreload) {
                            cardItem.hasFinishedPreload = true;
                        }
                        cardItem.hasEnteredScreen = true;
                        cardItem.revealOpacity = 1.0;
                        cardItem.scale = 1.0;
                        cardItem.y = 0;
                    }
                    if (!cardItem.hasFinishedPreload || enterAnim.running) return;
                    if (!cardItem.willAutoClose || cardItem.hasStartedCountdown || cardHover.hovered) return;
                    if (cardItem.isRestoredPopup && !cardItem.isScreenTransfer) {
                        if (cardItem.revealOpacity >= 0.99 && !restoreCountdownDelayTimer.running) {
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
                    preloadImageFailsafeTimer.stop();
                    preloadSwapFailsafeTimer.stop();
                    restoreCountdownDelayTimer.stop();
                    expireTimer.stop();
                    liquidDrainAnim.stop();
                    enterAnim.stop();
                    exitAnim.stop();
                    snapBackAnim.stop();
                    swipeExitAnim.stop();
                }

                NumberAnimation {
                    id: snapBackAnim
                    target: cardItem
                    property: "x"
                    to: 0
                    duration: 240
                    easing.type: Easing.OutBack
                    easing.overshoot: 0.9
                    onFinished: {
                        cardItem.isDraggingX = false;
                        cardItem.resumeAutoCloseIfNeeded();
                    }
                }

                ParallelAnimation {
                    id: swipeExitAnim
                    property real targetX: 240

                    NumberAnimation {
                        target: cardItem
                        property: "x"
                        to: swipeExitAnim.targetX
                        duration: 210
                        easing.type: Easing.OutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "revealOpacity"
                        to: 0.0
                        duration: 190
                        easing.type: Easing.OutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "scale"
                        to: 0.94
                        duration: 210
                        easing.type: Easing.OutCubic
                    }
                    onFinished: {
                        if (modelData) {
                            notifWindow.permanentlyDeleteNotif(modelData);
                        }
                    }
                }

                ParallelAnimation {
                    id: enterAnim
                    NumberAnimation {
                        target: cardItem
                        property: "revealOpacity"
                        to: 1.0
                        duration: 420
                        easing.type: Easing.OutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "y"
                        to: 0
                        duration: 540
                        easing.type: Easing.OutBack
                        easing.overshoot: 0.72
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "scale"
                        to: 1.0
                        duration: 540
                        easing.type: Easing.OutBack
                        easing.overshoot: 0.45
                    }
                    onFinished: {
                        cardItem.tryPresentAndScheduleCountdown();
                    }
                }

                ParallelAnimation {
                    id: exitAnim
                    NumberAnimation {
                        target: cardItem
                        property: "revealOpacity"
                        to: 0.0
                        duration: 400
                        easing.type: Easing.InOutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "y"
                        to: cardItem.slideTravelY
                        duration: 480
                        easing.type: Easing.InOutCubic
                    }
                    NumberAnimation {
                        target: cardItem
                        property: "scale"
                        to: 0.94
                        duration: 460
                        easing.type: Easing.InOutCubic
                    }
                    onFinished: {
                        if (modelData) {
                            notifWindow.finishExitingPopup(modelData);
                        }
                    }
                }

                // Rastreador de interação do usuário
                property bool wasClickedByUser: false
                property bool wasSentToHistory: true

                function pauseAutoCloseForDrag(): void {
                    restoreCountdownDelayTimer.stop();
                    if (!cardItem.willAutoClose || !cardItem.hasStartedCountdown) return;
                    expireTimer.stop();
                    if (liquidDrainAnim.running && !liquidDrainAnim.paused) {
                        liquidDrainAnim.pause();
                    }
                    cardItem.activeRemainingMs = Math.max(120, Math.round(cardItem.effectiveTimeout * cardItem.fillRatio));
                }

                function resumeAutoCloseIfNeeded(): void {
                    if (!cardItem.willAutoClose || exitAnim.running || cardItem.isSwipeDeleting || cardItem.isDraggingX || cardHover.hovered) {
                        return;
                    }
                    if (!cardItem.hasStartedCountdown) {
                        cardItem.tryPresentAndScheduleCountdown();
                        return;
                    }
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

                function swipeDeleteWithAnimation(direction): void {
                    if (cardItem.isSwipeDeleting) return;
                    cardItem.isSwipeDeleting = true;
                    cardItem.isDraggingX = false;
                    preloadImageFailsafeTimer.stop();
                    preloadSwapFailsafeTimer.stop();
                    restoreCountdownDelayTimer.stop();
                    expireTimer.stop();
                    liquidDrainAnim.stop();
                    enterAnim.stop();
                    exitAnim.stop();
                    snapBackAnim.stop();
                    cardItem.hasFinishedPreload = true;
                    swipeExitAnim.targetX = (direction >= 0) ? 240 : -230;
                    swipeExitAnim.restart();
                }

                function dismissWithAnimation(wasClicked) {
                    if (cardItem.isSwipeDeleting) return;
                    let targetNotif = modelData;
                    notifWindow.beginExitingPopup(targetNotif);
                    if (wasClicked === true) {
                        cardItem.wasClickedByUser = true;
                        NotificationHistory.markCriticalInteracted(targetNotif);
                    }
                    preloadImageFailsafeTimer.stop();
                    preloadSwapFailsafeTimer.stop();
                    snapBackAnim.stop();
                    swipeExitAnim.stop();
                    if (!exitAnim.running) {
                        restoreCountdownDelayTimer.stop();
                        expireTimer.stop();
                        liquidDrainAnim.stop();
                        enterAnim.stop();
                        cardItem.hasFinishedPreload = true;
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
                        if (!cardHover.hovered && !exitAnim.running && !cardItem.isDraggingX && !cardItem.isSwipeDeleting) {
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
                        cardItem.dismissWithAnimation(false);
                        NotificationHistory.markNormalPopupCompleted(modelData);
                    }
                }

                HoverHandler {
                    id: cardHover
                    onHoveredChanged: {
                        if (!cardItem.willAutoClose || exitAnim.running || cardItem.isSwipeDeleting) {
                            return;
                        }
                        if (!cardItem.hasStartedCountdown) {
                            if (cardHover.hovered) {
                                restoreCountdownDelayTimer.stop();
                            } else if (!cardItem.isDraggingX) {
                                cardItem.tryPresentAndScheduleCountdown();
                            }
                            return;
                        }
                        if (cardHover.hovered || cardItem.isDraggingX) {
                            cardItem.pauseAutoCloseForDrag();
                        } else {
                            cardItem.resumeAutoCloseIfNeeded();
                        }
                    }
                }

                // Área de clique e arraste horizontal (arrastar para esquerda/direita exclui por completo do histórico)
                MouseArea {
                    id: cardMouse
                    anchors.fill: parent
                    preventStealing: true
                    cursorShape: cardItem.isDraggingX
                        ? Qt.ClosedHandCursor
                        : ((cardItem.isFinalTimerNotif || cardItem.isAlarmNotif) ? Qt.ArrowCursor : Qt.PointingHandCursor)
                    acceptedButtons: Qt.LeftButton | Qt.RightButton

                    onPressed: mouse => {
                        if (mouse.button !== Qt.LeftButton || cardItem.isSwipeDeleting || exitAnim.running) {
                            return;
                        }
                        snapBackAnim.stop();
                        let pt = cardItem.mapToItem(cardWrapper, mouse.x, mouse.y);
                        cardItem.dragStartParentX = pt.x;
                        cardItem.dragLastParentX = pt.x;
                        cardItem.dragLastTimeMs = Date.now();
                        cardItem.swipeVelocityX = 0;
                        cardItem.justDragged = false;
                    }

                    onPositionChanged: mouse => {
                        if (!(mouse.buttons & Qt.LeftButton) || cardItem.isSwipeDeleting || exitAnim.running) {
                            return;
                        }
                        let pt = cardItem.mapToItem(cardWrapper, mouse.x, mouse.y);
                        let dx = pt.x - cardItem.dragStartParentX;
                        if (!cardItem.isDraggingX) {
                            if (Math.abs(dx) < 10) return;
                            cardItem.isDraggingX = true;
                            cardItem.justDragged = true;
                            cardItem.pauseAutoCloseForDrag();
                        }
                        let now = Date.now();
                        let dt = Math.max(8, now - cardItem.dragLastTimeMs);
                        cardItem.swipeVelocityX = (pt.x - cardItem.dragLastParentX) / dt;
                        cardItem.dragLastParentX = pt.x;
                        cardItem.dragLastTimeMs = now;
                        let maxSlide = cardItem.width * 0.72;
                        cardItem.x = Math.max(-maxSlide, Math.min(maxSlide, dx));
                    }

                    onReleased: mouse => {
                        if (cardItem.isDraggingX) {
                            cardItem.justDragged = true;
                            Qt.callLater(function() {
                                cardItem.justDragged = false;
                            });
                            if (cardItem.isSwipeReady) {
                                cardItem.swipeDeleteWithAnimation(cardItem.x >= 0 ? 1 : -1);
                            } else {
                                snapBackAnim.restart();
                            }
                        }
                    }

                    onCanceled: {
                        cardItem.justDragged = false;
                        if (cardItem.isDraggingX && !cardItem.isSwipeDeleting) {
                            snapBackAnim.restart();
                        }
                    }

                    onClicked: mouse => {
                        if (cardItem.justDragged || cardItem.isDraggingX || cardItem.isSwipeDeleting) {
                            cardItem.justDragged = false;
                            return;
                        }
                        // A última notificação de conclusão do timer/tasktimer ou alarme permanece fixa na tela até clicar nos botões dedicados
                        if (cardItem.isFinalTimerNotif || cardItem.isAlarmNotif) {
                            return;
                        }

                        if (mouse.button === Qt.RightButton) {
                            cardItem.dismissWithAnimation(true);
                            return;
                        }

                        // Invoca ação "default" ou abre/foca o app ANTES de encerrar o popup, mantendo saída animada intacta
                        let targetNotif = cardItem.notifObj;
                        notifWindow.beginExitingPopup(targetNotif);
                        let hasDefaultAct = false;
                        if (targetNotif && targetNotif.actions) {
                            for (let i = 0; i < targetNotif.actions.length; i++) {
                                if (targetNotif.actions[i] && targetNotif.actions[i].identifier === "default") {
                                    hasDefaultAct = true;
                                    break;
                                }
                            }
                        }
                        if (hasDefaultAct || cardItem.hasRealApp) {
                            NotificationHistory.invokeNotificationAction(targetNotif, "default", I18n.t("openAction"));
                        } else {
                            NotificationHistory.markCriticalInteracted(targetNotif);
                        }
                        cardItem.dismissWithAnimation(true);
                    }
                }

                // Conteúdo Interno da Notificação (Estética MediaWidget: Imagem/Ícone grande à esquerda + Título, Barra, Corpo e Botões à direita)
                RowLayout {
                    id: cardContent
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    spacing: 12

                    // Imagem própria anexa (prioridade) ou ícone grande do aplicativo / glifo como imagem no canto esquerdo
                    NotifArtTile {
                        id: leftMediaBox
                        Layout.preferredWidth: 78
                        Layout.preferredHeight: 78
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: Math.max(0, Math.round((cardContent.height - 78) * 0.5))
                        tileRadius: 14
                        iconSize: 46
                        glyphSize: 32
                        isCritical: cardItem.isCritical
                        imageSource: cardItem.resolveAttachedImage(cardWrapper.modelData)
                        iconSource: cardItem.resolveAppIcon(cardWrapper.modelData)
                        fallbackGlyph: cardItem.getAppGlyph(
                            cardWrapper.modelData ? cardWrapper.modelData.appName : "",
                            cardWrapper.modelData ? (cardWrapper.modelData.appIcon || cardWrapper.modelData.desktopEntry) : "",
                            cardWrapper.modelData ? cardWrapper.modelData.summary : ""
                        )
                    }

                    // Coluna direita: Título no topo (Theme.fg dinâmico claro/escuro), Barra de Progresso (Theme.accent), Conteúdo e Botões
                    ColumnLayout {
                        id: rightCol
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 6

                        // 1. Título no topo em linha única (corta com "..." e desliza ao posicionar o mouse)
                        MarqueeTitle {
                            Layout.fillWidth: true
                            text: {
                                let sum = (modelData && modelData.summary) ? String(modelData.summary).trim() : "";
                                if (sum.length > 0) return sum;
                                return cardItem.hasRealApp ? cardItem.displayAppName : I18n.t("notification");
                            }
                            pixelSize: 13
                            fontWeight: Font.Bold
                            color: Theme.fg
                            externalHovered: cardHover.hovered
                        }

                        // 2. Barra de Progresso Líquida abaixo do título em Theme.accent (CurveRenderer sem clip: true para zero serrilhado)
                        Item {
                            id: progressTrack
                            Layout.fillWidth: true
                            height: 4
                            visible: cardItem.willAutoClose

                            SmoothRect {
                                anchors.fill: parent
                                radius: 2
                                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.14 : 0.12)
                            }

                            SmoothRect {
                                id: progressFill
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.left: parent.left
                                width: (cardItem.fillRatio <= 0.002)
                                    ? 0
                                    : Math.min(parent.width, Math.max(height, Math.round(parent.width * cardItem.fillRatio)))
                                visible: width > 0
                                radius: 2
                                color: Theme.accent
                            }
                        }

                        // 3. Conteúdo / Corpo da Notificação
                        Text {
                            Layout.fillWidth: true
                            text: (modelData && modelData.body) ? modelData.body : ""
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                            wrapMode: Text.WrapAnywhere
                            maximumLineCount: 4
                            elide: Text.ElideRight
                            lineHeight: 1.2
                            visible: text.length > 0
                        }

                        // 4. Botões Pílula Liquid Glass estilo iPhone 17 abaixo do conteúdo
                        Flow {
                            Layout.fillWidth: true
                            Layout.topMargin: 3
                            spacing: 8
                            visible: cardItem.hasVisibleActionButtons

                            NotifActionButton {
                                visible: cardItem.isFinalTimerNotif
                                fixedWidth: Math.floor((parent.width - 8) / 2)
                                variant: "primary"
                                iconGlyph: "󰑐"
                                text: I18n.t("repeatTimer")
                                onClicked: {
                                    notifWindow.runTimerAction(cardItem.finalTimerId.length > 0 ? ["reset", cardItem.finalTimerId] : ["reset"]);
                                    cardItem.dismissWithAnimation(true);
                                }
                            }

                            NotifActionButton {
                                visible: cardItem.isFinalTimerNotif
                                fixedWidth: Math.floor((parent.width - 8) / 2)
                                variant: "alert"
                                iconGlyph: "󰓛"
                                text: I18n.t("finishTimer")
                                onClicked: {
                                    notifWindow.runTimerAction(cardItem.finalTimerId.length > 0 ? ["stop", cardItem.finalTimerId] : ["stop"]);
                                    cardItem.dismissWithAnimation(true);
                                }
                            }

                            NotifActionButton {
                                visible: cardItem.isAlarmNotif
                                fixedWidth: Math.floor((parent.width - 8) / 2)
                                variant: "primary"
                                iconGlyph: "󰒲"
                                text: I18n.t("snoozeAlarm")
                                onClicked: {
                                    notifWindow.runTimerAction(cardItem.alarmId.length > 0 ? ["alarm-snooze", cardItem.alarmId] : ["alarm-snooze"]);
                                    cardItem.dismissWithAnimation(true);
                                }
                            }

                            NotifActionButton {
                                visible: cardItem.isAlarmNotif
                                fixedWidth: Math.floor((parent.width - 8) / 2)
                                variant: "alert"
                                iconGlyph: "󰓛"
                                text: I18n.t("dismissAlarm")
                                onClicked: {
                                    notifWindow.runTimerAction(cardItem.alarmId.length > 0 ? ["alarm-stop", cardItem.alarmId] : ["alarm-stop"]);
                                    cardItem.dismissWithAnimation(true);
                                }
                            }

                            Repeater {
                                model: (!cardItem.isFinalTimerNotif && !cardItem.isAlarmNotif && modelData) ? modelData.actions : []

                                delegate: NotifActionButton {
                                    readonly property string labelText: {
                                        let txt = (modelData && modelData.text) ? String(modelData.text).trim() : "";
                                        if (txt.length > 0) return txt;
                                        if (modelData && modelData.identifier === "default") return I18n.t("openAction");
                                        return (modelData && modelData.identifier) ? String(modelData.identifier) : "";
                                    }

                                    visible: labelText.length > 0
                                    maxPillWidth: parent.width
                                    variant: "neutral"
                                    text: labelText
                                    onClicked: {
                                        let targetNotif = cardItem.notifObj;
                                        let actId = (modelData && modelData.identifier) ? String(modelData.identifier) : "";
                                        notifWindow.beginExitingPopup(targetNotif);
                                        NotificationHistory.invokeNotificationAction(targetNotif, actId, labelText);
                                        cardItem.dismissWithAnimation(true);
                                    }
                                }
                            }

                            NotifActionButton {
                                visible: cardItem.hasInteractiveActions && !cardItem.isFinalTimerNotif && !cardItem.isAlarmNotif
                                maxPillWidth: parent.width
                                variant: "danger"
                                text: I18n.t("close")
                                onClicked: cardItem.dismissWithAnimation(true)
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
