import QtQuick
import ".."

// Botão pílula estilo iPhone 17 Liquid Glass com bordas analíticas CurveRenderer e largura inteira sem serrilhado
Item {
    id: root

    property string text: ""
    property string iconGlyph: ""
    property string variant: "neutral" // "primary" | "neutral" | "alert" | "danger"
    property int fontSize: 11
    property int fixedWidth: -1
    property int maxPillWidth: 260

    signal clicked()

    readonly property bool isHovered: btnMouse.containsMouse
    readonly property bool isPressed: btnMouse.pressed
    readonly property int computedWidth: fixedWidth > 0
        ? fixedWidth
        : Math.min(maxPillWidth, Math.ceil(btnRow.implicitWidth + 24))

    implicitWidth: computedWidth
    implicitHeight: 32
    width: computedWidth
    height: 32

    Item {
        id: pillVisual
        anchors.fill: parent
        scale: isPressed ? 0.96 : (isHovered ? 1.02 : 1.0)
        transformOrigin: Item.Center

        Behavior on scale {
            NumberAnimation { duration: 130; easing.type: Easing.OutCubic }
        }

        SmoothRect {
            anchors.fill: parent
            radius: 16
            color: {
                if (root.variant === "primary") {
                    return root.isHovered
                        ? Theme.accent
                        : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.isDark ? 0.22 : 0.15);
                }
                if (root.variant === "danger") {
                    return root.isHovered
                        ? Theme.dangerRed
                        : (Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.11) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08));
                }
                if (root.variant === "alert") {
                    return root.isHovered
                        ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.24)
                        : (Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.11) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08));
                }
                return root.isHovered
                    ? (Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.22) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.15))
                    : (Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.11) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08));
            }
            borderWidth: 1
            borderColor: {
                if (root.variant === "primary") {
                    return root.isHovered
                        ? Qt.lighter(Theme.accent, 1.15)
                        : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.38);
                }
                if (root.variant === "danger" && root.isHovered) {
                    return Theme.dangerRed;
                }
                if (root.variant === "alert" && root.isHovered) {
                    return Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.45);
                }
                return Theme.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.16) : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.11);
            }

            Behavior on color { ColorAnimation { duration: 130 } }
            Behavior on borderColor { ColorAnimation { duration: 130 } }
        }

        Row {
            id: btnRow
            anchors.centerIn: parent
            spacing: 5

            Text {
                visible: root.iconGlyph.length > 0
                text: root.iconGlyph
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: root.fontSize
                anchors.verticalCenter: parent.verticalCenter
                color: {
                    if (root.variant === "primary") return root.isHovered ? Theme.bg : Theme.accent;
                    if (root.variant === "danger") return root.isHovered ? Theme.dangerRedInk : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90);
                    if (root.variant === "alert") return root.isHovered ? Theme.powerOff : Theme.fg;
                    return root.isHovered ? Theme.accent : Theme.fg;
                }
                Behavior on color { ColorAnimation { duration: 130 } }
            }

            Text {
                text: root.text
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: root.fontSize
                font.weight: Font.DemiBold
                elide: Text.ElideRight
                maximumLineCount: 1
                width: Math.min(Math.ceil(implicitWidth), Math.max(24, root.computedWidth - (root.iconGlyph.length > 0 ? 34 : 22)))
                horizontalAlignment: Text.AlignHCenter
                anchors.verticalCenter: parent.verticalCenter
                color: {
                    if (root.variant === "primary") return root.isHovered ? Theme.bg : Theme.accent;
                    if (root.variant === "danger") return root.isHovered ? Theme.dangerRedInk : Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.90);
                    if (root.variant === "alert") return root.isHovered ? Theme.powerOff : Theme.fg;
                    return root.isHovered ? Theme.accent : Theme.fg;
                }
                Behavior on color { ColorAnimation { duration: 130 } }
            }
        }
    }

    MouseArea {
        id: btnMouse
        anchors.fill: parent
        hoverEnabled: true
        preventStealing: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
