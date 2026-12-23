import QtQuick
import QtQuick.Layouts
import ".."
import "../i18n"

// Conteúdo compacto reutilizável para pseudo-notificação de mídia (imagem, título e artista)
RowLayout {
    id: miniRow

    property bool available: false
    property string title: ""
    property string artist: ""
    property string artUrl: ""
    property string offlineTitle: I18n.t("spotifyNotRunning")
    property string offlineSubtitle: I18n.t("spotifyMedia")
    property int moreCount: 0

    spacing: 10

    Rectangle {
        Layout.preferredWidth: 36
        Layout.preferredHeight: 36
        implicitWidth: 36
        implicitHeight: 36
        width: 36
        height: 36
        radius: 10
        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.08 : 0.06)
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.07) : Qt.rgba(0, 0, 0, 0.05)
        Layout.alignment: Qt.AlignVCenter

        RoundedImage {
            id: albumArt
            anchors.fill: parent
            anchors.margins: 1
            radius: 9
            source: (miniRow.available && miniRow.artUrl.length > 0) ? miniRow.artUrl : ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            cache: true
            sourceSize: Qt.size(96, 96)
        }

        Text {
            anchors.centerIn: parent
            visible: !miniRow.available || albumArt.status !== Image.Ready
            text: "󰓇"
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 17
            color: Theme.muted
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
                text: miniRow.available
                    ? (miniRow.title.length > 0 ? miniRow.title : miniRow.offlineSubtitle)
                    : miniRow.offlineTitle
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 12
                font.bold: true
                color: Theme.fg
                elide: Text.ElideRight
            }

            Rectangle {
                visible: miniRow.moreCount > 0
                Layout.preferredHeight: 16
                Layout.preferredWidth: moreTxt.implicitWidth + 10
                implicitHeight: 16
                implicitWidth: moreTxt.implicitWidth + 10
                radius: 8
                color: Theme.accentSurface
                Layout.alignment: Qt.AlignVCenter

                Text {
                    id: moreTxt
                    anchors.centerIn: parent
                    text: I18n.t("lockNotifMoreCount").arg(miniRow.moreCount)
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    font.bold: true
                    color: Theme.accent
                }
            }
        }

        Text {
            Layout.fillWidth: true
            text: miniRow.available ? miniRow.artist : miniRow.offlineSubtitle
            visible: text.length > 0
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 10
            color: Theme.muted
            elide: Text.ElideRight
        }
    }
}
