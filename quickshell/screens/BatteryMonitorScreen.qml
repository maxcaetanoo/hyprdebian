import QtQuick
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"
import "../components"

Item {
    id: root

    property var systemData: ({ hasBattery: false, percent: 0, charging: false, full: false, ac: false, status: "None", cells: [] })
    property var deviceList: []
    property int animPulseStep: 0

    signal backRequested()
    signal closeRequested()
    signal openTelemetryRequested()

    implicitWidth: 360
    implicitHeight: Math.min(540, Math.max(250, contentCol.implicitHeight + 24))

    focus: true

    function refreshNow(): void {
        if (!devicesProc.running) {
            devicesProc.running = true;
        }
    }

    function colorForBattery(pct: int, isCharging: bool, isFull: bool): color {
        if (isCharging || isFull) return Theme.reboot;
        if (pct < 20) return Theme.powerOff;
        if (pct <= 30) return Theme.lock;
        return Theme.fg;
    }

    function barFillForBattery(pct: int, isCharging: bool, isFull: bool): color {
        if (isCharging || isFull) return Theme.reboot;
        if (pct < 20) return Theme.powerOff;
        if (pct <= 30) return Theme.lock;
        return Theme.reboot;
    }

    function batteryLevelGlyph(pct: int, isCharging: bool, isFull: bool): string {
        if (isCharging) {
            switch (root.animPulseStep % 3) {
                case 0: return "\uf243";
                case 1: return "\uf241";
                default: return "\uf240";
            }
        }
        if (isFull || pct >= 90) return "\uf240";
        if (pct >= 65) return "\uf241";
        if (pct >= 40) return "\uf242";
        if (pct >= 15) return "\uf243";
        return "\uf244";
    }

    function iconBaseForDevice(dev, isSystem): string {
        if (isSystem || (dev && dev.kind === "laptop")) return "bat-laptop";
        if (!dev) return "bat-device";
        let kind = (dev.kind || "").toLowerCase();
        let icon = (dev.icon || "").toLowerCase();
        if (kind === "earbuds") return "bat-earbuds";
        if (kind === "speaker" || icon.includes("speaker")) return "bat-speaker";
        if (kind === "headset" || kind === "audio" || icon.includes("head") || icon.includes("audio")) return "bat-headset";
        if (kind === "gamepad" || icon.includes("gaming")) return "bat-gamepad";
        if (kind === "powerbank" || kind === "ups") return "bat-powerbank";
        if (kind === "watch" || icon.includes("watch")) return "bat-watch";
        if (kind === "mouse" || icon.includes("mouse")) return "bat-mouse";
        if (kind === "keyboard" || icon.includes("keyboard")) return "bat-keyboard";
        if (kind === "tablet" || icon.includes("tablet")) return "bat-tablet";
        if (kind === "phone" || icon.includes("phone")) return "bat-phone";
        return "bat-device";
    }

    function svgSourceForDevice(dev, isSystem): string {
        let base = iconBaseForDevice(dev, isSystem);
        let suffix = Theme.isDark ? "" : "-light";
        return Qt.resolvedUrl("../assets/icons/" + base + suffix + ".svg");
    }

    function sourceLabel(dev): string {
        if (!dev) return "";
        let src = (dev.source || "").toLowerCase();
        if (src === "typec") return "USB-C";
        if (src === "bluetooth") return I18n.t("batSourceBt");
        if (src === "ups") return I18n.t("batSourceUps");
        return I18n.t("batSourceUsb");
    }

    function statusLabel(pct: int, isCharging: bool, isFull: bool): string {
        if (isCharging) return I18n.t("charging");
        if (isFull) return I18n.t("fullyCharged");
        return I18n.t("discharging");
    }

    function hasAnyCharging(): bool {
        if (root.systemData && root.systemData.charging) return true;
        for (let i = 0; i < root.deviceList.length; i++) {
            if (root.deviceList[i] && root.deviceList[i].charging) return true;
        }
        return false;
    }

    Keys.onEscapePressed: {
        root.backRequested();
    }

    Component.onCompleted: {
        root.forceActiveFocus();
        root.refreshNow();
    }

    Process {
        id: devicesProc
        command: [Theme.binDir + "/qs-battery", "devices"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.system) {
                        root.systemData = parsed.system;
                    }
                    if (Array.isArray(parsed.devices)) {
                        root.deviceList = parsed.devices;
                    }
                } catch (e) {
                    // ignore incomplete output
                }
            }
        }
    }

    Timer {
        id: refreshTimer
        interval: 3000
        repeat: true
        running: root.visible
        onTriggered: root.refreshNow()
    }

    Timer {
        id: pulseTimer
        interval: 550
        repeat: true
        running: root.visible && root.hasAnyCharging()
        onTriggered: {
            root.animPulseStep = (root.animPulseStep + 1) % 3;
        }
    }

    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 10

        // 1. Cabeçalho (Botão Voltar caret_left + Título + Atualizar)
        Row {
            width: parent.width
            height: 32
            spacing: 8

            Item {
                id: backBtn
                width: 24
                height: 32
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: "\uf0d9"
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
                id: titleText
                text: I18n.t("batteryMonitor")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }

            Item {
                width: Math.max(0, parent.width - backBtn.width - 8 - titleText.implicitWidth - 8 - 32)
                height: 1
            }

            Item {
                width: 32
                height: 32
                anchors.verticalCenter: parent.verticalCenter

                SmoothRect {
                    anchors.fill: parent
                    radius: 10
                    color: refreshMouse.containsMouse ? Theme.surfaceHover : "transparent"
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: "\udb81\udc50"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: refreshMouse.containsMouse ? Theme.accent : Theme.muted

                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: refreshMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.refreshNow()
                }
            }
        }

        // 2. Card da Bateria do Sistema (Notebook + Células BAT0/BAT1 — clique abre Telemetria ao Vivo)
        Item {
            id: systemCard
            visible: Boolean(root.systemData && root.systemData.hasBattery === true)
            width: parent.width
            height: visible ? (sysInnerCol.implicitHeight + 22) : 0

            readonly property int sysPct: root.systemData ? (parseInt(root.systemData.percent, 10) || 0) : 0
            readonly property bool sysCharging: Boolean(root.systemData && root.systemData.charging)
            readonly property bool sysFull: Boolean(root.systemData && root.systemData.full)
            readonly property bool sysAc: Boolean(root.systemData && root.systemData.ac)
            readonly property var sysCells: (root.systemData && Array.isArray(root.systemData.cells)) ? root.systemData.cells : []
            readonly property bool isCardHovered: sysCardMouse.containsMouse

            SmoothRect {
                anchors.fill: parent
                radius: 14
                color: systemCard.isCardHovered
                    ? Theme.surfaceHover
                    : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)
                borderWidth: Theme.isBarTranslucent ? 1 : 0
                borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"

                Behavior on color { ColorAnimation { duration: 150 } }
            }

            MouseArea {
                id: sysCardMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openTelemetryRequested()
            }

            Column {
                id: sysInnerCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 11
                spacing: 8

                Row {
                    width: parent.width
                    spacing: 10

                    Item {
                        width: 34
                        height: 34
                        anchors.verticalCenter: parent.verticalCenter

                        SmoothRect {
                            anchors.fill: parent
                            radius: 17
                            color: systemCard.sysCharging || systemCard.sysFull
                                ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.18)
                                : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
                        }

                        Image {
                            anchors.centerIn: parent
                            readonly property int iconPx: 20
                            width: iconPx
                            height: iconPx
                            source: root.svgSourceForDevice(null, true)
                            sourceSize: Qt.size(iconPx * 2, iconPx * 2)
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            mipmap: true
                            asynchronous: false
                        }
                    }

                    Column {
                        width: parent.width - 34 - 10 - sysPctCol.implicitWidth - 10 - 16 - 6
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2

                        Text {
                            width: parent.width
                            text: I18n.t("notebookBattery")
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 12
                            color: Theme.fg
                            elide: Text.ElideRight
                        }

                        Row {
                            spacing: 6

                            Text {
                                visible: systemCard.sysCharging
                                text: "\udb85\udc0b"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: Theme.reboot
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: root.statusLabel(systemCard.sysPct, systemCard.sysCharging, systemCard.sysFull)
                                    + (systemCard.sysAc ? (" \u00b7 " + I18n.t("acConnected")) : "")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: (systemCard.sysCharging || systemCard.sysFull) ? Theme.reboot : Theme.muted
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }
                    }

                    Column {
                        id: sysPctCol
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 0

                        Text {
                            text: systemCard.sysPct + "%"
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 15
                            color: root.colorForBattery(systemCard.sysPct, systemCard.sysCharging, systemCard.sysFull)
                        }
                    }

                    Text {
                        text: "\uf0da"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        anchors.verticalCenter: parent.verticalCenter
                        color: systemCard.isCardHovered ? Theme.accent : Theme.muted
                        opacity: systemCard.isCardHovered ? 1.0 : 0.65

                        Behavior on color { ColorAnimation { duration: 150 } }
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                    }
                }

                // Barra de progresso principal do sistema
                Item {
                    width: parent.width
                    height: 6

                    SmoothRect {
                        anchors.fill: parent
                        radius: 3
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                    }

                    SmoothRect {
                        width: Math.max(6, Math.round(parent.width * (Math.max(0, Math.min(100, systemCard.sysPct)) / 100.0)))
                        height: parent.height
                        radius: 3
                        color: root.barFillForBattery(systemCard.sysPct, systemCard.sysCharging, systemCard.sysFull)
                        Behavior on width { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                }

                // Detalhamento individual das baterias internas (BAT0, BAT1, etc.)
                Flow {
                    visible: systemCard.sysCells.length > 0
                    width: parent.width
                    spacing: 6

                    Repeater {
                        model: systemCard.sysCells

                        delegate: Item {
                            id: cellBadge
                            required property var modelData
                            width: cellRow.implicitWidth + 14
                            height: 22

                            readonly property int cellPct: parseInt(modelData.percent, 10) || 0
                            readonly property bool cellChg: Boolean(modelData.charging)
                            readonly property bool cellFull: Boolean(modelData.full)

                            SmoothRect {
                                anchors.fill: parent
                                radius: 7
                                color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06)
                            }

                            Row {
                                id: cellRow
                                anchors.centerIn: parent
                                spacing: 4

                                Text {
                                    visible: cellBadge.cellChg
                                    text: "\udb85\udc0b"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.reboot
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    text: cellBadge.modelData.id
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 9
                                    color: Theme.muted
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    text: cellBadge.cellPct + "%"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 9
                                    color: root.colorForBattery(cellBadge.cellPct, cellBadge.cellChg, cellBadge.cellFull)
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2.5 Opção do formato do indicador na barra superior (apenas quando há bateria interna)
        Item {
            id: barModeCard
            visible: Boolean(root.systemData && root.systemData.hasBattery === true)
            width: parent.width
            height: visible ? (barModeCol.implicitHeight + 16) : 0

            SmoothRect {
                anchors.fill: parent
                radius: 12
                color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                borderWidth: Theme.isBarTranslucent ? 1 : 0
                borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"
            }

            Column {
                id: barModeCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 8
                spacing: 6

                Text {
                    text: I18n.t("barBatteryStyle")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                    color: Theme.muted
                }

                Row {
                    width: parent.width
                    spacing: 6

                    Repeater {
                        model: [
                            { id: "inside", label: I18n.t("batModeInside") },
                            { id: "outside", label: I18n.t("batModeOutside") },
                            { id: "icon", label: I18n.t("batModeIcon") }
                        ]

                        delegate: Item {
                            id: modePill
                            required property var modelData
                            readonly property bool isSelected: Theme.barBatteryMode === modelData.id
                            width: Math.floor((barModeCol.width - 12) / 3)
                            height: 28

                            SmoothRect {
                                anchors.fill: parent
                                radius: 9
                                color: modePill.isSelected
                                    ? Theme.accent
                                    : (modeMouse.containsMouse ? Theme.surfaceHover : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.06))
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            Text {
                                anchors.centerIn: parent
                                text: modePill.modelData.label
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 10
                                color: modePill.isSelected ? Theme.bg : Theme.fg
                                opacity: modePill.isSelected ? 1.0 : 0.85
                            }

                            MouseArea {
                                id: modeMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: Theme.setBarBatteryMode(modePill.modelData.id)
                            }
                        }
                    }
                }
            }
        }

        // 3. Título da seção de Dispositivos Conectados
        Row {
            width: parent.width
            spacing: 6

            Text {
                text: I18n.t("connectedDevicesBattery")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 11
                color: Theme.muted
                anchors.verticalCenter: parent.verticalCenter
            }

            Item {
                visible: root.deviceList.length > 0
                width: countTxt.implicitWidth + 10
                height: 16
                anchors.verticalCenter: parent.verticalCenter

                SmoothRect {
                    anchors.fill: parent
                    radius: 8
                    color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16)
                }

                Text {
                    id: countTxt
                    anchors.centerIn: parent
                    text: String(root.deviceList.length)
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 9
                    color: Theme.accent
                }
            }
        }

        // 4. Lista de Dispositivos Conectados com Bateria (Bluetooth, USB/HID, Nobreak)
        Flickable {
            id: devicesFlick
            width: parent.width
            height: root.deviceList.length > 0 ? Math.min(220, devicesCol.implicitHeight) : emptyCard.height
            contentWidth: width
            contentHeight: root.deviceList.length > 0 ? devicesCol.implicitHeight : emptyCard.height
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: devicesCol
                width: parent.width
                spacing: 8
                visible: root.deviceList.length > 0

                Repeater {
                    model: root.deviceList

                    delegate: Item {
                        id: devCard
                        required property var modelData
                        width: devicesCol.width
                        height: devInnerCol.implicitHeight + 18

                        readonly property bool devHasPct: (modelData.hasPercent !== false) && Number(modelData.percent) >= 0
                        readonly property int devPct: devHasPct ? Math.max(0, Math.min(100, parseInt(modelData.percent, 10) || 0)) : 0
                        readonly property real devWatts: Number(modelData.watts || 0)
                        readonly property string devMetricLabel: devHasPct
                            ? (devPct + "%")
                            : (devWatts > 0 ? (devWatts.toFixed(1).replace(/\.0$/, "") + "W") : "")
                        readonly property bool devCharging: Boolean(modelData.charging)
                        readonly property bool devFull: Boolean(modelData.full)

                        SmoothRect {
                            anchors.fill: parent
                            radius: 12
                            color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                            borderWidth: Theme.isBarTranslucent ? 1 : 0
                            borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"
                        }

                        Column {
                            id: devInnerCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: 9
                            spacing: 6

                            Row {
                                width: parent.width
                                spacing: 10

                                Item {
                                    width: 32
                                    height: 32
                                    anchors.verticalCenter: parent.verticalCenter

                                    SmoothRect {
                                        anchors.fill: parent
                                        radius: 16
                                        color: (devCard.devCharging || devCard.devFull)
                                            ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.18)
                                            : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.14)
                                    }

                                    Image {
                                        anchors.centerIn: parent
                                        readonly property int iconPx: 19
                                        width: iconPx
                                        height: iconPx
                                        source: root.svgSourceForDevice(devCard.modelData, false)
                                        sourceSize: Qt.size(iconPx * 2, iconPx * 2)
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                        mipmap: true
                                        asynchronous: false
                                    }
                                }

                                Column {
                                    width: parent.width - 32 - 10 - devPctRow.implicitWidth - 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        width: parent.width
                                        text: devCard.modelData.name || devCard.modelData.id
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        color: Theme.fg
                                        elide: Text.ElideRight
                                    }

                                    Row {
                                        spacing: 5

                                        Text {
                                            visible: devCard.devCharging
                                            text: "\udb85\udc0b"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 9
                                            color: Theme.reboot
                                            anchors.verticalCenter: parent.verticalCenter
                                        }

                                        Text {
                                            text: root.sourceLabel(devCard.modelData) + " \u00b7 " + root.statusLabel(devCard.devHasPct ? devCard.devPct : 100, devCard.devCharging, devCard.devFull)
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 9
                                            color: (devCard.devCharging || devCard.devFull) ? Theme.reboot : Theme.muted
                                            elide: Text.ElideRight
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }
                                }

                                Row {
                                    id: devPctRow
                                    spacing: 4
                                    anchors.verticalCenter: parent.verticalCenter

                                    Text {
                                        text: root.batteryLevelGlyph(devCard.devHasPct ? devCard.devPct : 100, devCard.devCharging, devCard.devFull)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: root.colorForBattery(devCard.devHasPct ? devCard.devPct : 100, devCard.devCharging, devCard.devFull)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Text {
                                        visible: devCard.devMetricLabel.length > 0
                                        text: devCard.devMetricLabel
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 12
                                        color: root.colorForBattery(devCard.devHasPct ? devCard.devPct : 100, devCard.devCharging, devCard.devFull)
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }
                            }

                            Item {
                                width: parent.width
                                height: 4

                                SmoothRect {
                                    anchors.fill: parent
                                    radius: 2
                                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.10)
                                }

                                SmoothRect {
                                    width: devCard.devHasPct
                                        ? Math.max(4, Math.round(parent.width * (devCard.devPct / 100.0)))
                                        : parent.width
                                    height: parent.height
                                    radius: 2
                                    color: root.barFillForBattery(devCard.devHasPct ? devCard.devPct : 100, devCard.devCharging, devCard.devFull)
                                    Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                            }
                        }
                    }
                }
            }

            // Estado vazio quando não há periféricos conectados
            Item {
                id: emptyCard
                visible: root.deviceList.length === 0
                width: devicesFlick.width
                height: 62

                SmoothRect {
                    anchors.fill: parent
                    radius: 12
                    color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                    borderWidth: Theme.isBarTranslucent ? 1 : 0
                    borderColor: Theme.isBarTranslucent ? Theme.barGlassRim : "transparent"
                }

                Row {
                    anchors.centerIn: parent
                    spacing: 8

                    Text {
                        text: "\udb80\udcaf"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        color: Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: I18n.t("noPeripheralBatteries")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }
    }
}
