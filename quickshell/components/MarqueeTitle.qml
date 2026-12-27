import QtQuick

// Título em linha única com reticências (...) em repouso e rolagem horizontal suave sob hover quando truncado
Item {
    id: root

    property string text: ""
    property color color: "#ffffff"
    property string fontFamily: "JetBrainsMono Nerd Font"
    property int pixelSize: 13
    property int fontWeight: Font.Bold
    property bool externalHovered: false
    property real speedPxPerSec: 46
    property int gapPx: 36

    readonly property string singleLineText: String(root.text || "").replace(/\r?\n+/g, " ").trim()
    readonly property bool isTruncated: root.width > 4 && probeText.implicitWidth > (root.width + 1)
    readonly property bool isHovered: titleHover.hovered || root.externalHovered
    readonly property bool isMarqueeActive: root.visible && root.isTruncated && root.isHovered

    implicitWidth: probeText.implicitWidth
    implicitHeight: Math.max(14, probeText.implicitHeight)
    height: implicitHeight
    clip: true

    onIsMarqueeActiveChanged: {
        if (!isMarqueeActive) {
            marqueeAnim.stop();
            scrollRow.x = 0;
        } else {
            scrollRow.x = 0;
            marqueeAnim.restart();
        }
    }

    onSingleLineTextChanged: {
        if (root.isMarqueeActive) {
            scrollRow.x = 0;
            marqueeAnim.restart();
        }
    }

    onWidthChanged: {
        if (root.isMarqueeActive) {
            scrollRow.x = 0;
            marqueeAnim.restart();
        }
    }

    HoverHandler {
        id: titleHover
    }

    // Medidor invisível para largura total real sem reticências e altura intrínseca da linha
    Text {
        id: probeText
        visible: false
        text: root.singleLineText
        font.family: root.fontFamily
        font.pixelSize: root.pixelSize
        font.weight: root.fontWeight
    }

    // Visão estática em repouso garantindo corte com "..." na linha única superior
    Text {
        id: staticText
        visible: !root.isMarqueeActive
        width: parent.width
        anchors.verticalCenter: parent.verticalCenter
        text: root.singleLineText
        font.family: root.fontFamily
        font.pixelSize: root.pixelSize
        font.weight: root.fontWeight
        color: root.color
        maximumLineCount: 1
        elide: Text.ElideRight
    }

    // Rolagem horizontal contínua (ativa exclusivamente durante hover sobre títulos cortados)
    Row {
        id: scrollRow
        visible: root.isMarqueeActive
        anchors.verticalCenter: parent.verticalCenter
        spacing: root.gapPx

        Text {
            id: firstCopy
            text: root.singleLineText
            font.family: root.fontFamily
            font.pixelSize: root.pixelSize
            font.weight: root.fontWeight
            color: root.color
        }

        Text {
            text: root.singleLineText
            font.family: root.fontFamily
            font.pixelSize: root.pixelSize
            font.weight: root.fontWeight
            color: root.color
        }
    }

    SequentialAnimation {
        id: marqueeAnim
        loops: Animation.Infinite
        running: false

        PauseAnimation {
            duration: 320
        }

        NumberAnimation {
            target: scrollRow
            property: "x"
            from: 0
            to: -(probeText.implicitWidth + root.gapPx)
            duration: Math.max(1200, Math.round(((probeText.implicitWidth + root.gapPx) / Math.max(16, root.speedPxPerSec)) * 1000))
            easing.type: Easing.Linear
        }
    }
}
