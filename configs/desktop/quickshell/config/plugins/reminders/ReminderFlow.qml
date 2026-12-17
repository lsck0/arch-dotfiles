pragma ComponentBehavior: Bound
import Quickshell
import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Ui
import "ReminderFlowModel.js" as ReminderFlowModel

Item {
  id: root

  property bool opened: false
  property string step: "minutes"
  // the duration or clock word the name step is for
  property string when: ""
  property string filterText: ""
  property var renameTarget: null
  // the Pending row DEL cancels and R renames, moved with the arrows on an empty prompt
  property int selectedIndex: 0

  readonly property var pomo: TimerState.pomo
  readonly property var reminders: TimerState.reminders
  // clamped, so a fired or cancelled last row leaves the new last one selected
  readonly property int selectedRow: Math.min(selectedIndex, reminders.length - 1)
  readonly property var selectedReminder: selectedRow >= 0 ? reminders[selectedRow] : null
  readonly property int pendingShownMax: 6
  // the pending reminder DEL armed: Y/ENTER cancels it, any other key keeps it
  property string cancelArmedUnit: ""

  readonly property string reminderScript: Paths.script("reminder.nu")
  readonly property string pomodoroScript: Paths.script("pomodoro.nu")

  component IconButton: Button {
    variant: "icon"
    foreground: Colors.menu.text
  }

  readonly property string promptText: step === "name" ? "name for the " + ReminderFlowModel.whenLabel(when) + " reminder (optional)"
    : step === "rename" ? "new name for " + (renameTarget ? renameTarget.label : "")
    : "10m tea, 15:00 dentist"

  function reset() {
    root.step = "minutes"
    root.when = ""
    root.filterText = ""
    root.renameTarget = null
    root.cancelArmedUnit = ""
  }

  function open() {
    root.opened = true
    root.reset()
    root.selectedIndex = 0
    root.pomoDraft = ({})
    TimerState.reload()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function close() { root.opened = false }

  function run(argv) {
    Quickshell.execDetached(argv)
    TimerState.reload()
  }

  function remindAt(when, name) {
    run([root.reminderScript].concat(ReminderFlowModel.reminderArgs(when, name, new Date())))
  }

  function ask(step) {
    root.step = step
    root.filterText = ""
    keyCatcher.forceActiveFocus()
  }

  function askName(when) {
    root.when = String(when)
    root.ask("name")
  }

  function askRename(reminder) {
    root.renameTarget = reminder
    root.ask("rename")
  }

  function submit() {
    if (root.step === "minutes") {
      if (!root.filterText.trim()) return
      let entry = ReminderFlowModel.parseEntry(root.filterText)
      if (!entry) {
        Util.actionNotify("", "Invalid reminder", ReminderFlowModel.WHEN_HINT)
        return
      }
      if (entry.name) {
        root.remindAt(entry.when, entry.name)
        root.reset()
      } else {
        root.askName(entry.when)
      }
      return
    }

    if (root.step === "rename") {
      if (root.renameTarget) run([root.reminderScript, "rename", root.renameTarget.unit, "--", root.filterText.trim()])
      root.reset()
      return
    }

    root.remindAt(root.when, root.filterText)
    root.reset()
  }

  property var pomoDraft: ({})
  readonly property var pomoLengths: [
    { key: "focus", label: "Focus", step: 5, unit: "m" },
    { key: "break", label: "Break", step: 1, unit: "m" },
    { key: "long", label: "Long break", step: 5, unit: "m" },
    { key: "cycles", label: "Cycles", step: 1, unit: "" }
  ]
  // the pomodoro_* options' min and max, which pomodoro-config in mod.nu writes into pomodoro.json
  readonly property var pomoBounds: TimerState.pomoConfig.bounds || ({})
  // without a bound in the file: no length below one, and dot set still rejects one past the option's max
  readonly property int pomoFloor: 1

  function pomoBound(key, side, fallback) {
    var bound = Number((root.pomoBounds[key] || {})[side])
    return isFinite(bound) ? bound : fallback
  }

  function pomoMin(key) { return root.pomoBound(key, "min", root.pomoFloor) }
  function pomoMax(key) { return root.pomoBound(key, "max", Infinity) }

  function pomoValue(key) {
    return Number(key in root.pomoDraft ? root.pomoDraft[key] : TimerState.pomoConfig[key])
  }

  function pomoStep(length, direction) {
    var value = root.pomoValue(length.key)
    var next = direction > 0 ? (Math.floor(value / length.step) + 1) * length.step
                             : (Math.ceil(value / length.step) - 1) * length.step
    next = Math.max(root.pomoMin(length.key), Math.min(root.pomoMax(length.key), next))
    if (next === value) return
    root.pomoDraft = Util.mapSet(root.pomoDraft, length.key, next)
    pomoCommit.restart()
  }

  Timer {
    id: pomoCommit
    interval: 700
    onTriggered: TimerState.setPomoConfig(root.pomoDraft)
  }

  Connections {
    target: TimerState
    function onPomoConfigChanged() { if (!pomoCommit.running && !TimerState.pomoSaving) root.pomoDraft = ({}) }
  }

  function selectMove(step) {
    root.selectedIndex = Math.max(0, Math.min(root.reminders.length - 1, root.selectedRow + step))
  }

  // an empty minutes prompt has no use for letters, so they drive the pomodoro and the selected reminder
  function pomoKey(event) {
    if (event.text === " ") root.run([root.pomodoroScript, root.pomo.running ? "toggle" : "start"])
    else if ((event.text === "n" || event.text === "N") && root.pomo.running) root.run([root.pomodoroScript, "skip"])
    else if (event.text === "S" && root.pomo.running) root.run([root.pomodoroScript, "stop"])
    else if ((event.key === Qt.Key_Down || event.text === "j") && root.reminders.length > 0) root.selectMove(1)
    else if ((event.key === Qt.Key_Up || event.text === "k") && root.reminders.length > 0) root.selectMove(-1)
    else if (event.key === Qt.Key_Delete && root.selectedReminder && !event.isAutoRepeat) root.cancelArmedUnit = root.selectedReminder.unit
    else if ((event.text === "r" || event.text === "R") && root.selectedReminder) root.askRename(root.selectedReminder)
    else return false
    return true
  }

  function phaseLabel() {
    if (!pomo.running) return "Ready"
    if (pomo.paused) return "Paused"
    return pomo.phase === "work" ? "Focus" : pomo.phase === "long" ? "Long break" : "Break"
  }

  Binding { target: TimerState; property: "overlayOpen"; value: root.opened }

  OverlayCard {
    open: root.opened
    name: "reminders"
    title: "reminders"
    prompt: true
    query: root.filterText
    placeholder: root.promptText
    hints: root.cancelArmedUnit ? [["Y/ENTER", "cancel"], ["N/ESC", "keep"]]
      : root.step !== "minutes" ? [["ENTER", "set"], ["ESC", root.filterText ? "clear" : "back"]]
      : root.filterText !== "" ? [["0-9", "duration or time"], ["ENTER", "next"], ["ESC", "clear"]]
      : [["0-9", "duration or time"], ["SPACE", !root.pomo.running ? "pomodoro" : root.pomo.paused ? "resume" : "pause"]]
        .concat(root.pomo.running ? [["N", "skip"], ["SHIFT+S", "stop"]] : [])
        .concat(root.reminders.length > 1 ? [["^/v", "select"]] : [])
        .concat(root.reminders.length > 0 ? [["DEL", "cancel"], ["R", "rename"]] : [])
        .concat([["ESC", "close"]])
    cardWidth: Style.space(560)
    cardHeight: flowContent.implicitHeight + chromeHeight
    onDismissed: root.close()

    Item {
      id: keyCatcher
      anchors.fill: parent
      focus: true

      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) {
        const ctrl = (event.modifiers & Qt.ControlModifier) !== 0
        if (root.cancelArmedUnit) {
          const confirmed = event.key === Qt.Key_Y || event.key === Qt.Key_Return || event.key === Qt.Key_Enter
          if (!event.isAutoRepeat && confirmed) root.run([root.reminderScript, "cancel", root.cancelArmedUnit])
          if (!event.isAutoRepeat && event.key !== Qt.Key_Shift) root.cancelArmedUnit = ""
        } else if (event.key === Qt.Key_Escape) {
          if (root.filterText) root.filterText = ""
          else if (root.step !== "minutes") root.reset()
          else root.close()
        } else if (Util.isNext(event.key, event.modifiers)) root.selectMove(1)
        else if (Util.isPrev(event.key, event.modifiers)) root.selectMove(-1)
        else if (ctrl && event.key === Qt.Key_U) root.filterText = ""
        else if (Util.isWordDelete(event.key, event.modifiers)) root.filterText = Util.wordDelete(root.filterText)
        else if (event.key === Qt.Key_Backspace) root.filterText = root.filterText.slice(0, -1)
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.submit()
        else if (root.step === "minutes" && root.filterText === "" && root.pomoKey(event)) {}
        else if (Util.printable(event.text)) {
          if (root.step !== "minutes" || /[0-9]/.test(event.text) || /^[0-9]/.test(root.filterText)) root.filterText += event.text
        } else return
        event.accepted = true
      }
    }

    Column {
      id: flowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      spacing: Style.spacing.xl

      Row {
        id: chips
        width: parent.width
        spacing: Style.spacing.xs
        readonly property var presets: [5, 10, 15, 30, 45, 60]

        Repeater {
          model: chips.presets

          Button {
            variant: "chip"
            required property int modelData
            width: (chips.width - chips.spacing * (chips.presets.length - 1)) / chips.presets.length
            text: modelData + "m"
            onClicked: root.askName(modelData)
          }
        }
      }

      Column {
        width: parent.width
        spacing: Style.spacing.xs

        PanelSectionHeader { text: "Pending" }

        Label {
          visible: root.reminders.length === 0
          text: "> NO REMINDERS"
          dim: true
        }

        Item {
          width: parent.width
          height: pendingList.height
          visible: root.reminders.length > 0

          FadedList {
            id: pendingList
            readonly property int rowPitch: Style.row.list + spacing
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.rightMargin: pendingBar.gutter
            // bounded, so a long pending set scrolls instead of pushing the pomodoro off the clamped card
            height: Math.min(root.reminders.length, root.pendingShownMax) * rowPitch - spacing
            model: root.reminders
            clip: true
            spacing: Style.spacing.xs
            boundsBehavior: Flickable.StopAtBounds
            currentIndex: root.selectedRow
            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)
            ScrollBar.vertical: ListScrollBar { id: pendingBar; list: pendingList }
            fade: pendingFade

            delegate: CursorFill {
              id: reminderRow
              required property var modelData
              required property int index

              hasCursor: index === root.selectedRow
              hovered: rowHover.hovered
              width: ListView.view.width
              height: Style.row.list
              HoverHandler { id: rowHover }

              Label {
                id: reticle
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.xs
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(12)
                text: reminderRow.hasCursor ? ">" : ""
                color: Colors.accentText
                layer.enabled: reminderRow.hasCursor && Style.fx.glow > 0
                layer.effect: Glow {}
              }
              Label {
                id: bell
                anchors.left: reticle.right
                anchors.verticalCenter: parent.verticalCenter
                text: "\u{f009c}" // md-bell_outline
                color: Colors.accentText
                icon: true
                font.pixelSize: Style.font.icon
              }
              Label {
                anchors.left: bell.right
                anchors.leftMargin: Style.spacing.sm
                anchors.right: when.left
                anchors.rightMargin: Style.spacing.sm
                anchors.verticalCenter: parent.verticalCenter
                text: reminderRow.modelData.label || ""
                color: reminderRow.hasCursor ? Colors.menu.selectedText : Colors.menu.text
                elide: Text.ElideRight
              }
              Row {
                id: when
                anchors.right: rename.left
                anchors.rightMargin: Style.spacing.sm
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xs
                Label {
                  text: reminderRow.modelData.unit === root.cancelArmedUnit ? "> CANCEL?" : "in " + (reminderRow.modelData.remaining || "")
                  color: reminderRow.hasCursor ? Colors.menu.selectedText : Colors.menu.text
                }
                Label {
                  text: reminderRow.modelData.atTime || ""
                  dim: true
                  highlighted: reminderRow.hasCursor || rowHover.hovered
                }
              }
              IconButton {
                id: rename
                anchors.right: cancel.left
                anchors.verticalCenter: parent.verticalCenter
                iconText: "\u{f03eb}" // md-pencil
                tooltipText: "Rename reminder"
                onClicked: root.askRename(reminderRow.modelData)
              }
              IconButton {
                id: cancel
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.xs
                anchors.verticalCenter: parent.verticalCenter
                iconText: "\u{f0156}"
                tooltipText: "Cancel reminder"
                onClicked: root.run([root.reminderScript, "cancel", reminderRow.modelData.unit])
              }

              HudFrame { shown: reminderRow.hasCursor }
            }
          }

          ListFade {
            id: pendingFade
            list: pendingList
          }
        }
      }

      Column {
        width: parent.width
        spacing: Style.spacing.sm

        Item {
          width: parent.width
          height: pomoHeader.implicitHeight
          PanelSectionHeader { id: pomoHeader; text: "Pomodoro" }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.xs
            visible: root.pomo.running

            Repeater {
              model: root.pomo.longEvery || 4

              Rectangle {
                required property int index
                readonly property int done: root.pomo.cycle > 0
                  ? (root.pomo.cycle - 1) % (root.pomo.longEvery || 4) + (root.pomo.phase === "work" ? 0 : 1) : 0
                width: Style.space(8)
                height: width
                color: index < done ? Colors.accent : "transparent"
                border.width: Math.max(1, Style.space(1))
                border.color: index < done || (index === done && root.pomo.phase === "work") ? Colors.accent : Colors.menu.text
                opacity: index < done || (index === done && root.pomo.phase === "work") ? 1 : Style.emphasis.faint
              }
            }
          }
        }

        Item {
          width: parent.width
          height: Math.max(pomoTime.implicitHeight + pomoPhase.implicitHeight, pomoButtons.implicitHeight)
          visible: root.pomo.running

          Label {
            id: pomoTime
            anchors.left: parent.left
            anchors.top: parent.top
            text: root.pomo.remaining || "0:00"
            color: Colors.menu.text
            font.pixelSize: Style.font.display
            font.bold: true
            style: Style.fx.glow > 0 ? Text.Outline : Text.Normal
            styleColor: Util.alpha(Colors.accent, 0.35)
          }

          Label {
            id: pomoPhase
            anchors.left: parent.left
            anchors.top: pomoTime.bottom
            text: root.phaseLabel() + (root.pomo.cycle > 0 ? " :: pomodoro " + root.pomo.cycle : "")
            color: root.pomo.paused ? Colors.menu.text : Colors.accentText
          }

          Row {
            id: pomoButtons
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.xs

            IconButton {
              iconText: root.pomo.paused ? "\u{f040a}" : "\u{f03e4}"
              tooltipText: root.pomo.paused ? "Resume" : "Pause"
              fontSize: Style.font.heading
              onClicked: root.run([root.pomodoroScript, "toggle"])
            }

            IconButton {
              iconText: "\u{f04ad}"
              tooltipText: "Skip to next phase"
              fontSize: Style.font.heading
              onClicked: root.run([root.pomodoroScript, "skip"])
            }

            IconButton {
              iconText: "\u{f04db}"
              tooltipText: "Stop"
              fontSize: Style.font.heading
              onClicked: root.run([root.pomodoroScript, "stop"])
            }
          }
        }

        BarGauge {
          width: parent.width
          height: Math.max(4, Style.space(4))
          visible: root.pomo.running
          segments: 32
          value: root.pomo.totalSeconds > 0
            ? Math.max(0, Math.min(1, 1 - root.pomo.remainingSeconds / root.pomo.totalSeconds)) : 0
          color: root.pomo.paused ? Colors.menu.text : Colors.accent
        }

        PanelRow {
          width: parent.width
          visible: !root.pomo.running
          glyph: "\u{f040a}"
          label: "Start focus :: " + root.pomoValue("focus") + "m"
          filled: true
          onActivated: root.run([root.pomodoroScript, "start"])
        }

        Row {
          id: lengths
          width: parent.width
          // wider than a stepper's own -/value/+ gaps, so a + never reads as paired with the next stepper's -
          spacing: Style.spacing.xl

          Repeater {
            model: root.pomoLengths

            Column {
              id: length
              required property var modelData
              width: (lengths.width - lengths.spacing * (root.pomoLengths.length - 1)) / root.pomoLengths.length
              spacing: Style.spacing.xxs

              Label {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: length.modelData.label
                dim: true
                caption: true
                elide: Text.ElideRight
              }

              Item {
                width: parent.width
                height: Math.max(less.height, amount.implicitHeight)

                IconButton {
                  id: less
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "\u{f0374}" // md-minus
                  tooltipText: "Shorter"
                  enabled: root.pomoValue(length.modelData.key) > root.pomoMin(length.modelData.key)
                  onClicked: root.pomoStep(length.modelData, -1)
                }

                Label {
                  id: amount
                  anchors.centerIn: parent
                  text: root.pomoValue(length.modelData.key) + length.modelData.unit
                  color: Colors.menu.text
                }

                IconButton {
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "\u{f0415}" // md-plus
                  tooltipText: "Longer"
                  enabled: root.pomoValue(length.modelData.key) < root.pomoMax(length.modelData.key)
                  onClicked: root.pomoStep(length.modelData, 1)
                }
              }
            }
          }
        }
      }
    }
  }
}
