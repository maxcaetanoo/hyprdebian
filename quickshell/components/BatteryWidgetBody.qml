import QtQuick
import QtQuick.Shapes
import ".."
import "../i18n"

// Conteúdo responsivo estilo iOS Batteries Widget:
// sempre mantém grade de 4 espaços estilo iPhone (preenchidos + slots vazios sutis), nome reduzido abaixo e percentual revelado sob hover.
Item {
    id: bodyRoot

    required property string widgetId
    required property var dragStage
    required property var cardContainer
    required property bool isWidgetVisible
    required property bool isEditMode
    required property bool isDragging

    required property var systemData
    required property var deviceList

    signal editActivityRequested()
    signal refreshRequested()

    readonly property color inkPrimary: Theme.fg
    readonly property color inkSecondary: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.80)
    readonly property color ringTrackBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.15)
    readonly property color emptySlotBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.08)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)
    readonly property color rowCardBg: Theme.isDark
        ? Qt.rgba(1.0, 1.0, 1.0, 0.075)
        : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.055)
    readonly property color iosGreen: Theme.isDark ? "#30d158" : "#28cd41"
    readonly property color iosYellow: Theme.isDark ? "#ffd60a" : "#ca8a04"
    readonly property color iosRed: Theme.isDark ? "#ff453a" : "#dc2626"

    readonly property var unifiedDevices: {
        let items = [];
        if (bodyRoot.systemData && bodyRoot.systemData.hasBattery === true) {
            items.push({
                id: "system",
                kind: "laptop",
                icon: "computer",
                source: "system",
                name: I18n.t("notebookShort"),
                fullName: I18n.t("notebookBattery"),
                percent: Math.max(0, Math.min(100, parseInt(bodyRoot.systemData.percent, 10) || 0)),
                hasPercent: true,
                watts: 0,
                charging: Boolean(bodyRoot.systemData.charging),
                full: Boolean(bodyRoot.systemData.full),
                ac: Boolean(bodyRoot.systemData.ac),
                isSystem: true
            });
        }
        let ext = Array.isArray(bodyRoot.deviceList) ? bodyRoot.deviceList : [];
        for (let i = 0; i < ext.length; i++) {
            let d = ext[i];
            if (!d || d.connected === false) continue;
            let rawPct = (d.percent !== undefined ? Number(d.percent) : Number(d.battery));
            let hasPct = (d.hasPercent !== false) && !isNaN(rawPct) && rawPct >= 0;
            items.push({
                id: d.id || ("dev_" + i),
                kind: d.kind || "peripheral",
                icon: d.icon || "battery",
                source: d.source || "bluetooth",
                name: d.name || d.id || I18n.t("battery"),
                fullName: d.name || d.id || I18n.t("battery"),
                percent: hasPct ? Math.max(0, Math.min(100, Math.round(rawPct))) : 0,
                hasPercent: hasPct,
                watts: Number(d.watts || 0),
                charging: Boolean(d.charging),
                full: Boolean(d.full),
                ac: false,
                isSystem: false
            });
        }
        return items;
    }

    // Sempre exibe ao menos 4 espaços estilo iPhone (dispositivos conectados + slots reservados vazios)
    readonly property var fourRingSlots: {
        let items = bodyRoot.unifiedDevices;
        let slots = [];
        for (let i = 0; i < 4; i++) {
            slots.push(i < items.length ? items[i] : null);
        }
        return slots;
    }

    readonly property int deviceCount: unifiedDevices.length
    readonly property bool isListMode: (height >= 250) || (deviceCount > 4 && height >= 195)
    readonly property bool isSingleRowMode: !isListMode && (height < 185 || (width >= 380 && height < 230))

    readonly property int outerPad: (width < 220 || height < 130) ? 7 : 11
    readonly property real innerW: Math.max(120, width - outerPad * 2)
    readonly property real innerH: Math.max(72, height - outerPad * 2)

    readonly property int gridCols: isSingleRowMode ? 4 : 2
    readonly property int gridRows: isSingleRowMode ? 1 : 2

    readonly property real gridColGap: (width < 230 || height < 130) ? 8 : 12
    readonly property real gridRowGap: (height < 185) ? 6 : 10

    readonly property real maxCellW: Math.floor((innerW - (gridCols - 1) * gridColGap) / gridCols)
    readonly property real maxCellH: Math.floor((innerH - (gridRows - 1) * gridRowGap) / gridRows)

    readonly property int ringLabelH: 13
    readonly property real ringDiameter: Math.max(32, Math.min(72, Math.floor(Math.min(maxCellW - 6, maxCellH - ringLabelH - 4))))
    readonly property real tightCellW: Math.min(maxCellW, Math.max(ringDiameter + 10, 66))
    readonly property real tightCellH: Math.min(maxCellH, ringDiameter + ringLabelH + 4)

    function ringColorFor(pct: int, isCharging: bool, isFull: bool): color {
        if (isCharging || isFull) return bodyRoot.iosGreen;
        if (pct <= 10) return bodyRoot.iosRed;
        if (pct <= 20) return bodyRoot.iosYellow;
        return bodyRoot.iosGreen;
    }

    function iconBaseForDevice(dev): string {
        if (!dev) return "bat-device";
        if (dev.isSystem || dev.kind === "laptop") return "bat-laptop";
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

    function svgSourceForDevice(dev): string {
        let base = iconBaseForDevice(dev);
        let suffix = Theme.isDark ? "" : "-light";
        return Qt.resolvedUrl("../assets/icons/" + base + suffix + ".svg");
    }

    function sourceBadgeText(dev): string {
        if (!dev) return "";
        if (dev.isSystem) return dev.ac ? I18n.t("acConnected") : I18n.t("discharging");
        let src = (dev.source || "").toLowerCase();
        if (src === "typec") {
            let wTxt = (dev.watts > 0) ? (" \u00b7 " + dev.watts.toFixed(1).replace(/\.0$/, "") + "W") : "";
            return "USB-C \u00b7 " + I18n.t("charging") + wTxt;
        }
        let base = (src === "bluetooth")
            ? I18n.t("batSourceBt")
            : (src === "ups" ? I18n.t("batSourceUps") : I18n.t("batSourceUsb"));
        if (dev.charging) return base + " \u00b7 " + I18n.t("charging");
        if (dev.full) return base + " \u00b7 " + I18n.t("fullyCharged");
        return base;
    }

    function formatHoverMetric(dev): string {
        if (!dev) return "";
        if (dev.hasPercent !== false) return dev.percent + "%";
        if (dev.watts > 0) return dev.watts.toFixed(1).replace(/\.0$/, "") + "W";
        return I18n.t("charging");
    }

    component BatteryRingTile: Item {
        id: tileRoot
        required property var modelData
        readonly property bool hasDevice: modelData !== null
        readonly property bool hasPct: hasDevice && (modelData.hasPercent !== false)
        readonly property int pct: hasDevice ? modelData.percent : 0
        readonly property bool isCharging: hasDevice && modelData.charging
        readonly property bool isFull: hasDevice && modelData.full
        readonly property bool isHovered: tileHover.hovered
        readonly property color activeRingColor: hasDevice
            ? bodyRoot.ringColorFor(hasPct ? pct : 100, isCharging, isFull)
            : "transparent"
        readonly property real ringStroke: Math.max(3.8, Math.min(7.0, Math.round(bodyRoot.ringDiameter * 0.11)))

        width: bodyRoot.tightCellW
        height: bodyRoot.tightCellH

        HoverHandler {
            id: tileHover
        }

        Column {
            anchors.centerIn: parent
            spacing: 3

            Item {
                id: ringCanvasBox
                width: bodyRoot.ringDiameter
                height: bodyRoot.ringDiameter
                anchors.horizontalCenter: parent.horizontalCenter
                scale: (tileRoot.hasDevice && tileRoot.isHovered) ? 1.04 : 1.0

                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                readonly property real arcRadius: Math.max(7, (width - tileRoot.ringStroke) * 0.5)
                readonly property real cx: width * 0.5
                readonly property real cy: height * 0.5

                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    antialiasing: true
                    opacity: tileRoot.hasDevice ? 1.0 : 0.42

                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: tileRoot.hasDevice ? bodyRoot.ringTrackBg : bodyRoot.emptySlotBg
                        strokeWidth: tileRoot.ringStroke
                        capStyle: ShapePath.RoundCap

                        PathAngleArc {
                            centerX: ringCanvasBox.cx
                            centerY: ringCanvasBox.cy
                            radiusX: ringCanvasBox.arcRadius
                            radiusY: ringCanvasBox.arcRadius
                            startAngle: 0
                            sweepAngle: 360
                        }
                    }
                }

                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    antialiasing: true
                    visible: tileRoot.hasDevice && ((tileRoot.hasPct && tileRoot.pct > 0) || tileRoot.isCharging)
                    opacity: tileRoot.hasPct ? 1.0 : 0.72

                    ShapePath {
                        fillColor: "transparent"
                        strokeColor: tileRoot.activeRingColor
                        strokeWidth: tileRoot.ringStroke
                        capStyle: ShapePath.RoundCap

                        PathAngleArc {
                            centerX: ringCanvasBox.cx
                            centerY: ringCanvasBox.cy
                            radiusX: ringCanvasBox.arcRadius
                            radiusY: ringCanvasBox.arcRadius
                            startAngle: -90
                            sweepAngle: tileRoot.hasPct ? Math.max(6, Math.min(360, tileRoot.pct * 3.6)) : 360

                            Behavior on sweepAngle {
                                NumberAnimation { duration: 280; easing.type: Easing.OutCubic }
                            }
                        }

                        Behavior on strokeColor {
                            ColorAnimation { duration: 180 }
                        }
                    }
                }

                Image {
                    visible: tileRoot.hasDevice
                    anchors.centerIn: parent
                    readonly property int iconPx: Math.max(16, Math.round(bodyRoot.ringDiameter * 0.46))
                    width: iconPx
                    height: iconPx
                    source: tileRoot.hasDevice ? bodyRoot.svgSourceForDevice(tileRoot.modelData) : ""
                    sourceSize: Qt.size(iconPx * 2, iconPx * 2)
                    fillMode: Image.PreserveAspectFit
                    smooth: true
                    mipmap: true
                    asynchronous: false
                }

                // Placeholder sutil para slots livres (estética iOS Batteries)
                SmoothRect {
                    visible: !tileRoot.hasDevice
                    anchors.centerIn: parent
                    width: Math.max(10, Math.round(bodyRoot.ringDiameter * 0.28))
                    height: Math.max(6, Math.round(bodyRoot.ringDiameter * 0.16))
                    radius: 2
                    color: "transparent"
                    borderWidth: 1.4
                    borderColor: bodyRoot.ringTrackBg
                    opacity: 0.45
                }

                Item {
                    visible: tileRoot.isCharging
                    width: Math.max(13, Math.round(bodyRoot.ringDiameter * 0.28))
                    height: width
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.rightMargin: -1
                    anchors.topMargin: -1

                    SmoothRect {
                        anchors.fill: parent
                        radius: width * 0.5
                        color: bodyRoot.iosGreen
                        borderWidth: 0
                        borderColor: "transparent"
                    }

                    Shape {
                        id: boltShape
                        anchors.centerIn: parent
                        width: Math.max(8, Math.round(parent.width * 0.62))
                        height: width
                        preferredRendererType: Shape.CurveRenderer
                        antialiasing: true

                        ShapePath {
                            strokeColor: "transparent"
                            strokeWidth: 0
                            fillColor: "#ffffff"
                            startX: boltShape.width * 0.58
                            startY: boltShape.height * 0.08

                            PathLine { x: boltShape.width * 0.20; y: boltShape.height * 0.56 }
                            PathLine { x: boltShape.width * 0.48; y: boltShape.height * 0.56 }
                            PathLine { x: boltShape.width * 0.40; y: boltShape.height * 0.92 }
                            PathLine { x: boltShape.width * 0.80; y: boltShape.height * 0.44 }
                            PathLine { x: boltShape.width * 0.52; y: boltShape.height * 0.44 }
                            PathLine { x: boltShape.width * 0.58; y: boltShape.height * 0.08 }
                        }
                    }
                }
            }

            // Abaixo do anel: apenas o nome reduzido por padrão; percentual surge exclusivamente ao passar o mouse
            Item {
                width: tileRoot.width
                height: 12

                Text {
                    anchors.fill: parent
                    anchors.leftMargin: 2
                    anchors.rightMargin: 2
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    text: tileRoot.hasDevice ? tileRoot.modelData.name : ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 8
                    color: bodyRoot.inkSecondary
                    elide: Text.ElideRight
                    opacity: (tileRoot.hasDevice && !tileRoot.isHovered) ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 140 } }
                }

                Text {
                    anchors.centerIn: parent
                    text: tileRoot.hasDevice ? bodyRoot.formatHoverMetric(tileRoot.modelData) : ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 9
                    color: tileRoot.isCharging ? bodyRoot.iosGreen : bodyRoot.inkPrimary
                    opacity: (tileRoot.hasDevice && tileRoot.isHovered) ? 1.0 : 0.0
                    Behavior on opacity { NumberAnimation { duration: 140 } }
                }
            }
        }
    }

    // ----------------------------------------------------------
    // MODO 1: ANÉIS CIRCULARES ESTILO IPHONE (Sempre 4 espaços em faixa 4x1 ou grade 2x2)
    // ----------------------------------------------------------
    Item {
        id: ringsStage
        visible: !bodyRoot.isListMode
        anchors.centerIn: parent
        width: bodyRoot.innerW
        height: bodyRoot.innerH

        Flickable {
            anchors.fill: parent
            contentWidth: (bodyRoot.isSingleRowMode && bodyRoot.deviceCount > 4) ? stripRow.implicitWidth : width
            contentHeight: height
            interactive: bodyRoot.isSingleRowMode && bodyRoot.deviceCount > 4 && !bodyRoot.isEditMode
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Item {
                width: Math.max(ringsStage.width, stripRow.implicitWidth)
                height: ringsStage.height

                Row {
                    id: stripRow
                    visible: bodyRoot.isSingleRowMode
                    anchors.centerIn: parent
                    spacing: bodyRoot.gridColGap

                    Repeater {
                        model: bodyRoot.isSingleRowMode
                            ? (bodyRoot.deviceCount > 4 ? bodyRoot.unifiedDevices : bodyRoot.fourRingSlots)
                            : []
                        delegate: BatteryRingTile {}
                    }
                }

                Grid {
                    id: ringGrid
                    visible: !bodyRoot.isSingleRowMode
                    anchors.centerIn: parent
                    columns: bodyRoot.gridCols
                    columnSpacing: bodyRoot.gridColGap
                    rowSpacing: bodyRoot.gridRowGap

                    Repeater {
                        model: (!bodyRoot.isSingleRowMode && !bodyRoot.isListMode) ? bodyRoot.fourRingSlots : []
                        delegate: BatteryRingTile {}
                    }
                }
            }
        }
    }

    // ----------------------------------------------------------
    // MODO 2: LISTA IPHONE BATTERIES EXPANDIDA (Altura >= 250 ou 5+ dispositivos)
    // ----------------------------------------------------------
    Item {
        id: listStage
        visible: bodyRoot.isListMode
        anchors.fill: parent
        anchors.margins: bodyRoot.outerPad

        Row {
            id: listHeader
            width: parent.width
            height: 20
            anchors.top: parent.top
            spacing: 6

            Text {
                text: I18n.t("widgetBatteryName")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 10
                color: bodyRoot.inkPrimary
                anchors.verticalCenter: parent.verticalCenter
            }

            Item {
                width: Math.max(0, parent.width - hdrLeftWidth - countPill.width - 6)
                height: 1
                readonly property real hdrLeftWidth: listTitleMeasure.implicitWidth
                Text {
                    id: listTitleMeasure
                    visible: false
                    text: I18n.t("widgetBatteryName")
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                }
            }

            Item {
                id: countPill
                width: countPillTxt.implicitWidth + 10
                height: 16
                anchors.verticalCenter: parent.verticalCenter

                SmoothRect {
                    anchors.fill: parent
                    radius: 8
                    color: bodyRoot.rowCardBg
                }

                Text {
                    id: countPillTxt
                    anchors.centerIn: parent
                    text: String(bodyRoot.unifiedDevices.length)
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 9
                    color: bodyRoot.inkSecondary
                }
            }
        }

        Flickable {
            anchors.top: listHeader.bottom
            anchors.topMargin: 6
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            contentWidth: width
            contentHeight: listCol.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: listCol
                width: parent.width
                spacing: 6

                Repeater {
                    model: bodyRoot.unifiedDevices

                    delegate: Item {
                        id: listRow
                        required property var modelData
                        width: listCol.width
                        height: 40

                        readonly property color rowColor: bodyRoot.ringColorFor(
                            (modelData.hasPercent !== false) ? modelData.percent : 100,
                            modelData.charging,
                            modelData.full
                        )

                        HoverHandler {
                            id: listRowHover
                        }

                        SmoothRect {
                            anchors.fill: parent
                            radius: 10
                            color: bodyRoot.rowCardBg
                        }

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: 9
                            anchors.rightMargin: 9
                            spacing: 9

                            Image {
                                readonly property int iconPx: 19
                                width: iconPx
                                height: iconPx
                                anchors.verticalCenter: parent.verticalCenter
                                source: bodyRoot.svgSourceForDevice(listRow.modelData)
                                sourceSize: Qt.size(iconPx * 2, iconPx * 2)
                                fillMode: Image.PreserveAspectFit
                                smooth: true
                                mipmap: true
                                asynchronous: false
                            }

                            Column {
                                width: Math.max(50, parent.width - 19 - 9 - rightGauge.implicitWidth - 9)
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1

                                Text {
                                    width: parent.width
                                    text: listRow.modelData.fullName
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 9
                                    color: bodyRoot.inkPrimary
                                    elide: Text.ElideRight
                                }

                                Text {
                                    width: parent.width
                                    text: bodyRoot.sourceBadgeText(listRow.modelData)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 8
                                    color: listRow.modelData.charging ? bodyRoot.iosGreen : bodyRoot.inkSecondary
                                    elide: Text.ElideRight
                                }
                            }

                            Row {
                                id: rightGauge
                                spacing: 5
                                anchors.verticalCenter: parent.verticalCenter

                                Text {
                                    visible: listRow.modelData.charging
                                    text: "\udb85\udc0b"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 10
                                    color: bodyRoot.iosGreen
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Text {
                                    visible: listRowHover.hovered
                                    text: bodyRoot.formatHoverMetric(listRow.modelData)
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: listRow.modelData.charging ? bodyRoot.iosGreen : bodyRoot.inkPrimary
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                Item {
                                    width: 28
                                    height: 14
                                    anchors.verticalCenter: parent.verticalCenter

                                    SmoothRect {
                                        anchors.fill: parent
                                        radius: 4.5
                                        color: bodyRoot.ringTrackBg
                                    }

                                    SmoothRect {
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        anchors.margins: 2
                                        width: (listRow.modelData.hasPercent !== false)
                                            ? Math.max(4, Math.round((parent.width - 4) * (listRow.modelData.percent / 100.0)))
                                            : (parent.width - 4)
                                        radius: 2.5
                                        color: listRow.rowColor
                                        Behavior on width { NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
                                        Behavior on color { ColorAnimation { duration: 150 } }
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
