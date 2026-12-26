import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

// Seletor compacto de aplicativos instalados para o Acesso Rápido (estética 1:1 DynamicBar)
Item {
    id: root

    property var addedExecs: []
    property var appsList: []
    property int selectedIndex: 0

    signal appChosen(var appItem)
    signal closeRequested()

    readonly property color hubBaseColor: "#141620"
    readonly property color hubFgColor: "#f3f5fc"
    readonly property color hubMutedColor: "#a6adc8"
    readonly property color hubAccentColor: "#89b4fa"

    readonly property int maxVisibleRows: 6
    readonly property int rowHeight: 34
    readonly property real listHeight: appsList.length > 0
        ? (Math.min(maxVisibleRows, appsList.length) * rowHeight)
        : 44

    implicitWidth: 320
    implicitHeight: 46 + 1 + listHeight + 12
    width: implicitWidth
    height: implicitHeight

    function focusSearch(): void {
        searchInput.text = "";
        root.selectedIndex = 0;
        root.runQuery("");
        Qt.callLater(() => searchInput.forceActiveFocus());
    }

    function isAlreadyAdded(execCmd): bool {
        if (!execCmd || !root.addedExecs) return false;
        return root.addedExecs.indexOf(execCmd) !== -1;
    }

    function moveSelection(delta): void {
        if (root.appsList.length === 0) return;
        root.selectedIndex = (root.selectedIndex + delta + root.appsList.length) % root.appsList.length;
        appListView.positionViewAtIndex(root.selectedIndex, ListView.Contain);
    }

    function activateCurrent(): void {
        if (root.appsList.length === 0) return;
        if (root.selectedIndex < 0 || root.selectedIndex >= root.appsList.length) return;
        let item = root.appsList[root.selectedIndex];
        if (item && !root.isAlreadyAdded(item.exec)) {
            root.appChosen(item);
        }
    }

    function runQuery(text): void {
        queryProc.running = false;
        queryProc.command = [Theme.binDir + "/qs-search", "query", text || ""];
        queryProc.running = true;
    }

    Component.onCompleted: root.focusSearch()

    Process {
        id: queryProc
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: data => {
                let trimmed = (data || "").trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.appsList = parsed.apps || [];
                    root.selectedIndex = 0;
                    appListView.positionViewAtIndex(0, ListView.Beginning);
                } catch (e) {}
            }
        }
    }

    Timer {
        id: searchDebounce
        interval: 40
        repeat: false
        onTriggered: root.runQuery(searchInput.text)
    }

    SmoothRect {
        anchors.fill: parent
        color: root.hubBaseColor
        radius: 18

        Behavior on color { ColorAnimation { duration: 180 } }
    }

    // Absorve cliques dentro do popup para não fechar ao interagir com a lista/busca
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onClicked: {}
    }

    Column {
        anchors.fill: parent
        anchors.topMargin: 2
        anchors.bottomMargin: 8

        // Caixa de Busca
        Item {
            width: parent.width
            height: 44

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 14
                anchors.rightMargin: 14
                spacing: 8

                Text {
                    text: "󰍉"
                    font.family: "JetBrainsMono Nerd Font Propo"
                    font.pixelSize: 15
                    renderType: Text.CurveRendering
                    antialiasing: true
                    color: searchInput.activeFocus ? root.hubAccentColor : root.hubMutedColor
                    Layout.alignment: Qt.AlignVCenter
                    Behavior on color { ColorAnimation { duration: 150 } }
                }

                Item {
                    Layout.fillWidth: true
                    height: 28
                    Layout.alignment: Qt.AlignVCenter

                    Text {
                        anchors.fill: parent
                        verticalAlignment: Text.AlignVCenter
                        text: I18n.t("quickAppsSearchPlaceholder")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: root.hubMutedColor
                        visible: searchInput.text.length === 0
                    }

                    TextInput {
                        id: searchInput
                        anchors.fill: parent
                        verticalAlignment: Text.AlignVCenter
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: root.hubFgColor
                        selectionColor: Qt.rgba(root.hubAccentColor.r, root.hubAccentColor.g, root.hubAccentColor.b, 0.30)
                        selectedTextColor: root.hubFgColor
                        clip: true

                        onTextChanged: searchDebounce.restart()

                        Keys.onUpPressed: event => {
                            root.moveSelection(-1);
                            event.accepted = true;
                        }
                        Keys.onDownPressed: event => {
                            root.moveSelection(1);
                            event.accepted = true;
                        }
                        Keys.onReturnPressed: event => {
                            root.activateCurrent();
                            event.accepted = true;
                        }
                        Keys.onEnterPressed: event => {
                            root.activateCurrent();
                            event.accepted = true;
                        }
                        Keys.onEscapePressed: event => {
                            root.closeRequested();
                            event.accepted = true;
                        }
                    }
                }
            }
        }

        // Divisória sutil
        Rectangle {
            width: parent.width
            height: 1
            color: Qt.rgba(root.hubFgColor.r, root.hubFgColor.g, root.hubFgColor.b, 0.14)
        }

        // Estado vazio
        Item {
            width: parent.width
            height: 44
            visible: root.appsList.length === 0

            Text {
                anchors.centerIn: parent
                text: I18n.t("noResults")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 12
                color: root.hubMutedColor
            }
        }

        // Lista de programas
        ListView {
            id: appListView

            width: parent.width - 12
            height: root.listHeight
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.topMargin: 4
            visible: root.appsList.length > 0
            clip: true
            spacing: 2
            boundsBehavior: Flickable.StopAtBounds
            model: root.appsList

            delegate: Rectangle {
                id: appRow
                required property var modelData
                required property int index

                readonly property bool isCurrent: root.selectedIndex === index
                readonly property bool isAdded: root.isAlreadyAdded(modelData.exec)

                width: appListView.width
                height: root.rowHeight
                radius: 9
                color: isCurrent ? Qt.rgba(root.hubFgColor.r, root.hubFgColor.g, root.hubFgColor.b, 0.12) : "transparent"
                opacity: isAdded ? 0.50 : 1.0

                Behavior on color { ColorAnimation { duration: 120 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 10

                    Item {
                        width: 20
                        height: 20
                        Layout.alignment: Qt.AlignVCenter

                        Image {
                            id: iconImg
                            anchors.fill: parent
                            source: (appRow.modelData.icon && appRow.modelData.icon.startsWith("/"))
                                ? ("file://" + appRow.modelData.icon)
                                : ""
                            visible: status === Image.Ready
                            fillMode: Image.PreserveAspectFit
                            sourceSize.width: 40
                            sourceSize.height: 40
                            smooth: true
                            mipmap: true
                            asynchronous: true
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: !iconImg.visible
                            text: "󰣆"
                            font.family: "JetBrainsMono Nerd Font Propo"
                            font.pixelSize: 15
                            renderType: Text.CurveRendering
                            antialiasing: true
                            color: appRow.isCurrent ? root.hubAccentColor : root.hubFgColor
                        }
                    }

                    Text {
                        text: appRow.modelData.name || ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        font.bold: appRow.isCurrent
                        color: root.hubFgColor
                        elide: Text.ElideRight
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                        visible: appRow.isAdded
                        text: "󰄬"
                        font.family: "JetBrainsMono Nerd Font Propo"
                        font.pixelSize: 13
                        renderType: Text.CurveRendering
                        antialiasing: true
                        color: root.hubAccentColor
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: appRow.isAdded ? Qt.ArrowCursor : Qt.PointingHandCursor
                    onEntered: root.selectedIndex = appRow.index
                    onClicked: {
                        if (!appRow.isAdded) {
                            root.appChosen(appRow.modelData);
                        }
                    }
                }
            }
        }
    }
}
