pragma ComponentBehavior: Bound
import Quickshell
import QtQuick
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
  readonly property int pomoLongEvery: pomo.longEvery || 4
  readonly property var reminders: TimerState.reminders
  // clamped, so a fired or cancelled last row leaves the new last one selected
  readonly property int selectedRow: Math.min(selectedIndex, reminders.length - 1)
  readonly property var selectedReminder: selectedRow >= 0 ? reminders[selectedRow] : null
  readonly property int pendingShownMax: 6
  // the pending reminder DEL or its cancel button armed, its unit the target: Y/ENTER or a second click cancels it
  ConfirmArm {
    id: cancelArm
    onConfirmed: function(unit) {
      console.assert(!!unit, "cancelArm: a cancel of no reminder")
      root.run([root.reminderScript, "cancel", unit])
    }
  }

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
    cancelArm.disarm()
    console.assert(!cancelArm.armed, "reset: a cancel is armed on a fresh prompt", root.selectedRow)
  }

  function open() {
    root.opened = true
    root.reset()
    root.selectedIndex = 0
    root.pomoDraft = ({})
    TimerState.reload()
    Qt.callLater(panel.focusKeys)
    console.assert(root.step === "minutes", "open: the prompt opens on an old step", root.step)
    console.assert(root.selectedRow <= 0, "open: the cursor is on an old row", root.selectedRow)
  }

  function close() { root.opened = false }

  function run(argv) {
    console.assert(argv[0].charAt(0) === "/", "run: the script is not absolute", argv[0])
    console.assert(argv.every(arg => typeof arg === "string"), "run: an argument that is no text", argv.length)
    Quickshell.execDetached(argv)
    TimerState.reload()
  }

  function remindAt(when, name) {
    const args = ReminderFlowModel.reminderArgs(when, name, new Date())
    console.assert(args.length > 0, "remindAt: neither a duration nor a time", when)
    run([root.reminderScript].concat(args))
  }

  function ask(step) {
    console.assert(["minutes", "name", "rename"].includes(step), "ask: no such step", step)
    console.assert(step !== "name" || root.when !== "", "ask: a name is asked for no time")
    console.assert(step !== "rename" || root.renameTarget !== null, "ask: a new name is asked for no reminder")
    root.step = step
    root.filterText = ""
    panel.focusKeys()
  }

  function askName(when) {
    console.assert(ReminderFlowModel.whenArgs(when, new Date()).length > 0, "askName: neither a duration nor a time", when)
    root.when = String(when)
    root.ask("name")
  }

  function askRename(reminder) {
    console.assert(!!reminder.unit, "askRename: a reminder without its unit", reminder.label)
    root.renameTarget = reminder
    root.ask("rename")
  }

  function submit() {
    console.assert(root.renameTarget === null || root.step === "rename", "submit: an abandoned rename is still held", root.step)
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
    console.assert(root.step === "minutes", "submit: the prompt stays on a finished step", root.step)
    console.assert(root.when === "", "submit: the last time is kept for the next reminder", root.when)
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
    console.assert(side === "min" || side === "max", "pomoBound: no such side", side)
    console.assert(isFinite(fallback) || side === "max", "pomoBound: a length without a floor", key)
    var bound = Number((root.pomoBounds[key] || {})[side])
    return isFinite(bound) ? bound : fallback
  }

  function pomoMin(key) {
    const floor = root.pomoBound(key, "min", root.pomoFloor)
    console.assert(floor > 0, "pomoMin: a length of nothing is allowed", key)
    return floor
  }
  function pomoMax(key) {
    const ceiling = root.pomoBound(key, "max", Infinity)
    console.assert(ceiling >= 1, "pomoMax: no length fits", key)
    return ceiling
  }

  function pomoValue(key) {
    console.assert(root.pomoLengths.some(length => length.key === key), "pomoValue: no pomodoro setting", key)
    return Number(key in root.pomoDraft ? root.pomoDraft[key] : TimerState.pomoConfig[key])
  }

  function pomoStep(length, direction) {
    console.assert(Math.abs(direction) === 1, "pomoStep: more than one step a press", direction)
    console.assert(length.step > 0, "pomoStep: a step that goes nowhere", length.key)
    console.assert(root.pomoMin(length.key) <= root.pomoMax(length.key), "pomoStep: the bounds exclude every value", length.key)
    var value = root.pomoValue(length.key)
    var next = direction > 0 ? (Math.floor(value / length.step) + 1) * length.step
                             : (Math.ceil(value / length.step) - 1) * length.step
    next = Math.max(root.pomoMin(length.key), Math.min(root.pomoMax(length.key), next))
    console.assert(Number.isInteger(next), "pomoStep: a length in parts of a minute", next)
    console.assert(next % length.step === 0 || next === root.pomoMin(length.key) || next === root.pomoMax(length.key),
      "pomoStep: a length off its grid", next)
    if (next === value) return
    root.pomoDraft = Util.mapSet(root.pomoDraft, length.key, next)
    pomoCommit.restart()
    console.assert(root.pomoValue(length.key) === next, "pomoStep: the changed length is not the one shown", next)
    console.assert(pomoCommit.running, "pomoStep: the changed length is never saved", length.key)
  }

  Timer {
    id: pomoCommit
    interval: 700
    onTriggered: TimerState.setPomoConfig(root.pomoDraft)
  }

  Connections {
    target: TimerState
    function onPomoConfigChanged() {
      console.assert(Util.isPlainObject(TimerState.pomoConfig), "onPomoConfigChanged: the pomodoro settings are no record")
      if (!pomoCommit.running && !TimerState.pomoSaving) root.pomoDraft = ({})
    }
  }

  function selectMove(step) {
    console.assert(Math.abs(step) === 1, "selectMove: more than one row a key", step)
    const before = root.selectedRow
    root.selectedIndex = Math.max(0, Math.min(root.reminders.length - 1, root.selectedRow + step))
    console.assert(root.selectedIndex >= 0, "selectMove: before the first reminder", root.selectedIndex)
    console.assert(root.selectedReminder !== null || root.reminders.length === 0, "selectMove: the cursor is on no reminder", root.selectedIndex)
    console.assert(Math.abs(root.selectedIndex - before) <= 1, "selectMove: the cursor jumped", root.selectedIndex)
  }

  // an empty minutes prompt has no use for letters, so they drive the pomodoro and the selected reminder
  function pomoKey(event) {
    console.assert(root.step === "minutes", "pomoKey: a name's letter drives the pomodoro", root.step)
    console.assert(root.filterText === "", "pomoKey: a typed letter drives the pomodoro", root.filterText.length)
    console.assert(!cancelArm.armed, "pomoKey: the armed cancel does not get its answer")
    if (event.text === " ") root.run([root.pomodoroScript, root.pomo.running ? "toggle" : "start"])
    else if ((event.text === "n" || event.text === "N") && root.pomo.running) root.run([root.pomodoroScript, "skip"])
    else if (event.text === "S" && root.pomo.running) root.run([root.pomodoroScript, "stop"])
    else if ((event.key === Qt.Key_Down || event.text === "j") && root.reminders.length > 0) root.selectMove(1)
    else if ((event.key === Qt.Key_Up || event.text === "k") && root.reminders.length > 0) root.selectMove(-1)
    else if (event.key === Qt.Key_Delete && root.selectedReminder && !event.isAutoRepeat) cancelArm.arm(root.selectedReminder.unit)
    else if ((event.text === "r" || event.text === "R") && root.selectedReminder) root.askRename(root.selectedReminder)
    else return false
    return true
  }

  function phaseLabel() {
    if (!pomo.running) return "ready"
    if (pomo.paused) return "paused"
    console.assert(["work", "break", "long"].includes(pomo.phase), "phaseLabel: a running pomodoro in no phase", pomo.phase)
    return pomo.phase === "work" ? "focus" : pomo.phase === "long" ? "long break" : "break"
  }

  Binding { target: TimerState; property: "overlayOpen"; value: root.opened }

  OverlayCard {
    id: panel
    open: root.opened
    name: "reminders"
    title: "reminders"
    prompt: true
    query: root.filterText
    placeholder: root.promptText
    hints: cancelArm.armed ? [["Y/ENTER", "cancel"], ["N/ESC", "keep"]]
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

    onKeyPressed: function(event) {
      const ctrl = (event.modifiers & Qt.ControlModifier) !== 0
      if (cancelArm.armed) cancelArm.answer(event)
      else if (event.key === Qt.Key_Escape) {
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
            upper: false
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
            anchors.rightMargin: gutter
            // bounded, so a long pending set scrolls instead of pushing the pomodoro off the clamped card
            height: Math.min(root.reminders.length, root.pendingShownMax) * rowPitch - spacing
            model: root.reminders
            currentIndex: root.selectedRow
            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

            delegate: CursorFill {
              id: reminderRow
              required property var modelData
              required property int index

              hasCursor: index === root.selectedRow
              hovered: rowHover.hovered
              width: ListView.view.width
              height: Style.row.list
              HoverHandler { id: rowHover }

              CursorMark {
                id: reticle
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.xs
                anchors.verticalCenter: parent.verticalCenter
                shown: reminderRow.hasCursor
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
                  readonly property bool armed: cancelArm.armed && reminderRow.modelData.unit === cancelArm.target
                  text: armed ? "> CANCEL?" : "in " + (reminderRow.modelData.remaining || "")
                  color: armed ? Colors.textOnRow(Colors.warnText, true) : reminderRow.hasCursor ? Colors.menu.selectedText : Colors.menu.text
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
                onClicked: {
                  root.selectedIndex = reminderRow.index
                  cancelArm.press(false, reminderRow.modelData.unit)
                }
              }

              HudFrame { shown: reminderRow.hasCursor }
            }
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
              model: root.pomoLongEvery

              Rectangle {
                required property int index
                readonly property int done: root.pomo.cycle > 0
                  ? (root.pomo.cycle - 1) % root.pomoLongEvery + (root.pomo.phase === "work" ? 0 : 1) : 0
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
            styleColor: Util.alpha(Style.fx.glowColor, Style.fx.glowOutlineAlpha)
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
          label: "Start focus"
          trailing: root.pomoValue("focus") + "m"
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
                font.capitalization: Font.AllUppercase
                font.letterSpacing: Style.labelTracking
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
