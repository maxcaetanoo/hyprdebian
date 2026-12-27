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

                // Miniatura frontal com imagem/ícone à esquerda e título + conteúdo à direita
                Rectangle {
                    id: frontMiniCard
                    readonly property var entry: lockedStackContainer.topEntry
                    readonly property bool isCritical: NotificationHistory.isCriticalNotification(entry)
                    readonly property string resolvedIcon: NotificationHistory.resolveAppIcon(entry)
                    readonly property string resolvedImage: NotificationHistory.resolveAttachedImage(entry)
                    readonly property string appGlyph: NotificationHistory.getAppGlyph(entry ? entry.appName : "", entry ? (entry.appIcon || entry.desktopEntry) : "", entry ? entry.summary : "")
                    readonly property string displayAppName: NotificationHistory.getDisplayAppName(entry)

                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 0
                    width: parent.width
                    height: 64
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
                        anchors.leftMargin: 10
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
                            isCritical: frontMiniCard.isCritical
                            imageSource: frontMiniCard.resolvedImage
                            iconSource: frontMiniCard.resolvedIcon
                            fallbackGlyph: frontMiniCard.appGlyph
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
                                    text: (frontMiniCard.entry && frontMiniCard.entry.summary)
                                        ? frontMiniCard.entry.summary
                                        : frontMiniCard.displayAppName
                                    pixelSize: 12
                                    fontWeight: Font.Bold
                                    color: Theme.fg
                                    externalHovered: miniCardHover.hovered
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
                            }

                            Text {
                                Layout.fillWidth: true
                                text: (frontMiniCard.entry && frontMiniCard.entry.body)
                                    ? String(frontMiniCard.entry.body).replace(/\n/g, " ").trim()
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

                        delegate: Item {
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
                            readonly property string resolvedImage: NotificationHistory.resolveAttachedImage(entry)
                            readonly property string appGlyph: NotificationHistory.getAppGlyph(entry ? entry.appName : "", entry ? (entry.appIcon || entry.desktopEntry) : "", entry ? entry.summary : "")
                            readonly property var actionsList: {
                                let _rev = NotificationHistory.liveRevision;
                                return NotificationHistory.getLiveActions(entry, _rev);
                            }
                            readonly property bool hasButtons: isFinalTimer || isAlarm || (actionsList && actionsList.length > 0)
                            readonly property real radius: 15

                            width: unlockedListCol.width
                            implicitHeight: isExpanded ? Math.ceil(Math.max(102, expandedInnerRow.implicitHeight + 24)) : 64
                            height: implicitHeight

                            Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                            LockGlassSurface {
                                backdropSource: rootPanel.backdropSource
                                slideY: slideTranslate.y
                                scrollY: unlockedFlickable.contentY
                                refreshTrigger: cardDelegate.isExpanded ? 1 : 0
                                radius: cardDelegate.radius
                                showLiquidRim: !cardDelegate.isCritical && !cardDelHover.hovered
                            }

                            SmoothRect {
                                anchors.fill: parent
                                z: 3
                                radius: cardDelegate.radius
                                color: "transparent"
                                borderWidth: cardDelegate.isCritical ? 1.5 : 1
                                borderColor: cardDelegate.isCritical
                                    ? Theme.powerOff
                                    : (cardDelHover.hovered
                                        ? Theme.accent
                                        : (Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(1, 1, 1, 0.54)))

                                Behavior on borderColor { ColorAnimation { duration: 150 } }
                            }

                            // Miniatura condensada (imagem/ícone à esquerda + título e conteúdo à direita)
                            Item {
                                anchors.fill: parent
                                visible: !cardDelegate.isExpanded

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
                                        isCritical: cardDelegate.isCritical
                                        imageSource: cardDelegate.resolvedImage
                                        iconSource: cardDelegate.resolvedIcon
                                        fallbackGlyph: cardDelegate.appGlyph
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
                                                text: (cardDelegate.entry && cardDelegate.entry.summary)
                                                    ? cardDelegate.entry.summary
                                                    : cardDelegate.displayAppName
                                                pixelSize: 12
                                                fontWeight: Font.Bold
                                                color: Theme.fg
                                                externalHovered: cardDelHover.hovered
                                            }

                                            Rectangle {
                                                visible: cardDelegate.hasButtons
                                                width: 6
                                                height: 6
                                                radius: 3
                                                color: cardDelegate.isCritical ? Theme.powerOff : Theme.accent
                                                Layout.alignment: Qt.AlignVCenter
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: (cardDelegate.entry && cardDelegate.entry.body)
                                                ? String(cardDelegate.entry.body).replace(/\n/g, " ").trim()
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

                            // Card expandido completo (estética MediaWidget: imagem/ícone grande à esquerda + título, corpo e botões à direita)
                            RowLayout {
                                id: expandedInnerRow
                                visible: cardDelegate.isExpanded && cardDelegate.height > 84
                                z: 2
                                anchors.top: parent.top
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.margins: 12
                                spacing: 12

                                NotifArtTile {
                                    Layout.preferredWidth: 78
                                    Layout.preferredHeight: 78
                                    Layout.alignment: Qt.AlignVCenter
                                    tileRadius: 14
                                    iconSize: 46
                                    glyphSize: 32
                                    isCritical: cardDelegate.isCritical
                                    imageSource: cardDelegate.resolvedImage
                                    iconSource: cardDelegate.resolvedIcon
                                    fallbackGlyph: cardDelegate.appGlyph
                                }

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
                                                let sum = (cardDelegate.entry && cardDelegate.entry.summary) ? String(cardDelegate.entry.summary).trim() : "";
                                                if (sum.length > 0) return sum;
                                                return cardDelegate.displayAppName.length > 0 ? cardDelegate.displayAppName : I18n.t("notification");
                                            }
                                            pixelSize: 13
                                            fontWeight: Font.Bold
                                            color: Theme.fg
                                            externalHovered: cardDelHover.hovered
                                        }

                                        Item {
                                            Layout.preferredWidth: 26
                                            Layout.preferredHeight: 26
                                            width: 26
                                            height: 26
                                            Layout.alignment: Qt.AlignTop

                                            SmoothRect {
                                                anchors.fill: parent
                                                radius: 13
                                                color: delCardMouse.containsMouse
                                                    ? Theme.dangerRed
                                                    : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.10 : 0.07)
                                                borderWidth: 1
                                                borderColor: delCardMouse.containsMouse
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
                                                color: delCardMouse.containsMouse ? Theme.dangerRedInk : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                                                Behavior on color { ColorAnimation { duration: 120 } }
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

                                    Text {
                                        Layout.fillWidth: true
                                        text: (cardDelegate.entry && cardDelegate.entry.body) ? cardDelegate.entry.body : ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        font.weight: Font.Medium
                                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90)
                                        wrapMode: Text.WrapAnywhere
                                        lineHeight: 1.2
                                        visible: text.length > 0
                                    }

                                    Flow {
                                        Layout.fillWidth: true
                                        Layout.topMargin: 3
                                        spacing: 8
                                        visible: cardDelegate.hasButtons

                                        NotifActionButton {
                                            visible: cardDelegate.isFinalTimer
                                            fixedWidth: Math.floor((parent.width - 8) / 2)
                                            variant: "primary"
                                            iconGlyph: "󰑐"
                                            text: I18n.t("repeatTimer")
                                            fontSize: 10
                                            onClicked: {
                                                rootPanel.interactionDetected();
                                                let tid = cardDelegate.timerId;
                                                NotificationHistory.runTimerAction(tid.length > 0 ? ["reset", tid] : ["reset"]);
                                                NotificationHistory.removeNotification(cardDelegate.entryId);
                                            }
                                        }

                                        NotifActionButton {
                                            visible: cardDelegate.isFinalTimer
                                            fixedWidth: Math.floor((parent.width - 8) / 2)
                                            variant: "alert"
                                            iconGlyph: "󰓛"
                                            text: I18n.t("finishTimer")
                                            fontSize: 10
                                            onClicked: {
                                                rootPanel.interactionDetected();
                                                let tid = cardDelegate.timerId;
                                                NotificationHistory.runTimerAction(tid.length > 0 ? ["stop", tid] : ["stop"]);
                                                NotificationHistory.removeNotification(cardDelegate.entryId);
                                            }
                                        }

                                        NotifActionButton {
                                            visible: cardDelegate.isAlarm
                                            fixedWidth: Math.floor((parent.width - 8) / 2)
                                            variant: "primary"
                                            iconGlyph: "󰒲"
                                            text: I18n.t("snoozeAlarm")
                                            fontSize: 10
                                            onClicked: {
                                                rootPanel.interactionDetected();
                                                let aid = cardDelegate.alarmId;
                                                NotificationHistory.runTimerAction(aid.length > 0 ? ["alarm-snooze", aid] : ["alarm-snooze"]);
                                                NotificationHistory.removeNotification(cardDelegate.entryId);
                                            }
                                        }

                                        NotifActionButton {
                                            visible: cardDelegate.isAlarm
                                            fixedWidth: Math.floor((parent.width - 8) / 2)
                                            variant: "alert"
                                            iconGlyph: "󰓛"
                                            text: I18n.t("dismissAlarm")
                                            fontSize: 10
                                            onClicked: {
                                                rootPanel.interactionDetected();
                                                let aid = cardDelegate.alarmId;
                                                NotificationHistory.runTimerAction(aid.length > 0 ? ["alarm-stop", aid] : ["alarm-stop"]);
                                                NotificationHistory.removeNotification(cardDelegate.entryId);
                                            }
                                        }

                                        Repeater {
                                            model: (!cardDelegate.isFinalTimer && !cardDelegate.isAlarm) ? cardDelegate.actionsList : []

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
                                                fontSize: 10
                                                onClicked: {
                                                    rootPanel.interactionDetected();
                                                    if (modelData) {
                                                        NotificationHistory.invokeNotificationAction(cardDelegate.entry, modelData.identifier, labelText);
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
