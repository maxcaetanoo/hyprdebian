import QtQuick
import Quickshell
import ".."
import "../i18n"

Item {
    id: root

    signal backRequested()
    signal closeRequested()
    signal depthClockRequested()

    // Dimensões intrínsecas calculadas dinamicamente a partir do conteúdo (Regra 2)
    implicitWidth: 360
    implicitHeight: Math.max(240, contentCol.implicitHeight + 24)

    focus: true

    Keys.onEscapePressed: {
        root.backRequested();
    }

    property string noticeText: ""
    property bool showNotice: false

    Timer {
        id: noticeTimer
        interval: 2800
        repeat: false
        onTriggered: root.showNotice = false
    }

    function triggerNotice(msg) {
        noticeText = msg;
        showNotice = true;
        noticeTimer.restart();
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        WidgetManager.refreshHyprlandGaps();
    }

    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Seta de retorno sem contorno + Título + Contador)
        // ----------------------------------------------------------
        Item {
            width: parent.width
            height: 30

            // Botão Voltar (nf-fa-caret_left: ) - Regra 8
            Item {
                id: backBtn
                width: 24
                height: 30
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 16
                    color: backMouse.containsMouse ? Theme.accent : Theme.muted
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: backMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.backRequested()
                }
            }

            Text {
                anchors.left: backBtn.right
                anchors.leftMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.t("widgets")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
            }

            Rectangle {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                height: 20
                width: summaryText.implicitWidth + 14
                radius: 10
                color: WidgetManager.widgetsEnabled ? Theme.accentSurface : Theme.surfaceHover

                Text {
                    id: summaryText
                    anchors.centerIn: parent
                    text: WidgetManager.activeCount + "/" + WidgetManager.catalog.length
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                    color: WidgetManager.widgetsEnabled ? Theme.accent : Theme.muted
                }
            }
        }

        // ----------------------------------------------------------
        // 2. CHAVE GLOBAL LIGA/DESLIGA (Ocultar / Exibir Widgets na Área de Trabalho)
        // ----------------------------------------------------------
        Rectangle {
            width: parent.width
            height: 54
            radius: 12
            color: masterMouse.containsMouse ? Theme.surfaceHover : Theme.surface
            border.width: 1
            border.color: WidgetManager.widgetsEnabled ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.35) : Theme.surfaceBorder
            Behavior on color { ColorAnimation { duration: 150 } }
            Behavior on border.color { ColorAnimation { duration: 150 } }

            Item {
                anchors.fill: parent
                anchors.margins: 10

                Rectangle {
                    id: masterIconRect
                    width: 32
                    height: 32
                    radius: 16
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    color: WidgetManager.widgetsEnabled ? Theme.accent : Theme.surfaceHover
                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        anchors.centerIn: parent
                        text: "󰕮"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 15
                        color: WidgetManager.widgetsEnabled ? Theme.bg : Theme.fg
                        opacity: WidgetManager.widgetsEnabled ? 1.0 : 0.35
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                    }
                }

                Column {
                    anchors.left: masterIconRect.right
                    anchors.leftMargin: 10
                    anchors.right: masterSwitchTrack.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Text {
                        width: parent.width
                        text: I18n.t("widgetsShowDesktop")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: Theme.fg
                        elide: Text.ElideRight
                    }

                    Text {
                        width: parent.width
                        text: WidgetManager.widgetsEnabled ? I18n.t("widgetsVisibleDesc") : I18n.t("widgetsHiddenDesc")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: Theme.muted
                        elide: Text.ElideRight
                    }
                }

                // Chave estilo macOS / iOS (Liga/Desliga)
                Rectangle {
                    id: masterSwitchTrack
                    width: 42
                    height: 24
                    radius: 12
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    color: WidgetManager.widgetsEnabled ? Theme.accent : Theme.surfaceHover
                    border.width: WidgetManager.widgetsEnabled ? 0 : 1
                    border.color: Theme.surfaceBorder
                    Behavior on color { ColorAnimation { duration: 180 } }

                    Rectangle {
                        width: 18
                        height: 18
                        radius: 9
                        anchors.verticalCenter: parent.verticalCenter
                        x: WidgetManager.widgetsEnabled ? parent.width - width - 3 : 3
                        color: WidgetManager.widgetsEnabled ? Theme.bg : Theme.muted
                        Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }
            }

            MouseArea {
                id: masterMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: WidgetManager.toggleGlobalEnabled()
            }
        }

        // Aviso discreto apenas se não houver espaço sem colisão para inserir/redimensionar
        Rectangle {
            width: parent.width
            height: root.showNotice ? 28 : 0
            opacity: root.showNotice ? 1.0 : 0.0
            clip: true
            radius: 8
            color: Qt.rgba(Theme.lock.r, Theme.lock.g, Theme.lock.b, 0.16)
            border.width: root.showNotice ? 1 : 0
            border.color: Theme.lock

            Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on opacity { NumberAnimation { duration: 150 } }

            Row {
                anchors.centerIn: parent
                spacing: 6
                Text {
                    text: "󰀦"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    color: Theme.lock
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: root.noticeText
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    color: Theme.fg
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }

        // ----------------------------------------------------------
        // 3. CATÁLOGO DE WIDGETS DISPONÍVEIS PARA INSERIR NO DESKTOP
        // ----------------------------------------------------------
        Text {
            text: I18n.t("widgetsAvailable")
            font.family: "JetBrainsMono Nerd Font"
            font.bold: true
            font.pixelSize: 10
            color: Theme.muted
        }

        Column {
            width: parent.width
            spacing: 8

            Repeater {
                model: WidgetManager.catalog

                delegate: Rectangle {
                    id: widgetCard
                    required property var modelData

                    readonly property var wState: {
                        let _v = WidgetManager.stateVersion;
                        return WidgetManager.getWidgetState(modelData.id);
                    }
                    readonly property bool isAdded: Boolean(wState && wState.enabled)

                    width: parent.width
                    height: cardInnerCol.implicitHeight + 20
                    radius: 12
                    color: Theme.surface
                    border.width: isAdded ? 1.5 : 1
                    border.color: isAdded ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55) : Theme.surfaceBorder
                    Behavior on border.color { ColorAnimation { duration: 150 } }
                    Behavior on height { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                    Column {
                        id: cardInnerCol
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 10
                        spacing: 8

                        Item {
                            width: parent.width
                            height: 36

                            Rectangle {
                                id: wIconRect
                                width: 34
                                height: 34
                                radius: 17
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                color: widgetCard.isAdded ? Theme.accentSurface : Theme.surfaceHover

                                Text {
                                    anchors.centerIn: parent
                                    text: widgetCard.modelData.icon
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 16
                                    color: widgetCard.isAdded ? Theme.accent : Theme.fg
                                }
                            }

                            Column {
                                anchors.left: wIconRect.right
                                anchors.leftMargin: 10
                                anchors.right: actionPillBtn.left
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2

                                Text {
                                    width: parent.width
                                    text: I18n.t(widgetCard.modelData.nameKey)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 11
                                    color: Theme.fg
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: parent.width
                                    text: I18n.t(widgetCard.modelData.descKey)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                    elide: Text.ElideRight
                                }
                            }

                            // Botão Inserir / Remover widget na área de trabalho
                            Rectangle {
                                id: actionPillBtn
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                height: 26
                                width: actionRow.implicitWidth + 16
                                radius: 13
                                color: widgetCard.isAdded
                                    ? (actionMouse.containsMouse ? Theme.surfaceHover : Theme.accentSurface)
                                    : (actionMouse.containsMouse ? Theme.accent : Theme.surfaceHover)
                                Behavior on color { ColorAnimation { duration: 150 } }

                                Row {
                                    id: actionRow
                                    anchors.centerIn: parent
                                    spacing: 4

                                    Text {
                                        text: widgetCard.isAdded ? (actionMouse.containsMouse ? "󰍴" : "󰄬") : "󰐕"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: widgetCard.isAdded
                                            ? Theme.accent
                                            : (actionMouse.containsMouse ? Theme.bg : Theme.fg)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        text: widgetCard.isAdded
                                            ? (actionMouse.containsMouse ? I18n.t("widgetsRemove") : I18n.t("widgetsAdded"))
                                            : I18n.t("widgetsInsert")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 10
                                        color: widgetCard.isAdded
                                            ? Theme.accent
                                            : (actionMouse.containsMouse ? Theme.bg : Theme.fg)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: actionMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (widgetCard.isAdded) {
                                            WidgetManager.removeWidget(widgetCard.modelData.id);
                                        } else {
                                            let ok = WidgetManager.insertWidget(widgetCard.modelData.id);
                                            if (!ok) {
                                                root.triggerNotice(I18n.t("widgetsNoFreeSpace"));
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

        // ----------------------------------------------------------
        // 4. RELÓGIO COM PROFUNDIDADE (Estilo Bento ControlCenter - Regras 8 e 9)
        // ----------------------------------------------------------
        Text {
            text: I18n.t("depthClockTitle")
            font.family: "JetBrainsMono Nerd Font"
            font.bold: true
            font.pixelSize: 10
            color: Theme.muted
        }

        Rectangle {
            id: depthBentoCard
            readonly property bool isAnyOn: DepthClockService.desktopEnabled || DepthClockService.lockEnabled
            readonly property string conciseStatus: {
                if (DepthClockService.desktopEnabled && DepthClockService.lockEnabled) {
                    return I18n.t("depthClockDesktop") + " · " + I18n.t("depthClockLock");
                }
                if (DepthClockService.desktopEnabled) return I18n.t("depthClockDesktop");
                if (DepthClockService.lockEnabled) return I18n.t("depthClockLock");
                return I18n.t("widgetsOff");
            }

            width: parent.width
            height: depthBentoCol.implicitHeight + 12
            radius: 14
            color: Theme.surface
            border.width: 1
            border.color: isAnyOn ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.35) : Theme.surfaceBorder
            Behavior on border.color { ColorAnimation { duration: 150 } }

            Column {
                id: depthBentoCol
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: 6
                spacing: 4

                // Tile principal: ícone e switch ligam/desligam o relógio; linha e caret abrem o submenu
                Rectangle {
                    id: depthMainTile
                    width: parent.width
                    height: 50
                    radius: 10
                    color: depthTileMouse.containsMouse ? Theme.surfaceHover : "transparent"
                    Behavior on color { ColorAnimation { duration: 140 } }

                    MouseArea {
                        id: depthTileMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.depthClockRequested()
                    }

                    Item {
                        anchors.fill: parent
                        anchors.margins: 6

                        Rectangle {
                            id: depthTileIconRect
                            width: 32
                            height: 32
                            radius: 16
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            color: depthBentoCard.isAnyOn ? Theme.accent : Theme.surfaceHover
                            Behavior on color { ColorAnimation { duration: 150 } }

                            Text {
                                anchors.centerIn: parent
                                text: "󰥔"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 15
                                color: depthBentoCard.isAnyOn ? Theme.bg : Theme.fg
                                opacity: depthBentoCard.isAnyOn ? 1.0 : 0.35
                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }

                            MouseArea {
                                id: depthIconToggleMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: DepthClockService.setAllEnabled(!depthBentoCard.isAnyOn)
                            }
                        }

                        Column {
                            anchors.left: depthTileIconRect.right
                            anchors.leftMargin: 8
                            anchors.right: depthSwitchTrack.left
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 2

                            Text {
                                width: parent.width
                                text: I18n.t("depthClockTitle")
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 11
                                color: Theme.fg
                                elide: Text.ElideRight
                            }

                            Text {
                                width: parent.width
                                text: depthBentoCard.conciseStatus
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: depthBentoCard.isAnyOn ? Theme.accent : Theme.muted
                                elide: Text.ElideRight
                            }
                        }

                        // Chave estilo macOS / iOS (Liga/Desliga o Relógio no Desktop + Tela de Bloqueio)
                        Rectangle {
                            id: depthSwitchTrack
                            width: 42
                            height: 24
                            radius: 12
                            anchors.right: depthTileCaret.left
                            anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            color: depthBentoCard.isAnyOn ? Theme.accent : Theme.surfaceHover
                            border.width: depthBentoCard.isAnyOn ? 0 : 1
                            border.color: Theme.surfaceBorder
                            Behavior on color { ColorAnimation { duration: 180 } }

                            Rectangle {
                                width: 18
                                height: 18
                                radius: 9
                                anchors.verticalCenter: parent.verticalCenter
                                x: depthBentoCard.isAnyOn ? parent.width - width - 3 : 3
                                color: depthBentoCard.isAnyOn ? Theme.bg : Theme.muted
                                Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            MouseArea {
                                id: depthSwitchMouse
                                anchors.fill: parent
                                anchors.margins: -3
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: DepthClockService.setAllEnabled(!depthBentoCard.isAnyOn)
                            }
                        }

                        Text {
                            id: depthTileCaret
                            text: ""
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 13
                            anchors.right: parent.right
                            anchors.rightMargin: 4
                            anchors.verticalCenter: parent.verticalCenter
                            color: depthTileMouse.containsMouse ? Theme.accent : Theme.muted
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }
                    }
                }

                // Linha compacta de ações rápidas (apenas ícones estilo ControlCenter)
                Row {
                    width: parent.width
                    spacing: 4

                    Repeater {
                        model: [
                            { key: "desktop", icon: "󰍹", active: DepthClockService.desktopEnabled },
                            { key: "lock", icon: "", active: DepthClockService.lockEnabled },
                            { key: "depth", icon: "󰆤", active: DepthClockService.depthEffectEnabled },
                            { key: "edit", icon: "󰆾", active: DepthClockService.isEditMode }
                        ]

                        delegate: Rectangle {
                            id: quickTile
                            required property var modelData
                            readonly property bool isHighlighted: modelData.active || (modelData.key === "edit" && quickActionMouse.containsMouse)

                            width: Math.floor((parent.width - 12) / 4)
                            height: 36
                            radius: 10
                            color: quickActionMouse.containsMouse ? Theme.surfaceHover : "transparent"
                            Behavior on color { ColorAnimation { duration: 140 } }

                            Rectangle {
                                anchors.centerIn: parent
                                width: 28
                                height: 28
                                radius: 14
                                color: quickTile.isHighlighted ? Theme.accent : Theme.surfaceHover
                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.icon
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: quickTile.isHighlighted ? Theme.bg : Theme.fg
                                    opacity: (modelData.active || modelData.key === "edit") ? 1.0 : 0.35
                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: quickActionMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (modelData.key === "desktop") {
                                        DepthClockService.setDesktopEnabled(!DepthClockService.desktopEnabled);
                                    } else if (modelData.key === "lock") {
                                        DepthClockService.setLockEnabled(!DepthClockService.lockEnabled);
                                    } else if (modelData.key === "depth") {
                                        DepthClockService.setDepthEffectEnabled(!DepthClockService.depthEffectEnabled);
                                    } else {
                                        DepthClockService.enterDesktopEditMode();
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
}
