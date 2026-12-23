import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import ".."
import "../i18n"

Item {
    id: root

    // Paleta de 11 cores para identificação rápida de compromissos (padrão Google Calendar)
    readonly property var eventPalette: [
        "#039BE5", // Peacock
        "#3F51B5", // Blueberry
        "#7986CB", // Lavender
        "#8E24AA", // Grape
        "#E67C73", // Flamingo
        "#D50000", // Tomato
        "#F4511E", // Tangerine
        "#F6BF26", // Banana
        "#33B679", // Sage
        "#0B8043", // Basil
        "#616161"  // Graphite
    ]

    readonly property var reminderOptions: [0, 5, 10, 15, 30, 60]

    // Estado de navegação do calendário e subviews ("agenda", "editor")
    property string activeSubView: "agenda"
    onActiveSubViewChanged: {
        if (activeSubView === "agenda") {
            root.forceActiveFocus();
        }
    }
    property int viewYear: (new Date()).getFullYear()
    property int viewMonth: (new Date()).getMonth() + 1
    property string todayStr: formatIsoDate(new Date())
    property string selectedDateStr: todayStr

    // Dados carregados pelo backend nativo qs-calendar
    property var monthEvents: []
    property int monthEventCount: 0
    property int overdueCount: 0

    // Estado do editor de compromisso
    property string editingEventId: ""
    property bool formAllDay: false
    property string formColor: "#039BE5"
    property int formRemindMin: 10

    // Protege contra auto-fechamento da DynamicBar enquanto o usuário digita
    readonly property bool isInputFocused:
        activeSubView === "editor" && (titleInput.activeFocus || dateInput.activeFocus || startInput.activeFocus || endInput.activeFocus || descInput.activeFocus)

    readonly property var monthNamesList: I18n.t("calMonths").split(",")
    readonly property var weekdayHeaders: I18n.t("calWeekdaysShort").split(",")

    // Grade de 42 células (6 semanas x 7 dias) do mês em visualização
    readonly property var calendarCells: {
        let cells = [];
        let firstDay = new Date(root.viewYear, root.viewMonth - 1, 1);
        let startWeekday = firstDay.getDay(); // 0 = Domingo
        let daysInMonth = new Date(root.viewYear, root.viewMonth, 0).getDate();
        let prevMonthDays = new Date(root.viewYear, root.viewMonth - 1, 0).getDate();

        for (let i = 0; i < 42; i++) {
            let dayNum = 0;
            let cellYear = root.viewYear;
            let cellMonth = root.viewMonth;
            let inCurrentMonth = true;

            if (i < startWeekday) {
                inCurrentMonth = false;
                dayNum = prevMonthDays - startWeekday + 1 + i;
                cellMonth = root.viewMonth - 1;
                if (cellMonth < 1) {
                    cellMonth = 12;
                    cellYear -= 1;
                }
            } else if (i >= startWeekday + daysInMonth) {
                inCurrentMonth = false;
                dayNum = i - (startWeekday + daysInMonth) + 1;
                cellMonth = root.viewMonth + 1;
                if (cellMonth > 12) {
                    cellMonth = 1;
                    cellYear += 1;
                }
            } else {
                dayNum = i - startWeekday + 1;
            }

            let iso = String(cellYear).padStart(4, "0") + "-"
                + String(cellMonth).padStart(2, "0") + "-"
                + String(dayNum).padStart(2, "0");

            cells.push({
                day: dayNum,
                iso: iso,
                inMonth: inCurrentMonth
            });
        }
        return cells;
    }

    // Mapa rápido de cores de eventos por data (YYYY-MM-DD -> ["#...", ...])
    readonly property var eventColorsByDate: {
        let map = {};
        for (let i = 0; i < root.monthEvents.length; i++) {
            let ev = root.monthEvents[i];
            if (!ev || !ev.date) continue;
            if (!map[ev.date]) map[ev.date] = [];
            let col = ev.color || "#039BE5";
            if (map[ev.date].length < 3) {
                map[ev.date].push(col);
            }
        }
        return map;
    }

    // Eventos atrasados (pendentes de horários passados, inclusive quando PC esteve desligado)
    readonly property var overdueEvents: {
        let list = [];
        for (let i = 0; i < root.monthEvents.length; i++) {
            let ev = root.monthEvents[i];
            if (ev && ev.overdue === true && !ev.done) {
                list.push(ev);
            }
        }
        return list;
    }

    // Eventos do dia selecionado
    readonly property var selectedDayEvents: {
        let list = [];
        for (let i = 0; i < root.monthEvents.length; i++) {
            let ev = root.monthEvents[i];
            if (ev && ev.date === root.selectedDateStr) {
                list.push(ev);
            }
        }
        return list;
    }

    signal closeRequested()

    // Dimensões intrínsecas reativas (Regra 2 - sempre abaixo do teto de 650px da DynamicBar)
    implicitWidth: 632
    implicitHeight: 428
    focus: true

    function formatIsoDate(d): string {
        return String(d.getFullYear()).padStart(4, "0") + "-"
            + String(d.getMonth() + 1).padStart(2, "0") + "-"
            + String(d.getDate()).padStart(2, "0");
    }

    function currentMonthParam(): string {
        return String(root.viewYear).padStart(4, "0") + "-" + String(root.viewMonth).padStart(2, "0");
    }

    function formatDisplayDate(iso): string {
        if (!iso || iso.length < 10) return "";
        let parts = iso.split("-");
        if (parts.length < 3) return iso;
        let mIdx = Math.max(0, Math.min(11, parseInt(parts[1], 10) - 1));
        let mName = (mIdx < root.monthNamesList.length) ? root.monthNamesList[mIdx] : parts[1];
        let dayNum = parseInt(parts[2], 10);
        if (I18n.lang === "pt-BR") {
            return dayNum + " de " + mName;
        }
        return mName + " " + dayNum;
    }

    function formatRemindLabel(mins): string {
        if (mins <= 0) return I18n.t("calRemindAtTime");
        if (mins >= 60) return Math.floor(mins / 60) + "h";
        return mins + "m";
    }

    function refreshMonth(): void {
        statusProc.running = false;
        statusProc.command = [Theme.binDir + "/qs-calendar", "status", root.currentMonthParam()];
        statusProc.running = true;
    }

    function resetAndFocus(): void {
        let now = new Date();
        root.todayStr = formatIsoDate(now);
        root.viewYear = now.getFullYear();
        root.viewMonth = now.getMonth() + 1;
        root.selectedDateStr = root.todayStr;
        root.activeSubView = "agenda";
        root.refreshMonth();
        root.forceActiveFocus();
    }

    function stepMonth(delta): void {
        let m = root.viewMonth + delta;
        let y = root.viewYear;
        if (m < 1) {
            m = 12;
            y -= 1;
        } else if (m > 12) {
            m = 1;
            y += 1;
        }
        root.viewYear = y;
        root.viewMonth = m;
        root.refreshMonth();
    }

    function jumpToToday(): void {
        let now = new Date();
        root.todayStr = formatIsoDate(now);
        root.viewYear = now.getFullYear();
        root.viewMonth = now.getMonth() + 1;
        root.selectedDateStr = root.todayStr;
        root.activeSubView = "agenda";
        root.refreshMonth();
    }

    function openCreateEditor(): void {
        root.editingEventId = "";
        titleInput.text = "";
        dateInput.text = root.selectedDateStr;
        let nextHour = Math.min(22, (new Date()).getHours() + 1);
        startInput.text = String(nextHour).padStart(2, "0") + ":00";
        endInput.text = String(Math.min(23, nextHour + 1)).padStart(2, "0") + ":00";
        descInput.text = "";
        root.formAllDay = false;
        root.formColor = "#039BE5";
        root.formRemindMin = 10;
        root.activeSubView = "editor";
        Qt.callLater(() => titleInput.forceActiveFocus());
    }

    function openEditEditor(ev): void {
        if (!ev) return;
        root.editingEventId = ev.id || "";
        titleInput.text = ev.title || "";
        dateInput.text = ev.date || root.selectedDateStr;
        startInput.text = ev.start_time || "09:00";
        endInput.text = ev.end_time || "10:00";
        descInput.text = ev.desc || "";
        root.formAllDay = Boolean(ev.all_day);
        root.formColor = ev.color || "#039BE5";
        root.formRemindMin = (ev.remind_min !== undefined) ? ev.remind_min : 10;
        root.activeSubView = "editor";
        Qt.callLater(() => titleInput.forceActiveFocus());
    }

    function saveEvent(): void {
        let cleanTitle = titleInput.text.trim();
        let cleanDate = dateInput.text.trim();
        let cleanStart = startInput.text.trim();
        let cleanEnd = endInput.text.trim();
        let cleanDesc = descInput.text.trim();

        if (cleanTitle.length === 0 || !/^\d{4}-\d{2}-\d{2}$/.test(cleanDate)) {
            return;
        }
        if (!root.formAllDay && !/^\d{2}:\d{2}$/.test(cleanStart)) {
            cleanStart = "09:00";
        }
        if (!root.formAllDay && !/^\d{2}:\d{2}$/.test(cleanEnd)) {
            cleanEnd = cleanStart;
        }

        actionProc.running = false;
        if (root.editingEventId.length > 0) {
            actionProc.command = [
                Theme.binDir + "/qs-calendar", "update",
                root.editingEventId, cleanTitle, cleanDate, cleanStart, cleanEnd,
                root.formAllDay ? "1" : "0", root.formColor, String(root.formRemindMin), cleanDesc
            ];
        } else {
            actionProc.command = [
                Theme.binDir + "/qs-calendar", "add",
                cleanTitle, cleanDate, cleanStart, cleanEnd,
                root.formAllDay ? "1" : "0", root.formColor, String(root.formRemindMin), cleanDesc
            ];
        }
        root.selectedDateStr = cleanDate;
        let parts = cleanDate.split("-");
        root.viewYear = parseInt(parts[0], 10);
        root.viewMonth = parseInt(parts[1], 10);
        root.activeSubView = "agenda";
        actionProc.running = true;
    }

    function deleteEvent(eventId): void {
        if (!eventId) return;
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-calendar", "delete", String(eventId)];
        root.activeSubView = "agenda";
        actionProc.running = true;
    }

    function toggleEventDone(eventId): void {
        if (!eventId) return;
        actionProc.running = false;
        actionProc.command = [Theme.binDir + "/qs-calendar", "toggle-done", String(eventId)];
        actionProc.running = true;
    }

    Keys.onEscapePressed: {
        if (root.activeSubView !== "agenda") {
            root.activeSubView = "agenda";
            root.forceActiveFocus();
        } else {
            root.closeRequested();
        }
    }

    Component.onCompleted: {
        root.refreshMonth();
    }

    Process {
        id: statusProc
        stdout: SplitParser {
            onRead: data => {
                let trimmed = data.trim();
                if (trimmed.length === 0 || !trimmed.startsWith("{")) return;
                try {
                    let parsed = JSON.parse(trimmed);
                    if (parsed.today) root.todayStr = parsed.today;
                    if (Array.isArray(parsed.events)) root.monthEvents = parsed.events;
                    if (parsed.month_count !== undefined) root.monthEventCount = parsed.month_count;
                    if (parsed.overdue_count !== undefined) root.overdueCount = parsed.overdue_count;
                } catch (e) {
                    console.warn("[CalendarScreen] JSON parse error:", e);
                }
            }
        }
    }

    Process {
        id: actionProc
        onExited: root.refreshMonth()
    }

    // ======================================================================
    // LAYOUT DUAL-PANE: CALENDÁRIO MENSAL (ESQ) + AGENDA / EDITOR (DIR)
    // ======================================================================
    Row {
        id: mainRow
        anchors.fill: parent
        anchors.margins: 14
        spacing: 12

        // ------------------------------------------------------------------
        // PAINEL ESQUERDO: GRADE MENSAL DO CALENDÁRIO
        // ------------------------------------------------------------------
        Item {
            id: leftCalendarPane
            width: 248
            height: parent.height

            // Cabeçalho do Mês + Setas sem contorno (Regra 8) + Botão Hoje
            Item {
                id: monthHeader
                width: parent.width
                height: 28
                anchors.top: parent.top

                // Seta Anterior (nf-fa-caret_left:  - Regra 8)
                Item {
                    id: prevMonthBtn
                    width: 24
                    height: 24
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 15
                        color: prevMonthMouse.containsMouse ? Theme.accent : Theme.muted

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    MouseArea {
                        id: prevMonthMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.stepMonth(-1)
                    }
                }

                // Título Mês e Ano
                Text {
                    anchors.left: prevMonthBtn.right
                    anchors.right: nextMonthBtn.left
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    text: ((root.viewMonth - 1 < root.monthNamesList.length) ? root.monthNamesList[root.viewMonth - 1] : "") + " " + root.viewYear
                    font.family: "JetBrainsMono Nerd Font"
                    font.bold: true
                    font.pixelSize: 12
                    color: Theme.fg
                }

                // Seta Próximo (nf-fa-caret_right:  - Regra 8)
                Item {
                    id: nextMonthBtn
                    width: 24
                    height: 24
                    anchors.right: todayPill.left
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 15
                        color: nextMonthMouse.containsMouse ? Theme.accent : Theme.muted

                        Behavior on color { ColorAnimation { duration: 150 } }
                    }

                    MouseArea {
                        id: nextMonthMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.stepMonth(1)
                    }
                }

                // Botão Hoje
                Rectangle {
                    id: todayPill
                    width: todayLbl.implicitWidth + 12
                    height: 22
                    radius: 8
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    color: todayMouse.containsMouse ? Theme.accent : Theme.surfaceHover

                    Behavior on color { ColorAnimation { duration: 150 } }

                    Text {
                        id: todayLbl
                        anchors.centerIn: parent
                        text: I18n.t("calToday")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 9
                        color: todayMouse.containsMouse ? Theme.bg : Theme.fg
                    }

                    MouseArea {
                        id: todayMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.jumpToToday()
                    }
                }
            }

            // Cabeçalho dos dias da semana
            Grid {
                id: weekdayRow
                columns: 7
                width: parent.width
                height: 20
                anchors.top: monthHeader.bottom
                anchors.topMargin: 8

                Repeater {
                    model: root.weekdayHeaders
                    delegate: Item {
                        required property string modelData
                        width: Math.floor(leftCalendarPane.width / 7)
                        height: 20

                        Text {
                            anchors.centerIn: parent
                            text: modelData
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 10
                            color: Theme.muted
                        }
                    }
                }
            }

            // Grade 6x7 de Dias
            Grid {
                id: daysGrid
                columns: 7
                width: parent.width
                anchors.top: weekdayRow.bottom
                anchors.topMargin: 4
                rowSpacing: 4

                Repeater {
                    model: root.calendarCells
                    delegate: Item {
                        required property var modelData
                        readonly property bool isToday: modelData.iso === root.todayStr
                        readonly property bool isSelected: modelData.iso === root.selectedDateStr
                        readonly property var dayDots: root.eventColorsByDate[modelData.iso] || []

                        width: Math.floor(leftCalendarPane.width / 7)
                        height: 40

                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.top: parent.top
                            anchors.topMargin: 2
                            width: 28
                            height: 28
                            radius: 14
                            color: isToday
                                ? Theme.accent
                                : (isSelected
                                    ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.24)
                                    : (dayMouse.containsMouse ? Theme.surfaceHover : "transparent"))
                            border.width: (isSelected && !isToday) ? 1 : 0
                            border.color: Theme.accent

                            Behavior on color { ColorAnimation { duration: 120 } }

                            Text {
                                anchors.centerIn: parent
                                text: modelData.day
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: isToday || isSelected
                                font.pixelSize: 11
                                color: isToday ? Theme.bg : (modelData.inMonth ? Theme.fg : Theme.muted)
                            }
                        }

                        // Pontos coloridos dos compromissos do dia
                        Row {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 2
                            spacing: 3
                            visible: dayDots.length > 0

                            Repeater {
                                model: dayDots
                                delegate: Rectangle {
                                    required property string modelData
                                    width: 5
                                    height: 5
                                    radius: 2.5
                                    color: modelData
                                }
                            }
                        }

                        MouseArea {
                            id: dayMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.selectedDateStr = modelData.iso;
                                if (!modelData.inMonth) {
                                    let parts = modelData.iso.split("-");
                                    root.viewYear = parseInt(parts[0], 10);
                                    root.viewMonth = parseInt(parts[1], 10);
                                    root.refreshMonth();
                                }
                                if (root.activeSubView !== "agenda") {
                                    root.activeSubView = "agenda";
                                }
                            }
                        }
                    }
                }
            }

            // Rodapé esquerdo: Resumo de Atrasados ou Total do Mês
            Rectangle {
                id: leftFooterCard
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 36
                radius: 10
                color: root.overdueCount > 0
                    ? Qt.rgba(0.84, 0.0, 0.0, 0.16)
                    : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 8

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.overdueCount > 0 ? "󰀪" : "󰸗"
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 14
                        color: root.overdueCount > 0 ? Theme.powerOff : Theme.accent
                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - 28
                        elide: Text.ElideRight
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.bold: root.overdueCount > 0
                        color: root.overdueCount > 0 ? Theme.fg : Theme.muted
                        text: root.overdueCount > 0
                            ? (root.overdueCount + " " + I18n.t("calOverdueSection"))
                            : (root.monthEventCount > 0
                                ? (root.monthEventCount + " " + (root.monthEventCount === 1 ? I18n.t("calMonthEventsSingle") : I18n.t("calMonthEventsPlural")))
                                : I18n.t("calNoMonthEvents"))
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (root.overdueCount > 0 && root.overdueEvents.length > 0) {
                            root.selectedDateStr = root.overdueEvents[0].date;
                            root.activeSubView = "agenda";
                        } else {
                            root.openCreateEditor();
                        }
                    }
                }
            }
        }

        // Divisória vertical sutil
        Rectangle {
            width: 1
            height: parent.height
            color: Theme.surfaceBorder
            opacity: 0.75
        }

        // ------------------------------------------------------------------
        // PAINEL DIREITO: AGENDA DO DIA / EDITOR
        // ------------------------------------------------------------------
        Item {
            id: rightPane
            width: mainRow.width - leftCalendarPane.width - 25
            height: parent.height

            // ==============================================================
            // SUBVIEW 1: AGENDA DO DIA
            // ==============================================================
            Item {
                id: agendaView
                anchors.fill: parent
                visible: root.activeSubView === "agenda"

                // Cabeçalho da Agenda
                Item {
                    id: agendaHeader
                    width: parent.width
                    height: 28
                    anchors.top: parent.top

                    Text {
                        anchors.left: parent.left
                        anchors.right: newEvtBtn.left
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        text: root.formatDisplayDate(root.selectedDateStr)
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 13
                        color: Theme.fg
                    }

                    // Botão Novo Compromisso
                    Rectangle {
                        id: newEvtBtn
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: newEvtLbl.implicitWidth + 14
                        height: 24
                        radius: 8
                        color: newEvtMouse.containsMouse ? Theme.accent : Theme.surfaceHover

                        Behavior on color { ColorAnimation { duration: 150 } }

                        Row {
                            id: newEvtLbl
                            anchors.centerIn: parent
                            spacing: 4

                            Text {
                                text: "󰐕"
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: newEvtMouse.containsMouse ? Theme.bg : Theme.accent
                                anchors.verticalCenter: parent.verticalCenter
                            }

                            Text {
                                text: I18n.t("calNewEvent")
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 10
                                color: newEvtMouse.containsMouse ? Theme.bg : Theme.fg
                                anchors.verticalCenter: parent.verticalCenter
                            }
                        }

                        MouseArea {
                            id: newEvtMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.openCreateEditor()
                        }
                    }
                }

                // Lista Rolável: Atrasados (se houver) + Compromissos do Dia
                Flickable {
                    id: agendaFlick
                    anchors.top: agendaHeader.bottom
                    anchors.topMargin: 8
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    contentWidth: width
                    contentHeight: agendaCol.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Column {
                        id: agendaCol
                        width: agendaFlick.width
                        spacing: 6

                        // Seção de Tarefas Atrasadas / Perdidas (PC desligado)
                        Column {
                            width: parent.width
                            spacing: 5
                            visible: root.overdueEvents.length > 0

                            Text {
                                text: "󰀪 " + I18n.t("calOverdueSection").toUpperCase()
                                font.family: "JetBrainsMono Nerd Font"
                                font.bold: true
                                font.pixelSize: 9
                                color: Theme.powerOff
                            }

                            Repeater {
                                model: root.overdueEvents
                                delegate: Rectangle {
                                    required property var modelData
                                    width: agendaCol.width
                                    height: 44
                                    radius: 9
                                    color: Qt.rgba(0.84, 0.0, 0.0, 0.14)
                                    border.width: 1
                                    border.color: Qt.rgba(0.84, 0.0, 0.0, 0.35)

                                    Rectangle {
                                        width: 4
                                        anchors.left: parent.left
                                        anchors.top: parent.top
                                        anchors.bottom: parent.bottom
                                        anchors.margins: 4
                                        radius: 2
                                        color: modelData.color || Theme.powerOff
                                    }

                                    Rectangle {
                                        id: overdueDoneBtn
                                        width: 22
                                        height: 22
                                        radius: 11
                                        anchors.left: parent.left
                                        anchors.leftMargin: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: overdueDoneMouse.containsMouse ? Theme.accent : "transparent"
                                        border.width: 1.5
                                        border.color: Theme.fg

                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰄬"
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 11
                                            color: Theme.bg
                                            visible: overdueDoneMouse.containsMouse
                                        }

                                        MouseArea {
                                            id: overdueDoneMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.toggleEventDone(modelData.id)
                                        }
                                    }

                                    Column {
                                        anchors.left: overdueDoneBtn.right
                                        anchors.leftMargin: 8
                                        anchors.right: parent.right
                                        anchors.rightMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 1

                                        Text {
                                            width: parent.width
                                            elide: Text.ElideRight
                                            text: modelData.title
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.bold: true
                                            font.pixelSize: 11
                                            color: Theme.fg
                                        }

                                        Text {
                                            width: parent.width
                                            elide: Text.ElideRight
                                            text: modelData.date + " • " + (modelData.all_day ? I18n.t("calAllDay") : modelData.start_time) + " • " + I18n.t("calOverdueBadge")
                                            font.family: "JetBrainsMono Nerd Font"
                                            font.pixelSize: 9
                                            color: Theme.powerOff
                                        }
                                    }
                                }
                            }
                        }

                        // Estado vazio do dia
                        Item {
                            width: parent.width
                            height: 160
                            visible: root.selectedDayEvents.length === 0

                            Column {
                                anchors.centerIn: parent
                                spacing: 6

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: "󰸗"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 28
                                    color: Theme.muted
                                }

                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: I18n.t("calNoEventsDay")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: Theme.muted
                                }
                            }
                        }

                        // Cards dos eventos do dia selecionado
                        Repeater {
                            model: root.selectedDayEvents
                            delegate: Rectangle {
                                id: evCard
                                required property var modelData
                                readonly property color evColor: modelData.color || "#039BE5"

                                width: agendaCol.width
                                height: evContentCol.implicitHeight + 16
                                radius: 10
                                color: evMouse.containsMouse
                                    ? Theme.surfaceHover
                                    : (Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface)

                                Behavior on color { ColorAnimation { duration: 130 } }

                                // Faixa lateral colorida
                                Rectangle {
                                    width: 4
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.margins: 5
                                    radius: 2
                                    color: evCard.evColor
                                }

                                // Checkbox de conclusão
                                Rectangle {
                                    id: doneCircle
                                    width: 18
                                    height: 18
                                    radius: 9
                                    anchors.left: parent.left
                                    anchors.leftMargin: 14
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: modelData.done ? evCard.evColor : "transparent"
                                    border.width: 1.5
                                    border.color: modelData.done ? evCard.evColor : Theme.muted

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰄬"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: "#ffffff"
                                        visible: modelData.done
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        z: 5
                                        onClicked: root.toggleEventDone(modelData.id)
                                    }
                                }

                                Column {
                                    id: evContentCol
                                    anchors.left: parent.left
                                    anchors.leftMargin: 40
                                    anchors.right: delEvtBtn.left
                                    anchors.rightMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2

                                    Text {
                                        width: parent.width
                                        elide: Text.ElideRight
                                        text: modelData.title
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: true
                                        font.pixelSize: 11
                                        font.strikeout: Boolean(modelData.done)
                                        color: modelData.done ? Theme.muted : Theme.fg
                                    }

                                    Text {
                                        text: modelData.all_day
                                            ? I18n.t("calAllDay")
                                            : (modelData.start_time + (modelData.end_time && modelData.end_time !== modelData.start_time ? (" - " + modelData.end_time) : ""))
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                    }

                                    Text {
                                        visible: Boolean(modelData.desc && modelData.desc.length > 0)
                                        width: parent.width
                                        elide: Text.ElideRight
                                        text: modelData.desc || ""
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 9
                                        color: Theme.muted
                                    }
                                }

                                // Botão excluir rápido sob hover
                                Item {
                                    id: delEvtBtn
                                    width: 24
                                    height: 24
                                    anchors.right: parent.right
                                    anchors.rightMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    visible: evMouse.containsMouse

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰆴"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 12
                                        color: delEvtMouse.containsMouse ? Theme.dangerRed : Theme.muted
                                    }

                                    MouseArea {
                                        id: delEvtMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        z: 6
                                        onClicked: root.deleteEvent(modelData.id)
                                    }
                                }

                                MouseArea {
                                    id: evMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.openEditEditor(modelData)
                                }
                            }
                        }
                    }
                }
            }

            // ==============================================================
            // SUBVIEW 2: CRIAR / EDITAR COMPROMISSO
            // ==============================================================
            Item {
                id: editorView
                anchors.fill: parent
                visible: root.activeSubView === "editor"

                // Cabeçalho com seta de retorno sem contorno (Regra 8)
                Item {
                    id: editorHeader
                    width: parent.width
                    height: 26
                    anchors.top: parent.top

                    Item {
                        id: editorBackBtn
                        width: 24
                        height: 24
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter

                        Text {
                            anchors.centerIn: parent
                            text: "" // nf-fa-caret_left (Regra 8)
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 15
                            color: editorBackMouse.containsMouse ? Theme.accent : Theme.muted

                            Behavior on color { ColorAnimation { duration: 150 } }
                        }

                        MouseArea {
                            id: editorBackMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.activeSubView = "agenda"
                        }
                    }

                    Text {
                        anchors.left: editorBackBtn.right
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.editingEventId.length > 0 ? I18n.t("calEditEvent") : I18n.t("calCreateEvent")
                        font.family: "JetBrainsMono Nerd Font"
                        font.bold: true
                        font.pixelSize: 12
                        color: Theme.fg
                    }
                }

                Column {
                    anchors.top: editorHeader.bottom
                    anchors.topMargin: 8
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: editorFooter.top
                    anchors.bottomMargin: 8
                    spacing: 8

                    // Campo Título
                    Rectangle {
                        width: parent.width
                        height: 32
                        radius: 8
                        color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                        border.width: titleInput.activeFocus ? 1 : 0
                        border.color: Theme.accent

                        TextInput {
                            id: titleInput
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 11
                            color: Theme.fg
                            clip: true
                            onAccepted: root.saveEvent()

                            Text {
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: I18n.t("calTitlePlaceholder")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: Theme.muted
                                visible: titleInput.text.length === 0
                            }
                        }
                    }

                    // Data + Toggle Dia Inteiro
                    Row {
                        width: parent.width
                        spacing: 8

                        Rectangle {
                            width: parent.width - allDayBtn.width - 8
                            height: 30
                            radius: 8
                            color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                            border.width: dateInput.activeFocus ? 1 : 0
                            border.color: Theme.accent

                            TextInput {
                                id: dateInput
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                verticalAlignment: TextInput.AlignVCenter
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 11
                                color: Theme.fg
                                clip: true
                            }
                        }

                        Rectangle {
                            id: allDayBtn
                            width: allDayRow.implicitWidth + 16
                            height: 30
                            radius: 8
                            color: root.formAllDay ? Theme.accent : Theme.surfaceHover

                            Behavior on color { ColorAnimation { duration: 150 } }

                            Row {
                                id: allDayRow
                                anchors.centerIn: parent
                                spacing: 5

                                Text {
                                    text: "󰃰"
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 12
                                    color: root.formAllDay ? Theme.bg : Theme.fg
                                    opacity: root.formAllDay ? 1.0 : 0.35

                                    Behavior on opacity { NumberAnimation { duration: 150 } }
                                }

                                Text {
                                    text: I18n.t("calAllDay")
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.bold: true
                                    font.pixelSize: 10
                                    color: root.formAllDay ? Theme.bg : Theme.fg
                                }
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.formAllDay = !root.formAllDay
                            }
                        }
                    }

                    // Horário Início / Fim
                    Row {
                        width: parent.width
                        spacing: 8
                        visible: !root.formAllDay

                        Column {
                            width: (parent.width - 8) / 2
                            spacing: 3

                            Text {
                                text: I18n.t("calStartLabel")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: Theme.muted
                            }

                            Rectangle {
                                width: parent.width
                                height: 28
                                radius: 8
                                color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                                border.width: startInput.activeFocus ? 1 : 0
                                border.color: Theme.accent

                                TextInput {
                                    id: startInput
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    verticalAlignment: TextInput.AlignVCenter
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: Theme.fg
                                }
                            }
                        }

                        Column {
                            width: (parent.width - 8) / 2
                            spacing: 3

                            Text {
                                text: I18n.t("calEndLabel")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 9
                                color: Theme.muted
                            }

                            Rectangle {
                                width: parent.width
                                height: 28
                                radius: 8
                                color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                                border.width: endInput.activeFocus ? 1 : 0
                                border.color: Theme.accent

                                TextInput {
                                    id: endInput
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    verticalAlignment: TextInput.AlignVCenter
                                    font.family: "JetBrainsMono Nerd Font"
                                    font.pixelSize: 11
                                    color: Theme.fg
                                }
                            }
                        }
                    }

                    // Lembrete (chips rápidos)
                    Column {
                        width: parent.width
                        spacing: 4

                        Text {
                            text: I18n.t("calReminderLabel")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            color: Theme.muted
                        }

                        Row {
                            spacing: 5

                            Repeater {
                                model: root.reminderOptions
                                delegate: Rectangle {
                                    required property int modelData
                                    readonly property bool isSel: root.formRemindMin === modelData
                                    width: remLbl.implicitWidth + 12
                                    height: 22
                                    radius: 7
                                    color: isSel ? Theme.accent : Theme.surfaceHover

                                    Text {
                                        id: remLbl
                                        anchors.centerIn: parent
                                        text: root.formatRemindLabel(modelData)
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.bold: isSel
                                        font.pixelSize: 9
                                        color: isSel ? Theme.bg : Theme.fg
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.formRemindMin = modelData
                                    }
                                }
                            }
                        }
                    }

                    // Paleta de 11 cores
                    Column {
                        width: parent.width
                        spacing: 4

                        Text {
                            text: I18n.t("calColorLabel")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 9
                            color: Theme.muted
                        }

                        Row {
                            spacing: 6

                            Repeater {
                                model: root.eventPalette
                                delegate: Rectangle {
                                    required property string modelData
                                    readonly property bool isSel: root.formColor === modelData
                                    width: 22
                                    height: 22
                                    radius: 11
                                    color: modelData
                                    border.width: isSel ? 2 : 0
                                    border.color: Theme.fg

                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰄬"
                                        font.family: "JetBrainsMono Nerd Font"
                                        font.pixelSize: 10
                                        color: "#ffffff"
                                        visible: isSel
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.formColor = modelData
                                    }
                                }
                            }
                        }
                    }

                    // Observações
                    Rectangle {
                        width: parent.width
                        height: 30
                        radius: 8
                        color: Theme.isBarTranslucent ? Theme.barGlassCard : Theme.surface
                        border.width: descInput.activeFocus ? 1 : 0
                        border.color: Theme.accent

                        TextInput {
                            id: descInput
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            verticalAlignment: TextInput.AlignVCenter
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: Theme.fg
                            clip: true
                            onAccepted: root.saveEvent()

                            Text {
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: I18n.t("calDescPlaceholder")
                                font.family: "JetBrainsMono Nerd Font"
                                font.pixelSize: 10
                                color: Theme.muted
                                visible: descInput.text.length === 0
                            }
                        }
                    }
                }

                // Rodapé do Editor (Salvar / Excluir)
                Row {
                    id: editorFooter
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    spacing: 8

                    Rectangle {
                        visible: root.editingEventId.length > 0
                        width: delBtnLbl.implicitWidth + 18
                        height: 28
                        radius: 8
                        color: delBtnMouse.containsMouse ? Theme.dangerRed : Theme.surfaceHover

                        Text {
                            id: delBtnLbl
                            anchors.centerIn: parent
                            text: I18n.t("calDelete")
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 10
                            color: delBtnMouse.containsMouse ? Theme.dangerRedInk : Theme.fg
                        }

                        MouseArea {
                            id: delBtnMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.deleteEvent(root.editingEventId)
                        }
                    }

                    Rectangle {
                        width: saveBtnLbl.implicitWidth + 22
                        height: 28
                        radius: 8
                        color: Theme.accent

                        Text {
                            id: saveBtnLbl
                            anchors.centerIn: parent
                            text: I18n.t("calSave")
                            font.family: "JetBrainsMono Nerd Font"
                            font.bold: true
                            font.pixelSize: 10
                            color: Theme.bg
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.saveEvent()
                        }
                    }
                }
            }
        }
    }
}
