import QtQuick
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    property bool isSensorAvailable: true
    property var enrolledItems: []

    property bool isEnrolling: false
    property int enrollStage: 0
    property string enrollingLabel: ""
    property bool isCompleted: false
    property bool hasScanRetry: false

    property bool isTesting: false
    property string testStatus: ""
    property string matchedSlot: ""
    property string matchedName: ""

    property string editingSlot: ""
    property string editingDraft: ""
    property bool isRenameFocused: false
    property string confirmDeleteSlot: ""
    property bool isConfirmingClear: false

    property string statusBannerText: ""
    property bool isStatusBannerError: false

    readonly property bool isInputFocused: root.isEnrolling
        || root.isTesting
        || newNameInput.activeFocus
        || root.editingSlot.length > 0
        || root.isRenameFocused

    readonly property int enrolledCount: root.enrolledItems.length
    readonly property int activeStepIndex: Math.min(4, Math.max(0, root.enrollStage))

    // Sequência exata: 1. Centro -> 2. Topo -> 3. Direita -> 4. Esquerda -> 5. Base do dedo
    readonly property var enrollSteps: [
        { isCenter: true,  arrow: "",  dx: 0,  dy: 0,  titleKey: "fprintStepCenterTitle", descKey: "fprintStepCenterDesc" },
        { isCenter: false, arrow: "󰁝", dx: 0,  dy: -1, titleKey: "fprintStepTopTitle",    descKey: "fprintStepTopDesc" },
        { isCenter: false, arrow: "󰁔", dx: 1,  dy: 0,  titleKey: "fprintStepRightTitle",  descKey: "fprintStepRightDesc" },
        { isCenter: false, arrow: "󰁍", dx: -1, dy: 0,  titleKey: "fprintStepLeftTitle",   descKey: "fprintStepLeftDesc" },
        { isCenter: false, arrow: "󰁅", dx: 0,  dy: 1,  titleKey: "fprintStepBaseTitle",   descKey: "fprintStepBaseDesc" }
    ]

    readonly property var ghostArrows: [
        { arrow: "󰁝", dx: 0,  dy: -1, stepIdx: 1 },
        { arrow: "󰁔", dx: 1,  dy: 0,  stepIdx: 2 },
        { arrow: "󰁍", dx: -1, dy: 0,  stepIdx: 3 },
        { arrow: "󰁅", dx: 0,  dy: 1,  stepIdx: 4 }
    ]

    readonly property var currentDirection: root.enrollSteps[root.activeStepIndex]

    property real ringProgress: {
        if (root.isCompleted || root.testStatus === "match") return 1.0;
        if (root.isEnrolling) {
            if (root.enrollStage <= 0) return 0.0;
            if (root.enrollStage === 1) return 0.20;
            if (root.enrollStage === 2) return 0.40;
            if (root.enrollStage === 3) return 0.60;
            if (root.enrollStage === 4) return 0.80;
            return Math.min(0.95, 0.90 + (root.enrollStage - 5) * 0.03);
        }
        if (root.enrolledCount > 0 && !root.isTesting) return 1.0;
        return 0.0;
    }

    signal backRequested()
    signal closeRequested()
    signal enrolledChanged(int count)

    implicitWidth: 360
    implicitHeight: Math.max(280, contentCol.implicitHeight + 24)

    focus: true

    Behavior on ringProgress {
        NumberAnimation { duration: 360; easing.type: Easing.OutCubic }
    }

    function displayNameForItem(itemObj: var, idx: int): string {
        if (itemObj && itemObj.name && String(itemObj.name).trim().length > 0) {
            return String(itemObj.name).trim();
        }
        return I18n.t("fprintDefaultPrefix") + " " + (idx + 1);
    }

    function resolveNextDefaultName(): string {
        let base = I18n.t("fprintDefaultPrefix");
        let n = root.enrolledCount + 1;
        while (n < 999) {
            let candidate = base + " " + n;
            let exists = false;
            for (let i = 0; i < root.enrolledItems.length; i++) {
                if (root.displayNameForItem(root.enrolledItems[i], i).toLowerCase() === candidate.toLowerCase()) {
                    exists = true;
                    break;
                }
            }
            if (!exists) return candidate;
            n++;
        }
        return base + " " + (root.enrolledCount + 1);
    }

    function findDisplayNameBySlot(slotId: string): string {
        if (!slotId || slotId.length === 0) return "";
        for (let i = 0; i < root.enrolledItems.length; i++) {
            let it = root.enrolledItems[i];
            if (it && it.slot === slotId) {
                return root.displayNameForItem(it, i);
            }
        }
        return "";
    }

    function refreshStatus(): void {
        if (!statusProc.running) {
            statusProc.running = true;
        }
    }

    function cancelInlineStates(): void {
        confirmClearTimer.stop();
        confirmDeleteTimer.stop();
        root.isConfirmingClear = false;
        root.confirmDeleteSlot = "";
        root.editingSlot = "";
        root.editingDraft = "";
    }

    function stopActiveOperations(): void {
        retryFlashTimer.stop();
        root.cancelInlineStates();
        root.hasScanRetry = false;
        if (enrollProc.running) {
            enrollProc.running = false;
        }
        if (testProc.running) {
            testProc.running = false;
        }
        root.isEnrolling = false;
        root.isTesting = false;
    }

    function startNewEnrollment(): void {
        if (!root.isSensorAvailable) return;
        let customLabel = newNameInput.text.trim();
        if (customLabel.length === 0) {
            customLabel = root.resolveNextDefaultName();
        }
        root.stopActiveOperations();
        newNameInput.focus = false;
        root.forceActiveFocus();
        root.statusBannerText = "";
        root.isStatusBannerError = false;
        root.testStatus = "";
        root.matchedSlot = "";
        root.matchedName = "";
        root.isCompleted = false;
        root.enrollStage = 0;
        root.enrollingLabel = customLabel;
        root.isEnrolling = true;
        enrollProc.command = [Theme.binDir + "/qs-auth", "fingerprint-enroll", customLabel, "auto"];
        enrollProc.running = true;
    }

    function toggleLiveTest(): void {
        if (root.isTesting) {
            root.stopActiveOperations();
            root.testStatus = "";
            return;
        }
        if (!root.isSensorAvailable || root.enrolledCount === 0) return;
        root.stopActiveOperations();
        root.isCompleted = false;
        root.statusBannerText = "";
        root.matchedSlot = "";
        root.matchedName = "";
        root.isTesting = true;
        root.testStatus = "listening";
        testProc.running = true;
    }

    function beginRenameItem(slotId: string, currentLabel: string): void {
        if (root.isEnrolling || root.isTesting) return;
        root.confirmDeleteSlot = "";
        root.isConfirmingClear = false;
        root.editingSlot = slotId;
        root.editingDraft = currentLabel;
    }

    function commitRenameItem(slotId: string, newLabel: string): void {
        let cleaned = newLabel.trim();
        root.editingSlot = "";
        root.editingDraft = "";
        root.forceActiveFocus();
        if (slotId.length === 0 || cleaned.length === 0 || renameProc.running) return;
        renameProc.command = [Theme.binDir + "/qs-auth", "fingerprint-rename", slotId, cleaned];
        renameProc.running = true;
    }

    function requestDeleteSingle(slotId: string): void {
        if (root.isEnrolling || root.isTesting || deleteOneProc.running) return;
        if (root.confirmDeleteSlot !== slotId) {
            root.editingSlot = "";
            root.confirmDeleteSlot = slotId;
            confirmDeleteTimer.restart();
            return;
        }
        confirmDeleteTimer.stop();
        root.confirmDeleteSlot = "";
        if (root.matchedSlot === slotId) {
            root.matchedSlot = "";
            root.matchedName = "";
            root.testStatus = "";
        }
        deleteOneProc.command = [Theme.binDir + "/qs-auth", "fingerprint-delete", slotId];
        deleteOneProc.running = true;
    }

    function requestClearAll(): void {
        if (!root.isConfirmingClear) {
            root.confirmDeleteSlot = "";
            root.editingSlot = "";
            root.isConfirmingClear = true;
            confirmClearTimer.restart();
            return;
        }
        confirmClearTimer.stop();
        root.isConfirmingClear = false;
        root.stopActiveOperations();
        root.isCompleted = false;
        root.testStatus = "";
        root.matchedSlot = "";
        root.matchedName = "";
        clearProc.running = true;
    }

    function showBanner(msg: string, isErr: bool): void {
        root.statusBannerText = msg;
        root.isStatusBannerError = isErr;
        bannerHideTimer.restart();
    }

    onRingProgressChanged: progressCanvas.requestPaint()
    onHasScanRetryChanged: progressCanvas.requestPaint()
    onTestStatusChanged: progressCanvas.requestPaint()
    onIsEnrollingChanged: progressCanvas.requestPaint()
    onIsTestingChanged: progressCanvas.requestPaint()
    onActiveStepIndexChanged: progressCanvas.requestPaint()

    Component.onCompleted: {
        root.forceActiveFocus();
        root.refreshStatus();
        progressCanvas.requestPaint();
    }

    Component.onDestruction: {
        root.stopActiveOperations();
    }

    onVisibleChanged: {
        if (root.visible) {
            root.refreshStatus();
            progressCanvas.requestPaint();
        } else {
            root.stopActiveOperations();
            root.isCompleted = false;
            root.testStatus = "";
            root.matchedSlot = "";
            root.matchedName = "";
        }
    }

    Keys.onEscapePressed: {
        if (root.editingSlot.length > 0) {
            root.editingSlot = "";
            root.editingDraft = "";
            root.forceActiveFocus();
            return;
        }
        if (newNameInput.activeFocus) {
            newNameInput.focus = false;
            root.forceActiveFocus();
            return;
        }
        if (root.isEnrolling || root.isTesting) {
            root.stopActiveOperations();
            root.refreshStatus();
            return;
        }
        root.backRequested();
    }

    Connections {
        target: Theme
        function onAccentChanged() { progressCanvas.requestPaint(); }
        function onFgChanged() { progressCanvas.requestPaint(); }
        function onRebootChanged() { progressCanvas.requestPaint(); }
    }

    Timer {
        id: retryFlashTimer
        interval: 900
        repeat: false
        onTriggered: root.hasScanRetry = false
    }

    Timer {
        id: confirmDeleteTimer
        interval: 2600
        repeat: false
        onTriggered: root.confirmDeleteSlot = ""
    }

    Timer {
        id: confirmClearTimer
        interval: 3200
        repeat: false
        onTriggered: root.isConfirmingClear = false
    }

    Timer {
        id: bannerHideTimer
        interval: 3600
        repeat: false
        onTriggered: root.statusBannerText = ""
    }

    Process {
        id: statusProc
        command: [Theme.binDir + "/qs-auth", "fingerprint-status"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    root.isSensorAvailable = (parsed.available === true);
                    if (Array.isArray(parsed.items)) {
                        root.enrolledItems = parsed.items;
                    } else if (Array.isArray(parsed.fingers)) {
                        let fallback = [];
                        for (let i = 0; i < parsed.fingers.length; i++) {
                            fallback.push({ slot: parsed.fingers[i], name: "" });
                        }
                        root.enrolledItems = fallback;
                    } else {
                        root.enrolledItems = [];
                    }
                    root.enrolledChanged(root.enrolledItems.length);
                } catch (e) {}
            }
        }
    }

    Process {
        id: enrollProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    let st = parsed.status || "";
                    if (st === "enrolling") {
                        root.enrollStage = 0;
                        root.hasScanRetry = false;
                    } else if (st === "stage") {
                        root.hasScanRetry = false;
                        root.enrollStage = (parsed.stage !== undefined) ? parseInt(parsed.stage, 10) : (root.enrollStage + 1);
                        touchPulseAnim.restart();
                    } else if (st === "retry") {
                        root.hasScanRetry = true;
                        retryFlashTimer.restart();
                    } else if (st === "completed") {
                        root.hasScanRetry = false;
                        root.isEnrolling = false;
                        root.isCompleted = true;
                        newNameInput.text = "";
                        touchPulseAnim.restart();
                        root.refreshStatus();
                    } else if (st === "busy") {
                        root.isEnrolling = false;
                        root.showBanner(I18n.t("fprintSensorBusy"), true);
                    } else if (st === "failed" || st === "unavailable") {
                        root.isEnrolling = false;
                        root.showBanner(I18n.t("fprintSensorUnavailable"), true);
                        root.refreshStatus();
                    }
                } catch (e) {}
            }
        }
        onExited: {
            if (root.isEnrolling) {
                root.isEnrolling = false;
                root.refreshStatus();
            }
        }
    }

    Process {
        id: testProc
        command: [Theme.binDir + "/qs-auth", "fingerprint-test"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.authenticated === true) {
                        root.isTesting = false;
                        root.testStatus = "match";
                        root.matchedSlot = parsed.slot ? String(parsed.slot) : "";
                        let nm = parsed.name ? String(parsed.name).trim() : "";
                        if (nm.length === 0 && root.matchedSlot.length > 0) {
                            nm = root.findDisplayNameBySlot(root.matchedSlot);
                        }
                        root.matchedName = nm;
                        touchPulseAnim.restart();
                        return;
                    }
                    let st = parsed.status || "";
                    if (st === "listening") {
                        root.testStatus = "listening";
                    } else if (st === "retry" || (st === "no-match" && parsed.attempt !== undefined)) {
                        root.testStatus = "retry";
                        root.hasScanRetry = true;
                        retryFlashTimer.restart();
                    } else if (st === "no-match" || st === "exhausted") {
                        root.isTesting = false;
                        root.testStatus = "no-match";
                    } else if (st === "busy") {
                        root.isTesting = false;
                        root.testStatus = "";
                        root.showBanner(I18n.t("fprintSensorBusy"), true);
                    }
                } catch (e) {}
            }
        }
        onExited: {
            root.isTesting = false;
        }
    }

    Process {
        id: renameProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.status === "renamed") {
                        root.showBanner(I18n.t("fprintRenamedMsg"), false);
                    }
                } catch (e) {}
            }
        }
        onExited: {
            root.refreshStatus();
        }
    }

    Process {
        id: deleteOneProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.status === "deleted") {
                        root.showBanner(I18n.t("fprintDeletedMsg"), false);
                    } else if (parsed.reason === "driver-update-needed") {
                        root.showBanner(I18n.t("fprintNeedDriverUpdate"), true);
                    }
                } catch (e) {}
            }
        }
        onExited: {
            root.refreshStatus();
        }
    }

    Process {
        id: clearProc
        command: [Theme.binDir + "/qs-auth", "fingerprint-clear"]
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.status === "cleared") {
                        root.showBanner(I18n.t("fprintClearedMsg"), false);
                    }
                } catch (e) {}
            }
        }
        onExited: {
            root.refreshStatus();
        }
    }

    Column {
        id: contentCol
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 12
        width: 332
        spacing: 9

        // 1. Cabeçalho (Seta de retorno sem contorno - Regra 8 + Título + Contador)
        Item {
            width: parent.width
            height: 28

            Item {
                id: backBtn
                width: 24
                height: 28
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter

                Text {
                    anchors.centerIn: parent
                    text: ""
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
                    onClicked: {
                        root.stopActiveOperations();
                        root.backRequested();
                    }
                }
            }

            Text {
                anchors.left: backBtn.right
                anchors.leftMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.t("fingerprintTitle")
                font.family: "JetBrainsMono Nerd Font"
                font.bold: true
                font.pixelSize: 14
                color: Theme.fg
            }

            Rectangle {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                height: 20
                width: countBadgeText.implicitWidth + 14
                radius: 10
                color: root.enrolledCount > 0 ? Theme.accentSurface : Theme.surfaceHover

                Text {
                    id: countBadgeText
                    anchors.centerIn: parent
                    text: root.enrolledCount === 1
                        ? I18n.t("fingerprintEnrolledSingle")
                        : (root.enrolledCount + " " + I18n.t("fingerprintEnrolledPlural"))
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 10
                    color: root.enrolledCount > 0 ? Theme.accent : Theme.muted
                }
            }
        }

        // 2. Barra de Criação de Nova Digital com Nome Personalizado Livre
        Column {
            width: parent.width
            spacing: 4

            Text {
                text: I18n.t("fprintNewSection")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 10
                font.bold: true
                color: Theme.muted
            }

            Row {
                width: parent.width
                height: 32
                spacing: 6

                Rectangle {
                    id: newNameBox
                    width: parent.width - addEnrollBtn.width - 6
                    height: 32
                    radius: 9
                    color: Theme.surface
                    border.width: 1
                    border.color: newNameInput.activeFocus ? Theme.accent : Theme.surfaceBorder
                    clip: true

                    Behavior on border.color { ColorAnimation { duration: 140 } }

                    Text {
                        id: newPrintGlyph
                        anchors.left: parent.left
                        anchors.leftMargin: 9
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.isEnrolling ? "󰈷" : "+"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: root.isEnrolling ? 13 : 14
                        font.bold: true
                        color: (newNameInput.activeFocus || root.isEnrolling) ? Theme.accent : Theme.muted
                    }

                    TextInput {
                        id: newNameInput
                        visible: !root.isEnrolling
                        anchors.left: newPrintGlyph.right
                        anchors.leftMargin: 7
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.fg
                        selectionColor: Theme.accent
                        selectedTextColor: Theme.bg
                        maximumLength: 42
                        clip: true
                        enabled: root.isSensorAvailable && !root.isEnrolling && !root.isTesting
                        onAccepted: root.startNewEnrollment()

                        Text {
                            visible: newNameInput.text.length === 0 && !newNameInput.activeFocus
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            elide: Text.ElideRight
                            text: I18n.t("fprintNamePlaceholder")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.muted
                        }
                    }

                    Text {
                        visible: root.isEnrolling
                        anchors.left: newPrintGlyph.right
                        anchors.leftMargin: 7
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        text: I18n.t("fprintEnrollingNow") + " " + root.enrollingLabel
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: Theme.reboot
                    }
                }

                Rectangle {
                    id: addEnrollBtn
                    width: Math.max(82, addEnrollText.implicitWidth + 20)
                    height: 32
                    radius: 9
                    color: root.isEnrolling
                        ? (addEnrollMouse.containsMouse ? Theme.surfaceHover : Theme.surface)
                        : (addEnrollMouse.containsMouse ? Qt.lighter(Theme.accent, 1.08) : Theme.accent)
                    border.width: root.isEnrolling ? 1 : 0
                    border.color: Theme.surfaceBorder
                    opacity: root.isSensorAvailable ? 1.0 : 0.35

                    Behavior on color { ColorAnimation { duration: 140 } }
                    Behavior on opacity { NumberAnimation { duration: 150 } }

                    Text {
                        id: addEnrollText
                        anchors.centerIn: parent
                        text: root.isEnrolling ? I18n.t("fprintCancel") : I18n.t("fprintAddBtn")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: root.isEnrolling ? Theme.fg : Theme.bg
                    }

                    MouseArea {
                        id: addEnrollMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: root.isSensorAvailable
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.isEnrolling) {
                                root.stopActiveOperations();
                                root.refreshStatus();
                            } else {
                                root.startNewEnrollment();
                            }
                        }
                    }
                }
            }
        }

        // 3. Anel Circular Estilo iPhone + Rosa dos Ventos (4 Direções Verdes Translúcidas Sobre a Digital)
        Rectangle {
            width: parent.width
            height: stageCardCol.implicitHeight + 20
            radius: 14
            color: Theme.surface
            border.width: 1
            border.color: (root.isCompleted || root.testStatus === "match")
                ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.45)
                : Theme.surfaceBorder

            Behavior on border.color { ColorAnimation { duration: 180 } }

            Column {
                id: stageCardCol
                anchors.centerIn: parent
                width: parent.width - 24
                spacing: 8

                Item {
                    id: touchIdRingBox
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 112
                    height: 112
                    scale: 1.0

                    SequentialAnimation {
                        id: touchPulseAnim
                        NumberAnimation { target: touchIdRingBox; property: "scale"; to: 1.06; duration: 110; easing.type: Easing.OutQuad }
                        NumberAnimation { target: touchIdRingBox; property: "scale"; to: 1.0; duration: 180; easing.type: Easing.OutBack }
                    }

                    Canvas {
                        id: progressCanvas
                        anchors.fill: parent
                        antialiasing: true

                        onPaint: {
                            let ctx = getContext("2d");
                            ctx.reset();

                            let cx = width / 2;
                            let cy = height / 2;
                            let r = (Math.min(width, height) / 2) - 5;
                            let totalSegments = 25;
                            let gapAngle = 0.046;
                            let segAngle = (Math.PI * 2) / totalSegments;
                            let startBase = -Math.PI / 2;

                            for (let i = 0; i < totalSegments; i++) {
                                let a0 = startBase + i * segAngle + gapAngle / 2;
                                let a1 = startBase + (i + 1) * segAngle - gapAngle / 2;
                                let segProgress = (i + 0.5) / totalSegments;
                                let isFilled = root.ringProgress >= segProgress || root.ringProgress >= 0.995;

                                ctx.beginPath();
                                ctx.arc(cx, cy, r, a0, a1, false);
                                ctx.lineWidth = isFilled ? 4.2 : 3.2;
                                ctx.lineCap = "round";

                                if (root.hasScanRetry && root.isEnrolling && Math.abs(segProgress - root.ringProgress) < 0.18) {
                                    ctx.strokeStyle = Theme.powerOff.toString();
                                } else if (root.testStatus === "no-match") {
                                    ctx.strokeStyle = Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.70).toString();
                                } else if (isFilled) {
                                    ctx.strokeStyle = Theme.reboot.toString();
                                } else if (root.isTesting) {
                                    ctx.strokeStyle = Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.35).toString();
                                } else {
                                    ctx.strokeStyle = Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.13).toString();
                                }
                                ctx.stroke();
                            }
                        }
                    }

                    Rectangle {
                        id: innerFingerPad
                        anchors.centerIn: parent
                        width: 84
                        height: 84
                        radius: 42
                        color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.04)
                        border.width: 1
                        border.color: Qt.rgba(Theme.fg.r, Theme.fg.g, Theme.fg.b, 0.08)

                        // Camada 1: Linhas base da digital
                        Text {
                            id: baseFingerGlyph
                            anchors.centerIn: parent
                            text: "󰈷"
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 48
                            color: root.testStatus === "no-match" ? Theme.powerOff : Theme.muted
                            opacity: root.testStatus === "no-match" ? 0.55 : 0.25

                            Behavior on color { ColorAnimation { duration: 150 } }
                            Behavior on opacity { NumberAnimation { duration: 150 } }
                        }

                        // Camada 2: Preenchimento progressivo estilo iPhone Touch ID
                        Item {
                            anchors.bottom: baseFingerGlyph.bottom
                            anchors.horizontalCenter: baseFingerGlyph.horizontalCenter
                            width: baseFingerGlyph.width
                            height: baseFingerGlyph.height * root.ringProgress
                            clip: true

                            Text {
                                anchors.bottom: parent.bottom
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: "󰈷"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 48
                                color: root.hasScanRetry ? Theme.powerOff : Theme.reboot
                                opacity: (root.isEnrolling && !root.isCompleted) ? 0.52 : 0.90

                                Behavior on color { ColorAnimation { duration: 150 } }
                                Behavior on opacity { NumberAnimation { duration: 180 } }
                            }
                        }

                        // Camada 3: Guia visual verde translúcido sobre a digital (Centro -> Topo -> Direita -> Esquerda -> Base)
                        Item {
                            id: directionOverlay
                            anchors.fill: parent
                            visible: root.isEnrolling && !root.isCompleted

                            property real driftOffset: 0.0

                            SequentialAnimation on driftOffset {
                                running: root.isEnrolling && !root.isCompleted
                                loops: Animation.Infinite
                                NumberAnimation { from: -2.5; to: 4.0; duration: 720; easing.type: Easing.InOutSine }
                                NumberAnimation { from: 4.0; to: -2.5; duration: 720; easing.type: Easing.InOutSine }
                            }

                            Repeater {
                                model: root.ghostArrows

                                Text {
                                    required property var modelData
                                    visible: modelData.stepIdx !== root.activeStepIndex
                                    x: (directionOverlay.width - width) / 2 + (modelData.dx * 25)
                                    y: (directionOverlay.height - height) / 2 + (modelData.dy * 25)
                                    text: modelData.arrow
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 14
                                    color: Theme.reboot
                                    opacity: 0.13
                                }
                            }

                            // Passo 1 (Centro): Halo central verde com pouca opacidade sobre a digital
                            Rectangle {
                                visible: root.currentDirection.isCenter
                                anchors.centerIn: parent
                                width: 36 + directionOverlay.driftOffset * 1.4
                                height: width
                                radius: width / 2
                                color: Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.16)
                                border.width: 2
                                border.color: Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.42)
                            }

                            // Passos 2..5 (Topo ↑, Direita →, Esquerda ←, Base ↓): Seta verde translúcida sobre a digital
                            Item {
                                visible: !root.currentDirection.isCenter
                                width: 40
                                height: 40
                                x: (parent.width - width) / 2 + (root.currentDirection.dx * (10 + directionOverlay.driftOffset))
                                y: (parent.height - height) / 2 + (root.currentDirection.dy * (10 + directionOverlay.driftOffset))

                                Rectangle {
                                    anchors.centerIn: parent
                                    width: 34
                                    height: 34
                                    radius: 17
                                    color: Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.14)
                                }

                                Text {
                                    anchors.centerIn: parent
                                    text: root.currentDirection.arrow
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 26
                                    font.bold: true
                                    color: Theme.reboot
                                    opacity: 0.45
                                }
                            }
                        }

                        // Selo de confirmação ao atingir 100% ou leitura reconhecida
                        Rectangle {
                            visible: root.isCompleted || root.testStatus === "match"
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            anchors.rightMargin: 1
                            anchors.bottomMargin: 1
                            width: 22
                            height: 22
                            radius: 11
                            color: Theme.reboot

                            Text {
                                anchors.centerIn: parent
                                text: ""
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                font.bold: true
                                color: Theme.bg
                            }
                        }
                    }
                }

                // Textos de orientação abaixo da Rosa dos Ventos
                Column {
                    width: parent.width
                    spacing: 3

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        font.bold: true
                        color: {
                            if (root.hasScanRetry || root.testStatus === "no-match") return Theme.powerOff;
                            if (root.isCompleted || root.testStatus === "match") return Theme.reboot;
                            return Theme.fg;
                        }
                        text: {
                            if (root.isCompleted) return I18n.t("fprintCompletedTitle");
                            if (root.testStatus === "match") {
                                return root.matchedName.length > 0
                                    ? (I18n.t("fprintMatchedWithName") + " " + root.matchedName)
                                    : I18n.t("fprintTestSuccess");
                            }
                            if (root.testStatus === "no-match") return I18n.t("fprintTestNoMatch");
                            if (root.isTesting) return I18n.t("fprintTestBtn");
                            if (root.isEnrolling) return I18n.t(root.currentDirection.titleKey);
                            return I18n.t("fingerprintTitle");
                        }
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        lineHeight: 1.12
                        color: root.hasScanRetry ? Theme.powerOff : Theme.muted
                        text: {
                            if (!root.isSensorAvailable) return I18n.t("fprintSensorUnavailable");
                            if (root.hasScanRetry) return I18n.t("fprintRetryScan");
                            if (root.isCompleted) return I18n.t("fprintCompletedDesc");
                            if (root.isTesting || root.testStatus === "retry") return I18n.t("fprintTestPrompt");
                            if (root.isEnrolling) {
                                return root.enrollStage >= 5
                                    ? I18n.t("fprintStepSealDesc")
                                    : I18n.t(root.currentDirection.descKey);
                            }
                            return I18n.t("fprintGuideIntro");
                        }
                    }

                    Text {
                        visible: root.isEnrolling
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        font.bold: true
                        color: Theme.reboot
                        opacity: 0.85
                        text: Math.round(root.ringProgress * 100) + "%  •  " + I18n.t("fprintStepProgress") + " " + (root.activeStepIndex + 1) + " " + I18n.t("fprintOf") + " 5"
                    }
                }
            }
        }

        // Banner transitório de feedback
        Rectangle {
            visible: root.statusBannerText.length > 0
            width: parent.width
            height: 24
            radius: 8
            color: root.isStatusBannerError
                ? Qt.rgba(Theme.powerOff.r, Theme.powerOff.g, Theme.powerOff.b, 0.16)
                : Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.16)

            Text {
                anchors.centerIn: parent
                width: parent.width - 14
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                text: root.statusBannerText
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 10
                font.bold: true
                color: root.isStatusBannerError ? Theme.powerOff : Theme.reboot
            }
        }

        // 4. Lista Ilimitada de Digitais Cadastradas (Renomear Livremente + Excluir Individual)
        Column {
            width: parent.width
            spacing: 4
            opacity: root.isEnrolling ? 0.40 : 1.0
            Behavior on opacity { NumberAnimation { duration: 150 } }

            Text {
                text: I18n.t("fprintSavedSection")
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 10
                font.bold: true
                color: Theme.muted
            }

            Rectangle {
                visible: root.enrolledCount === 0
                width: parent.width
                height: 30
                radius: 8
                color: Theme.surface
                border.width: 1
                border.color: Theme.surfaceBorder

                Text {
                    anchors.centerIn: parent
                    text: I18n.t("fprintEmptyList")
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 10
                    color: Theme.muted
                }
            }

            ListView {
                id: enrolledListView
                visible: root.enrolledCount > 0
                width: parent.width
                height: root.enrolledCount > 0 ? Math.min(112, root.enrolledCount * 34 - 4) : 0
                spacing: 4
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: root.enrolledItems

                delegate: Rectangle {
                    id: rowItem
                    required property var modelData
                    required property int index

                    readonly property string itemSlot: modelData.slot ? String(modelData.slot) : ""
                    readonly property string itemLabel: root.displayNameForItem(modelData, index)
                    readonly property bool isRowEditing: root.editingSlot === itemSlot && itemSlot.length > 0
                    readonly property bool isRowMatched: root.testStatus === "match" && root.matchedSlot === itemSlot && itemSlot.length > 0
                    readonly property bool isConfirmDel: root.confirmDeleteSlot === itemSlot && itemSlot.length > 0

                    width: enrolledListView.width
                    height: 30
                    radius: 8
                    color: isRowMatched
                        ? Qt.rgba(Theme.reboot.r, Theme.reboot.g, Theme.reboot.b, 0.14)
                        : Theme.surface
                    border.width: 1
                    border.color: isRowEditing
                        ? Theme.accent
                        : (isRowMatched ? Theme.reboot : Theme.surfaceBorder)

                    Behavior on color { ColorAnimation { duration: 150 } }
                    Behavior on border.color { ColorAnimation { duration: 150 } }

                    Text {
                        id: rowFingerIcon
                        anchors.left: parent.left
                        anchors.leftMargin: 9
                        anchors.verticalCenter: parent.verticalCenter
                        text: "󰈷"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 13
                        color: rowItem.isRowMatched ? Theme.reboot : Theme.accent
                    }

                    Text {
                        visible: !rowItem.isRowEditing
                        anchors.left: rowFingerIcon.right
                        anchors.leftMargin: 8
                        anchors.right: rowActions.left
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        text: rowItem.itemLabel
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: rowItem.isRowMatched
                        color: rowItem.isRowMatched ? Theme.reboot : Theme.fg

                        MouseArea {
                            anchors.fill: parent
                            enabled: !root.isEnrolling && !root.isTesting
                            cursorShape: Qt.PointingHandCursor
                            onDoubleClicked: root.beginRenameItem(rowItem.itemSlot, rowItem.itemLabel)
                        }
                    }

                    TextInput {
                        id: inlineRenameInput
                        visible: rowItem.isRowEditing
                        anchors.left: rowFingerIcon.right
                        anchors.leftMargin: 8
                        anchors.right: rowActions.left
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Theme.fg
                        selectionColor: Theme.accent
                        selectedTextColor: Theme.bg
                        maximumLength: 42
                        clip: true
                        onVisibleChanged: {
                            if (visible) {
                                text = root.editingDraft;
                                forceActiveFocus();
                                selectAll();
                            }
                        }
                        onActiveFocusChanged: {
                            root.isRenameFocused = activeFocus;
                        }
                        Component.onDestruction: {
                            if (activeFocus) root.isRenameFocused = false;
                        }
                        onAccepted: root.commitRenameItem(rowItem.itemSlot, text)
                    }

                    Row {
                        id: rowActions
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 4

                        // Botão Renomear (󰏫) / Salvar Nome ()
                        Item {
                            width: 22
                            height: 22
                            visible: !rowItem.isConfirmDel

                            Text {
                                anchors.centerIn: parent
                                text: rowItem.isRowEditing ? "" : "󰏫"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 12
                                color: rowItem.isRowEditing
                                    ? Theme.reboot
                                    : (renameMouse.containsMouse ? Theme.accent : Theme.fg)
                                opacity: (rowItem.isRowEditing || renameMouse.containsMouse) ? 1.0 : 0.40
                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }

                            MouseArea {
                                id: renameMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                enabled: !root.isEnrolling && !root.isTesting
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (rowItem.isRowEditing) {
                                        root.commitRenameItem(rowItem.itemSlot, inlineRenameInput.text);
                                    } else {
                                        root.beginRenameItem(rowItem.itemSlot, rowItem.itemLabel);
                                    }
                                }
                            }
                        }

                        // Botão Remover Individual (󰆴 — 2 toques, sem ícone 'X')
                        Rectangle {
                            visible: !rowItem.isRowEditing
                            height: 22
                            width: rowItem.isConfirmDel ? (delRowText.implicitWidth + 10) : 22
                            radius: 6
                            color: rowItem.isConfirmDel
                                ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.16)
                                : "transparent"

                            Text {
                                id: delRowText
                                anchors.centerIn: parent
                                text: rowItem.isConfirmDel ? I18n.t("fprintConfirmDeleteShort") : "󰆴"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: rowItem.isConfirmDel ? 9 : 12
                                font.bold: rowItem.isConfirmDel
                                color: (rowItem.isConfirmDel || delOneMouse.containsMouse) ? Theme.dangerRed : Theme.fg
                                opacity: (rowItem.isConfirmDel || delOneMouse.containsMouse) ? 1.0 : 0.35
                                Behavior on opacity { NumberAnimation { duration: 150 } }
                            }

                            MouseArea {
                                id: delOneMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                enabled: !root.isEnrolling && !root.isTesting
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.requestDeleteSingle(rowItem.itemSlot)
                            }
                        }
                    }
                }
            }
        }

        // 5. Ações Inferiores (Testar Leitura + Limpar Todas)
        Row {
            visible: root.enrolledCount > 0 && !root.isEnrolling
            width: parent.width
            height: 32
            spacing: 8

            Rectangle {
                width: root.enrolledCount > 1 ? ((parent.width - 8) * 0.56) : parent.width
                height: 32
                radius: 9
                color: root.isTesting
                    ? Theme.accentSurface
                    : (testBtnMouse.containsMouse ? Theme.surfaceHover : Theme.surface)
                border.width: 1
                border.color: root.isTesting ? Theme.accent : Theme.surfaceBorder

                Behavior on color { ColorAnimation { duration: 140 } }

                Row {
                    anchors.centerIn: parent
                    spacing: 6

                    Text {
                        text: "󰈷"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 12
                        color: root.isTesting ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: root.isTesting ? I18n.t("fprintStopTest") : I18n.t("fprintTestBtn")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: true
                        color: root.isTesting ? Theme.accent : Theme.fg
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                MouseArea {
                    id: testBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.toggleLiveTest()
                }
            }

            Rectangle {
                visible: root.enrolledCount > 1
                width: (parent.width - 8) * 0.44
                height: 32
                radius: 9
                color: root.isConfirmingClear
                    ? Qt.rgba(Theme.dangerRed.r, Theme.dangerRed.g, Theme.dangerRed.b, 0.16)
                    : (clearBtnMouse.containsMouse ? Theme.surfaceHover : Theme.surface)
                border.width: 1
                border.color: root.isConfirmingClear ? Theme.dangerRed : Theme.surfaceBorder
                opacity: (root.isConfirmingClear || clearBtnMouse.containsMouse) ? 1.0 : 0.78

                Behavior on color { ColorAnimation { duration: 140 } }
                Behavior on opacity { NumberAnimation { duration: 150 } }

                Row {
                    anchors.centerIn: parent
                    spacing: 5

                    Text {
                        text: "󰆴"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: root.isConfirmingClear ? Theme.dangerRed : Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                        text: root.isConfirmingClear ? I18n.t("fprintConfirmClear") : I18n.t("fprintClearAll")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: root.isConfirmingClear
                        color: root.isConfirmingClear ? Theme.dangerRed : Theme.muted
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                MouseArea {
                    id: clearBtnMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.requestClearAll()
                }
            }
        }
    }
}
