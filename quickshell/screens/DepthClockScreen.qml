import QtQuick
import QtQuick.Layouts
import Quickshell
import ".."
import "../i18n"

Item {
    id: root

    signal backRequested()
    signal closeRequested()

    implicitWidth: 360
    implicitHeight: Math.max(260, contentCol.implicitHeight + 24)

    focus: true

    Keys.onEscapePressed: {
        root.backRequested();
    }

    Component.onCompleted: {
        root.forceActiveFocus();
    }

    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Seta sem contorno + Título + Atalho Editar)
        // ----------------------------------------------------------
        Item {
            width: parent.width
            height: 30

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
                anchors.right: headerEditBtn.left
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.t("depthClockTitle")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 13
                color: Theme.fg
                elide: Text.ElideRight
            }

            Rectangle {
                id: headerEditBtn
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: 28
                height: 28
                radius: 14
                color: headerEditMouse.containsMouse ? Theme.accent : Theme.accentSurface
                Behavior on color { ColorAnimation { duration: 140 } }

                Text {
                    anchors.centerIn: parent
                    text: "󰆾"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 13
                    color: headerEditMouse.containsMouse ? Theme.bg : Theme.accent
                }

                MouseArea {
                    id: headerEditMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        DepthClockService.enterDesktopEditMode();
                        root.closeRequested();
                    }
                }
            }
        }

        // ----------------------------------------------------------
        // 2. CONTEÚDO ROLÁVEL ESTILO BENTO (ControlCenter)
        // ----------------------------------------------------------
        Flickable {
            id: scrollArea
            width: parent.width
            height: Math.min(480, innerCol.implicitHeight)
            contentWidth: width
            contentHeight: innerCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true

            Column {
                id: innerCol
                width: scrollArea.width
                spacing: 8

                // --- CARTÃO 1: ATIVAÇÃO (Desktop, Lock, IA) & PROFUNDIDADE ---
                Rectangle {
                    width: parent.width
                    height: topCardCol.implicitHeight + 16
                    radius: 14
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.surfaceBorder

                    Column {
                        id: topCardCol
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 8
                        spacing: 8

                        Row {
                            width: parent.width
                            spacing: 6

                            Repeater {
                                model: [
                                    { key: "desktop", label: I18n.t("depthClockShortDesktop"), icon: "󰍹", active: DepthClockService.desktopEnabled },
                                    { key: "lock", label: I18n.t("depthClockShortLock"), icon: "", active: DepthClockService.lockEnabled },
                                    { key: "depth", label: "IA", icon: "󰆤", active: DepthClockService.depthEffectEnabled }
                                ]

                                delegate: Rectangle {
                                    id: topQuickPill
                                    required property var modelData
                                    width: Math.floor((parent.width - 12) / 3)
                                    height: 36
                                    radius: 10
                                    color: modelData.active
                                        ? Theme.accentSurface
                                        : (topPillMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04))
                                    border.width: 1
                                    border.color: modelData.active ? Theme.accent : Theme.surfaceBorder
                                    Behavior on color { ColorAnimation { duration: 140 } }

                                    Row {
                                        anchors.centerIn: parent
                                        spacing: 5

                                        Text {
                                            text: modelData.icon
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 12
                                            color: modelData.active ? Theme.accent : Theme.fg
                                            opacity: modelData.active ? 1.0 : 0.35
                                            Behavior on opacity { NumberAnimation { duration: 150 } }
                                            anchors.verticalCenter: parent.verticalCenter
                                        }

                                        Text {
                                            text: modelData.label
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: modelData.active
                                            font.pixelSize: 9
                                            color: modelData.active ? Theme.accent : Theme.muted
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }

                                    MouseArea {
                                        id: topPillMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (modelData.key === "desktop") {
                                                DepthClockService.setDesktopEnabled(!DepthClockService.desktopEnabled);
                                            } else if (modelData.key === "lock") {
                                                DepthClockService.setLockEnabled(!DepthClockService.lockEnabled);
                                            } else {
                                                DepthClockService.setDepthEffectEnabled(!DepthClockService.depthEffectEnabled);
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        RowLayout {
                            width: parent.width
                            spacing: 8
                            visible: DepthClockService.depthEffectEnabled

                            Text {
                                text: "󰆤"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 13
                                color: DepthClockService.isProcessing ? Theme.accent : Theme.muted
                                Layout.alignment: Qt.AlignVCenter
                            }

                            Item {
                                id: screenDepthSlider
                                Layout.fillWidth: true
                                height: 22

                                readonly property real visualRatio: (DepthClockService.depthLevel < 0)
                                    ? 0.50
                                    : (DepthClockService.depthLevel / 100.0)

                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width
                                    height: 6
                                    radius: 3
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)

                                    Rectangle {
                                        width: Math.max(6, parent.width * screenDepthSlider.visualRatio)
                                        height: parent.height
                                        radius: 3
                                        color: Theme.accent
                                    }
                                }

                                Rectangle {
                                    width: 13
                                    height: 13
                                    radius: 6.5
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: Math.max(0, Math.min(parent.width - width, parent.width * screenDepthSlider.visualRatio - width / 2))
                                    color: Theme.fg
                                    border.width: 2
                                    border.color: Theme.accent
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    preventStealing: true
                                    cursorShape: Qt.PointingHandCursor
                                    function applyVal(mx) {
                                        let r = Math.max(0.0, Math.min(1.0, mx / width));
                                        DepthClockService.setDepthLevel(Math.round(r * 100));
                                    }
                                    onPressed: mouse => applyVal(mouse.x)
                                    onPositionChanged: mouse => { if (pressed) applyVal(mouse.x); }
                                }
                            }

                            Rectangle {
                                height: 22
                                width: Math.max(38, autoPillTxt.implicitWidth + 12)
                                radius: 11
                                color: DepthClockService.depthLevel < 0 ? Theme.accentSurface : Theme.surfaceHover
                                border.width: 1
                                border.color: DepthClockService.depthLevel < 0 ? Theme.accent : Theme.surfaceBorder

                                Text {
                                    id: autoPillTxt
                                    anchors.centerIn: parent
                                    text: DepthClockService.depthLevel < 0
                                        ? I18n.t("depthClockAuto")
                                        : (DepthClockService.depthLevel + "%")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 9
                                    color: DepthClockService.depthLevel < 0 ? Theme.accent : Theme.fg
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: DepthClockService.setDepthLevel(-1)
                                }
                            }
                        }
                    }
                }

                // --- CARTÃO 2: MODELO, FONTE (HH:mm) & TAMANHO ---
                Rectangle {
                    width: parent.width
                    height: styleCardCol.implicitHeight + 16
                    radius: 14
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.surfaceBorder

                    Column {
                        id: styleCardCol
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 8
                        spacing: 7

                        // Seletor segmentado de Modelo
                        Rectangle {
                            width: parent.width
                            height: 30
                            radius: 10
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)

                            Row {
                                anchors.fill: parent
                                anchors.margins: 3
                                spacing: 3

                                Repeater {
                                    model: [
                                        { id: "ios", label: I18n.t("depthClockModelIos") },
                                        { id: "editorial", label: I18n.t("depthClockModelEditorial") },
                                        { id: "stacked", label: I18n.t("depthClockModelStacked") },
                                        { id: "minimal", label: I18n.t("depthClockModelMinimal") }
                                    ]

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool selected: DepthClockService.clockModel === modelData.id
                                        width: Math.floor((parent.width - 9) / 4)
                                        height: parent.height
                                        radius: 7
                                        color: selected ? Theme.accentSurface : (mMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: selected ? 1 : 0
                                        border.color: Theme.accent
                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: selected
                                            font.pixelSize: 9
                                            color: selected ? Theme.accent : Theme.muted
                                            elide: Text.ElideRight
                                        }

                                        MouseArea {
                                            id: mMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: DepthClockService.setClockModel(modelData.id)
                                        }
                                    }
                                }
                            }
                        }

                        // Grade 3x2 com amostra real da hora em cada fonte
                        Grid {
                            width: parent.width
                            columns: 3
                            rowSpacing: 5
                            columnSpacing: 5

                            Repeater {
                                model: DepthClockService.availableFonts

                                delegate: Rectangle {
                                    required property var modelData
                                    readonly property bool selected: DepthClockService.clockFont === modelData.id
                                    width: Math.floor((parent.width - 10) / 3)
                                    height: 30
                                    radius: 9
                                    color: selected ? Theme.accentSurface : (fMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04))
                                    border.width: 1
                                    border.color: selected ? Theme.accent : Theme.surfaceBorder
                                    Behavior on color { ColorAnimation { duration: 130 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: Qt.formatTime(DepthClockService.sharedNow, "HH:mm")
                                        font.family: modelData.id
                                        font.bold: (DepthClockService.clockModel !== "minimal")
                                        font.pixelSize: 14
                                        color: selected ? Theme.accent : Theme.fg
                                    }

                                    MouseArea {
                                        id: fMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: DepthClockService.setClockFont(modelData.id)
                                    }
                                }
                            }
                        }

                        // Seletor segmentado de Tamanho (P / M / G / XG)
                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 9
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)

                            Row {
                                anchors.fill: parent
                                anchors.margins: 3
                                spacing: 3

                                Repeater {
                                    model: [
                                        { val: 0.78, label: I18n.t("depthClockSizeSmall") },
                                        { val: 1.00, label: I18n.t("depthClockSizeMedium") },
                                        { val: 1.22, label: I18n.t("depthClockSizeLarge") },
                                        { val: 1.42, label: I18n.t("depthClockSizeXLarge") }
                                    ]

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool selected: Math.abs(DepthClockService.clockScale - modelData.val) < 0.08
                                        width: Math.floor((parent.width - 9) / 4)
                                        height: parent.height
                                        radius: 6
                                        color: selected ? Theme.accentSurface : (sMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: selected ? 1 : 0
                                        border.color: Theme.accent
                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: selected
                                            font.pixelSize: 9
                                            color: selected ? Theme.accent : Theme.muted
                                        }

                                        MouseArea {
                                            id: sMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: DepthClockService.setClockScale(modelData.val)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // --- CARTÃO 3: VIDRO/SÓLIDO, OPACIDADE & CORES ---
                Rectangle {
                    width: parent.width
                    height: colorCardCol.implicitHeight + 16
                    radius: 14
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.surfaceBorder

                    Column {
                        id: colorCardCol
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 8
                        spacing: 8

                        // Linha 1: Vidro/Sólido + Barra de Transparência + %
                        RowLayout {
                            id: opacitySliderRow
                            width: parent.width
                            spacing: 8

                            readonly property bool isGlass: DepthClockService.clockTranslucent
                            readonly property real minOp: isGlass ? 0.05 : 0.15
                            readonly property real maxOp: isGlass ? 0.90 : 1.00
                            readonly property real currentOp: isGlass ? DepthClockService.clockGlassOpacity : DepthClockService.clockSolidOpacity

                            Rectangle {
                                height: 26
                                width: modeRow.implicitWidth + 14
                                radius: 13
                                color: opacitySliderRow.isGlass ? Theme.accentSurface : Theme.surfaceHover
                                border.width: 1
                                border.color: opacitySliderRow.isGlass ? Theme.accent : Theme.surfaceBorder
                                Behavior on color { ColorAnimation { duration: 140 } }

                                Row {
                                    id: modeRow
                                    anchors.centerIn: parent
                                    spacing: 4

                                    Text {
                                        text: opacitySliderRow.isGlass ? "󰂵" : "󰝤"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 11
                                        color: opacitySliderRow.isGlass ? Theme.accent : Theme.fg
                                        opacity: opacitySliderRow.isGlass ? 1.0 : 0.65
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        text: opacitySliderRow.isGlass ? I18n.t("depthClockTranslucent") : I18n.t("depthClockSolid")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 9
                                        color: opacitySliderRow.isGlass ? Theme.accent : Theme.fg
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: DepthClockService.setClockTranslucent(!DepthClockService.clockTranslucent)
                                }
                            }

                            Item {
                                id: screenGlassSlider
                                Layout.fillWidth: true
                                height: 22

                                readonly property real visualRatio: Math.max(0.0, Math.min(1.0,
                                    (opacitySliderRow.currentOp - opacitySliderRow.minOp) / (opacitySliderRow.maxOp - opacitySliderRow.minOp)))

                                Rectangle {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width
                                    height: 6
                                    radius: 3
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.14)

                                    Rectangle {
                                        width: Math.max(6, parent.width * screenGlassSlider.visualRatio)
                                        height: parent.height
                                        radius: 3
                                        color: Theme.accent
                                    }
                                }

                                Rectangle {
                                    width: 13
                                    height: 13
                                    radius: 6.5
                                    anchors.verticalCenter: parent.verticalCenter
                                    x: Math.max(0, Math.min(parent.width - width, parent.width * screenGlassSlider.visualRatio - width / 2))
                                    color: Theme.fg
                                    border.width: 2
                                    border.color: Theme.accent
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    preventStealing: true
                                    cursorShape: Qt.PointingHandCursor
                                    function applyOpacity(mx) {
                                        let r = Math.max(0.0, Math.min(1.0, mx / width));
                                        let val = opacitySliderRow.minOp + r * (opacitySliderRow.maxOp - opacitySliderRow.minOp);
                                        if (opacitySliderRow.isGlass) {
                                            DepthClockService.setClockGlassOpacity(val, false);
                                        } else {
                                            DepthClockService.setClockSolidOpacity(val, false);
                                        }
                                    }
                                    onPressed: mouse => applyOpacity(mouse.x)
                                    onPositionChanged: mouse => { if (pressed) applyOpacity(mouse.x); }
                                    onReleased: {
                                        if (opacitySliderRow.isGlass) {
                                            DepthClockService.setClockGlassOpacity(DepthClockService.clockGlassOpacity, true);
                                        } else {
                                            DepthClockService.setClockSolidOpacity(DepthClockService.clockSolidOpacity, true);
                                        }
                                    }
                                }
                            }

                            Text {
                                text: Math.round(opacitySliderRow.currentOp * 100) + "%"
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 9
                                color: Theme.muted
                                Layout.preferredWidth: 28
                                horizontalAlignment: Text.AlignRight
                            }
                        }

                        // Linha 2: 9 círculos de cor do relógio alinhados uniformemente
                        Row {
                            width: parent.width
                            spacing: 12

                            Repeater {
                                model: [
                                    { key: "white", clr: "#ffffff" },
                                    { key: "black", clr: "#111118" },
                                    { key: "accent", clr: Theme.accent },
                                    { key: "fg", clr: Theme.fg },
                                    { key: "color1", clr: Theme.color1 },
                                    { key: "color2", clr: Theme.color2 },
                                    { key: "color3", clr: Theme.color3 },
                                    { key: "color5", clr: Theme.color5 },
                                    { key: "color6", clr: Theme.color6 }
                                ]

                                delegate: Rectangle {
                                    required property var modelData
                                    readonly property bool selected: (DepthClockService.clockColorKey === modelData.key)
                                        || (modelData.key === "white" && DepthClockService.clockColorKey === "glass")
                                    width: 24
                                    height: 24
                                    radius: 12
                                    color: modelData.clr
                                    border.width: selected ? 2.5 : 1
                                    border.color: selected
                                        ? (modelData.key === "accent" ? Theme.fg : Theme.accent)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.28)
                                    scale: selected ? 1.10 : (ccMouse.containsMouse ? 1.06 : 1.0)
                                    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }

                                    MouseArea {
                                        id: ccMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: DepthClockService.setClockColorKey(modelData.key)
                                    }
                                }
                            }
                        }

                        // Linha 3: Cor da Data em uma única linha (Ícone + Igual + 8 círculos)
                        Row {
                            width: parent.width
                            spacing: 6

                            Text {
                                text: "󰃭"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: Theme.muted
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Rectangle {
                                height: 22
                                width: matchTxt.implicitWidth + 12
                                radius: 11
                                anchors.verticalCenter: parent.verticalCenter
                                color: DepthClockService.dateColorKey === "same" ? Theme.accentSurface : "transparent"
                                border.width: 1
                                border.color: DepthClockService.dateColorKey === "same" ? Theme.accent : Theme.surfaceBorder

                                Text {
                                    id: matchTxt
                                    anchors.centerIn: parent
                                    text: I18n.t("depthClockSameAsClock")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: DepthClockService.dateColorKey === "same"
                                    font.pixelSize: 8
                                    color: DepthClockService.dateColorKey === "same" ? Theme.accent : Theme.muted
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: DepthClockService.setDateColorKey("same")
                                }
                            }

                            Repeater {
                                model: [
                                    { key: "white", clr: "#ffffff" },
                                    { key: "black", clr: "#111118" },
                                    { key: "accent", clr: Theme.accent },
                                    { key: "color1", clr: Theme.color1 },
                                    { key: "color2", clr: Theme.color2 },
                                    { key: "color3", clr: Theme.color3 },
                                    { key: "color5", clr: Theme.color5 },
                                    { key: "color6", clr: Theme.color6 }
                                ]

                                delegate: Rectangle {
                                    required property var modelData
                                    readonly property bool selected: DepthClockService.dateColorKey === modelData.key
                                    width: 20
                                    height: 20
                                    radius: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: modelData.clr
                                    border.width: selected ? 2.5 : 1
                                    border.color: selected
                                        ? (modelData.key === "accent" ? Theme.fg : Theme.accent)
                                        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.28)

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: DepthClockService.setDateColorKey(modelData.key)
                                    }
                                }
                            }
                        }
                    }
                }

                // --- CARTÃO 4: DATA (Posição/Formato) & AÇÕES DE POSIÇÃO ---
                Rectangle {
                    width: parent.width
                    height: posCardCol.implicitHeight + 16
                    radius: 14
                    color: Theme.surface
                    border.width: 1
                    border.color: Theme.surfaceBorder

                    Column {
                        id: posCardCol
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.margins: 8
                        spacing: 7

                        // Posição da data segmentada (1 palavra por opção)
                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 9
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)

                            Row {
                                anchors.fill: parent
                                anchors.margins: 3
                                spacing: 3

                                Repeater {
                                    model: [
                                        { id: "above", label: I18n.t("depthClockDateAbove") },
                                        { id: "below", label: I18n.t("depthClockDateBelow") },
                                        { id: "left", label: I18n.t("depthClockDateLeft") },
                                        { id: "right", label: I18n.t("depthClockDateRight") },
                                        { id: "hidden", label: I18n.t("depthClockDateHidden") }
                                    ]

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool selected: DepthClockService.datePosition === modelData.id
                                        width: Math.floor((parent.width - 12) / 5)
                                        height: parent.height
                                        radius: 6
                                        color: selected ? Theme.accentSurface : (dpMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: selected ? 1 : 0
                                        border.color: Theme.accent
                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            width: parent.width - 4
                                            horizontalAlignment: Text.AlignHCenter
                                            text: modelData.label
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: selected
                                            font.pixelSize: 8
                                            color: selected ? Theme.accent : Theme.muted
                                            elide: Text.ElideRight
                                        }

                                        MouseArea {
                                            id: dpMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: DepthClockService.setDatePosition(modelData.id)
                                        }
                                    }
                                }
                            }
                        }

                        // Formato da Data segmentado
                        Rectangle {
                            width: parent.width
                            height: 28
                            radius: 9
                            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)

                            Row {
                                anchors.fill: parent
                                anchors.margins: 3
                                spacing: 3

                                Repeater {
                                    model: [
                                        { id: "full", label: I18n.t("depthClockDateFull") },
                                        { id: "short", label: I18n.t("depthClockDateShort") },
                                        { id: "numeric", label: I18n.t("depthClockDateNumeric") }
                                    ]

                                    delegate: Rectangle {
                                        required property var modelData
                                        readonly property bool selected: DepthClockService.dateFormat === modelData.id
                                        width: Math.floor((parent.width - 6) / 3)
                                        height: parent.height
                                        radius: 6
                                        color: selected ? Theme.accentSurface : (dfMouse.containsMouse ? Theme.surfaceHover : "transparent")
                                        border.width: selected ? 1 : 0
                                        border.color: Theme.accent
                                        Behavior on color { ColorAnimation { duration: 130 } }

                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: selected
                                            font.pixelSize: 9
                                            color: selected ? Theme.accent : Theme.muted
                                        }

                                        MouseArea {
                                            id: dfMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: DepthClockService.setDateFormat(modelData.id)
                                        }
                                    }
                                }
                            }
                        }

                        // Ações de Posição no Desktop + Centralizar
                        Row {
                            width: parent.width
                            spacing: 6

                            Rectangle {
                                width: parent.width - 40
                                height: 32
                                radius: 10
                                color: moveBtnMouse.containsMouse ? Theme.accent : Theme.accentSurface
                                Behavior on color { ColorAnimation { duration: 140 } }

                                Row {
                                    anchors.centerIn: parent
                                    spacing: 6

                                    Text {
                                        text: "󰆾"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: moveBtnMouse.containsMouse ? Theme.bg : Theme.accent
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        text: I18n.t("depthClockMoveWidget")
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 9
                                        color: moveBtnMouse.containsMouse ? Theme.bg : Theme.accent
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                MouseArea {
                                    id: moveBtnMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        DepthClockService.enterDesktopEditMode();
                                        root.closeRequested();
                                    }
                                }
                            }

                            Rectangle {
                                width: 34
                                height: 32
                                radius: 10
                                color: centerBtnMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)
                                border.width: 1
                                border.color: Theme.surfaceBorder

                                Text {
                                    anchors.centerIn: parent
                                    text: "󰜉"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 13
                                    color: centerBtnMouse.containsMouse ? Theme.accent : Theme.fg
                                }

                                MouseArea {
                                    id: centerBtnMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: DepthClockService.resetPosition()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
