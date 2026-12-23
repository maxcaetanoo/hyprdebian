import QtQuick
import QtQuick.Layouts
import Quickshell
import ".."
import "../i18n"
import "../components"

// Painel modular de notificações na tela de bloqueio (estilo iPhone):
// Miniatura ocultável na base inferior central, pilha empilhada e lista expansível após desbloqueio biométrico.
Item {
    id: rootPanel

    property Item backdropSource: null
    property var notifications: NotificationHistory.lockScreenNotifications
    property string expandedNotifId: ""
    property bool isMediaExpanded: false
    property bool isPeekVisible: false

    readonly property bool hasMediaCard: WidgetManager.hasLockMediaActive
    readonly property bool hasAnyContent: hasMediaCard || (rootPanel.notifications && rootPanel.notifications.length > 0)
    readonly property bool isUnlocked: NotificationHistory.isLockNotificationsUnlocked
    readonly property bool isPromptingFingerprint: NotificationHistory.isUnlockingNotificationsOnly
    readonly property bool isHoveredAny: bottomHotZoneHover.hovered || stackAreaHover.hovered
    readonly property bool isPanelShown: rootPanel.isUnlocked || rootPanel.isPeekVisible || rootPanel.isHoveredAny
    readonly property bool isListScrollable: unlockedFlickable.interactive
    readonly property real cardWidth: 360
    readonly property real revealProximityPx: 20
    readonly property real maxListHeight: 380

    signal interactionDetected()

    implicitWidth: rootPanel.cardWidth + (rootPanel.revealProximityPx * 2)
    implicitHeight: Math.max(bottomHotZone.height, panelColumn.implicitHeight + 12 + rootPanel.revealProximityPx)
    width: implicitWidth
    height: implicitHeight

    function triggerPeek(): void {
        if (rootPanel.isUnlocked) return;
        rootPanel.isPeekVisible = true;
        peekHideTimer.restart();
    }

    function toggleExpanded(entryId: string): void {
        rootPanel.interactionDetected();
        if (!rootPanel.isUnlocked) {
            NotificationHistory.isUnlockingNotificationsOnly = true;
            return;
        }
        NotificationHistory.markCriticalInteracted(entryId);
        rootPanel.isMediaExpanded = false;
        rootPanel.expandedNotifId = (rootPanel.expandedNotifId === entryId) ? "" : entryId;
    }

    function toggleMediaExpanded(): void {
        rootPanel.interactionDetected();
        if (!rootPanel.isUnlocked) {
            WidgetManager.pendingLockExpandMedia = true;
            NotificationHistory.pendingLockExpandNotifId = "";
            NotificationHistory.isUnlockingNotificationsOnly = true;
            return;
        }
        rootPanel.expandedNotifId = "";
        rootPanel.isMediaExpanded = !rootPanel.isMediaExpanded;
    }

    onNotificationsChanged: {
        if (!rootPanel.notifications || rootPanel.notifications.length === 0) {
            rootPanel.expandedNotifId = "";
            rootPanel.isPeekVisible = false;
            return;
        }
        if (rootPanel.expandedNotifId.length > 0) {
            let found = false;
            for (let i = 0; i < rootPanel.notifications.length; i++) {
                if (rootPanel.notifications[i] && rootPanel.notifications[i].id === rootPanel.expandedNotifId) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                rootPanel.expandedNotifId = "";
            }
        }
    }

    onHasMediaCardChanged: {
        if (rootPanel.hasMediaCard && !rootPanel.isUnlocked && !rootPanel.isPanelShown) {
            rootPanel.triggerPeek();
        } else if (!rootPanel.hasMediaCard) {
            rootPanel.isMediaExpanded = false;
        }
    }

    onIsUnlockedChanged: {
        if (rootPanel.isUnlocked) {
            peekHideTimer.stop();
            rootPanel.isPeekVisible = false;
            if (WidgetManager.pendingLockExpandMedia && rootPanel.hasMediaCard) {
                WidgetManager.pendingLockExpandMedia = false;
                rootPanel.expandedNotifId = "";
                rootPanel.isMediaExpanded = true;
            } else if (NotificationHistory.pendingLockExpandNotifId.length > 0) {
                let targetId = NotificationHistory.pendingLockExpandNotifId;
                NotificationHistory.pendingLockExpandNotifId = "";
                NotificationHistory.markCriticalInteracted(targetId);
                rootPanel.isMediaExpanded = false;
                rootPanel.expandedNotifId = targetId;
            }
        } else {
            rootPanel.expandedNotifId = "";
            rootPanel.isMediaExpanded = false;
            WidgetManager.pendingLockExpandMedia = false;
        }
    }

    onIsHoveredAnyChanged: {
        if (rootPanel.isHoveredAny) {
            hoverHideGraceTimer.stop();
            rootPanel.interactionDetected();
        } else if (!rootPanel.isUnlocked && rootPanel.isPeekVisible) {
            hoverHideGraceTimer.restart();
        }
    }

    Component.onCompleted: {
        if (rootPanel.hasAnyContent && !rootPanel.isUnlocked) {
            rootPanel.triggerPeek();
        }
    }

    Connections {
        target: NotificationHistory
        function onLockNotificationArrived() {
            rootPanel.triggerPeek();
        }
    }

    Timer {
        id: peekHideTimer
        interval: 4000
        repeat: false
        onTriggered: {
            if (!rootPanel.isHoveredAny && !rootPanel.isUnlocked) {
                rootPanel.isPeekVisible = false;
            }
        }
    }

    Timer {
        id: hoverHideGraceTimer
        interval: 350
        repeat: false
        onTriggered: {
            if (!rootPanel.isHoveredAny && !rootPanel.isUnlocked) {
                rootPanel.isPeekVisible = false;
            }
        }
    }

    // Faixa expandida em 20px em todas as direções ao redor da área da notificação para reexibi-la ao aproximar o cursor
    Item {
        id: bottomHotZone
        readonly property real lockedAreaHeight: (lockedStackContainer.height > 0 ? lockedStackContainer.height : 60)
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        width: rootPanel.cardWidth + (rootPanel.revealProximityPx * 2)
        height: rootPanel.isUnlocked ? 22 : (12 + lockedAreaHeight + rootPanel.revealProximityPx)
        z: 30

        HoverHandler {
            id: bottomHotZoneHover
        }

        // Indicador sutil na borda inferior quando recolhido
        Rectangle {
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 5
            anchors.horizontalCenter: parent.horizontalCenter
            width: 44
            height: 4
            radius: 2
            visible: !rootPanel.isPanelShown && rootPanel.hasAnyContent
            color: rootPanel.isPromptingFingerprint ? Theme.accent : Theme.muted
            opacity: rootPanel.isHoveredAny ? 0.9 : 0.48

            Behavior on opacity { NumberAnimation { duration: 180 } }
        }
    }

    // Container principal animado (desliza para fora da borda inferior quando oculto)
    Item {
        id: slideStage
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 12
        anchors.horizontalCenter: parent.horizontalCenter
        width: rootPanel.cardWidth
        height: panelColumn.implicitHeight
        opacity: rootPanel.isPanelShown ? 1.0 : 0.0
        visible: opacity > 0.01

        transform: Translate {
            id: slideTranslate
            y: rootPanel.isPanelShown ? 0 : (panelColumn.implicitHeight + 28)

            Behavior on y {
                NumberAnimation { duration: 260; easing.type: Easing.OutCubic }
            }
        }

        Behavior on opacity {
            NumberAnimation { duration: 210; easing.type: Easing.OutCubic }
        }

        HoverHandler {
            id: stackAreaHover
        }

        Column {
            id: panelColumn
            width: parent.width
            spacing: 8

            // Pílula de status biométrico / instrução de gesto de desbloqueio
            Rectangle {
                id: statusHintPill
                visible: rootPanel.isPromptingFingerprint || rootPanel.isUnlocked
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(parent.width, statusHintRow.implicitWidth + 22)
                height: visible ? 26 : 0
                radius: 13
                color: "transparent"
                border.width: 1
                border.color: rootPanel.isPromptingFingerprint
                    ? Theme.accent
                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0.48))

                LockGlassSurface {
                    backdropSource: rootPanel.backdropSource
                    slideY: slideTranslate.y
                    radius: statusHintPill.radius
                    showLiquidRim: !rootPanel.isPromptingFingerprint
                }

                Row {
                    id: statusHintRow
                    anchors.centerIn: parent
                    spacing: 6

                    Text {
                        text: rootPanel.isPromptingFingerprint ? "󰈷" : "󰁞"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: Theme.accent
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: rootPanel.isPromptingFingerprint
                            ? I18n.t("lockNotifUnlockHint")
                            : I18n.t("lockNotifSwipeHint")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }

            // 1. MODO BLOQUEADO: Miniatura estilo NotificationMenuScreen + pilha empilhada estilo iPhone
            Item {
                id: lockedStackContainer
                visible: !rootPanel.isUnlocked && rootPanel.hasAnyContent
                width: parent.width
                height: visible ? (frontMiniCard.height + (stackDepth > 0 ? (stackDepth * 8) : 0)) : 0

                readonly property bool frontIsMedia: rootPanel.hasMediaCard
                readonly property var topEntry: (!frontIsMedia && rootPanel.notifications && rootPanel.notifications.length > 0) ? rootPanel.notifications[0] : null
                readonly property int notifCount: rootPanel.notifications ? rootPanel.notifications.length : 0
                readonly property int stackCount: notifCount + (frontIsMedia ? 1 : 0)
                readonly property int stackDepth: Math.min(2, Math.max(0, stackCount - 1))

                // Carta de fundo #2 (3+ notificações)
                Rectangle {
                    visible: lockedStackContainer.stackDepth >= 2
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 14
                    width: parent.width - 28
                    height: 54
                    radius: 13
                    color: "transparent"
                    opacity: 0.65
                    border.width: 1
                    border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(1, 1, 1, 0.40)

                    LockGlassSurface {
                        backdropSource: rootPanel.backdropSource
                        slideY: slideTranslate.y
                        radius: 13
                        showLiquidRim: false
                    }
                }

                // Carta de fundo #1 (2+ notificações)
                Rectangle {
                    visible: lockedStackContainer.stackDepth >= 1
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 7
                    width: parent.width - 14
                    height: 56
                    radius: 14
                    color: "transparent"
                    opacity: 0.84
                    border.width: 1
                    border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.16) : Qt.rgba(1, 1, 1, 0.45)

                    LockGlassSurface {
                        backdropSource: rootPanel.backdropSource
                        slideY: slideTranslate.y
                        radius: 14
                        showLiquidRim: false
                    }
                }

                // Miniatura frontal idêntica ao card condensado de NotificationMenuScreen.qml
                Rectangle {
                    id: frontMiniCard
                    readonly property var entry: lockedStackContainer.topEntry
                    readonly property bool isCritical: NotificationHistory.isCriticalNotification(entry)
                    readonly property string resolvedIcon: NotificationHistory.resolveAppIcon(entry)
                    readonly property string appGlyph: NotificationHistory.getAppGlyph(entry ? entry.appName : "", entry ? (entry.appIcon || entry.desktopEntry) : "", entry ? entry.summary : "")
                    readonly property string displayAppName: NotificationHistory.getDisplayAppName(entry)

                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 0
                    width: parent.width
                    height: 60
                    radius: 15
                    color: "transparent"
                    border.width: isCritical ? 1.5 : 1
                    border.color: isCritical
                        ? Theme.powerOff
                        : (miniCardHover.hovered
                            ? Theme.accent
                            : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(1, 1, 1, 0.54)))

                    Behavior on border.color { ColorAnimation { duration: 150 } }

                    LockGlassSurface {
                        backdropSource: rootPanel.backdropSource
                        slideY: slideTranslate.y
                        radius: frontMiniCard.radius
                        showLiquidRim: !frontMiniCard.isCritical && !miniCardHover.hovered
                    }

                    MediaPseudoMiniRow {
                        visible: lockedStackContainer.frontIsMedia
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        available: true
                        title: WidgetManager.lockScreenMediaTitle
                        artist: WidgetManager.lockScreenMediaArtist
                        artUrl: WidgetManager.lockScreenMediaArtUrl
                        moreCount: lockedStackContainer.notifCount
                    }

                    RowLayout {
                        visible: !lockedStackContainer.frontIsMedia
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
                            color: frontMiniCard.isCritical
                                ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.08 : 0.06)
                            border.width: 1
                            border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0, 0, 0, 0.05)
                            Layout.alignment: Qt.AlignVCenter

                            Image {
                                id: miniIconImg
                                anchors.centerIn: parent
                                width: 22
                                height: 22
                                source: frontMiniCard.resolvedIcon
                                visible: status === Image.Ready
                                fillMode: Image.PreserveAspectFit
                                asynchronous: true
                                smooth: true
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: !miniIconImg.visible
                                text: frontMiniCard.appGlyph
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 16
                                color: frontMiniCard.isCritical ? Theme.powerOff : Theme.accent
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
                                    text: (frontMiniCard.entry && frontMiniCard.entry.summary)
                                        ? frontMiniCard.entry.summary
                                        : frontMiniCard.displayAppName
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    font.bold: true
                                    color: Theme.fg
                                    elide: Text.ElideRight
                                }

                                Rectangle {
                                    visible: lockedStackContainer.stackCount > 1
                                    Layout.preferredHeight: 16
                                    Layout.preferredWidth: moreCountTxt.implicitWidth + 10
                                    implicitHeight: 16
                                    implicitWidth: moreCountTxt.implicitWidth + 10
                                    radius: 8
                                    color: Theme.accentSurface
                                    Layout.alignment: Qt.AlignVCenter

                                    Text {
                                        id: moreCountTxt
                                        anchors.centerIn: parent
                                        text: I18n.t("lockNotifMoreCount").arg(lockedStackContainer.stackCount - 1)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        font.bold: true
                                        color: Theme.accent
                                    }
                                }

                                Text {
                                    text: frontMiniCard.entry ? I18n.formatRelativeTime(frontMiniCard.entry.timestamp) : ""
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                    Layout.alignment: Qt.AlignVCenter
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: {
                                    let b = (frontMiniCard.entry && frontMiniCard.entry.body)
                                        ? String(frontMiniCard.entry.body).replace(/\n/g, " ").trim()
                                        : "";
                                    if (b.length > 0) return b;
                                    return frontMiniCard.displayAppName;
                                }
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: Theme.muted
                                elide: Text.ElideRight
                                visible: text.length > 0
                            }
                        }

                        Rectangle {
                            visible: miniThumbImg.status === Image.Ready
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
                                id: miniThumbImg
                                anchors.fill: parent
                                anchors.margins: 2
                                source: (frontMiniCard.entry && frontMiniCard.entry.image) ? frontMiniCard.entry.image : ""
                                sourceSize.width: 72
                                sourceSize.height: 72
                                fillMode: Image.PreserveAspectFit
                                asynchronous: true
                                cache: true
                                smooth: true
                            }
                        }
                    }

                    HoverHandler {
                        id: miniCardHover
                    }

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            rootPanel.interactionDetected();
                            if (lockedStackContainer.frontIsMedia) {
                                WidgetManager.pendingLockExpandMedia = true;
                                NotificationHistory.pendingLockExpandNotifId = "";
                            } else {
                                WidgetManager.pendingLockExpandMedia = false;
                                NotificationHistory.pendingLockExpandNotifId = (frontMiniCard.entry && frontMiniCard.entry.id)
                                    ? String(frontMiniCard.entry.id)
                                    : "";
                            }
                            NotificationHistory.isUnlockingNotificationsOnly = true;
                        }
                    }
                }
            }

            // 2. MODO DESBLOQUEADO NA TELA DE BLOQUEIO: Lista iPhone expansível
            Flickable {
                id: unlockedFlickable
                visible: rootPanel.isUnlocked && rootPanel.hasAnyContent
                width: parent.width
                height: visible ? Math.min(rootPanel.maxListHeight, unlockedListCol.implicitHeight) : 0
                contentWidth: width
                contentHeight: unlockedListCol.implicitHeight
                interactive: unlockedListCol.implicitHeight > rootPanel.maxListHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                onContentYChanged: rootPanel.interactionDetected()

                Column {
                    id: unlockedListCol
                    width: unlockedFlickable.width
                    spacing: 8

                    // Pseudo-notificação persistente de música na tela de bloqueio (expande com MediaScreen completa)
                    Rectangle {
                        id: lockMediaPseudoCard
                        visible: rootPanel.hasMediaCard
                        width: unlockedListCol.width
                        implicitHeight: rootPanel.isMediaExpanded
                            ? Math.max(108, lockMediaExpandedLoader.item ? lockMediaExpandedLoader.item.implicitHeight : 140)
                            : 60
                        height: visible ? implicitHeight : 0
                        radius: 15
                        clip: true
                        color: "transparent"
                        border.width: 1
                        border.color: (lockMediaHover.hovered || rootPanel.isMediaExpanded)
                            ? Theme.accent
                            : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(1, 1, 1, 0.54))

                        Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on border.color { ColorAnimation { duration: 150 } }

                        LockGlassSurface {
                            backdropSource: rootPanel.backdropSource
                            slideY: slideTranslate.y
                            scrollY: unlockedFlickable.contentY
                            refreshTrigger: rootPanel.isMediaExpanded ? 1 : 0
                            radius: lockMediaPseudoCard.radius
                            showLiquidRim: !lockMediaHover.hovered && !rootPanel.isMediaExpanded
                        }

                        Item {
                            anchors.fill: parent
                            visible: !rootPanel.isMediaExpanded

                            MediaPseudoMiniRow {
                                anchors.fill: parent
                                anchors.leftMargin: 12
                                anchors.rightMargin: 12
                                available: true
                                title: WidgetManager.lockScreenMediaTitle
                                artist: WidgetManager.lockScreenMediaArtist
                                artUrl: WidgetManager.lockScreenMediaArtUrl
                            }
                        }

                        Loader {
                            id: lockMediaExpandedLoader
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            active: rootPanel.isUnlocked && rootPanel.hasMediaCard && rootPanel.isMediaExpanded
                            visible: active && status === Loader.Ready
                            source: Qt.resolvedUrl("MediaScreen.qml")
                            onLoaded: {
                                if (item) {
                                    item.embeddedMode = true;
                                    item.embeddedWidth = rootPanel.cardWidth;
                                    item.syncStatus();
                                }
                            }
                        }

                        HoverHandler {
                            id: lockMediaHover
                        }

                        MouseArea {
                            anchors.fill: parent
                            z: -1
                            cursorShape: Qt.PointingHandCursor
                            onClicked: rootPanel.toggleMediaExpanded()
                        }
                    }

                    Repeater {
                        model: rootPanel.isUnlocked ? rootPanel.notifications : []

                        delegate: Rectangle {
                            id: cardDelegate
                            required property var modelData

                            readonly property var entry: modelData
                            readonly property string entryId: entry ? String(entry.id || "") : ""
                            readonly property bool isExpanded: rootPanel.expandedNotifId === entryId
                            readonly property bool isCritical: NotificationHistory.isCriticalNotification(entry)
                            readonly property bool isFinalTimer: NotificationHistory.isFinalTimerNotification(entry)
                            readonly property bool isAlarm: NotificationHistory.isAlarmNotification(entry)
                            readonly property string timerId: (entry && entry.timerId) ? String(entry.timerId).trim() : ""
                            readonly property string alarmId: (entry && entry.alarmId) ? String(entry.alarmId).trim() : ""
                            readonly property string displayAppName: NotificationHistory.getDisplayAppName(entry)
                            readonly property string resolvedIcon: NotificationHistory.resolveAppIcon(entry)
                            readonly property string appGlyph: NotificationHistory.getAppGlyph(entry ? entry.appName : "", entry ? (entry.appIcon || entry.desktopEntry) : "", entry ? entry.summary : "")
                            readonly property var actionsList: {
                                let _rev = NotificationHistory.liveRevision;
                                return NotificationHistory.getLiveActions(entry, _rev);
                            }
                            readonly property bool hasButtons: isFinalTimer || isAlarm || (actionsList && actionsList.length > 0)

                            width: unlockedListCol.width
                            implicitHeight: isExpanded ? (expandedInnerCol.implicitHeight + 24) : 60
                            height: implicitHeight
                            radius: 15
                            color: "transparent"
                            border.width: isCritical ? 1.5 : 1
                            border.color: isCritical
                                ? Theme.powerOff
                                : (cardDelHover.hovered
                                    ? Theme.accent
                                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(1, 1, 1, 0.54)))
                            clip: true

                            Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                            Behavior on border.color { ColorAnimation { duration: 150 } }

                            LockGlassSurface {
                                backdropSource: rootPanel.backdropSource
                                slideY: slideTranslate.y
                                scrollY: unlockedFlickable.contentY
                                refreshTrigger: cardDelegate.isExpanded ? 1 : 0
                                radius: cardDelegate.radius
                                showLiquidRim: !cardDelegate.isCritical && !cardDelHover.hovered
                            }

                            // Miniatura condensada
                            Item {
                                anchors.fill: parent
                                visible: !cardDelegate.isExpanded

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 12
                                    spacing: 10

                                    Rectangle {
                                        Layout.preferredWidth: 36
                                        Layout.preferredHeight: 36
                                        width: 36
                                        height: 36
                                        radius: 10
                                        color: cardDelegate.isCritical
                                            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.08 : 0.06)
                                        Layout.alignment: Qt.AlignVCenter

                                        Image {
                                            id: delMiniIconImg
                                            anchors.centerIn: parent
                                            width: 22
                                            height: 22
                                            source: cardDelegate.resolvedIcon
                                            visible: status === Image.Ready
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            visible: !delMiniIconImg.visible
                                            text: cardDelegate.appGlyph
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 16
                                            color: cardDelegate.isCritical ? Theme.powerOff : Theme.accent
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
                                                text: (cardDelegate.entry && cardDelegate.entry.summary)
                                                    ? cardDelegate.entry.summary
                                                    : cardDelegate.displayAppName
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 12
                                                font.bold: true
                                                color: Theme.fg
                                                elide: Text.ElideRight
                                            }

                                            Rectangle {
                                                visible: cardDelegate.hasButtons
                                                width: 6
                                                height: 6
                                                radius: 3
                                                color: cardDelegate.isCritical ? Theme.powerOff : Theme.accent
                                                Layout.alignment: Qt.AlignVCenter
                                            }

                                            Text {
                                                text: cardDelegate.entry ? I18n.formatRelativeTime(cardDelegate.entry.timestamp) : ""
                                                font.family: "JetBrainsMono Nerd Font"
                                                font.pixelSize: 9
                                                color: Theme.muted
                                                Layout.alignment: Qt.AlignVCenter
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: {
                                                let b = (cardDelegate.entry && cardDelegate.entry.body)
                                                    ? String(cardDelegate.entry.body).replace(/\n/g, " ").trim()
                                                    : "";
                                                if (b.length > 0) return b;
                                                return cardDelegate.displayAppName;
                                            }
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 10
                                            color: Theme.muted
                                            elide: Text.ElideRight
                                            visible: text.length > 0
                                        }
                                    }
                                }
                            }

                            // Card expandido completo (com corpo, data, imagem, ações e exclusão)
                            ColumnLayout {
                                id: expandedInnerCol
                                visible: cardDelegate.isExpanded
                                z: 2
                                anchors.top: parent.top
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.margins: 12
                                spacing: 8

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8

                                    Rectangle {
                                        Layout.preferredWidth: 22
                                        Layout.preferredHeight: 22
                                        width: 22
                                        height: 22
                                        radius: 6
                                        color: cardDelegate.isCritical
                                            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.18)
                                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.09 : 0.07)

                                        Image {
                                            id: delExpIconImg
                                            anchors.centerIn: parent
                                            width: 14
                                            height: 14
                                            source: cardDelegate.resolvedIcon
                                            visible: status === Image.Ready
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                        }

                                        Text {
                                            anchors.centerIn: parent
                                            visible: !delExpIconImg.visible
                                            text: cardDelegate.appGlyph
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: cardDelegate.isCritical ? Theme.powerOff : Theme.accent
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: cardDelegate.displayAppName.length > 0 ? cardDelegate.displayAppName : I18n.t("notification")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        font.bold: true
                                        color: cardDelegate.isCritical ? Theme.powerOff : Theme.accent
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        Layout.preferredWidth: 24
                                        Layout.preferredHeight: 24
                                        width: 24
                                        height: 24
                                        radius: 12
                                        color: delCardMouse.containsMouse
                                            ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.20)
                                            : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.06 : 0.05)

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰆴"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            color: delCardMouse.containsMouse ? Theme.dangerRed : Theme.muted
                                        }

                                        MouseArea {
                                            id: delCardMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                rootPanel.interactionDetected();
                                                NotificationHistory.removeNotification(cardDelegate.entryId);
                                            }
                                        }
                                    }
                                }

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 10

                                    Rectangle {
                                        visible: expThumbImg.status === Image.Ready
                                        Layout.preferredWidth: 56
                                        Layout.preferredHeight: 56
                                        width: 56
                                        height: 56
                                        radius: 10
                                        color: "#000000"
                                        clip: true
                                        Layout.alignment: Qt.AlignTop

                                        Image {
                                            id: expThumbImg
                                            anchors.fill: parent
                                            anchors.margins: 2
                                            source: (cardDelegate.entry && cardDelegate.entry.image) ? cardDelegate.entry.image : ""
                                            sourceSize.width: 112
                                            sourceSize.height: 112
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 4

                                        Text {
                                            Layout.fillWidth: true
                                            text: (cardDelegate.entry && cardDelegate.entry.summary) ? cardDelegate.entry.summary : ""
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 13
                                            font.bold: true
                                            color: Theme.fg
                                            wrapMode: Text.WrapAnywhere
                                            visible: text.length > 0
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: (cardDelegate.entry && cardDelegate.entry.body) ? cardDelegate.entry.body : ""
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            color: Theme.muted
                                            wrapMode: Text.WrapAnywhere
                                            lineHeight: 1.2
                                            visible: text.length > 0
                                        }

                                        Text {
                                            text: cardDelegate.entry ? I18n.formatFullDateTime(cardDelegate.entry.timestamp) : ""
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 9
                                            color: Theme.muted
                                            opacity: 0.85
                                        }

                                        Flow {
                                            Layout.fillWidth: true
                                            Layout.topMargin: 2
                                            spacing: 8
                                            visible: cardDelegate.hasButtons

                                            Rectangle {
                                                visible: cardDelegate.isFinalTimer
                                                height: visible ? 30 : 0
                                                width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                                radius: 10
                                                color: lockRepeatMouse.containsMouse ? Theme.accent : Theme.accentSurface

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: "󰑐 " + I18n.t("repeatTimer")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 10
                                                    font.bold: true
                                                    color: lockRepeatMouse.containsMouse ? Theme.bg : Theme.accent
                                                }

                                                MouseArea {
                                                    id: lockRepeatMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        rootPanel.interactionDetected();
                                                        let tid = cardDelegate.timerId;
                                                        NotificationHistory.runTimerAction(tid.length > 0 ? ["reset", tid] : ["reset"]);
                                                        NotificationHistory.removeNotification(cardDelegate.entryId);
                                                    }
                                                }
                                            }

                                            Rectangle {
                                                visible: cardDelegate.isFinalTimer
                                                height: visible ? 30 : 0
                                                width: visible ? Math.floor((parent.width - 8) / 2) : 0
                                                radius: 10
                                                color: lockFinishMouse.containsMouse
                                                    ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.24)
                                                    : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.08) : Qt.rgba(0, 0, 0, 0.06))

                                                Text {
                                                    anchors.centerIn: parent
                                                    text: "󰓛 " + I18n.t("finishTimer")
                                                    font.family: "JetBrainsMono Nerd Font"
                                                    font.pixelSize: 10
                                                    font.bold: true
                                                    color: lockFinishMouse.containsMouse ? Theme.powerOff : Theme.fg
                                                }

                                                MouseArea {
                                                    id: lockFinishMouse
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        rootPanel.interactionDetected();
                                                        let tid = cardDelegate.timerId;
                                                        NotificationHistory.runTimerAction(tid.length > 0 ? ["stop", tid] : ["stop"]);
                                                        NotificationHistory.removeNotification(cardDelegate.entryId);
                                                    }
                                                }
                                            }

                                            Repeater {
                                                model: (!cardDelegate.isFinalTimer && !cardDelegate.isAlarm) ? cardDelegate.actionsList : []

                                                delegate: Rectangle {
                                                    id: lockActBtn
                                                    readonly property string labelText: {
                                                        let txt = (modelData && modelData.text) ? String(modelData.text).trim() : "";
                                                        if (txt.length > 0) return txt;
                                                        if (modelData && modelData.identifier === "default") return I18n.t("openAction");
                                                        return (modelData && modelData.identifier) ? String(modelData.identifier) : "";
                                                    }
                                                    visible: labelText.length > 0
                                                    height: visible ? 30 : 0
                                                    width: visible ? Math.min(parent.width, lockActTxt.implicitWidth + 20) : 0
                                                    radius: 10
                                                    color: lockActMouse.containsMouse
                                                        ? Theme.accentSurface
                                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.09) : Qt.rgba(0, 0, 0, 0.06))

                                                    Text {
                                                        id: lockActTxt
                                                        anchors.centerIn: parent
                                                        text: lockActBtn.labelText
                                                        font.family: "JetBrainsMono Nerd Font"
                                                        font.pixelSize: 10
                                                        font.bold: true
                                                        color: lockActMouse.containsMouse ? Theme.accent : Theme.fg
                                                    }

                                                    MouseArea {
                                                        id: lockActMouse
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: {
                                                            rootPanel.interactionDetected();
                                                            if (modelData) {
                                                                NotificationHistory.markCriticalInteracted(cardDelegate.entryId);
                                                                NotificationHistory.invokeAction(cardDelegate.entryId, modelData.identifier);
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            HoverHandler {
                                id: cardDelHover
                            }

                            MouseArea {
                                anchors.fill: parent
                                z: 1
                                cursorShape: Qt.PointingHandCursor
                                onClicked: rootPanel.toggleExpanded(cardDelegate.entryId)
                            }
                        }
                    }
                }
            }
        }
    }
}
