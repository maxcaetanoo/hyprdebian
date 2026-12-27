import QtQuick
import QtQuick.Layouts
import ".."
import "../i18n"
import "../components"

// Card discreto estilo miniatura de notificação para feedback exclusivo de volume, brilho,
// microfone e mídia diretamente na tela de bloqueio (sem abrir o OSD padrão).
Item {
    id: statusCardRoot

    property Item backdropSource: null

    readonly property string feedbackKind: WidgetManager.lockMediaFeedbackKind
    readonly property int feedbackRevision: WidgetManager.lockMediaFeedbackRevision
    readonly property bool isLevelKind: feedbackKind === "volume" || feedbackKind === "brightness" || feedbackKind === "micVolume"
    readonly property bool isMutedState: WidgetManager.lockMediaFeedbackMuted
    readonly property bool hasAlbumArt: feedbackKind === "media" && WidgetManager.lockMediaFeedbackArtUrl.length > 0

    implicitWidth: 360
    implicitHeight: 60
    width: implicitWidth
    height: implicitHeight
    opacity: WidgetManager.lockMediaFeedbackVisible ? 1.0 : 0.0

    Behavior on opacity {
        NumberAnimation {
            duration: 180
            easing.type: Easing.OutCubic
        }
    }

    function restartAutoHide(): void {
        if (!WidgetManager.lockMediaFeedbackVisible) return;
        autoHideTimer.interval = (statusCardRoot.feedbackKind === "media") ? 2200 : 1800;
        autoHideTimer.restart();
    }

    onFeedbackRevisionChanged: {
        restartAutoHide();
    }

    Component.onCompleted: {
        restartAutoHide();
    }

    Timer {
        id: autoHideTimer
        interval: 1800
        repeat: false
        onTriggered: {
            WidgetManager.clearLockFeedback();
        }
    }

    Connections {
        target: WidgetManager
        function onLockMediaFeedbackVisibleChanged() {
            if (WidgetManager.lockMediaFeedbackVisible) {
                statusCardRoot.restartAutoHide();
            } else {
                autoHideTimer.stop();
            }
        }
    }

    Rectangle {
        id: cardBody
        anchors.fill: parent
        radius: 15
        color: "transparent"
        border.width: 1
        border.color: Theme.isDark ? Qt.rgba(1, 1, 1, 0.22) : Qt.rgba(1, 1, 1, 0.54)

        LockGlassSurface {
            backdropSource: statusCardRoot.backdropSource
            radius: cardBody.radius
            refreshTrigger: WidgetManager.lockMediaFeedbackRevision
            showLiquidRim: true
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            spacing: 10

            // Círculo de vidro translúcido esbranquiçado com ícone vetorial puro ou capa de álbum
            OsdGlassBadge {
                Layout.preferredWidth: 36
                Layout.preferredHeight: 36
                Layout.alignment: Qt.AlignVCenter
                badgeSize: 36
                artSource: statusCardRoot.hasAlbumArt ? WidgetManager.lockMediaFeedbackArtUrl : ""
                iconSource: {
                    let sfx = Theme.isDark ? "" : "-light";
                    if (statusCardRoot.feedbackKind === "volume") return String(Qt.resolvedUrl("../assets/icons/osd-volume" + sfx + ".svg"));
                    if (statusCardRoot.feedbackKind === "brightness") return String(Qt.resolvedUrl("../assets/icons/osd-brightness.svg"));
                    if (statusCardRoot.feedbackKind === "microphone" || statusCardRoot.feedbackKind === "micVolume") return String(Qt.resolvedUrl("../assets/icons/osd-microphone" + sfx + ".svg"));
                    return String(Qt.resolvedUrl("../assets/icons/osd-media.svg"));
                }
                fallbackGlyph: WidgetManager.lockMediaFeedbackGlyph.length > 0 ? WidgetManager.lockMediaFeedbackGlyph : "󰎈"
                isDimmed: statusCardRoot.isMutedState
                artRadius: 9
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4
                Layout.alignment: Qt.AlignVCenter

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Text {
                        Layout.fillWidth: true
                        text: {
                            if (statusCardRoot.feedbackKind === "volume") return I18n.t("volume");
                            if (statusCardRoot.feedbackKind === "brightness") return I18n.t("brightness");
                            if (statusCardRoot.feedbackKind === "microphone" || statusCardRoot.feedbackKind === "micVolume") return I18n.t("microphone");
                            return WidgetManager.lockMediaFeedbackTitle.length > 0
                                ? WidgetManager.lockMediaFeedbackTitle
                                : I18n.t("media");
                        }
                        font.family: "Inter"
                        font.pixelSize: 12
                        font.weight: Font.Bold
                        color: Theme.fg
                        elide: Text.ElideRight
                    }

                    Text {
                        visible: text.length > 0
                        text: {
                            if (statusCardRoot.feedbackKind === "volume" || statusCardRoot.feedbackKind === "micVolume") {
                                return statusCardRoot.isMutedState
                                    ? I18n.t("muted")
                                    : (WidgetManager.lockMediaFeedbackValue + "%");
                            }
                            if (statusCardRoot.feedbackKind === "brightness") {
                                return WidgetManager.lockMediaFeedbackValue + "%";
                            }
                            if (statusCardRoot.feedbackKind === "microphone") {
                                return statusCardRoot.isMutedState ? I18n.t("muted") : I18n.t("active");
                            }
                            return "";
                        }
                        font.family: "Inter"
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: statusCardRoot.isMutedState ? Theme.muted : Theme.accent
                    }
                }

                // Barra de nível para volume/brilho
                Rectangle {
                    visible: statusCardRoot.isLevelKind
                    Layout.fillWidth: true
                    height: 4
                    radius: 2
                    color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, Theme.isDark ? 0.14 : 0.10)

                    Rectangle {
                        height: parent.height
                        radius: parent.radius
                        width: Math.max(0, Math.min(parent.width, parent.width * (WidgetManager.lockMediaFeedbackValue / 100.0)))
                        color: statusCardRoot.isMutedState ? Theme.muted : Theme.accent
                        opacity: statusCardRoot.isMutedState ? 0.45 : 1.0

                        Behavior on width {
                            NumberAnimation {
                                duration: 90
                                easing.type: Easing.OutCubic
                            }
                        }
                    }
                }

                // Subtítulo para mídia (artista/estado) ou microfone
                Text {
                    visible: !statusCardRoot.isLevelKind && text.length > 0
                    Layout.fillWidth: true
                    text: WidgetManager.lockMediaFeedbackSubtitle
                    font.family: "Inter"
                    font.pixelSize: 11
                    color: Theme.fg
                    opacity: 0.72
                    elide: Text.ElideRight
                }
            }
        }
    }
}
