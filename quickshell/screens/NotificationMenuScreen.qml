import QtQuick
import QtQuick.Layouts
import Quickshell
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    property int focusAttempts: 0
    property int selectedIndex: 0
    property string expandedNotifId: ""
    property int loadedCount: initialBatchSize
    property double nowMs: Date.now()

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
        nowMs = Date.now();
        selectedIndex = (allHistory && allHistory.length > 0) ? 0 : -1;
        expandedNotifId = "";
        loadedCount = Math.min(allHistory.length, initialBatchSize);
        notifFlickable.contentY = 0;
        root.syncListModel();
        root.focusAttempts = 0;
        root.forceActiveFocus();
        if (!root.activeFocus) {
            focusWatcherTimer.restart();
        }
    }

    function ensureSelectedVisible() {
        if (!allHistory || allHistory.length === 0 || selectedIndex < 0) return;
        let item = notifRepeater.itemAt(selectedIndex);
        if (!item) return;
        let topY = notifItemsCol.y + item.y - 6;
        let bottomY = notifItemsCol.y + item.y + item.height + 18;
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
        if (!allHistory || allHistory.length === 0) {
            selectedIndex = -1;
            return;
        }
        let next = selectedIndex + delta;
        if (next < 0) next = 0;
        if (next >= allHistory.length) next = allHistory.length - 1;
        selectedIndex = next;
        if (next >= root.loadedCount - 2 && root.loadedCount < allHistory.length) {
            root.loadMoreBatch(next + 4);
        }
        Qt.callLater(root.ensureSelectedVisible);
    }

    function toggleSelectedExpansion() {
        if (!allHistory || selectedIndex < 0 || selectedIndex >= allHistory.length) return;
        let item = allHistory[selectedIndex];
        if (!item) return;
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

    onVisibleChanged: {
        if (visible) {
            root.nowMs = Date.now();
        }
    }

    Timer {
        id: relativeTimeRefreshTimer
        interval: 15000
        repeat: true
        running: root.visible
        onTriggered: root.nowMs = Date.now()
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

    // Componente sob demanda para visão expandida estilo MediaWidget (imagem/ícone grande à esquerda + título, corpo e botões à direita)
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
            readonly property string entryImage: host ? host.entryImage : ""
            readonly property string appGlyph: host ? host.entryGlyph : "󰂚"
            readonly property var liveActionsList: host ? host.entryActions : []
            readonly property bool hasActionButtons: host ? host.entryHasButtons : false
            readonly property bool cardHovered: host ? host.entryHovered : false

            implicitHeight: Math.max(102, expandedRow.implicitHeight + 24)
            height: implicitHeight

            RowLayout {
                id: expandedRow
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: 12
                spacing: 12

                // Imagem própria anexa (prioridade) ou ícone grande do aplicativo / glifo como imagem no canto esquerdo
                NotifArtTile {
                    Layout.preferredWidth: 78
                    Layout.preferredHeight: 78
                    Layout.alignment: Qt.AlignVCenter
                    tileRadius: 14
                    iconSize: 46
                    glyphSize: 32
                    isCritical: expandedRoot.isCritical
                    imageSource: expandedRoot.entryImage
                    iconSource: expandedRoot.resolvedIcon
                    fallbackGlyph: expandedRoot.appGlyph
                }

                // Coluna direita: apenas Título no topo (Theme.fg), botão discreto de exclusão, Conteúdo e Botões
                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 6

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        MarqueeTitle {
                            Layout.fillWidth: true
                            text: {
                                let sum = (expandedRoot.entry && expandedRoot.entry.summary) ? String(expandedRoot.entry.summary).trim() : "";
                                if (sum.length > 0) return sum;
                                return expandedRoot.displayAppName.length > 0 ? expandedRoot.displayAppName : I18n.t("notification");
                            }
                            pixelSize: 13
                            fontWeight: Font.Bold
                            color: Theme.fg
                            externalHovered: expandedRoot.cardHovered
                        }

                        Item {
                            Layout.preferredWidth: 26
                            Layout.preferredHeight: 26
                            implicitWidth: 26
                            implicitHeight: 26
                            width: 26
                            height: 26
                            Layout.alignment: Qt.AlignTop

                            SmoothRect {
                                anchors.fill: parent
                                radius: 13
                                color: delBtnMouse.containsMouse
                                    ? Theme.dangerRed
                                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.10 : 0.07)
                                borderWidth: 1
                                borderColor: delBtnMouse.containsMouse
                                    ? Theme.dangerRed
                                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10))
                                Behavior on color { ColorAnimation { duration: 120 } }
                                Behavior on borderColor { ColorAnimation { duration: 120 } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "󰆴"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: delBtnMouse.containsMouse ? Theme.dangerRedInk : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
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

                    Text {
                        Layout.fillWidth: true
                        text: (expandedRoot.entry && expandedRoot.entry.body) ? expandedRoot.entry.body : ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                        wrapMode: Text.WrapAnywhere
                        maximumLineCount: 8
                        elide: Text.ElideRight
                        lineHeight: 1.2
                        visible: text.length > 0
                    }

                    Flow {
                        Layout.fillWidth: true
                        Layout.topMargin: 3
                        spacing: 8
                        visible: expandedRoot.hasActionButtons

                        NotifActionButton {
                            visible: expandedRoot.isFinalTimerNotif
                            fixedWidth: Math.floor((parent.width - 8) / 2)
                            variant: "primary"
                            iconGlyph: "󰑐"
                            text: I18n.t("repeatTimer")
                            onClicked: {
                                root.forceActiveFocus();
                                let tid = expandedRoot.finalTimerId;
                                NotificationHistory.runTimerAction(tid.length > 0 ? ["reset", tid] : ["reset"]);
                                if (expandedRoot.entry) {
                                    NotificationHistory.removeNotification(expandedRoot.entry.id);
                                }
                            }
                        }

                        NotifActionButton {
                            visible: expandedRoot.isFinalTimerNotif
                            fixedWidth: Math.floor((parent.width - 8) / 2)
                            variant: "alert"
                            iconGlyph: "󰓛"
                            text: I18n.t("finishTimer")
                            onClicked: {
                                root.forceActiveFocus();
                                let tid = expandedRoot.finalTimerId;
                                NotificationHistory.runTimerAction(tid.length > 0 ? ["stop", tid] : ["stop"]);
                                if (expandedRoot.entry) {
                                    NotificationHistory.removeNotification(expandedRoot.entry.id);
                                }
                            }
                        }

                        NotifActionButton {
                            visible: expandedRoot.isAlarmNotif
                            fixedWidth: Math.floor((parent.width - 8) / 2)
                            variant: "primary"
                            iconGlyph: "󰒲"
                            text: I18n.t("snoozeAlarm")
                            onClicked: {
                                root.forceActiveFocus();
                                let aid = expandedRoot.alarmId;
                                NotificationHistory.runTimerAction(aid.length > 0 ? ["alarm-snooze", aid] : ["alarm-snooze"]);
                                if (expandedRoot.entry) {
                                    NotificationHistory.removeNotification(expandedRoot.entry.id);
                                }
                            }
                        }

                        NotifActionButton {
                            visible: expandedRoot.isAlarmNotif
                            fixedWidth: Math.floor((parent.width - 8) / 2)
                            variant: "alert"
                            iconGlyph: "󰓛"
                            text: I18n.t("dismissAlarm")
                            onClicked: {
                                root.forceActiveFocus();
                                let aid = expandedRoot.alarmId;
                                NotificationHistory.runTimerAction(aid.length > 0 ? ["alarm-stop", aid] : ["alarm-stop"]);
                                if (expandedRoot.entry) {
                                    NotificationHistory.removeNotification(expandedRoot.entry.id);
                                }
                            }
                        }

                        Repeater {
                            model: (!expandedRoot.isFinalTimerNotif && !expandedRoot.isAlarmNotif)
                                ? expandedRoot.liveActionsList
                                : []

                            delegate: NotifActionButton {
                                readonly property string labelText: {
                                    let txt = (modelData && modelData.text) ? String(modelData.text).trim() : "";
                                    if (txt.length > 0) return txt;
                                    if (modelData && modelData.identifier === "default") return I18n.t("openAction");
                                    return (modelData && modelData.identifier) ? String(modelData.identifier) : "";
                                }
                                readonly property int totalActions: expandedRoot.liveActionsList ? expandedRoot.liveActionsList.length : 0

                                visible: labelText.length > 0
                                fixedWidth: {
                                    if (!visible) return 0;
                                    let availW = parent.width;
                                    if (totalActions === 1) return availW;
                                    if (totalActions === 2) return Math.floor((availW - 8) / 2);
                                    return -1;
                                }
                                maxPillWidth: parent.width
                                variant: "neutral"
                                text: labelText
                                onClicked: {
                                    root.forceActiveFocus();
                                    if (modelData && expandedRoot.entry) {
                                        NotificationHistory.invokeNotificationAction(expandedRoot.entry, modelData.identifier, labelText);
                                        root.closeRequested();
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
        // PILHA DE CARTÕES FLUTUANTES
        // ----------------------------------------------------------
        Flickable {
            id: notifFlickable
            visible: root.allHistory.length > 0
            x: -12
            width: root.width
            height: Math.min(root.maxViewportHeight, notifItemsCol.implicitHeight + 28)
            contentWidth: width
            contentHeight: notifItemsCol.implicitHeight + 28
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
                x: 16
                y: 8
                width: notifFlickable.width - 32
                spacing: 10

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
                        readonly property bool isHighlighted: isSelected || isExpanded
                        property real floatLiftY: isHighlighted ? -3 : 0

                        Behavior on floatLiftY { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        z: isHighlighted ? 10 : 0
                        readonly property bool isCritical: NotificationHistory.isCriticalNotification(notifData)
                        readonly property bool isFinalTimerNotif: NotificationHistory.isFinalTimerNotification(notifData)
                        readonly property bool isAlarmNotif: NotificationHistory.isAlarmNotification(notifData)
                        readonly property string finalTimerId: (notifData && notifData.timerId) ? String(notifData.timerId).trim() : ""
                        readonly property string alarmId: (notifData && notifData.alarmId) ? String(notifData.alarmId).trim() : ""
                        readonly property string displayAppName: NotificationHistory.getDisplayAppName(notifData)
                        readonly property string resolvedIcon: NotificationHistory.resolveAppIcon(notifData)
                        readonly property string resolvedImage: NotificationHistory.resolveAttachedImage(notifData)
                        readonly property string appGlyph: NotificationHistory.getAppGlyph(
                            notifData ? notifData.appName : "",
                            notifData ? (notifData.appIcon || notifData.desktopEntry) : "",
                            notifData ? notifData.summary : ""
                        )
                        readonly property var liveActionsList: NotificationHistory.getLiveActions(notifData, NotificationHistory.liveRevision)
                        readonly property string timeAgoText: (notifData && notifData.timestamp)
                            ? I18n.formatRelativeTime(notifData.timestamp, root.nowMs)
                            : ""
                        readonly property int timeHeaderHeight: timeAgoText.length > 0 ? 15 : 0
                        readonly property int cardHeight: isExpanded
                            ? Math.ceil(Math.max(102, expandedLoader.item ? expandedLoader.item.implicitHeight : 102))
                            : 64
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

                        height: cardHeight + timeHeaderHeight

                        Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                        Text {
                            visible: itemDelegate.timeAgoText.length > 0
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 8
                            anchors.rightMargin: 8
                            height: 12
                            verticalAlignment: Text.AlignVCenter
                            text: itemDelegate.timeAgoText
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            font.weight: Font.DemiBold
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.72)
                            opacity: itemDelegate.isHighlighted ? 1.0 : 0.60
                            elide: Text.ElideRight

                            Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                        }

                        // Sombra de tamanho integral exatamente atrás do cartão flutuante selecionado (sem vazar dentro do vidro)
                        Item {
                            id: selectionShadow
                            anchors.fill: cardBg
                            z: -1
                            opacity: itemDelegate.isHighlighted ? 1.0 : 0.0
                            visible: opacity > 0.01
                            scale: cardBg.scale
                            transform: Translate { y: itemDelegate.floatLiftY }

                            readonly property int padX: 14
                            readonly property int padTop: 8
                            readonly property int padBot: 18

                            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                            Canvas {
                                id: shadowCanvas
                                x: -selectionShadow.padX
                                y: -selectionShadow.padTop
                                width: selectionShadow.width + (selectionShadow.padX * 2)
                                height: selectionShadow.height + selectionShadow.padTop + selectionShadow.padBot
                                renderTarget: Canvas.Image
                                antialiasing: true
                                enabled: false

                                readonly property int cardW: Math.round(selectionShadow.width)
                                readonly property int cardH: Math.round(selectionShadow.height)
                                readonly property bool darkTheme: Theme.isDark

                                Component.onCompleted: requestPaint()
                                onCardWChanged: requestPaint()
                                onCardHChanged: requestPaint()
                                onDarkThemeChanged: requestPaint()

                                function drawRoundedRect(ctx, rx, ry, rw, rh, rr) {
                                    let rad = Math.max(0, Math.min(rr, rw * 0.5, rh * 0.5));
                                    ctx.beginPath();
                                    ctx.moveTo(rx + rad, ry);
                                    ctx.lineTo(rx + rw - rad, ry);
                                    ctx.arcTo(rx + rw, ry, rx + rw, ry + rad, rad);
                                    ctx.lineTo(rx + rw, ry + rh - rad);
                                    ctx.arcTo(rx + rw, ry + rh, rx + rw - rad, ry + rh, rad);
                                    ctx.lineTo(rx + rad, ry + rh);
                                    ctx.arcTo(rx, ry + rh, rx, ry + rh - rad, rad);
                                    ctx.lineTo(rx, ry + rad);
                                    ctx.arcTo(rx, ry, rx + rad, ry, rad);
                                    ctx.closePath();
                                }

                                onPaint: {
                                    let ctx = getContext("2d");
                                    if (!ctx) return;

                                    let cw = width;
                                    let ch = height;
                                    let w = shadowCanvas.cardW;
                                    let h = shadowCanvas.cardH;
                                    if (cw <= 0 || ch <= 0 || w <= 4 || h <= 4) return;

                                    ctx.clearRect(0, 0, cw, ch);

                                    let peak = shadowCanvas.darkTheme ? 0.54 : 0.28;
                                    let steps = 10;
                                    let totalWeight = 0;
                                    let weights = [];
                                    for (let i = 0; i < steps; i++) {
                                        let t = i / (steps - 1);
                                        let wgt = Math.pow(1.0 - t, 1.8);
                                        weights.push(wgt);
                                        totalWeight += wgt;
                                    }

                                    ctx.globalCompositeOperation = "source-over";
                                    for (let i = steps - 1; i >= 0; i--) {
                                        let t = i / (steps - 1);
                                        let exp = 0.5 + t * 11.5;
                                        let dropY = 2.0 + t * 6.0;
                                        let alpha = Math.min(0.22, (peak * 1.1) * (weights[i] / totalWeight));
                                        if (alpha <= 0.001) continue;

                                        ctx.fillStyle = "rgba(0, 0, 0, " + alpha.toFixed(4) + ")";
                                        drawRoundedRect(
                                            ctx,
                                            selectionShadow.padX - exp,
                                            selectionShadow.padTop - exp * 0.35 + dropY,
                                            w + exp * 2.0,
                                            h + exp * 1.15,
                                            18 + exp
                                        );
                                        ctx.fill();
                                    }

                                    // Recorta exatamente a área interna do cartão para manter a sombra apenas ao redor/por trás sem escurecer o vidro
                                    ctx.globalCompositeOperation = "destination-out";
                                    ctx.fillStyle = "#000000";
                                    drawRoundedRect(ctx, selectionShadow.padX, selectionShadow.padTop, w, h, 18);
                                    ctx.fill();

                                    ctx.globalCompositeOperation = "source-over";
                                }
                            }
                        }

                        Item {
                            id: cardBg
                            anchors.top: parent.top
                            anchors.topMargin: itemDelegate.timeHeaderHeight
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            opacity: itemDelegate.isHighlighted ? 1.0 : 0.64
                            scale: itemDelegate.isHighlighted ? 1.015 : 1.0
                            transform: Translate { y: itemDelegate.floatLiftY }

                            Behavior on opacity { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
                            Behavior on scale { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                            SmoothRect {
                                anchors.fill: parent
                                radius: 18
                                color: itemDelegate.isHighlighted
                                    ? (Theme.isBarTranslucent
                                        ? Qt.rgba(Theme.bg.r, Theme.bg.g, Theme.bg.b, Theme.isDark ? 0.62 : 0.72)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.11))
                                    : (Theme.isBarTranslucent ? Theme.notifGlassCard : Theme.surface)
                                borderWidth: isCritical ? 1.5 : 1
                                borderColor: isCritical
                                    ? Theme.powerOff
                                    : (isSelected && !isExpanded
                                        ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.52)
                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.45)))

                                Behavior on color { ColorAnimation { duration: 140 } }
                                Behavior on borderColor { ColorAnimation { duration: 140 } }
                            }

                            // --- MODO CONDENSADO (IMAGEM/ÍCONE À ESQUERDA + TÍTULO E CONTEÚDO À DIREITA) ---
                            Item {
                                id: collapsedRow
                                anchors.fill: parent
                                visible: !itemDelegate.isExpanded

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 12
                                    spacing: 10

                                    NotifArtTile {
                                        Layout.preferredWidth: 44
                                        Layout.preferredHeight: 44
                                        Layout.alignment: Qt.AlignVCenter
                                        tileRadius: 11
                                        iconSize: 26
                                        glyphSize: 18
                                        isCritical: itemDelegate.isCritical
                                        imageSource: itemDelegate.resolvedImage
                                        iconSource: itemDelegate.resolvedIcon
                                        fallbackGlyph: itemDelegate.appGlyph
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 2
                                        Layout.alignment: Qt.AlignVCenter

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6

                                            MarqueeTitle {
                                                Layout.fillWidth: true
                                                text: (itemDelegate.notifData && itemDelegate.notifData.summary)
                                                    ? itemDelegate.notifData.summary
                                                    : itemDelegate.displayAppName
                                                pixelSize: 12
                                                fontWeight: Font.Bold
                                                color: Theme.fg
                                                externalHovered: delegateHover.hovered
                                            }

                                            Rectangle {
                                                visible: itemDelegate.hasActionButtons
                                                width: 6
                                                height: 6
                                                radius: 3
                                                color: itemDelegate.isCritical ? Theme.powerOff : Theme.accent
                                                Layout.alignment: Qt.AlignVCenter
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: (itemDelegate.notifData && itemDelegate.notifData.body)
                                                ? String(itemDelegate.notifData.body).replace(/\n/g, " ").trim()
                                                : ""
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 10
                                            font.weight: Font.Medium
                                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                                            elide: Text.ElideRight
                                            visible: text.length > 0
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
                                property string entryImage: itemDelegate.resolvedImage
                                property string entryGlyph: itemDelegate.appGlyph
                                property var entryActions: itemDelegate.liveActionsList
                                property bool entryHasButtons: itemDelegate.hasActionButtons
                                property bool entryHovered: delegateHover.hovered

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
        // ESTADO VAZIO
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
