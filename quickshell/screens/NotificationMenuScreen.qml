import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    property int focusAttempts: 0
    property int selectedIndex: 0
    property string expandedNotifId: ""
    property bool isMediaExpanded: false
    property int loadedCount: initialBatchSize

    // Estado leve da música atual (Spotify via qs-media watch) para a pseudo-notificação persistente
    property bool mediaAvailable: false
    property string mediaTitle: ""
    property string mediaArtist: ""
    property string mediaArtUrl: ""

    readonly property int initialBatchSize: 8
    readonly property int batchStep: 6
    readonly property real maxViewportHeight: 400
    readonly property var allHistory: NotificationHistory.history || []

    signal closeRequested()

    implicitWidth: 360
    implicitHeight: Math.max(132, contentCol.implicitHeight + 24)
    width: implicitWidth
    height: implicitHeight

    focus: true
    Keys.priority: Keys.BeforeItem

    function syncListModel() {
        let total = root.allHistory ? root.allHistory.length : 0;
        let targetCount = Math.min(total, Math.max(root.initialBatchSize, root.loadedCount));
        root.loadedCount = targetCount;

        let common = Math.min(notifListModel.count, targetCount);
        for (let i = 0; i < common; i++) {
            let entry = root.allHistory[i];
            if (!entry) continue;
            let cur = notifListModel.get(i);
            if (!cur || cur.notifId !== entry.id || cur.notifIndex !== i) {
                notifListModel.set(i, { "notifId": entry.id, "notifIndex": i });
            }
        }

        for (let j = common; j < targetCount; j++) {
            let entry = root.allHistory[j];
            if (!entry) continue;
            notifListModel.append({ "notifId": entry.id, "notifIndex": j });
        }

        if (notifListModel.count > targetCount) {
            notifListModel.remove(targetCount, notifListModel.count - targetCount);
        }
    }

    function loadMoreBatch(minTarget) {
        let total = root.allHistory ? root.allHistory.length : 0;
        if (root.loadedCount >= total) return;

        let next = Math.min(total, root.loadedCount + root.batchStep);
        if (minTarget !== undefined && minTarget > next) {
            next = Math.min(total, minTarget);
        }
        if (next <= root.loadedCount) return;

        root.loadedCount = next;
        root.syncListModel();
    }

    function resetAndFocus() {
        NotificationHistory.openMenu();
        selectedIndex = (allHistory && allHistory.length > 0) ? 0 : -1;
        expandedNotifId = "";
        isMediaExpanded = false;
        loadedCount = Math.min(allHistory.length, initialBatchSize);
        notifFlickable.contentY = 0;
        root.syncListModel();
        if (!mediaWatchProc.running) {
            mediaWatchProc.running = true;
        }
        root.focusAttempts = 0;
        root.forceActiveFocus();
        if (!root.activeFocus) {
            focusWatcherTimer.restart();
        }
    }

    function applyCompactMediaJson(raw): void {
        let trimmed = (raw || "").trim();
        if (trimmed.length === 0) return;
        try {
            let obj = JSON.parse(trimmed);
            root.mediaAvailable = (obj.available === true);
            root.mediaTitle = obj.title ? String(obj.title) : "";
            root.mediaArtist = obj.artist ? String(obj.artist) : "";
            root.mediaArtUrl = obj.artUrl ? String(obj.artUrl) : "";
        } catch (e) {}
    }

    function ensureSelectedVisible() {
        if (selectedIndex < 0) {
            notifFlickable.contentY = 0;
            return;
        }
        if (!allHistory || allHistory.length === 0) return;
        let item = notifRepeater.itemAt(selectedIndex);
        if (!item) return;
        let topY = item.y;
        let bottomY = item.y + item.height;
        let viewTop = notifFlickable.contentY;
        let viewBottom = viewTop + notifFlickable.height;

        if (topY < viewTop) {
            notifFlickable.contentY = Math.max(0, topY);
        } else if (bottomY > viewBottom) {
            let maxY = Math.max(0, notifFlickable.contentHeight - notifFlickable.height);
            notifFlickable.contentY = Math.min(maxY, bottomY - notifFlickable.height);
        }
    }

    function moveSelection(delta) {
        let minIdx = -1;
        let maxIdx = (allHistory && allHistory.length > 0) ? (allHistory.length - 1) : -1;
        let next = selectedIndex + delta;
        if (next < minIdx) next = minIdx;
        if (next > maxIdx) next = maxIdx;
        selectedIndex = next;
        if (next >= 0 && next >= root.loadedCount - 2 && root.loadedCount < allHistory.length) {
            root.loadMoreBatch(next + 4);
        }
        Qt.callLater(root.ensureSelectedVisible);
    }

    function toggleSelectedExpansion() {
        if (selectedIndex === -1) {
            root.expandedNotifId = "";
            root.isMediaExpanded = !root.isMediaExpanded;
            Qt.callLater(root.ensureSelectedVisible);
            return;
        }
        if (!allHistory || selectedIndex < 0 || selectedIndex >= allHistory.length) return;
        let item = allHistory[selectedIndex];
        if (!item) return;
        root.isMediaExpanded = false;
        NotificationHistory.markCriticalInteracted(item.id);
        root.expandedNotifId = (root.expandedNotifId === item.id) ? "" : item.id;
        Qt.callLater(root.ensureSelectedVisible);
    }

    function removeSelected() {
        if (!allHistory || selectedIndex < 0 || selectedIndex >= allHistory.length) return;
        let item = allHistory[selectedIndex];
        if (!item) return;
        NotificationHistory.removeNotification(item.id);
    }

    Component.onCompleted: {
        NotificationHistory.openMenu();
        root.resetAndFocus();
    }

    Component.onDestruction: {
        NotificationHistory.closeMenu();
    }

    onActiveFocusChanged: {
        if (activeFocus) {
            focusWatcherTimer.stop();
        }
    }

    onAllHistoryChanged: {
        if (selectedIndex >= allHistory.length) {
            selectedIndex = Math.max(0, allHistory.length - 1);
        }
        if (expandedNotifId.length > 0) {
            let stillExists = false;
            for (let i = 0; i < allHistory.length; i++) {
                if (allHistory[i] && allHistory[i].id === expandedNotifId) {
                    stillExists = true;
                    break;
                }
            }
            if (!stillExists) {
                expandedNotifId = "";
            }
        }
        root.syncListModel();
    }

    Keys.onEscapePressed: event => {
        event.accepted = true;
        root.closeRequested();
    }
    Keys.onUpPressed: event => {
        event.accepted = true;
        root.moveSelection(-1);
    }
    Keys.onDownPressed: event => {
        event.accepted = true;
        root.moveSelection(1);
    }
    Keys.onTabPressed: event => {
        event.accepted = true;
        root.moveSelection(1);
    }
    Keys.onBacktabPressed: event => {
        event.accepted = true;
        root.moveSelection(-1);
    }
    Keys.onReturnPressed: event => {
        event.accepted = true;
        root.toggleSelectedExpansion();
    }
    Keys.onEnterPressed: event => {
        event.accepted = true;
        root.toggleSelectedExpansion();
    }
    Keys.onSpacePressed: event => {
        event.accepted = true;
        root.toggleSelectedExpansion();
    }
    Keys.onDeletePressed: event => {
        event.accepted = true;
        root.removeSelected();
    }

    Timer {
        id: focusWatcherTimer
        interval: 35
        repeat: true
        running: false
        onTriggered: {
            root.focusAttempts++;
            root.forceActiveFocus();
            if (root.activeFocus || root.focusAttempts >= 10) {
                stop();
            }
        }
    }

    ListModel {
        id: notifListModel
    }

    Process {
        id: mediaWatchProc
        command: [Theme.binDir + "/qs-media", "watch"]
        running: root.visible
        stdout: SplitParser {
            onRead: data => {
                root.applyCompactMediaJson(data);
            }
        }
    }

    // Componente sob demanda para visão expandida estilo iPhone (instanciado apenas no card expandido)
    Component {
        id: expandedCardComponent

        Item {
            id: expandedRoot

            readonly property var host: parent
            readonly property var entry: host ? host.entryData : null
            readonly property bool isCritical: host ? host.entryCritical : false
            readonly property bool isFinalTimerNotif: host ? host.entryFinalTimer : false
            readonly property bool isAlarmNotif: host ? host.entryAlarm : false
            readonly property string finalTimerId: host ? host.entryTimerId : ""
            readonly property string alarmId: host ? host.entryAlarmId : ""
            readonly property string displayAppName: host ? host.entryAppName : ""
            readonly property string resolvedIcon: host ? host.entryIcon : ""
            readonly property string appGlyph: host ? host.entryGlyph : "󰂚"
            readonly property var liveActionsList: host ? host.entryActions : []
            readonly property bool hasActionButtons: host ? host.entryHasButtons : false

            implicitHeight: expandedCol.implicitHeight + 26
            height: implicitHeight

            ColumnLayout {
                id: expandedCol
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: 13
                spacing: 9

                // 1. Cabeçalho iOS: Squircle pequeno + Nome do App + Badge Crítico + Tempo + Lixeira Circular
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Rectangle {
                        Layout.preferredWidth: 22
                        Layout.preferredHeight: 22
                        implicitWidth: 22
                        implicitHeight: 22
                        width: 22
                        height: 22
                        radius: 6
                        color: expandedRoot.isCritical
                            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.09 : 0.07)
                        Layout.alignment: Qt.AlignVCenter

                        Image {
                            id: expandedAppIconImg
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: expandedRoot.resolvedIcon
                            visible: status === Image.Ready
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                            smooth: true
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: !expandedAppIconImg.visible
                            text: expandedRoot.appGlyph
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 12
                            color: expandedRoot.isCritical ? Theme.powerOff : Theme.accent
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: expandedRoot.displayAppName.length > 0 ? expandedRoot.displayAppName : I18n.t("notification")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        font.bold: true
                        color: expandedRoot.isCritical ? Theme.powerOff : Theme.accent
                        elide: Text.ElideRight
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Rectangle {
                        visible: expandedRoot.isCritical
                        Layout.preferredHeight: 18
                        Layout.preferredWidth: critBadgeRow.implicitWidth + 10
                        implicitHeight: 18
                        implicitWidth: critBadgeRow.implicitWidth + 10
                        height: 18
                        width: critBadgeRow.implicitWidth + 10
                        radius: 9
                        color: Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.22)
                        border.width: 1
                        border.color: Theme.powerOff
                        Layout.alignment: Qt.AlignVCenter

                        Row {
                            id: critBadgeRow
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

                    Text {
                        visible: !expandedRoot.isCritical
                        text: expandedRoot.entry ? I18n.formatRelativeTime(expandedRoot.entry.timestamp) : ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: Theme.muted
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Rectangle {
                        Layout.preferredWidth: 24
                        Layout.preferredHeight: 24
                        implicitWidth: 24
                        implicitHeight: 24
                        width: 24
                        height: 24
                        radius: 12
                        color: delBtnMouse.containsMouse
                            ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.20)
                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.06 : 0.05)
                        Layout.alignment: Qt.AlignVCenter

                        Behavior on color { ColorAnimation { duration: 120 } }

                        Text {
                            anchors.centerIn: parent
                            text: "󰆴"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: delBtnMouse.containsMouse ? Theme.dangerRed : Theme.muted
                            Behavior on color { ColorAnimation { duration: 120 } }
                        }

                        MouseArea {
                            id: delBtnMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.forceActiveFocus();
                                if (expandedRoot.entry) {
                                    NotificationHistory.removeNotification(expandedRoot.entry.id);
                                }
                            }
                        }
                    }
                }

                // 2. Conteúdo Principal: Imagem Destacada + Título + Corpo + Data Completa
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 11

                    Rectangle {
                        visible: expandedAttachedImg.status === Image.Ready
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
                            id: expandedAttachedImg
                            anchors.fill: parent
                            anchors.margins: 3
                            source: (expandedRoot.entry && expandedRoot.entry.image) ? expandedRoot.entry.image : ""
                            sourceSize.width: 128
                            sourceSize.height: 128
                            fillMode: Image.PreserveAspectFit
                            asynchronous: true
                            cache: true
                            smooth: true
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4
                        Layout.alignment: Qt.AlignTop

                        Text {
                            Layout.fillWidth: true
                            text: (expandedRoot.entry && expandedRoot.entry.summary) ? expandedRoot.entry.summary : ""
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            font.bold: true
                            color: Theme.fg
                            wrapMode: Text.WrapAnywhere
                            maximumLineCount: 4
                            elide: Text.ElideRight
                            visible: text.length > 0
                        }

                        Text {
                            Layout.fillWidth: true
                            text: (expandedRoot.entry && expandedRoot.entry.body) ? expandedRoot.entry.body : ""
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: Theme.muted
                            wrapMode: Text.WrapAnywhere
                            maximumLineCount: 8
                            elide: Text.ElideRight
                            lineHeight: 1.2
                            visible: text.length > 0
                        }

                        Row {
                            spacing: 4
                            opacity: 0.85

                            Text {
                                text: "󰃭"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: Theme.muted
                            }

                            Text {
                                text: expandedRoot.entry ? I18n.formatFullDateTime(expandedRoot.entry.timestamp) : ""
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: Theme.muted
                            }
                        }

                        // 3. Botões Táteis Estilo iOS (ao lado da imagem e abaixo do corpo, sem separador)
                        Flow {
                            Layout.fillWidth: true
                            Layout.topMargin: 3
                            spacing: 8
                            visible: expandedRoot.hasActionButtons

                            Rectangle {
                                visible: expandedRoot.isFinalTimerNotif
                                height: visible ? 32 : 0
                                width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                radius: 11
                                color: repeatMenuMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: "󰑐"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: repeatMenuMouse.containsMouse ? Theme.bg : Theme.accent
                                    }

                                    Text {
                                        text: I18n.t("repeatTimer")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: repeatMenuMouse.containsMouse ? Theme.bg : Theme.accent
                                    }
                                }

                                MouseArea {
                                    id: repeatMenuMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.forceActiveFocus();
                                        let tid = expandedRoot.finalTimerId;
                                        NotificationHistory.runTimerAction(tid.length > 0 ? ["reset", tid] : ["reset"]);
                                        if (expandedRoot.entry) {
                                            NotificationHistory.removeNotification(expandedRoot.entry.id);
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                visible: expandedRoot.isFinalTimerNotif
                                height: visible ? 32 : 0
                                width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                radius: 11
                                color: finishMenuMouse.containsMouse
                                    ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.24)
                                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0, 0, 0, 0.06))

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: "󰓛"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: finishMenuMouse.containsMouse ? Theme.powerOff : Theme.fg
                                    }

                                    Text {
                                        text: I18n.t("finishTimer")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: finishMenuMouse.containsMouse ? Theme.powerOff : Theme.fg
                                    }
                                }

                                MouseArea {
                                    id: finishMenuMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.forceActiveFocus();
                                        let tid = expandedRoot.finalTimerId;
                                        NotificationHistory.runTimerAction(tid.length > 0 ? ["stop", tid] : ["stop"]);
                                        if (expandedRoot.entry) {
                                            NotificationHistory.removeNotification(expandedRoot.entry.id);
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                visible: expandedRoot.isAlarmNotif
                                height: visible ? 32 : 0
                                width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                radius: 11
                                color: snoozeAlarmMenuMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: "󰒲"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: snoozeAlarmMenuMouse.containsMouse ? Theme.bg : Theme.accent
                                    }

                                    Text {
                                        text: I18n.t("snoozeAlarm")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: snoozeAlarmMenuMouse.containsMouse ? Theme.bg : Theme.accent
                                    }
                                }

                                MouseArea {
                                    id: snoozeAlarmMenuMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.forceActiveFocus();
                                        let aid = expandedRoot.alarmId;
                                        NotificationHistory.runTimerAction(aid.length > 0 ? ["alarm-snooze", aid] : ["alarm-snooze"]);
                                        if (expandedRoot.entry) {
                                            NotificationHistory.removeNotification(expandedRoot.entry.id);
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                visible: expandedRoot.isAlarmNotif
                                height: visible ? 32 : 0
                                width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                radius: 11
                                color: stopAlarmMenuMouse.containsMouse
                                    ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.24)
                                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0, 0, 0, 0.06))

                                Behavior on color { ColorAnimation { duration: 120 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 5

                                    Text {
                                        text: "󰓛"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: stopAlarmMenuMouse.containsMouse ? Theme.powerOff : Theme.fg
                                    }

                                    Text {
                                        text: I18n.t("dismissAlarm")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: stopAlarmMenuMouse.containsMouse ? Theme.powerOff : Theme.fg
                                    }
                                }

                                MouseArea {
                                    id: stopAlarmMenuMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.forceActiveFocus();
                                        let aid = expandedRoot.alarmId;
                                        NotificationHistory.runTimerAction(aid.length > 0 ? ["alarm-stop", aid] : ["alarm-stop"]);
                                        if (expandedRoot.entry) {
                                            NotificationHistory.removeNotification(expandedRoot.entry.id);
                                        }
                                    }
                                }
                            }

                            Repeater {
                                model: (!expandedRoot.isFinalTimerNotif && !expandedRoot.isAlarmNotif)
                                    ? expandedRoot.liveActionsList
                                    : []

                                delegate: Rectangle {
                                    id: menuActBtn
                                    readonly property string labelText: {
                                        let txt = (modelData && modelData.text) ? String(modelData.text).trim() : "";
                                        if (txt.length > 0) return txt;
                                        if (modelData && modelData.identifier === "default") return I18n.t("openAction");
                                        return (modelData && modelData.identifier) ? String(modelData.identifier) : "";
                                    }
                                    readonly property int totalActions: expandedRoot.liveActionsList ? expandedRoot.liveActionsList.length : 0

                                    visible: labelText.length > 0
                                    height: visible ? 32 : 0
                                    width: {
                                        if (!visible) return 0;
                                        let availW = parent.width;
                                        if (totalActions === 1) return availW;
                                        if (totalActions === 2) return Math.floor((availW - 8) / 2);
                                        return Math.min(availW, menuActRow.implicitWidth + 24);
                                    }
                                    radius: 11
                                    color: menuActMouse.containsMouse
                                        ? Theme.accentSurface
                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.09) : Qt.rgba(0, 0, 0, 0.06))

                                    Behavior on color { ColorAnimation { duration: 120 } }

                                    Row {
                                        id: menuActRow
                                        anchors.centerIn: parent
                                        spacing: 4

                                        Text {
                                            text: menuActBtn.labelText
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            font.bold: true
                                            color: menuActMouse.containsMouse ? Theme.accent : Theme.fg
                                            elide: Text.ElideRight
                                            maximumLineCount: 1
                                        }
                                    }

                                    MouseArea {
                                        id: menuActMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.forceActiveFocus();
                                            if (modelData && expandedRoot.entry) {
                                                NotificationHistory.markCriticalInteracted(expandedRoot.entry.id);
                                                NotificationHistory.invokeAction(expandedRoot.entry.id, modelData.identifier);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ==============================================================
    // CONTEÚDO PRINCIPAL (Central de Notificações Estilo iOS)
    // ==============================================================
    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 336
        spacing: 10

        // ----------------------------------------------------------
        // CABEÇALHO
        // ----------------------------------------------------------
        RowLayout {
            width: parent.width
            height: 28
            spacing: 8

            Text {
                text: "󰂚"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 15
                color: Theme.fg
                Layout.alignment: Qt.AlignVCenter
            }

            Text {
                text: I18n.t("notifications")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 14
                font.bold: true
                color: Theme.fg
                Layout.alignment: Qt.AlignVCenter
            }

            Rectangle {
                visible: root.allHistory.length > 0
                width: countText.implicitWidth + 12
                height: 18
                radius: 9
                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.12)
                Layout.alignment: Qt.AlignVCenter

                Text {
                    id: countText
                    anchors.centerIn: parent
                    text: String(root.allHistory.length)
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    font.bold: true
                    color: Theme.fg
                }
            }

            Item { Layout.fillWidth: true }

            // Botão circular estilo iOS para limpar todas as notificações
            Rectangle {
                visible: root.allHistory.length > 0
                width: 28
                height: 28
                radius: 14
                color: clearMouse.containsMouse
                    ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.18)
                    : (Theme.isBarTranslucent ? Theme.barGlassCard : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08))
                border.width: 1
                border.color: clearMouse.containsMouse
                    ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.45)
                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0, 0, 0, 0.06))
                Layout.alignment: Qt.AlignVCenter

                Behavior on color { ColorAnimation { duration: 120 } }
                Behavior on border.color { ColorAnimation { duration: 120 } }

                Text {
                    anchors.centerIn: parent
                    text: "󰆴"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: clearMouse.containsMouse ? Theme.dangerRed : Theme.muted
                    Behavior on color { ColorAnimation { duration: 120 } }
                }

                MouseArea {
                    id: clearMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.forceActiveFocus();
                        NotificationHistory.clearAll();
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // PILHA DE CARTÕES FLUTUANTES (PSEUDO-NOTIFICAÇÃO DE MÚSICA + NOTIFICAÇÕES)
        // ----------------------------------------------------------
        Flickable {
            id: notifFlickable
            visible: true
            width: parent.width
            height: Math.min(root.maxViewportHeight, notifItemsCol.implicitHeight)
            contentWidth: width
            contentHeight: notifItemsCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            onContentYChanged: {
                if (root.loadedCount < root.allHistory.length
                        && contentY > 0
                        && (contentY + height >= contentHeight - 100)) {
                    root.loadMoreBatch();
                }
            }

            Column {
                id: notifItemsCol
                width: notifFlickable.width
                spacing: 8

                // Pseudo-notificação persistente da música atual (sempre presente na central)
                Item {
                    id: mediaPseudoItem
                    width: notifItemsCol.width
                    height: root.isMediaExpanded
                        ? Math.max(108, mediaExpandedLoader.item ? mediaExpandedLoader.item.implicitHeight : 140)
                        : 60

                    Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                    Rectangle {
                        id: mediaCardBg
                        anchors.fill: parent
                        radius: 18
                        clip: true
                        color: (root.isMediaExpanded || root.selectedIndex === -1)
                            ? (Theme.isBarTranslucent
                                ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.58 : 0.68)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10))
                            : (mediaCardHover.hovered
                                ? (Theme.isBarTranslucent
                                    ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.54 : 0.64)
                                    : Theme.surfaceHover)
                                : (Theme.isBarTranslucent ? Theme.notifGlassCard : Theme.surface))
                        border.width: 1
                        border.color: (root.selectedIndex === -1 && !root.isMediaExpanded)
                            ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.50)
                            : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.45))

                        Behavior on color { ColorAnimation { duration: 140 } }
                        Behavior on border.color { ColorAnimation { duration: 140 } }

                        // Modo compacto: apenas imagem, título e artista
                        Item {
                            anchors.fill: parent
                            visible: !root.isMediaExpanded

                            MediaPseudoMiniRow {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                available: root.mediaAvailable
                                title: root.mediaTitle
                                artist: root.mediaArtist
                                artUrl: root.mediaArtUrl
                            }
                        }

                        // Modo expandido: todas as funcionalidades da MediaScreen carregadas sob demanda
                        Loader {
                            id: mediaExpandedLoader
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            active: root.isMediaExpanded
                            visible: active && status === Loader.Ready
                            source: Qt.resolvedUrl("MediaScreen.qml")
                            onLoaded: {
                                if (item) {
                                    item.embeddedMode = true;
                                    item.syncStatus();
                                }
                            }
                        }

                        Connections {
                            target: mediaExpandedLoader.item
                            ignoreUnknownSignals: true
                            function onCloseRequested() {
                                root.closeRequested();
                            }
                        }

                        HoverHandler {
                            id: mediaCardHover
                            onHoveredChanged: {
                                if (hovered) {
                                    root.selectedIndex = -1;
                                }
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            z: -1
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.forceActiveFocus();
                                root.selectedIndex = -1;
                                root.expandedNotifId = "";
                                root.isMediaExpanded = !root.isMediaExpanded;
                                Qt.callLater(root.ensureSelectedVisible);
                            }
                        }
                    }
                }

                Repeater {
                    id: notifRepeater
                    model: notifListModel

                    delegate: Item {
                        id: itemDelegate
                        width: notifItemsCol.width

                        readonly property string entryId: model.notifId
                        readonly property int itemIdx: model.notifIndex
                        readonly property var notifData: {
                            let list = root.allHistory;
                            if (list && itemIdx >= 0 && itemIdx < list.length && list[itemIdx] && list[itemIdx].id === entryId) {
                                return list[itemIdx];
                            }
                            return NotificationHistory.findById(entryId);
                        }
                        readonly property bool isSelected: root.selectedIndex === itemIdx
                        readonly property bool isExpanded: root.expandedNotifId === entryId
                        readonly property bool isCritical: NotificationHistory.isCriticalNotification(notifData)
                        readonly property bool isFinalTimerNotif: NotificationHistory.isFinalTimerNotification(notifData)
                        readonly property bool isAlarmNotif: NotificationHistory.isAlarmNotification(notifData)
                        readonly property string finalTimerId: (notifData && notifData.timerId) ? String(notifData.timerId).trim() : ""
                        readonly property string alarmId: (notifData && notifData.alarmId) ? String(notifData.alarmId).trim() : ""
                        readonly property string displayAppName: NotificationHistory.getDisplayAppName(notifData)
                        readonly property string resolvedIcon: NotificationHistory.resolveAppIcon(notifData)
                        readonly property string appGlyph: NotificationHistory.getAppGlyph(
                            notifData ? notifData.appName : "",
                            notifData ? (notifData.appIcon || notifData.desktopEntry) : "",
                            notifData ? notifData.summary : ""
                        )
                        readonly property var liveActionsList: NotificationHistory.getLiveActions(notifData, NotificationHistory.liveRevision)
                        readonly property bool hasActionButtons: {
                            if (isFinalTimerNotif || isAlarmNotif) return true;
                            if (!liveActionsList || liveActionsList.length === 0) return false;
                            for (let i = 0; i < liveActionsList.length; i++) {
                                let act = liveActionsList[i];
                                if (!act) continue;
                                let id = String(act.identifier || "").trim();
                                let txt = String(act.text || "").trim();
                                if (txt.length > 0 || id.length > 0) return true;
                            }
                            return false;
                        }

                        height: isExpanded
                            ? Math.max(108, expandedLoader.item ? expandedLoader.item.implicitHeight : 108)
                            : 60

                        Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        Rectangle {
                            id: cardBg
                            anchors.fill: parent
                            radius: 18
                            clip: true
                            color: (isExpanded || isSelected)
                                ? (Theme.isBarTranslucent
                                    ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.58 : 0.68)
                                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10))
                                : (delegateHover.hovered
                                    ? (Theme.isBarTranslucent
                                        ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.54 : 0.64)
                                        : Theme.surfaceHover)
                                    : (Theme.isBarTranslucent ? Theme.notifGlassCard : Theme.surface))
                            border.width: isCritical ? 1.5 : 1
                            border.color: isCritical
                                ? Theme.powerOff
                                : (isSelected && !isExpanded
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.50)
                                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.45)))

                            Behavior on color { ColorAnimation { duration: 140 } }
                            Behavior on border.color { ColorAnimation { duration: 140 } }

                            // --- MODO CONDENSADO (BANNER LEVE ESTILO IPHONE) ---
                            Item {
                                id: collapsedRow
                                anchors.fill: parent
                                visible: !itemDelegate.isExpanded

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 12
                                    spacing: 10

                                    Rectangle {
                                        Layout.preferredWidth: 36
                                        Layout.preferredHeight: 36
                                        implicitWidth: 36
                                        implicitHeight: 36
                                        width: 36
                                        height: 36
                                        radius: 10
                                        color: itemDelegate.isCritical
                                            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.08 : 0.06)
                                        border.width: 1
                                        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0, 0, 0, 0.05)
                                        Layout.alignment: Qt.AlignVCenter

                                        Image {
                                            id: appIconImg
                                            anchors.centerIn: parent
                                            width: 22
                                            height: 22
                                            source: itemDelegate.resolvedIcon
                                            visible: status === Image.Ready
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            visible: !appIconImg.visible
                                            text: itemDelegate.appGlyph
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 16
                                            color: itemDelegate.isCritical ? Theme.powerOff : Theme.accent
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2
                                        Layout.alignment: Qt.AlignVCenter

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6

                                            Text {
                                                Layout.fillWidth: true
                                                text: (itemDelegate.notifData && itemDelegate.notifData.summary)
                                                    ? itemDelegate.notifData.summary
                                                    : itemDelegate.displayAppName
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 12
                                                font.bold: true
                                                color: Theme.fg
                                                elide: Text.ElideRight
                                            }

                                            Rectangle {
                                                visible: itemDelegate.hasActionButtons
                                                width: 6
                                                height: 6
                                                radius: 3
                                                color: itemDelegate.isCritical ? Theme.powerOff : Theme.accent
                                                Layout.alignment: Qt.AlignVCenter
                                            }

                                            Text {
                                                text: itemDelegate.notifData ? I18n.formatRelativeTime(itemDelegate.notifData.timestamp) : ""
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 9
                                                color: Theme.muted
                                                Layout.alignment: Qt.AlignVCenter
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: {
                                                let b = (itemDelegate.notifData && itemDelegate.notifData.body)
                                                    ? String(itemDelegate.notifData.body).replace(/\n/g, " ").trim()
                                                    : "";
                                                if (b.length > 0) return b;
                                                return itemDelegate.displayAppName;
                                            }
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 10
                                            color: Theme.muted
                                            elide: Text.ElideRight
                                            visible: text.length > 0
                                        }
                                    }

                                    Rectangle {
                                        visible: collapsedThumbImg.status === Image.Ready
                                        Layout.preferredWidth: 36
                                        Layout.preferredHeight: 36
                                        Layout.minimumWidth: 36
                                        Layout.minimumHeight: 36
                                        implicitWidth: 36
                                        implicitHeight: 36
                                        width: 36
                                        height: 36
                                        radius: 9
                                        color: "#000000"
                                        border.width: 1
                                        border.color: Qt.rgba(255, 255, 255, 0.10)
                                        clip: true
                                        Layout.alignment: Qt.AlignVCenter

                                        Image {
                                            id: collapsedThumbImg
                                            anchors.fill: parent
                                            anchors.margins: 2
                                            source: (itemDelegate.notifData && itemDelegate.notifData.image) ? itemDelegate.notifData.image : ""
                                            sourceSize.width: 72
                                            sourceSize.height: 72
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            cache: true
                                            smooth: true
                                        }
                                    }
                                }
                            }

                            // --- MODO EXPANDIDO (CARREGADO SOB DEMANDA VIA LOADER) ---
                            Loader {
                                id: expandedLoader
                                property var entryData: itemDelegate.notifData
                                property bool entryCritical: itemDelegate.isCritical
                                property bool entryFinalTimer: itemDelegate.isFinalTimerNotif
                                property bool entryAlarm: itemDelegate.isAlarmNotif
                                property string entryTimerId: itemDelegate.finalTimerId
                                property string entryAlarmId: itemDelegate.alarmId
                                property string entryAppName: itemDelegate.displayAppName
                                property string entryIcon: itemDelegate.resolvedIcon
                                property string entryGlyph: itemDelegate.appGlyph
                                property var entryActions: itemDelegate.liveActionsList
                                property bool entryHasButtons: itemDelegate.hasActionButtons

                                anchors.top: parent.top
                                anchors.left: parent.left
                                anchors.right: parent.right
                                active: itemDelegate.isExpanded
                                visible: active && status === Loader.Ready
                                sourceComponent: expandedCardComponent
                            }

                            HoverHandler {
                                id: delegateHover
                                onHoveredChanged: {
                                    if (hovered && itemDelegate.itemIdx >= 0) {
                                        root.selectedIndex = itemDelegate.itemIdx;
                                    }
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                z: -1
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.forceActiveFocus();
                                    root.selectedIndex = itemDelegate.itemIdx;
                                    root.isMediaExpanded = false;
                                    NotificationHistory.markCriticalInteracted(itemDelegate.entryId);
                                    root.expandedNotifId = (root.expandedNotifId === itemDelegate.entryId) ? "" : itemDelegate.entryId;
                                    Qt.callLater(root.ensureSelectedVisible);
                                }
                            }
                        }
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // ESTADO VAZIO (Abaixo da pseudo-notificação persistente de música)
        // ----------------------------------------------------------
        Rectangle {
            visible: root.allHistory.length === 0
            width: parent.width
            height: 82
            radius: 18
            color: Theme.isBarTranslucent ? Theme.notifGlassCard : Theme.surface
            border.width: 1
            border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(1, 1, 1, 0.42)

            Column {
                anchors.centerIn: parent
                spacing: 6

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "󰂚"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 20
                    color: Theme.muted
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: I18n.t("noNotifications")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.muted
                }
            }
        }
    }
}
