pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
  id: root

  // beside, not under, a dir of its own: a watch whose parent is missing at start never sees the file appear
  readonly property string pomoPath: Paths.runtimeDir + "/quickshell-pomodoro.json"
  readonly property string reminderIndexPath: Paths.runtimeDir + "/quickshell-reminders.json"
  readonly property string pomoConfigPath: Paths.shellDir + "/pomodoro.json"

  readonly property string pomoScript: Paths.script("pomodoro.nu")

  // fallback only; link always writes pomodoro.json from the pomodoro_* options in mod.nu, desktop.test.nu holds
  // this copy to their defaults
  readonly property var pomoConfigDefault: ({ focus: 25, break: 5, long: 15, cycles: 4 })
  property var pomoConfig: pomoConfigDefault

  property bool overlayOpen: false

  property var pomoState: ({})
  property var reminderList: []

  property double nowSec: Math.floor(Date.now() / 1000)

  function reload() {
    reloadTimer.restart()
    console.assert(reloadTimer.running, "reload: no reload is due")
  }
  function tick() {
    root.nowSec = Math.floor(Date.now() / 1000)
    console.assert(root.nowSec * 1000 <= Date.now(), "tick: the countdowns run ahead of the clock", root.nowSec)
  }

  property var pomoSetQueued: ({})
  readonly property bool pomoSaving: pomoSetProc.running

  function setPomoConfig(changes) {
    console.assert(Util.isPlainObject(changes), "setPomoConfig: takes the changed lengths by name, not", changes)
    console.assert(Object.keys(changes).every(key => key in root.pomoConfigDefault),
      "setPomoConfig: no pomodoro length", Object.keys(changes))
    root.pomoSetQueued = Object.assign({}, root.pomoSetQueued, changes)
    if (!pomoSetProc.running) pomoSetNext()
  }

  function pomoSetNext() {
    console.assert(!pomoSetProc.running, "pomoSetNext: the last set still runs")
    var argv = [root.pomoScript, "set"]
    for (const key in root.pomoSetQueued) argv.push(key, String(root.pomoSetQueued[key]))
    root.pomoSetQueued = ({})
    console.assert(argv.length % 2 === 0, "pomoSetNext: a length without its value", argv)
    if (argv.length === 2) return false
    pomoSetProc.command = argv
    pomoSetProc.running = true
    console.assert(Object.keys(root.pomoSetQueued).length === 0, "pomoSetNext: a length would be set twice")

    return true
  }

  function applyPomoConfig(txt) {
    console.assert(typeof txt === "string", "applyPomoConfig: takes the file's text, not", txt)
    root.pomoConfig = Object.assign({}, root.pomoConfigDefault, Util.parseObject(txt))
    console.assert(Object.keys(root.pomoConfigDefault).every(key => root.pomoConfig[key] !== undefined),
      "applyPomoConfig: a length is missing", Object.keys(root.pomoConfig))
  }

  function applyPomo(txt) {
    root.pomoState = Util.parseObject(txt)
    console.assert(!root.pomoState.paused || root.pomoState.running, "applyPomo: paused without running")
    console.assert(root.pomoState.running === undefined || typeof root.pomoState.running === "boolean",
      "applyPomo: running is no boolean but", root.pomoState.running)
    root.tick()
  }

  function applyReminders(txt) {
    root.reminderList = Util.parseObject(txt).reminders || []
    console.assert(Util.isList(root.reminderList), "applyReminders: the reminders are no list", root.reminderList)
    console.assert(Array.from(root.reminderList).every(reminder => !!reminder.unit),
      "applyReminders: a reminder without its unit")
    root.tick()
  }

  function remainingText(seconds) {
    console.assert(typeof seconds === "number", "remainingText: takes seconds, not", seconds)
    var s = Math.max(0, Math.floor(seconds))
    var units = [[86400, "d"], [3600, "h"], [60, "m"], [1, "s"]]
    var i = units.findIndex(function (u) { return s >= u[0] })
    if (i < 0 || i === units.length - 1) return s + "s"
    var big = Math.floor(s / units[i][0]) + units[i][1]
    var rest = Math.floor(s % units[i][0] / units[i + 1][0])

    console.assert(rest * units[i + 1][0] < units[i][0],
      "remainingText: the rest holds one more of the larger unit", seconds)
    console.assert(parseInt(big, 10) > 0, "remainingText: starts with nothing of a unit", seconds, big)
    return rest > 0 ? big + " " + rest + units[i + 1][1] : big
  }

  readonly property bool pomoRunning: !!pomoState.running
  readonly property bool pomoPaused: !!pomoState.paused
  readonly property bool pomoTicking: pomoRunning && !pomoPaused

  readonly property int pomoRemainingSeconds: {
    if (!pomoRunning) return 0
    var left = pomoPaused ? Number(pomoState.remaining || 0) : Number(pomoState.endsAt || 0) - nowSec
    return Math.max(0, Math.floor(left))
  }

  readonly property int pomoTotalSeconds: {
    if (!pomoRunning) return 0
    var mins = pomoState.phase === "work" ? Number(pomoState.work || 0)
             : pomoState.phase === "long" ? Number(pomoState.long || 0) : Number(pomoState["break"] || 0)
    return mins * 60
  }

  readonly property string pomoPhaseLabel: pomoState.phase === "work" ? "Focus"
    : pomoState.phase === "long" ? "Long break" : "Break"

  readonly property var pomo: ({
    running: pomoRunning,
    paused: pomoPaused,
    phase: String(pomoState.phase || "idle"),
    remaining: pomoRunning ? Util.clock(pomoRemainingSeconds) : "",
    remainingSeconds: pomoRemainingSeconds,
    totalSeconds: pomoTotalSeconds,
    cycle: Number(pomoState.cycle || 0),
    longEvery: Number(pomoRunning && pomoState.cycles ? pomoState.cycles : pomoConfig.cycles),
    defaultWork: Number(pomoConfig.focus)
  })

  readonly property var reminders: {
    var out = []
    var list = reminderList || []

    for (let i = 0; i < list.length; i++) {
      let at = Number(list[i].at || 0)
      if (at <= nowSec) continue
      // key: a ScriptModel's objectProp, so a tick keeps the delegates; a rename or rearm still makes a new row
      out.push({
        key: list[i].unit + "\n" + at + "\n" + list[i].label, unit: list[i].unit, label: list[i].label, at: at,
        atTime: list[i].atTime, remaining: remainingText(at - nowSec)
      })
    }

    return out
  }

  readonly property int reminderCount: reminders.length

  // remainingText shows seconds only below this; a reminder further out needs a tick a minute, not a second
  readonly property int secondsShownBelowS: 3600

  readonly property real soonestReminderS: {
    var soonest = Infinity

    for (const reminder of reminderList || []) {
      const left = Number(reminder.at || 0) - nowSec
      if (left > 0) soonest = Math.min(soonest, left)
    }

    return soonest
  }

  // the switch to second ticks looks one minute tick ahead, since nowSec only moves when this timer fires
  Timer {
    interval: root.overlayOpen || root.pomoTicking || root.soonestReminderS - 60 < root.secondsShownBelowS ? 1000 : 60000
    // a fired reminder may linger in the index: only a future one keeps the clock going
    running: root.overlayOpen || root.pomoTicking || root.soonestReminderS < Infinity
    repeat: true
    triggeredOnStart: true
    onTriggered: root.tick()
  }

  Timer { id: reloadTimer; interval: 250; onTriggered: { pomoFile.reload(); reminderFile.reload() } }

  WatchedFile {
    id: pomoFile
    path: root.pomoPath
    onLoaded: root.applyPomo(text())
    onLoadFailed: root.pomoState = ({})
  }

  Process {
    id: pomoSetProc
    onExited: if (!root.pomoSetNext()) pomoConfigFile.reload()
  }

  WatchedFile {
    id: pomoConfigFile
    path: root.pomoConfigPath
    onLoaded: root.applyPomoConfig(text())
    onLoadFailed: root.applyPomoConfig("")
  }

  WatchedFile {
    id: reminderFile
    path: root.reminderIndexPath
    onLoaded: root.applyReminders(text())
    onLoadFailed: root.reminderList = []
  }
}
