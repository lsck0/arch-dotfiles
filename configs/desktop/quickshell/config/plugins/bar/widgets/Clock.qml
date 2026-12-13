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

  // the next three days' calendar events, as the desktop agenda lists them; a later day's row names its weekday
  readonly property int upcomingMax: 8
  property bool upcomingAll: false
  readonly property var upcomingEvents: CalendarState.events
  // the open panel counts as a viewer of the calendar, which then fetches at its full rate
  property bool calendarHeld: false

  function calendarHold(wanted) {
    if (wanted === calendarHeld) return
    calendarHeld = wanted
    CalendarState.viewers += wanted ? 1 : -1
  }

  Component.onDestruction: calendarHold(false)

  readonly property var pomo: TimerState.pomo
  readonly property var reminders: TimerState.reminders

  implicitWidth: label.implicitWidth + Style.bar.itemPaddingX * 2

  readonly property int msPerMinute: 60 * 1000
  readonly property real travelMs: travelHours * 60 * msPerMinute
  readonly property date travelledNow: new Date(now.getTime() + travelMs)
  readonly property date travelledPrecise: new Date(nowPrecise.getTime() + travelMs)

  readonly property int firstWeekday: Qt.locale().firstDayOfWeek % 7
  readonly property var weekdayLetters: [0, 1, 2, 3, 4, 5, 6].map(i => Qt.formatDate(new Date(2000, 0, 2 + (firstWeekday + i) % 7), "ddd").charAt(0))
  readonly property string preciseFormat: Qt.locale().timeFormat(Locale.LongFormat).replace("ss", "ss.zzz").replace(/t+/, "t")

  readonly property string calendarKey: Qt.formatDate(travelledNow, "yyyy-MM-dd") + Qt.formatDate(now, "yyyy-MM-dd")
  property var calendarModel: []
  onCalendarKeyChanged: calendarModel = calendarWeeks()

  Component.onCompleted: {
    calendarModel = calendarWeeks()
    offsetsProc.run()
  }

  function calendarWeeks() {
    var travelled = root.travelledNow
    var year = travelled.getFullYear()
    var month = travelled.getMonth()
    var firstOfMonth = new Date(year, month, 1)
    var daysInMonth = new Date(year, month + 1, 0).getDate()
    var leading = (firstOfMonth.getDay() - root.firstWeekday + 7) % 7
    var today = root.now

    var cells = []
    for (let i = 0; i < leading; i++) cells.push(null)

    for (let day = 1; day <= daysInMonth; day++) {
      cells.push({
        day: day,
        isTravelled: travelled.getDate() === day,
        isToday: today.getFullYear() === year && today.getMonth() === month && today.getDate() === day,
      })
    }

    while (cells.length % 7 !== 0) cells.push(null)

    var weeks = []
    for (let w = 0; w < cells.length; w += 7) weeks.push(cells.slice(w, w + 7))

    return weeks
  }

  function timeInZone(spans) {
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
    onParsed: function(data) { root.zoneOffsets = data }
  }

  // the next fire is taken from the wall clock each minute; a suspend stops the timer's clock, so a wake ticks too
  function minuteTick() {
    root.now = new Date()
    minuteTimer.interval = root.msPerMinute - (Date.now() % root.msPerMinute) + 50
    minuteTimer.restart()
  }

  Timer {
    id: minuteTimer
    // fires just past each minute boundary
    interval: root.msPerMinute - (Date.now() % root.msPerMinute) + 50
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.minuteTick()
  }

  // logind's PrepareForSleep, among its few other signals
  EventWatcher {
    command: ["gdbus", "monitor", "--system", "--dest", "org.freedesktop.login1", "--object-path", "/org/freedesktop/login1"]
    onFired: root.minuteTick()
  }

  Connections {
    target: CalendarState
    function onTimezoneChanged() { root.minuteTick() }
  }

  Timer {
    interval: 30
    running: root.bar !== null && root.bar.activePanel === root.moduleName
    repeat: true
    onTriggered: root.nowPrecise = new Date()
  }

  Label {
    id: label
    anchors.centerIn: parent
    text: Qt.formatDateTime(root.now, "ddd " + Util.dayFormat + " " + Util.timeFormat)
    color: Colors.bar.text
    font.letterSpacing: Style.displayTracking
  }

  HoverPanel {
    anchorWidget: root
    title: "CLOCK"
    onOpened: { offsetsProc.run(); TimerState.reload() }
    // a travel lasts while the panel shows: reopened, it shows the real time again
    onShownChanged: if (!shown) root.travelHours = 0

    onVisibleChanged: {
      root.calendarHold(visible)
      root.upcomingAll = false
    }

    implicitWidth: Style.panelWidth.normal

    Column {
      id: content
      width: parent.width
      spacing: Style.spacing.sm

      Label {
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

      PanelSectionHeader { text: "CALENDAR" }

      Item {
        width: parent.width
        implicitHeight: calGrid.implicitHeight + Style.spacing.xs * 2
        height: implicitHeight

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
                  width: calGrid.width / 7
                  height: Style.space(24)
                  radius: Style.shape.data
                  color: modelData && modelData.isTravelled ? Style.selectedFillFor(Colors.menu.text, Colors.accent) : "transparent"
                  border.width: modelData && modelData.isToday && !modelData.isTravelled ? Style.normalBorderWidth : 0
                  border.color: Util.alpha(Colors.accent, Style.hoverBorderAlpha)

                  Label {
                    anchors.centerIn: parent
                    text: dayCell.modelData ? dayCell.modelData.day : ""
                    color: !dayCell.modelData ? Colors.menu.text
                      : dayCell.modelData.isTravelled ? Colors.textOnFill(Colors.accent, Style.selectedFillFor(Colors.menu.text, Colors.accent))
                      : dayCell.modelData.isToday ? Colors.accentText : Colors.menu.text
                    font.bold: dayCell.modelData && dayCell.modelData.isTravelled
                    caption: true
                  }
                }
              }
            }
          }
        }
      }

      PanelSeparator { visible: root.upcomingEvents.length > 0 }

      PanelSectionHeader {
        text: "Next 3 days"
        suffix: CalendarState.stale ? ":: offline" : ""
        visible: root.upcomingEvents.length > 0
      }

      Repeater {
        model: root.upcomingAll ? root.upcomingEvents : root.upcomingEvents.slice(0, root.upcomingMax)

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
        visible: !root.upcomingAll && root.upcomingEvents.length > root.upcomingMax
        width: parent.width
        label: "All events"
        trailing: "+" + (root.upcomingEvents.length - root.upcomingMax)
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
      PanelSectionHeader { text: "TIMETRAVEL" }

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
        foreground: Colors.accentText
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
