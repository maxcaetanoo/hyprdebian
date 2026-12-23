import QtQuick
import QtQuick.Layouts
import Quickshell
import ".."
import "../i18n"

Item {
    id: root

    signal screenshotSelected()
    signal recordSelected()
    signal backRequested()
    signal closeRequested()

    // Dimensões intrínsecas dinâmicas (Regra 2 do GEMINI.md)
    implicitWidth: 360
    implicitHeight: contentCol.implicitHeight + 24

    focus: true

    // Índice de seleção ativa via teclado (0 = Captura, 1 = Gravação)
    property int focusIndex: 0

    Keys.onEscapePressed: {
        root.backRequested();
    }

    Keys.onLeftPressed: root.focusIndex = 0
    Keys.onRightPressed: root.focusIndex = 1
    Keys.onUpPressed: root.focusIndex = 0
    Keys.onDownPressed: root.focusIndex = 1
    Keys.onTabPressed: root.focusIndex = (root.focusIndex === 0 ? 1 : 0)

    Keys.onReturnPressed: root.triggerSelection()
    Keys.onEnterPressed: root.triggerSelection()
    Keys.onSpacePressed: root.triggerSelection()

    function triggerSelection() {
        if (root.focusIndex === 0) {
            root.screenshotSelected();
        } else {
            root.recordSelected();
        }
    }

    Component.onCompleted: {
        root.forceActiveFocus();
    }

    onVisibleChanged: {
        if (visible) root.forceActiveFocus();
    }

    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 12

        // ----------------------------------------------------------
        // 1. CABEÇALHO (Botão Voltar + Título)
        // ----------------------------------------------------------
        Row {
            width: parent.width
            height: 32
            spacing: 8

            // Botão Voltar (nf-fa-caret_left: ) - Sem contorno (Regra 8)
            Item {
                id: backBtn
                width: 24
                height: 32
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: "" // nf-fa-caret_left (U+F0D9)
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

            // Título
            Text {
                text: I18n.t("captureMenuTitle")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        // ----------------------------------------------------------
        // 2. CARDS SELETORES ESTILO IPHONE (Captura vs Gravação)
        // ----------------------------------------------------------
        Row {
            width: parent.width
            spacing: 12

            // Card 1: Captura de Tela (Screenshot)
            Rectangle {
                id: screenCard
                width: (parent.width - 12) / 2
                height: 96
                radius: 14
                color: (root.focusIndex === 0)
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16)
                    : (card1Mouse.containsMouse ? Theme.surfaceHover : Qt.rgba(1, 1, 1, 0.04))
                border.width: (root.focusIndex === 0) ? 2 : 1
                border.color: (root.focusIndex === 0) ? Theme.accent : Qt.rgba(255, 255, 255, 0.08)
                scale: (root.focusIndex === 0 || card1Mouse.containsMouse) ? 1.02 : 1.0

                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on color { ColorAnimation { duration: 150 } }
                Behavior on border.color { ColorAnimation { duration: 150 } }

                Column {
                    anchors.centerIn: parent
                    spacing: 8

                    Rectangle {
                        width: 42; height: 42; radius: 21
                        color: (root.focusIndex === 0) ? Theme.accent : Theme.surfaceHover
                        anchors.horizontalCenter: parent.horizontalCenter

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "" // nf-fa-camera (Câmera Fotográfica Clássica)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 20
                            color: (root.focusIndex === 0) ? Theme.bg : Theme.fg
                        }
                    }

                    Text {
                        text: I18n.t("screenshot")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: (root.focusIndex === 0) ? Theme.accent : Theme.fg
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }

                MouseArea {
                    id: card1Mouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.focusIndex = 0;
                        root.screenshotSelected();
                    }
                }
            }

            // Card 2: Gravação de Tela (Screen Record)
            Rectangle {
                id: recordCard
                width: (parent.width - 12) / 2
                height: 96
                radius: 14
                color: (root.focusIndex === 1)
                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16)
                    : (card2Mouse.containsMouse ? Theme.surfaceHover : Qt.rgba(1, 1, 1, 0.04))
                border.width: (root.focusIndex === 1) ? 2 : 1
                border.color: (root.focusIndex === 1) ? Theme.accent : Qt.rgba(255, 255, 255, 0.08)
                scale: (root.focusIndex === 1 || card2Mouse.containsMouse) ? 1.02 : 1.0

                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on color { ColorAnimation { duration: 150 } }
                Behavior on border.color { ColorAnimation { duration: 150 } }

                Column {
                    anchors.centerIn: parent
                    spacing: 8

                    Rectangle {
                        width: 42; height: 42; radius: 21
                        color: (root.focusIndex === 1) ? Theme.accent : Theme.surfaceHover
                        anchors.horizontalCenter: parent.horizontalCenter

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            text: "" // nf-fa-video_camera (Gravador de Vídeo / Câmera de Vídeo)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 20
                            color: (root.focusIndex === 1) ? Theme.bg : Theme.fg
                        }
                    }

                    Text {
                        text: I18n.t("screenRecord")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 11
                        color: (root.focusIndex === 1) ? Theme.accent : Theme.fg
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }

                MouseArea {
                    id: card2Mouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.focusIndex = 1;
                        root.recordSelected();
                    }
                }
            }
        }
    }
}
