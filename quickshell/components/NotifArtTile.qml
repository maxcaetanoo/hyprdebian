import QtQuick
import ".."

// Bloco visual anti-serrilhado (CurveRenderer + superamostragem 2x) para imagem anexa ou ícone do aplicativo
Item {
    id: root

    property string imageSource: ""
    property string iconSource: ""
    property string fallbackGlyph: "󰂚"
    property bool isCritical: false
    property real tileRadius: 14
    property int iconSize: 46
    property int glyphSize: 32

    readonly property bool allowAttachedImage: root.imageSource.length > 0
        && !root.imageSource.startsWith("image://icon/")
        && !root.imageSource.includes("/usr/share/icons/")
        && !root.imageSource.includes("/.local/share/icons/")
        && !root.imageSource.includes("/usr/share/pixmaps/")
    readonly property bool isAttachedDone: !root.allowAttachedImage || attachedImg.status !== Image.Loading
    readonly property bool isAppIconDone: attachedImg.visible || root.iconSource.length === 0 || appIconImg.status !== Image.Loading
    readonly property bool isVisualReady: isAttachedDone && isAppIconDone

    SmoothRect {
        anchors.fill: parent
        radius: root.tileRadius
        color: root.isCritical
            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.16)
            : (Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.08) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.07))
        borderWidth: 1
        borderColor: root.isCritical
            ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.34)
            : (Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.12) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.09))
    }

    RoundedImage {
        id: attachedImg
        anchors.fill: parent
        radius: root.tileRadius
        fillMode: Image.PreserveAspectCrop
        source: root.allowAttachedImage ? root.imageSource : ""
        sourceSize: Qt.size(Math.max(156, Math.round(root.width * 2)), Math.max(156, Math.round(root.height * 2)))
        cache: true
        asynchronous: true
        visible: root.allowAttachedImage && status === Image.Ready
    }

    Image {
        id: appIconImg
        anchors.centerIn: parent
        width: root.iconSize
        height: root.iconSize
        source: (!attachedImg.visible) ? root.iconSource : ""
        sourceSize: Qt.size(root.iconSize * 2, root.iconSize * 2)
        visible: !attachedImg.visible && status === Image.Ready
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
        asynchronous: true
    }

    Text {
        anchors.centerIn: parent
        visible: !attachedImg.visible && appIconImg.status !== Image.Ready
        text: root.fallbackGlyph
        font.family: "JetBrainsMono Nerd Font"
        font.pixelSize: root.glyphSize
        color: root.isCritical ? Theme.powerOff : Theme.fg
        opacity: 0.92
    }
}
