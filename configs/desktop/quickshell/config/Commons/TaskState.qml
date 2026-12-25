pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
  id: root

  // the open panel polls; closed, the db watch brings changes and a rare export catches a passing wait: or a recurrence
  readonly property int refreshMs: 3 * 60 * 1000
  readonly property int refreshClosedMs: 30 * 60 * 1000
  readonly property int dueSoonMs: 15 * 60 * 1000
  // d.m.y: a typed or prefilled date reads 20.11.26; ISO (with a time) and named dates parse whatever it is
  readonly property var taskArgv: ["task", "rc.verbose=nothing", "rc.confirmation=off", "rc.recurrence.confirmation=off",
    "rc.dateformat=d.m.y"]
  readonly property string notifiedPath: Paths.state + "/task-due-notified.json"
  readonly property string glyph: "\u{f0756}" // md-format-list-checks
  readonly property int msPerMinute: 60 * 1000
  readonly property int msPerHour: 60 * msPerMinute
  readonly property int msPerDay: 24 * msPerHour
  // a sync or another task process holds the db: one retry after this
  readonly property int lockRetryMs: 2000
  // a change from outside the shell lands in the db file; its burst of writes is one refresh
  readonly property int dbSettleMs: 500
  readonly property string dbPath: Paths.envDir("TASKDATA", Paths.home + "/.task") + "/taskchampion.sqlite3"

  property bool panelOpen: false

  property var tasks: []
  property var exported: []
  property bool loaded: false
  // a failed change stays shown until the next one succeeds or the panel closes
  property string actionError: ""
  property string exportError: ""
  readonly property string errorText: actionError || exportError
  // changes undo can still revert, newest last: {uuid, desc, op}; lastAction is the one the next undo takes
  property var undoStack: []
  readonly property int undoCountMax: 20
  readonly property var lastAction: undoStack.length > 0 ? undoStack[undoStack.length - 1] : null
  property var mutateItem: null

  // add and modify hand their text back, so the panel can put it into the input again
  signal inputFailed(string op, string uuid, string text)
  readonly property int pendingCount: tasks.length

  readonly property int overdueCount: {
    var n = 0
    for (let i = 0; i < tasks.length; i++) if (tasks[i].overdue) n++
    return n
  }

  property var notified: ({})
  property bool notifiedReady: false
  property ProcessQueue mutateQueue: ProcessQueue {
    onRunItem: function (item) { root.mutateItem = item; mutateProc.command = item.argv; mutateProc.running = true }
  }
  property var tracked: ({})

  function twDate(value) {
    console.assert(value === null || typeof value !== "object", "twDate: takes taskwarrior's text, not a date", value)
    var m = String(value || "").match(/^(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z$/)
    if (!m) return null
    const date = new Date(Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +m[6]))
    console.assert(!isNaN(date.getTime()), "twDate: no date", value)
    return date
  }

  // a bare day as dd.mm.yy (rc.dateformat), with a time as ISO: the one timed form taskwarrior reads beside d.m.y
  function cmdDate(value) {
    var d = twDate(value)
    if (!d) return ""
    const text = Qt.formatDateTime(d, d.getHours() === 0 && d.getMinutes() === 0 ? "dd.MM.yy" : "yyyy-MM-ddTHH:mm")
    console.assert(text !== "", "cmdDate: a date without its text", value)
    console.assert(!text.includes(" "), "cmdDate: reads as two words of a command", text)
    console.assert(/^\d/.test(text), "cmdDate: no date taskwarrior reads", text)
    return text
  }

  readonly property var editFields: ["project", "priority", "due", "scheduled", "wait", "until", "recur"]
  // set from the edit line though the line does not show them
  readonly property var editFieldsExtra: ["depends"]

  // The task as the command that would create it: what the edit line starts from.
  function commandText(task) {
    if (!task) return ""
    console.assert(Object.keys(task.fields || {}).every(key => root.editFields.includes(key)),
      "commandText: drops a field of", task.uuid)
    console.assert(typeof task.desc === "string", "commandText: takes a task of buildTasks, not", task)
    console.assert(Util.isList(task.tags), "commandText: a task without its tags", task.uuid)
    var out = [task.desc]

    for (let i = 0; i < root.editFields.length; i++) {
      let key = root.editFields[i]
      if (task.fields && task.fields[key]) out.push(key + ":" + task.fields[key])
    }

    for (let i = 0; i < task.tags.length; i++) out.push("+" + task.tags[i])

    const line = out.join(" ")
    console.assert(line.startsWith(task.desc), "commandText: the description moved from the front", line)
    return line
  }

  // A word of the edit line's tail: a field (its key a prefix of an editFields or editFieldsExtra key) or a +tag/-tag.
  function editToken(w) {
    console.assert(w.length > 0, "editToken: an empty word")
    console.assert(!/\s/.test(w), "editToken: takes one word, not", w)
    if (w.length > 1 && (w.charAt(0) === "+" || w.charAt(0) === "-")) return true
    var attr = w.match(/^([a-z]+):/)
    return !!attr && root.editFields.concat(root.editFieldsExtra).some(function (f) { return f.indexOf(attr[1]) === 0 })
  }

  // only what changed; the description stays one description: argument so its words stay as written
  function editArgs(task, text) {
    var list = root.words(text)
    var desc = root.words(task.desc)
    var floor = desc.length <= list.length && desc.every(function (w, i) { return list[i] === w }) ? desc.length : 0
    var end = list.length
    while (end > floor && root.editToken(list[end - 1])) end--
    console.assert(end >= floor, "editArgs: the description's own words read as fields", end, floor)
    console.assert(floor === 0 || floor === desc.length, "editArgs: part of the description counts as kept", floor)
    console.assert(list.slice(end).every(w => root.editToken(w)),
      "editArgs: a word of the description reads as a field", text)
    var set = {}, tags = {}, untag = []

    for (let i = end; i < list.length; i++) {
      let w = list[i]
      if (w.charAt(0) === "+") tags[w.slice(1)] = true
      else if (w.charAt(0) === "-") untag.push(w)
      else set[w.match(/^([a-z]+):/)[1]] = w
    }

    var args = []
    var bare = list.slice(0, end).join(" ")
    if (bare !== "" && bare !== desc.join(" ")) args.push("description:" + bare)

    for (let key in set) {
      let full = root.editFields.find(function (f) { return f.indexOf(key) === 0 }) || key
      if (set[key] !== key + ":" + ((task.fields || {})[full] || "")) args.push(set[key])
    }

    for (let i = 0; i < root.editFields.length; i++) {
      let key = root.editFields[i]
      let given = Object.keys(set).some(function (k) { return key.indexOf(k) === 0 })
      if (!given && task.fields && task.fields[key]) args.push(key + ":")
    }

    for (let t in tags) if (task.tags.indexOf(t) < 0) args.push("+" + t)
    for (let i = 0; i < task.tags.length; i++) if (!tags[task.tags[i]]) args.push("-" + task.tags[i])

    console.assert(args.every(arg => arg.length > 1), "editArgs: an empty change", args)
    return args.concat(untag)
  }

  function dueText(value) {
    var d = twDate(value)
    if (!d) return ""
    var diff = d.getTime() - Date.now()
    if (diff < 0) return "overdue"
    var days = Math.floor(diff / root.msPerDay)
    if (days >= 1) return "in " + days + "d"
    var hours = Math.floor(diff / root.msPerHour)
    if (hours >= 1) return "in " + hours + "h"

    return "in " + Math.max(1, Math.floor(diff / root.msPerMinute)) + "m"
  }

  function dayText(d) {
    console.assert(!!d, "dayText: no date")
    console.assert(!isNaN(d.getTime()), "dayText: no valid date")
    var now = new Date()
    if (d.toDateString() === now.toDateString()) return Qt.formatDateTime(d, Util.timeFormat)
    return Qt.formatDateTime(d, d.getTime() - now.getTime() < 6 * root.msPerDay ? "ddd" : "MMM d")
  }

  // until: the date the task expires and is deleted, shown as "until <day>"
  function untilText(value) {
    var d = twDate(value)
    const text = d ? "until " + root.dayText(d) : ""
    console.assert(text !== "until ", "untilText: no day after until", value)
    return text
  }

  // when a not-yet-ready task is scheduled, with its time past today when it has one; empty once ready
  function scheduledText(value) {
    var d = twDate(value)
    if (!d || d.getTime() <= Date.now()) return ""
    var timed = d.toDateString() !== new Date().toDateString() && (d.getHours() !== 0 || d.getMinutes() !== 0)
    const text = "@" + root.dayText(d) + (timed ? " " + Qt.formatDateTime(d, Util.timeFormat) : "")
    console.assert(text.length > 1, "scheduledText: no day after the @", value)
    return text
  }

  // timew sorts exported tags, so the description is the join key; `:day` returns intervals whole: clip at midnight
  function buildTracked(data) {
    var list = (data && data.length) ? Array.prototype.slice.call(data) : []
    var byTag = {}
    var closed = 0
    var openMs = 0
    var dayStartMs = new Date().setHours(0, 0, 0, 0)

    for (let i = 0; i < list.length; i++) {
      let iv = list[i]
      let start = twDate(iv.start)
      if (!start) continue
      let startMs = Math.max(start.getTime(), dayStartMs)
      if (!iv.end) { openMs = startMs; continue }
      let end = twDate(iv.end)
      if (!end) continue
      let secs = Math.max(0, (end.getTime() - startMs) / 1000)
      closed += secs
      let tags = iv.tags || []
      for (let j = 0; j < tags.length; j++) byTag[tags[j]] = (byTag[tags[j]] || 0) + secs
    }

    console.assert(closed >= 0, "buildTracked: less than nothing tracked", closed)
    root.openTags = list.length > 0 && !list[list.length - 1].end ? Array.prototype.slice.call(list[list.length - 1].tags || []) : []
    root.openStartMs = openMs
    root.closedSeconds = closed
    console.assert(root.openStartMs === 0 || root.openStartMs >= dayStartMs,
      "buildTracked: counts from before midnight", root.openStartMs)

    return byTag
  }

  property var openTags: []
  property real openStartMs: 0
  property real closedSeconds: 0

  function openSeconds() {
    console.assert(root.openStartMs === 0 || root.openStartMs > 1e12,
      "openSeconds: seconds in the milliseconds' place", root.openStartMs)
    return root.openStartMs > 0 ? Math.max(0, (root.nowTick - root.openStartMs) / 1000) : 0
  }

  function trackedText(desc) {
    console.assert(typeof desc === "string", "trackedText: takes a description, not", desc)
    console.assert(!(root.tracked[desc] < 0), "trackedText: less than nothing tracked", desc)
    var open = root.openTags.indexOf(desc) >= 0 ? root.openSeconds() : 0
    return root.durationText((root.tracked[desc] || 0) + open)
  }

  function durationText(secs) {
    console.assert(isFinite(secs), "durationText: no duration", secs)
    if (secs < 60) return ""
    var h = Math.floor(secs / 3600)
    var m = Math.floor((secs % 3600) / 60)
    console.assert(h * 3600 + m * 60 <= secs, "durationText: rounded up", secs)
    return (h > 0 ? h + "h" : "") + m + "m"
  }

  property real nowTick: Date.now()

  // the clock behind the elapsed and tracked texts: only the panel and a running task (the agenda's row) show one
  Timer {
    interval: 30000
    running: root.panelOpen || root.activeTask !== null
    repeat: true
    triggeredOnStart: true
    onTriggered: root.nowTick = Date.now()
  }

  readonly property var activeTask: {
    for (let i = 0; i < root.tasks.length; i++) if (root.tasks[i].active) return root.tasks[i]
    return null
  }

  function activeElapsedText() {
    var t = root.activeTask
    if (!t || !t.startMs) return ""
    console.assert(t.active, "activeElapsedText: the task does not run", t.uuid)
    return root.durationText(Math.max(0, (root.nowTick - t.startMs) / 1000))
  }

  readonly property int trackedTotalSeconds: root.closedSeconds + root.openSeconds()

  function totalTrackedText() {
    console.assert(root.trackedTotalSeconds >= root.closedSeconds,
      "totalTrackedText: less than what is closed", root.trackedTotalSeconds)
    return root.durationText(root.trackedTotalSeconds)
  }

  function buildTasks(data) {
    var list = (data && data.length) ? Array.prototype.slice.call(data) : []
    var out = []

    for (let i = 0; i < list.length; i++) {
      let t = list[i]
      if (!t || !t.uuid) continue
      let d = t.due ? twDate(t.due) : null
      let s = t.start ? twDate(t.start) : null
      let tags = (t.tags && t.tags.length) ? Array.prototype.slice.call(t.tags).map(String) : []
      out.push({
        uuid: String(t.uuid),
        desc: String(t.description || ""),
        project: String(t.project || ""),
        priority: String(t.priority || ""),
        tags: tags,
        dueRaw: String(t.due || ""),
        dueMs: d ? d.getTime() : Infinity,
        due: dueText(t.due),
        scheduled: scheduledText(t.scheduled),
        until: untilText(t.until),
        // the values the edit line writes back as a command, dates in cmdDate form
        fields: {
          project: String(t.project || ""), priority: String(t.priority || ""), due: cmdDate(t.due),
          scheduled: cmdDate(t.scheduled), wait: cmdDate(t.wait), until: cmdDate(t.until), recur: String(t.recur || "")
        },
        recur: String(t.recur || ""),
        blocked: !!(t.depends && t.depends.length),
        overdue: !!d && d.getTime() < Date.now(),
        active: !!t.start,
        startMs: s ? s.getTime() : 0,
        urgency: Number(t.urgency) || 0
      })
    }

    // overdue first, then urgency: it already weighs due proximity, priority and the tag coefficients, like task next
    out.sort(function (a, b) {
      if (a.overdue !== b.overdue) return a.overdue ? -1 : 1
      return b.urgency - a.urgency
    })

    console.assert(out.length <= list.length, "buildTasks: more tasks than were exported", out.length, list.length)
    console.assert(out.every(t => !t.overdue || t.dueMs < Infinity), "buildTasks: a task is overdue without a due date")
    console.assert(out.every((t, i) => i === 0 || !t.overdue || out[i - 1].overdue),
      "buildTasks: an overdue task below one that is not")
    return out
  }

  function refresh() {
    console.assert(exportProc.command.includes("status:pending"), "refresh: would take closed tasks for open ones")
    exportProc.run()
  }

  // item: {op, uuid, desc, text}; op is the task verb, except "undo"
  function run(args, item) {
    console.assert(args.length > 0, "run: no words")
    console.assert(args.every(arg => typeof arg === "string"), "run: a word that is no text", args)
    console.assert(!item || typeof item.op === "string", "run: a change without its verb", args)
    root.mutateQueue.enqueue(Object.assign({ op: "", uuid: "", desc: "", text: "", retried: false }, item || {},
      { argv: root.taskArgv.concat(args) }))
      console.assert(root.mutateQueue.running, "run: the change waits for nothing", args)
  }

  function words(text) {
    const list = String(text || "").trim().split(/\s+/).filter(function (w) { return w.length > 0 })
    console.assert(list.join(" ").length <= String(text || "").length, "words: longer than the text it came from", list)
    return list
  }

  function add(text) {
    console.assert(typeof text === "string", "add: takes the typed text, not", text)
    var list = root.withRecurDue(root.words(text), false)
    if (list.length === 0) return
    console.assert(list.length >= root.words(text).length, "add: a typed word went missing", list)
    run(["add"].concat(list), { op: "add", text: text })
  }

  // taskwarrior refuses recur: without a due date; eod, as today's midnight would be overdue at once
  function withRecurDue(list, hasDue) {
    console.assert(Util.isList(list), "withRecurDue: takes words, not", list)
    console.assert(typeof hasDue === "boolean", "withRecurDue: hasDue is no boolean but", hasDue)
    var recurs = list.some(function (w) { return /^recur:\S/.test(w) })
    var due = list.some(function (w) { return /^due:\S/.test(w) })
    const full = recurs && !due && !hasDue ? list.concat(["due:eod"]) : list
    console.assert(full.length <= list.length + 1, "withRecurDue: more than a due date came", full)
    return full
  }

  // the edit line holds the whole task as a command (commandText): what changed is set, what was deleted is cleared
  function modify(task, text) {
    console.assert(typeof text === "string", "modify: takes the typed text, not", text)
    if (!task || root.words(text).length === 0) return
    var list = root.editArgs(task, text)
    if (list.length === 0) return
    list = root.withRecurDue(list, task.dueRaw !== "" && list.indexOf("due:") < 0)
    console.assert(task.uuid !== "", "modify: would change every task")
    run([task.uuid, "modify"].concat(list), { op: "modify", uuid: task.uuid, desc: task.desc, text: text })
  }

  function runVerb(task, op) {
    console.assert(["done", "delete", "start", "stop"].includes(op), "runVerb: no verb of a task", op)
    console.assert(!!task.uuid, "runVerb: would run on every task", op)
    run([task.uuid, op], { op: op, uuid: task.uuid, desc: task.desc })
  }

  // One task tracks at a time: timew start closes the running interval, so the task that owned it stops too.
  function stopOthers(uuid) {
    console.assert(!!uuid, "stopOthers: no task to spare")
    for (let i = 0; i < root.tasks.length; i++) if (root.tasks[i].active && root.tasks[i].uuid !== uuid) run([root.tasks[i].uuid, "stop"])
  }

  function markDone(task) { if (task) runVerb(task, "done") }
  function remove(task) { if (task) runVerb(task, "delete") }

  function toggleActive(task) {
    if (!task) return
    console.assert(typeof task.active === "boolean", "toggleActive: the task does not say whether it runs", task.uuid)
    if (!task.active) root.stopOthers(task.uuid)
    runVerb(task, task.active ? "stop" : "start")
  }

  // done and delete go back to pending by uuid, which a sync in between does not break, unlike task undo
  function undoLast() {
    var last = root.lastAction
    if (!last) return
    root.undoStack = root.undoStack.slice(0, -1)
    console.assert(root.undoStack.indexOf(last) < 0, "undoLast: the change could be undone twice", last.op)
    console.assert(["done", "delete", "start", "stop"].includes(last.op), "undoLast: nothing undoes", last.op)
    if (last.op === "stop") root.stopOthers(last.uuid)
    var args = last.op === "start" ? [last.uuid, "stop"]
      : last.op === "stop" ? [last.uuid, "start"]
      : [last.uuid, "modify", "status:pending"]
    console.assert(args[0] === last.uuid, "undoLast: would undo on another task", args)
    run(args, { op: "undo", uuid: last.uuid, desc: last.desc, undone: last })
  }

  function mutateFinish(item, exitCode, stderr) {
    console.assert(!!item, "mutateFinish: no change")
    console.assert(typeof exitCode === "number", "mutateFinish: no exit code but", exitCode)
    if (exitCode !== 0) {
      root.actionError = String(stderr || "").trim().split("\n")[0] || "task exited " + exitCode
      console.assert(root.actionError !== "", "mutateFinish: a failure without a reason", item.op)
      if (item.op === "add" || item.op === "modify") root.inputFailed(item.op, item.uuid, item.text)
      console.assert(item.op !== "undo" || !!item.undone, "mutateFinish: an undo that does not say of what")
      if (item.op === "undo") root.undoStack = root.undoStack.concat([item.undone]).slice(-root.undoCountMax)
      return
    }

    root.actionError = ""
    if (["done", "delete", "start", "stop"].indexOf(item.op) >= 0)
      root.undoStack = root.undoStack.concat([{ uuid: item.uuid, desc: item.desc, op: item.op }]).slice(-root.undoCountMax)
      console.assert(root.undoStack.length <= root.undoCountMax,
        "mutateFinish: the undo stack outgrew its limit", root.undoStack.length)
  }

  onPanelOpenChanged: if (!panelOpen) root.actionError = ""

  function checkDue() {
    console.assert(Util.isPlainObject(root.notified), "checkDue: what was said is no object", root.notified)
    if (!root.notifiedReady || !root.loaded) return
    var now = Date.now()
    var next = ({})
    var fresh = []

    for (let i = 0; i < root.tasks.length; i++) {
      let t = root.tasks[i]
      if (t.dueMs === Infinity) continue
      let key = t.uuid + "@" + t.dueRaw
      if (root.notified[key]) { next[key] = root.notified[key]; continue }
      if (t.dueMs - now > root.dueSoonMs) continue
      next[key] = now
      fresh.push(t)
    }

    console.assert(fresh.length <= root.tasks.length, "checkDue: more tasks due than there are", fresh.length)
    console.assert(Object.keys(next).length >= fresh.length, "checkDue: a due task would be told again", fresh.length)
    var changed = fresh.length > 0 || Object.keys(next).length !== Object.keys(root.notified).length
    root.notified = next
    if (changed) notifiedFile.setText(JSON.stringify(next) + "\n")
    if (fresh.length === 0) return
    var title = fresh.length === 1 ? (fresh[0].overdue ? "Task overdue" : "Task due " + fresh[0].due) : fresh.length + " tasks due"
    var body = fresh.map(function (t) { return fresh.length === 1 ? t.desc : t.desc + " (" + t.due + ")" }).join("\n")
    // a timer's nag, not an answer to a click: under dnd it waits in history
    Util.actionNotify(root.glyph, title, body, "tasks")
  }

  JsonProcess {
    id: exportProc
    command: root.taskArgv.concat(["rc.json.array=on", "status:pending", "export"])
    intervalMs: root.panelOpen ? root.refreshMs : root.refreshClosedMs
    onParsed: function (data) {
      root.exported = data
      root.tasks = root.buildTasks(data)
      root.loaded = true
      root.exportError = ""
      root.checkDue()
    }
    onFailed: function (error) {
      // keep the last-good list: a transient export failure (a db lock from an overlapping poll) must not blank it
      root.loaded = true
      root.exportError = "task export failed"
    }
  }

  JsonProcess {
    id: timewProc
    command: ["timew", "export", ":day"]
    // tracked time shows in the panel only
    intervalMs: root.panelOpen ? root.refreshMs : 0
    onParsed: function (data) { root.tracked = root.buildTracked(data) }
  }

  CollectedProcess {
    id: mutateProc
    onExited: function (exitCode) { root.mutateEnded(exitCode) }
  }

  function mutateEnded(exitCode) {
    var item = root.mutateItem
    console.assert(!!item, "mutateEnded: a change ended that never began", exitCode)

    if (exitCode !== 0 && !item.retried && /database is locked/.test(String(mutateProc.errText || ""))) {
      console.assert(!lockRetry.running, "mutateEnded: a second retry is due", item.op)
      item.retried = true
      lockRetry.start()
      return
    }

    root.mutateFinish(item, exitCode, mutateProc.errText)
    timewProc.refresh()
    root.mutateQueue.done()
    console.assert(root.mutateItem !== item || !root.mutateQueue.running,
      "mutateEnded: the queue runs on without its next change")
    if (!root.mutateQueue.running) root.refresh()
  }

  Timer {
    interval: root.refreshMs
    running: !root.panelOpen && root.loaded
    repeat: true

    onTriggered: {
      root.tasks = root.buildTasks(root.exported)
      root.checkDue()
    }
  }

  Timer {
    id: lockRetry
    interval: root.lockRetryMs
    onTriggered: mutateProc.running = true
  }

  // watched, never read: the db is binary, only its change matters
  FileView {
    path: root.dbPath
    preload: false
    watchChanges: true
    printErrors: false

    onFileChanged: {
      dbSettle.restart()
      Util.rearmWatch(this)
    }
  }

  Timer {
    id: dbSettle
    interval: root.dbSettleMs
    onTriggered: root.refresh()
  }

  FileView {
    id: notifiedFile
    path: root.notifiedPath
    atomicWrites: true
    printErrors: false

    onLoaded: {
      root.notified = Util.parseObject(text())
      root.notifiedReady = true
      root.checkDue()
    }

    onLoadFailed: {
      root.notified = ({})
      root.notifiedReady = true
      root.checkDue()
    }
  }
}
