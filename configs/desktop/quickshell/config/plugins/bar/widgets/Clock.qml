pragma ComponentBehavior: Bound
import QtQuick
import qs.Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "clock"
  barPriority: 88
  hoverPanel: true
  hoverFill: true

  property date now: new Date()
  property date nowPrecise: new Date()
  property var zoneOffsets: []
  property real travelHours: 0
  // the calendar's month, in months from the travelled one, and a clicked day (CalendarState.dateKey) whose events list
  property int monthOffset: 0
  property string pickedDay: ""

  // the next three days' calendar events, as the desktop agenda lists them; a later day's row names its weekday
  readonly property int upcomingMax: 8
  property bool upcomingAll: false
  readonly property var upcomingEvents: CalendarState.events
  // the open panel counts as a viewer of the calendar, which then fetches at its full rate
  property bool calendarHeld: false

  function calendarHold(wanted) {
    console.assert(typeof wanted === "boolean", "calendarHold: wanted is no boolean but", wanted)
    if (wanted === calendarHeld) return
    calendarHeld = wanted
    CalendarState.viewers += wanted ? 1 : -1
    console.assert(CalendarState.viewers >= 0, "calendarHold: let go more often than held", CalendarState.viewers)
  }

  Component.onDestruction: calendarHold(false)

  readonly property var pomo: TimerState.pomo
  readonly property var reminders: TimerState.reminders

  implicitWidth: barLabel.implicitWidth + Style.bar.itemPaddingX * 2

  // a running pomodoro, else a reminder due within the hour, as a short suffix on the bar's clock: its glyph and 12m
  readonly property var countdown: {
    if (TimerState.pomoRunning) {
      return { glyph: pomo.paused ? "\u{f03e4}" : pomo.phase === "work" ? "\u{f051f}" : "\u{f0176}",
               seconds: TimerState.pomoRemainingSeconds, paused: pomo.paused }
    }
    if (TimerState.soonestReminderS < TimerState.secondsShownBelowS)
      return { glyph: "\u{f009c}", seconds: TimerState.soonestReminderS, paused: false }
    return null
  }

  // one unit, rounded up so a timer never reads 0m before it fires: 45s 12m 1h
  function shortLeft(seconds) {
    console.assert(typeof seconds === "number", "shortLeft: takes seconds, not", seconds)
    var s = Math.max(0, Math.ceil(seconds))
    console.assert(!(s < 0), "shortLeft: time left below none", seconds)
    return s < 60 ? s + "s" : s < 3600 ? Math.ceil(s / 60) + "m" : Math.floor(s / 3600) + "h"
  }

  readonly property int msPerMinute: 60 * 1000
  readonly property real travelMs: travelHours * 60 * msPerMinute
  readonly property date travelledNow: new Date(now.getTime() + travelMs)
  readonly property date travelledPrecise: new Date(nowPrecise.getTime() + travelMs)

  readonly property int firstWeekday: Qt.locale().firstDayOfWeek % 7
  readonly property var weekdayLetters: [0, 1, 2, 3, 4, 5, 6].map(i => Qt.formatDate(new Date(2000, 0, 2 + (firstWeekday + i) % 7), "ddd").charAt(0))
  readonly property string preciseFormat: Qt.locale().timeFormat(Locale.LongFormat).replace("ss", "ss.zzz").replace(/t+/, "t")

  readonly property date shownMonth: new Date(travelledNow.getFullYear(), travelledNow.getMonth() + monthOffset, 1)
  readonly property bool atToday: monthOffset === 0 && pickedDay === "" && travelHours === 0

  // the fetched events by local day, all-day ones on each day they span, in the agenda's row shape; the fetch covers
  // the agenda's three days, so only those can carry a dot
  readonly property int spanDaysMax: 62
  readonly property var dayEvents: {
    var out = ({})

    for (const e of CalendarState.all) {
      const keys = []

      if (e.all_day) {
        const start = String(e.start || "").slice(0, 10)
        const end = String(e.end || "").slice(0, 10)
        let day = new Date(start + "T00:00")
        for (let i = 0; i < spanDaysMax && !isNaN(day) && (i === 0 || CalendarState.dateKey(day) < end); i++) {
          keys.push(CalendarState.dateKey(day))
          day = new Date(day.getFullYear(), day.getMonth(), day.getDate() + 1)
        }
      } else {
        const at = new Date(Date.parse(e.start || ""))
        if (!isNaN(at)) keys.push(CalendarState.dateKey(at))
      }

      const row = { summary: String(e.summary || ""), when: CalendarState.whenText(e, true), allDay: !!e.all_day,
                    marker: CalendarState.sourceMarker(e), markerColor: CalendarState.sourceColors[e.source] || Colors.textDim }
      for (const key of keys) out[key] = (out[key] || []).concat([row])
    }

    return out
  }

  readonly property var listedEvents: pickedDay !== "" ? (dayEvents[pickedDay] || []) : upcomingEvents
  readonly property string pickedTitle: pickedDay !== "" ? Qt.formatDate(new Date(pickedDay + "T00:00"), "ddd d MMM") : ""

  readonly property string calendarKey: Qt.formatDate(travelledNow, "yyyy-MM-dd") + Qt.formatDate(now, "yyyy-MM-dd")
    + "/" + monthOffset + "/" + Object.keys(dayEvents).join(",")
  property var calendarModel: []
  onCalendarKeyChanged: calendarModel = calendarWeeks()

  Component.onCompleted: {
    calendarModel = calendarWeeks()
    offsetsProc.run()
  }

  function calendarWeeks() {
    var travelled = root.travelledNow
    var year = root.shownMonth.getFullYear()
    var month = root.shownMonth.getMonth()
    var firstOfMonth = new Date(year, month, 1)
    var daysInMonth = new Date(year, month + 1, 0).getDate()
    var leading = (firstOfMonth.getDay() - root.firstWeekday + 7) % 7
    var today = root.now

    console.assert(leading < 7, "calendarWeeks: the first week starts with an empty one", leading)
    var cells = []
    for (let i = 0; i < leading; i++) cells.push(null)

    for (let day = 1; day <= daysInMonth; day++) {
      let key = CalendarState.dateKey(new Date(year, month, day))
      cells.push({
        day: day,
        key: key,
        isTravelled: root.monthOffset === 0 && travelled.getDate() === day,
        isToday: today.getFullYear() === year && today.getMonth() === month && today.getDate() === day,
        hasEvents: (root.dayEvents[key] || []).length > 0,
      })
    }

    while (cells.length % 7 !== 0) cells.push(null)

    console.assert(cells.length % 7 === 0, "calendarWeeks: the last week is short", cells.length)
    var weeks = []
    for (let w = 0; w < cells.length; w += 7) weeks.push(cells.slice(w, w + 7))

    console.assert(weeks.length <= 6, "calendarWeeks: a month of more than six weeks", weeks.length)
    return weeks
  }

  function timeInZone(spans) {
    console.assert(!spans || Util.isList(spans), "timeInZone: takes a zone's offset spans, not", spans)
    console.assert(!isNaN(root.travelledNow), "timeInZone: no time to convert", root.travelledNow)
    var travelled = root.travelledNow
    var list = spans || []
    if (list.length === 0) return "--"
    var offsetSec = list[0].offsetSec
    for (let i = 1; i < list.length; i++)
      if (list[i].fromMs <= travelled.getTime()) offsetSec = list[i].offsetSec
    var wall = new Date(travelled.getTime() + offsetSec * 1000)

    return Qt.formatTime(new Date(2000, 0, 1, wall.getUTCHours(), wall.getUTCMinutes()), Util.timeFormat)
  }

  readonly property string travelText: {
    var hours = Math.abs(root.travelHours)
    return (root.travelHours > 0 ? "+" : root.travelHours < 0 ? "-" : "")
      + (hours === Math.floor(hours) ? String(hours) : hours.toFixed(1)) + "h"
  }

  JsonProcess {
    id: offsetsProc
    command: [Paths.barWidget("timezone-offsets.nu")]
    onParsed: function(data) { root.zoneOffsets = Util.isList(data) ? data : [] }
  }

  // the next fire is taken from the wall clock each minute; a suspend stops the timer's clock, so a wake ticks too
  function minuteTick() {
    root.now = new Date()
    minuteTimer.interval = root.msPerMinute - (Date.now() % root.msPerMinute) + 50
    console.assert(minuteTimer.interval > 0, "minuteTick: ticks without a pause", minuteTimer.interval)
    console.assert(minuteTimer.interval <= root.msPerMinute + 50, "minuteTick: skips a minute", minuteTimer.interval)
    minuteTimer.restart()
  }

  Timer {
    id: minuteTimer
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.minuteTick()
  }

  Connections {
    target: Power
    function onLogindSignaled() {
      root.minuteTick()
      console.assert(Math.abs(Date.now() - root.now) < root.msPerMinute,
        "onLogindSignaled: shows the time before the sleep", root.now)
      console.assert(minuteTimer.running, "onLogindSignaled: the clock stands still")
    }
  }

  Connections {
    target: CalendarState
    function onTimezoneChanged() {
      root.minuteTick()
      console.assert(root.now.getTimezoneOffset() === new Date().getTimezoneOffset(),
        "onTimezoneChanged: shows the old zone", root.now)
      console.assert(minuteTimer.running, "onTimezoneChanged: the clock stands still")
    }
  }

  function monthStep(delta) {
    console.assert(Number.isInteger(delta), "monthStep: no number of months", delta)
    console.assert(delta !== 0, "monthStep: a step to the same month")
    root.monthOffset += delta
    root.pickedDay = ""
  }

  function backToToday() {
    root.monthOffset = 0
    root.pickedDay = ""
    root.travelHours = 0
    console.assert(root.shownMonth.getMonth() === root.travelledNow.getMonth(),
      "backToToday: shows another month", root.shownMonth)
    console.assert(root.atToday, "backToToday: stays on another day", root.pickedDay)
  }

  Row {
    id: barLabel
    anchors.centerIn: parent
    spacing: Style.spacing.xs

    Label {
      anchors.verticalCenter: parent.verticalCenter
      text: Qt.formatDateTime(root.now, "ddd " + Util.dayFormat + " " + Util.timeFormat)
      color: Colors.bar.text
      font.letterSpacing: Style.displayTracking
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.countdown !== null
      text: root.countdown ? root.countdown.glyph : ""
      color: Colors.textDim
      icon: true
      font.pixelSize: Style.font.icon
    }

    Label {
      anchors.verticalCenter: parent.verticalCenter
      visible: root.countdown !== null
      text: root.countdown ? root.shortLeft(root.countdown.seconds) : ""
      color: root.countdown && root.countdown.paused ? Colors.textDim : Colors.bar.text
      font.letterSpacing: Style.displayTracking
      font.features: { "tnum": 1 }
    }
  }

  HoverPanel {
    id: panel
    anchorWidget: root
    title: "Clock"
    onOpened: { offsetsProc.run(); TimerState.reload() }
    // a travel, a paged month and a picked day last while the panel shows: reopened, it shows today again
    onShownChanged: if (!shown) root.backToToday()

    onVisibleChanged: {
      root.calendarHold(visible)
      root.upcomingAll = false
    }

    implicitWidth: Style.panelWidth.normal

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.sm

      // the millisecond clock ticks only while it is on screen: its panel shown and the label not scrolled away
      Timer {
        interval: 30
        running: panel.shown && precise.y + precise.height > panel.viewTop && precise.y < panel.viewBottom
        repeat: true
        triggeredOnStart: true
        onTriggered: root.nowPrecise = new Date()
      }

      Label {
        id: precise
        anchors.horizontalCenter: parent.horizontalCenter
        text: Qt.formatDateTime(root.travelledPrecise, root.preciseFormat)
        color: Colors.accentText
        font.bold: true
        font.pixelSize: Style.font.display
        font.letterSpacing: Style.displayTracking
      }

      Label {
        anchors.horizontalCenter: parent.horizontalCenter
        text: Qt.formatDate(root.travelledNow, Qt.locale().dateFormat(Locale.LongFormat))
        dim: true
        caption: true
        font.letterSpacing: Style.labelTracking
      }

      Item {
        width: parent.width
        implicitHeight: Math.max(calendarHeader.implicitHeight, monthNext.implicitHeight)

        PanelSectionHeader {
          id: calendarHeader
          anchors.left: parent.left
          anchors.right: monthPrev.left
          anchors.verticalCenter: parent.verticalCenter
          text: "Calendar"
          suffix: ":: " + Qt.formatDate(root.shownMonth, "MMMM yyyy")
        }

        Button {
          id: monthPrev
          anchors.right: todayChip.visible ? todayChip.left : monthNext.left
          anchors.rightMargin: Style.spacing.xs
          anchors.verticalCenter: parent.verticalCenter
          variant: "icon"
          focusable: true
          text: "\u{f0141}"
          tooltipText: "Previous month"
          onClicked: root.monthStep(-1)
        }

        Button {
          id: todayChip
          anchors.right: monthNext.left
          anchors.rightMargin: Style.spacing.xs
          anchors.verticalCenter: parent.verticalCenter
          visible: !root.atToday
          variant: "chip"
          focusable: true
          text: "Today"
          onClicked: root.backToToday()
        }

        Button {
          id: monthNext
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          variant: "icon"
          focusable: true
          text: "\u{f0142}"
          tooltipText: "Next month"
          onClicked: root.monthStep(1)
        }
      }

      // the wheel pages months, a notch at a time; the cells take the clicks
      MouseArea {
        width: parent.width
        implicitHeight: calGrid.implicitHeight + Style.spacing.xs * 2
        height: implicitHeight
        acceptedButtons: Qt.NoButton
        readonly property int wheelNotchDelta: 120
        property int wheelAccumDelta: 0

        onWheel: function(event) {
          wheelAccumDelta += event.angleDelta.y
          while (Math.abs(wheelAccumDelta) >= wheelNotchDelta) {
            root.monthStep(wheelAccumDelta > 0 ? -1 : 1)
            wheelAccumDelta -= wheelAccumDelta > 0 ? wheelNotchDelta : -wheelNotchDelta
          }
        }

        Column {
          id: calGrid
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.leftMargin: Style.spacing.sm
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.spacing.xs

          Row {
            width: parent.width

            Repeater {
              model: root.weekdayLetters

              Label {
                required property string modelData
                width: calGrid.width / 7
                horizontalAlignment: Text.AlignHCenter
                text: modelData
                dim: true
                caption: true
              }
            }
          }

          Repeater {
            model: root.calendarModel

            Row {
              id: week
              required property var modelData
              width: calGrid.width

              Repeater {
                model: week.modelData

                Rectangle {
                  id: dayCell
                  required property var modelData
                  // the picked day takes the travelled day's fill; picking rebinds this, not the model, so focus stays
                  readonly property bool selected: !!modelData
                    && (root.pickedDay !== "" ? modelData.key === root.pickedDay : modelData.isTravelled)
                  // a day with events lists them on a click, ENTER or SPACE; the others take no focus
                  readonly property bool pickable: !!modelData && modelData.hasEvents
                  readonly property color selectedFill: Style.selectedFillFor(Colors.menu.text, Colors.accent)
                  readonly property color textColor: !modelData ? Colors.menu.text
                    : selected ? Colors.textOnFill(Colors.accent, selectedFill)
                    : modelData.isToday ? Colors.accentText : Colors.menu.text

                  function pick() {
                    console.assert(!!modelData, "pick: a cell outside the month")
                    console.assert(dayCell.pickable, "pick: a day without events", modelData)
                    root.pickedDay = root.pickedDay === modelData.key ? "" : modelData.key
                  }

                  width: calGrid.width / 7
                  height: Style.space(24)
                  color: selected ? selectedFill : activeFocus || dayMouse.containsMouse ? Style.hoverFill : "transparent"
                  border.width: modelData && modelData.isToday && !selected ? Style.normalBorderWidth : 0
                  border.color: Util.alpha(Colors.accent, Style.hoverBorderAlpha)
                  activeFocusOnTab: pickable
                  Keys.onReturnPressed: pick()
                  Keys.onEnterPressed: pick()
                  Keys.onSpacePressed: pick()

                  Label {
                    anchors.centerIn: parent
                    text: dayCell.modelData ? dayCell.modelData.day : ""
                    color: dayCell.textColor
                    font.bold: dayCell.selected
                    caption: true
                  }

                  Rectangle {
                    visible: dayCell.pickable
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: Style.spacing.hair
                    width: Style.space(3)
                    height: width
                    color: dayCell.textColor
                  }

                  MouseArea {
                    id: dayMouse
                    anchors.fill: parent
                    enabled: dayCell.pickable
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: dayCell.pick()
                  }
                }
              }
            }
          }
        }
      }

      PanelSeparator { visible: root.listedEvents.length > 0 }

      PanelSectionHeader {
        text: root.pickedDay !== "" ? "Events" : "Next 3 days"
        suffix: [root.pickedTitle, CalendarState.stale ? "offline" : ""].filter(t => t !== "").map(t => ":: " + t).join(" ")
        visible: root.listedEvents.length > 0
      }

      Repeater {
        model: root.upcomingAll ? root.listedEvents : root.listedEvents.slice(0, root.upcomingMax)

        Item {
          id: eventRow
          required property var modelData
          width: content.width
          implicitHeight: eventWhen.implicitHeight
          height: implicitHeight

          Label {
            id: eventMark
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: eventRow.modelData.marker
            color: eventRow.modelData.markerColor
          }

          Label {
            anchors.left: eventMark.right
            anchors.leftMargin: Style.spacing.xs
            anchors.right: eventWhen.left
            anchors.rightMargin: Style.spacing.xs
            anchors.verticalCenter: parent.verticalCenter
            text: eventRow.modelData.summary
            color: Colors.menu.text
            elide: Text.ElideRight
          }

          Label {
            id: eventWhen
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: eventRow.modelData.when
            color: eventRow.modelData.allDay ? Colors.accent2Text : Colors.accentText
          }
        }
      }

      PanelRow {
        visible: !root.upcomingAll && root.listedEvents.length > root.upcomingMax
        width: parent.width
        label: "All events"
        trailing: "+" + (root.listedEvents.length - root.upcomingMax)
        onActivated: root.upcomingAll = true
      }

      PanelSeparator { visible: root.zoneOffsets.length > 0 }
      PanelSectionHeader { text: "World clocks"; visible: root.zoneOffsets.length > 0 }

      Repeater {
        model: root.zoneOffsets

        StatRow {
          required property var modelData
          label: modelData.zone
          value: root.timeInZone(modelData.spans)
          valueColor: Colors.accentText
        }
      }

      PanelSeparator {}
      PanelSectionHeader { text: "Timetravel" }

      // the slider's readout, and what it moves: the clock, the date, the calendar and the timezones
      StatRow {
        label: "Offset"
        value: root.travelText
        valueColor: root.travelHours !== 0 ? Colors.accentText : Colors.menu.text
      }

      Slider {
        width: parent.width
        value: root.travelHours
        minimum: -24
        maximum: 24
        step: 0.5
        fillColor: Colors.accent
        onMoved: function(v) { root.travelHours = v }
      }

      Button {
        focusable: true
        variant: "action"
        visible: root.travelHours !== 0
        width: parent.width
        text: "Reset to now"
        onClicked: root.travelHours = 0
      }

      // one link is no section: it closes the panel under a rule, like the patchbay row in the audio panel
      PanelSeparator {}

      PanelRow {
        width: parent.width
        glyph: root.pomo.running ? (root.pomo.phase === "work" ? "\u{f051f}" : "\u{f0176}") : "\u{f009c}"
        label: "Reminders & pomodoro"
        trailing: {
          var parts = []
          if (root.pomo.running) parts.push((root.pomo.paused ? "paused " : "") + root.pomo.remaining)
          if (root.reminders.length) parts.push(Util.count(root.reminders.length, "reminder"))
          return parts.join(" :: ")
        }
        onActivated: root.summon("panel.reminders", "{}")
      }
    }
  }
}
