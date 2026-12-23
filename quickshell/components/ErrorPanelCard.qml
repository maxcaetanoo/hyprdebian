import QtQuick
import QtQuick.Layouts
import ".."
import "../i18n"

// Cartão visual padronizado para exibição isolada de falhas em módulos QML (Regras 2, 3, 4, 7 e 8)
Rectangle {
    id: card

    property string componentName: ""
    property string errorText: ""
    property bool showBackButton: false
    property bool framed: false
    property real maxCardWidth: 340

    signal retryRequested()
    signal backRequested()

    implicitWidth: Math.min(card.maxCardWidth, Math.max(260, contentCol.implicitWidth + 28))
    implicitHeight: contentCol.implicitHeight + 28
    radius: 16
    color: card.framed ? Theme.surface : "transparent"
    border.width: card.framed ? 1 : 0
    border.color: card.framed ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.55) : "transparent"

    ColumnLayout {
        id: contentCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: 14
        anchors.rightMargin: 14
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            // Botão de retorno Caret Left sem contorno para submenus (Regra 8)
            Item {
                visible: card.showBackButton
                Layout.preferredWidth: visible ? 20 : 0
                Layout.preferredHeight: 24
                Layout.alignment: Qt.AlignVCenter

                Text {
                    anchors.centerIn: parent
                    text: ""
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: backMouse.containsMouse ? Theme.accent : Theme.muted

                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                MouseArea {
                    id: backMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: card.backRequested()
                }
            }

            Rectangle {
                Layout.preferredWidth: 26
                Layout.preferredHeight: 26
                radius: 8
                color: Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.16)
                Layout.alignment: Qt.AlignVCenter

                Text {
                    anchors.centerIn: parent
                    text: "󰀪"
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                    color: Theme.powerOff
                }
            }

            Text {
                Layout.fillWidth: true
                text: I18n.t("errorTitle") + (card.componentName.length > 0 ? (": " + card.componentName) : "")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 12
                color: Theme.powerOff
                elide: Text.ElideRight
                Layout.alignment: Qt.AlignVCenter
            }
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: Math.max(38, errDetails.implicitHeight + 14)
            radius: 10
            color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.05)
            border.width: 1
            border.color: Theme.surfaceBorder

            Text {
                id: errDetails
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: 8
                text: card.errorText.length > 0 ? card.errorText : I18n.t("errorInstantiation")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 10
                color: Theme.fg
                wrapMode: Text.WrapAnywhere
                maximumLineCount: 4
                elide: Text.ElideRight
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Text {
                Layout.fillWidth: true
                text: I18n.t("errorDismissHint")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 9
                color: Theme.muted
                elide: Text.ElideRight
                Layout.alignment: Qt.AlignVCenter
            }

            Rectangle {
                Layout.preferredWidth: Math.max(96, retryLabel.implicitWidth + 24)
                Layout.preferredHeight: 28
                radius: 14
                color: retryMouse.containsMouse ? Qt.lighter(Theme.accent, 1.12) : Theme.accent
                Layout.alignment: Qt.AlignVCenter

                Behavior on color { ColorAnimation { duration: 150 } }

                Text {
                    id: retryLabel
                    anchors.centerIn: parent
                    text: I18n.t("retry")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 11
                    font.bold: true
                    color: Theme.bg
                }

                MouseArea {
                    id: retryMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: card.retryRequested()
                }
            }
        }
    }
}
