pragma ComponentBehavior: Bound
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import QtQuick
import qs.Commons
import qs.Ui
import "../../services"
import "../../services/AppSearch.js" as AppSearch
import "../reminders/ReminderFlowModel.js" as ReminderFlowModel

Item {
  id: root

  property AppLibrary appLibrary: null

  // ":" typed: the clipboard opens in the launcher's place, which its claim closes
  signal clipboardRequested()

  property bool opened: false
  property string filterText: ""
  // the mode prefix openWith started on: ESC clears back to it, then closes
  property string homeText: ""
  property int selectedIndex: 0
  property var rows: []

  readonly property int rowHeight: Style.space(44)
  readonly property int iconSize: Style.space(28)
  // icon files that failed to load once (an Icon= path the package does not ship): their rows keep the glyph
  property var brokenIcons: ({})

  readonly property var prefixes: ({ "=": "calc", ">": "run", "@": "windows", "?": "keys", "+": "task", "!": "remind", "#": "note", "*": "screen" })
  readonly property string mode: prefixes[filterText.charAt(0)] || "apps"
  readonly property string modeQuery: mode === "apps" ? filterText : filterText.substring(1).trim()

  readonly property var modeTitles: ({
    apps: "applications", calc: "calculator", run: "run", windows: "windows",
    keys: "keybinds", task: "new task", remind: "reminder", note: "note", screen: "screen capture"
  })
  readonly property var modePlaceholders: ({
    apps: "search applications", calc: "enter an expression", run: "command to run",
    windows: "search windows", keys: "search keybinds",
    task: "Dino letter project:dino due:fri +uni", remind: "10m tea, 15:00 dentist",
    note: "a thought for " + Paths.tilde(Paths.inbox), screen: "region, window, output, record"
  })
  readonly property var modeHints: ({
    apps: [
      ["ENTER", "open"], ["=", "calc"], [">", "run"], ["@", "windows"],
      [":", "clipboard"], ["?", "keys"], ["+ ! #", "capture"], ["*", "screen"]
    ],
    task: [["ENTER", "add"]],
    remind: [["ENTER", "set"]],
    note: [["ENTER", "save"]],
    calc: [["ENTER", "copy"]],
    run: [["ENTER", "run"], ["SHIFT+ENTER", "in terminal"]],
    windows: [["^/v", "select"], ["ENTER", "focus"]],
    keys: [["^/v", "select"]],
    screen: [["^/v", "select"], ["ENTER", "capture"]]
  })
  // ESC clears back to the home prefix, then closes
  readonly property bool escClears: filterText !== "" && filterText.trim() !== homeText.trim()
  // what an empty list says while nothing is typed
  readonly property var modeEmpty: ({
    apps: "> NO APPS", calc: "> TYPE AN EXPRESSION", run: "> TYPE A COMMAND", windows: "> NO WINDOWS",
    keys: "> NO KEYBINDS", task: "> TYPE A TASK", remind: "> TYPE A REMINDER", note: "> TYPE A NOTE", screen: "> NO MATCH"
  })

  readonly property var modifierBits: [[64, "SUPER"], [4, "CTRL"], [8, "ALT"], [1, "SHIFT"]]
  // hyprctl names that the hint grammar spells differently; every other key name is shown upper case
  readonly property var keyNames: ({ "mouse:272": "LMB", "mouse:273": "RMB", "mouse:274": "MMB", "Return": "ENTER",
                                     "Escape": "ESC", "Delete": "DEL" })
  // binds on a keycode are a position on the board, whatever the layout prints there
  readonly property var keycodeNames: ({ 49: "BELOW ESC" })
  readonly property string keysSeparator: " / "
  property var binds: []
  property string bindsState: ""
  // the modes that read hyprctl binds: keys lists them, screen shows each capture's keys
  readonly property var bindModes: ["keys", "screen"]

  // the capture keybinds' scripts in configs/desktop/hyprland/scripts; a row's line and keys are those of the binds
  // whose description starts with bind (hyprland_keybindings.lua), so the launcher and the keys say the same
  readonly property var screenCaptures: [
    { name: "Region", glyph: "\u{f0100}", command: ["screenshot.nu", "region"], bind: "screenshot a region" },
    { name: "Window", glyph: "\u{f0100}", command: ["screenshot.nu", "window"], bind: "screenshot the active window" },
    { name: "Output", glyph: "\u{f0100}", command: ["screenshot.nu", "output"], bind: "screenshot the focused monitor" },
    { name: "Record", glyph: "\u{f044a}", command: ["record.nu"], bind: "start or stop a screen recording" }
  ]
  // a capture picked here, run once the card has faded out: launched sooner, the freeze and grim would catch it
  property var afterClose: null

  readonly property int calcDebounceMs: 150
  property string calcResult: ""
  property string calcMessage: ""
  property string calcState: ""
  // ENTER while qalc still runs: copy the result once it lands
  property bool copyWhenReady: false
  readonly property int exitNotFound: 127
  readonly property int calcTimeoutS: 5

  // > run commands, newest first; shown when the run query is empty
  property var runHistory: []
  readonly property int runHistoryMax: 20
  // the session's terminal by xdg-terminals.list: ghostty, kitty when ghostty hangs
  readonly property string terminal: "xdg-terminal-exec"

  function open() {
    panel.screen = Util.focusedScreen()
    root.opened = true
    root.filterText = ""
    root.homeText = ""
    root.selectedIndex = 0
    root.afterClose = null
    // focusHistoryID for the @ order; lands before a typed @ is read
    Hyprland.refreshToplevels()
    root.rebuild()
    Qt.callLater(panel.focusKeys)
    console.assert(root.rows.every(row => row.kind === "app"), "open: a row of the last search is still listed", root.rows.length)
    console.assert(root.selectedIndex === 0, "open: the cursor is not on the first app", root.selectedIndex)
  }

  function close() {
    root.opened = false
    root.copyWhenReady = false
    reminderArm.disarm()
    calcDebounce.stop()
    calcProc.running = false
    bindsProc.running = false
    console.assert(!reminderArm.armed, "close: an armed cancel outlives the launcher", reminderArm.target)
    console.assert(!calcDebounce.running, "close: a closed launcher calculates")
  }

  function toggle() {
    const before = root.opened
    root.opened ? root.close() : root.open()
    console.assert(root.opened !== before, "toggle: the key changed nothing", before)
  }

  function appRows() {
    console.assert(root.mode === "apps", "appRows: apps are listed in another mode", root.mode)
    if (!root.appLibrary) return []
    return root.appLibrary.sortedEntries(root.modeQuery).map(function (entry) {
      console.assert(!!entry.id, "appRows: an app that cannot be launched", entry.name)
      const name = AppSearch.entryName(entry)
      const sub = AppSearch.entrySubtext(entry)
      const icon = root.appLibrary.iconSource(entry.icon)
      return root.row("app", "\u{f08c6}", name, sub.toLowerCase() === name.toLowerCase() ? "" : sub, entry, root.brokenIcons[icon] ? "" : icon)
    })
  }

  // icon: an icon file shown instead of the glyph, apps and windows only; keys: the keybind rows' hint
  // key: all a row shows, the results model's objectProp, so typing keeps the delegates of rows that stay the same
  function row(kind, glyph, name, sub, payload, icon, keys) {
    console.assert(["app", "window", "calc", "run", "capture", "reminder", "bind", "screen"].includes(kind), "row: no such kind", kind)
    console.assert(!!glyph, "row: a row without its glyph", kind)
    console.assert(typeof name === "string", "row: a row without its name", kind)
    console.assert(typeof sub === "string", "row: a row whose line is no text", kind)
    console.assert(payload !== undefined, "row: a row that forgot its payload", kind)
    console.assert(!icon || kind === "app" || kind === "window", "row: an icon on a row of a glyph", kind)
    console.assert(!keys || kind === "bind" || kind === "screen", "row: keys on a row without a bind", kind)
    var target = Util.isPlainObject(payload) && payload.id !== undefined ? String(payload.id) : JSON.stringify(payload)
    return {
      key: [kind, glyph, name, sub, icon || "", keys || "", target].join("\n"),
      kind: kind, name: name, sub: sub, icon: icon || "", glyph: glyph, keys: keys || "", payload: payload
    }
  }

  function queryWords() {
    const words = root.modeQuery.toLowerCase().split(/\s+/).filter(function(w) { return w.length > 0 })
    console.assert(words.length > 0 || root.modeQuery.trim() === "", "queryWords: the typed words are lost", root.modeQuery.length)
    return words
  }

  function matchesAll(words, haystack) {
    console.assert(haystack === haystack.toLowerCase(), "matchesAll: upper case hides a match", haystack.length)
    return words.every(function(w) { return haystack.indexOf(w) >= 0 })
  }

  function focusOrder(toplevel) {
    const id = (toplevel.lastIpcObject || {}).focusHistoryID
    return typeof id === "number" && id >= 0 ? id : Number.MAX_SAFE_INTEGER
  }

  // most recently focused first, every word matched like apps and keys
  function windowRows() {
    console.assert(root.mode === "windows", "windowRows: windows are listed in another mode", root.mode)
    var words = root.queryWords()
    var values = Array.from(Hyprland.toplevels.values)
    values.sort(function(a, b) { return root.focusOrder(a) - root.focusOrder(b) })
    var out = []

    for (let i = 0; i < values.length; i++) {
      const t = values[i]
      // quickshell never prunes a toplevel whose closewindow it missed; closed or unmapped ones lack these
      if (!t.wayland || !t.workspace) continue
      const cls = String(t.wayland.appId || "")
      const title = String(t.title || "")
      const ws = String(t.workspace.id)
      if (!root.matchesAll(words, (title + " " + cls + " " + ws).toLowerCase())) continue
      out.push(root.row("window", "\u{f2d0}", title || cls || "--", "[" + ws + "] " + cls, String(t.address || ""),
                        cls ? Util.iconSource(cls.toLowerCase()) : ""))
    }

    return out
  }

  function calcRows() {
    console.assert(root.mode === "calc", "calcRows: a result is listed in another mode", root.mode)
    console.assert(["", "loading", "error", "missing"].includes(root.calcState), "calcRows: no such state", root.calcState)
    console.assert(root.calcState !== "error" || root.calcResult === "", "calcRows: a failed expression keeps a result")
    if (!root.modeQuery) return []
    console.assert(root.calcState !== "" || root.calcResult !== "", "calcRows: done without a result")
    var text = root.calcState === "missing" ? "x ERR qalc is not installed"
      : root.calcState === "error" ? "x ERR " + root.calcMessage
      : root.calcState === "loading" && !root.calcResult ? "--"
      : root.calcMessage ? root.calcResult + "  ! " + root.calcMessage
      : root.calcResult
    return [root.row("calc", "\u{f00ec}", "= " + text, root.modeQuery, root.calcResult)]
  }

  function runRows() {
    console.assert(root.mode === "run", "runRows: commands are listed in another mode", root.mode)
    var q = root.modeQuery
    var out = q ? [root.row("run", "\u{f018d}", q, "sh -c", q)] : []

    for (let i = 0; i < root.runHistory.length; i++) {
      const cmd = root.runHistory[i]
      if (cmd === q || cmd.indexOf(q) < 0) continue
      out.push(root.row("run", "\u{f02da}", cmd, "recent", cmd))
    }

    console.assert(!q || out[0].payload === q, "runRows: ENTER runs another command than the typed one", out.length)
    return out
  }

  function runRecord(cmd) {
    console.assert(cmd !== "", "runRecord: an empty command is recorded")
    var next = [cmd].concat(root.runHistory.filter(function(c) { return c !== cmd })).slice(0, root.runHistoryMax)
    root.runHistory = next
    runHistoryFile.setText(JSON.stringify(next) + "\n")
    console.assert(next.length <= root.runHistoryMax, "runRecord: the history is over its cap", next.length)
    console.assert(next.indexOf(cmd, 1) < 0, "runRecord: the command is listed twice", next.length)
  }

  // what taskwarrior will take from the words: project, tags, priority and dates
  function taskPreview(words) {
    console.assert(words.length > 0, "taskPreview: a preview of no task")
    console.assert(words.every(w => w !== ""), "taskPreview: an empty word", words.length)
    var parts = []

    for (let i = 0; i < words.length; i++) {
      const w = words[i]
      const project = w.match(/^pro(?:ject)?:(.+)$/)
      if (project) parts.push(project[1])
      else if (/^(?:prio(?:rity)?|due|sch(?:eduled)?|wait|recur):./.test(w) || /^\+\S/.test(w)) parts.push(w)
    }

    return parts.length > 0 ? parts.join(", ") : "task add"
  }

  // the duration grammar and the clock time are ReminderFlowModel's, so the overlay and capture.nu read the same words
  function reminderPreviewRows(words, script) {
    console.assert(script.charAt(0) === "/", "reminderPreviewRows: the script is not absolute", script)
    console.assert(words.every(w => w !== ""), "reminderPreviewRows: an empty word", words.length)
    if (words.length === 0) return []
    const now = new Date()
    const clock = ReminderFlowModel.clockNext(words[0], now)
    const minutes = ReminderFlowModel.minutesOf(words[0])
    if (!clock && minutes <= 0)
      return [root.row("capture", "\u{f0f3}", "x " + ReminderFlowModel.WHEN_HINT, "reminder", null)]
    const at = clock || new Date(now.getTime() + minutes * 60000)
    console.assert(at.getTime() >= now.getTime(), "reminderPreviewRows: the reminder is set in the past", at)
    const name = words.slice(1).join(" ") || (clock ? "reminder at " + Qt.formatDateTime(at, Util.timeFormat) : minutes + "m reminder")
    const sub = "at " + Qt.formatDateTime(at, Util.timeFormat)
      + (clock ? " (in " + TimerState.remainingText((at.getTime() - now.getTime()) / 1000) + ")" : "")

    return [root.row("capture", "\u{f0f3}", name, sub, [script, "remind"].concat(words))]
  }

  // what is already set, so a duplicate is seen and cancelled (DEL) without the overlay
  function reminderPendingRows() {
    return TimerState.reminders.map(function(r) {
      console.assert(!!r.unit, "reminderPendingRows: a reminder DEL cannot cancel", r.label)
      return root.row("reminder", "\u{f009c}", r.label,
        reminderArm.armed && r.unit === reminderArm.target ? "> CANCEL?" : "pending, at " + r.atTime, r.unit)
    })
  }

  // the pending reminder DEL armed, its unit the target; the row's line shows the armed state
  ConfirmArm {
    id: reminderArm
    onConfirmed: function(unit) {
      console.assert(!!unit, "reminderArm: a cancel of no reminder")
      Quickshell.execDetached([Paths.script("reminder.nu"), "cancel", unit])
    }
    onArmedChanged: root.rebuild()
  }

  // capture.nu takes the words as separate arguments, so taskwarrior's own attribute syntax goes through unchanged
  function captureRows() {
    console.assert(["task", "remind", "note"].includes(root.mode), "captureRows: nothing to capture in this mode", root.mode)
    var words = root.modeQuery.split(/\s+/).filter(function (w) { return w !== "" })
    var script = Paths.script("capture.nu")
    if (root.mode === "remind") return reminderPreviewRows(words, script).concat(reminderPendingRows())
    if (words.length === 0) return []
    if (root.mode === "task")
      return [root.row("capture", "\u{f0ae}", root.modeQuery, root.taskPreview(words), [script, "task"].concat(words))]

    return [root.row("capture", "\u{f0f6}", root.modeQuery, Paths.tilde(Paths.inbox), [script, "note"].concat(words))]
  }

  function bindKeys(bind) {
    var parts = root.modifierBits.filter(function (bit) { return bind.modmask & bit[0] }).map(function (bit) { return bit[1] })
    const key = String(bind.key || "")
    parts.push(bind.catch_all ? "ANY"
      : root.keyNames[key] || key.toUpperCase() || root.keycodeNames[bind.keycode] || "CODE:" + bind.keycode)
    console.assert(!parts.includes(""), "bindKeys: a key without a name", bind.keycode)
    return parts.join("+")
  }

  // one row per action: binds sharing a description and a submap (h and Left, a letter with and without SUPER) fold
  function bindRows() {
    console.assert(root.mode === "keys", "bindRows: keybinds are listed in another mode", root.mode)
    console.assert(root.binds.length === 0 || root.bindsState === "", "bindRows: an older list shows while the new one is read", root.bindsState)
    var words = root.queryWords()
    var topLevel = []
    var submaps = []
    var rowOf = ({})

    for (let i = 0; i < root.binds.length; i++) {
      const b = root.binds[i]
      const keys = root.bindKeys(b)
      const name = String(b.description || "") || String(b.dispatcher || "") + " " + String(b.arg || "")
      const sub = b.submap ? "[" + b.submap + "]" : ""
      const id = sub + "\n" + name
      if (rowOf[id]) {
        rowOf[id].keys += root.keysSeparator + keys
        continue
      }
      rowOf[id] = root.row("bind", "\u{f030c}", name, sub, "", "", keys)
      if (b.submap) submaps.push(rowOf[id])
      else topLevel.push(rowOf[id])
    }

    console.assert(Object.keys(rowOf).length === topLevel.length + submaps.length,
      "bindRows: an action is lost or listed twice", topLevel.length + submaps.length)
    return topLevel.concat(submaps).filter(function(row) {
      return root.matchesAll(words, (row.name + " " + row.keys + " " + row.sub).toLowerCase())
    })
  }

  function screenRows() {
    console.assert(root.mode === "screen", "screenRows: captures are listed in another mode", root.mode)
    var words = root.queryWords()
    var scripts = Paths.dotfiles + "/configs/desktop/hyprland/scripts/"
    console.assert(scripts.charAt(0) === "/", "screenRows: the scripts are not absolute", scripts)

    return root.screenCaptures.map(function(capture) {
      console.assert(capture.command[0].endsWith(".nu"), "screenRows: the first word is no script", capture.name)
      console.assert(capture.bind === capture.bind.trim(), "screenRows: a stray blank matches no description", capture.bind)
      const binds = root.binds.filter(function(b) { return String(b.description || "").indexOf(capture.bind) === 0 })
      const sub = binds.length > 0 ? String(binds[0].description) : ""
      const keys = binds.map(function(b) { return root.bindKeys(b) }).join(root.keysSeparator)
      return root.row("screen", capture.glyph, capture.name, sub, [scripts + capture.command[0]].concat(capture.command.slice(1)), "", keys)
    }).filter(function(row) { return root.matchesAll(words, (row.name + " " + row.sub).toLowerCase()) })
  }

  function rebuild() {
    console.assert(root.modeTitles[root.mode] !== undefined, "rebuild: no such mode", root.mode)
    root.rows = root.mode === "calc" ? calcRows()
      : root.mode === "run" ? runRows()
      : root.mode === "windows" ? windowRows()
      : root.mode === "keys" ? bindRows()
      : root.mode === "screen" ? screenRows()
      : (root.mode === "task" || root.mode === "remind" || root.mode === "note") ? captureRows()
      : appRows()
    root.selectedIndex = Math.max(0, Math.min(root.selectedIndex, root.rows.length - 1))
    console.assert(root.selectedIndex < Math.max(1, root.rows.length), "rebuild: past the last row", root.selectedIndex)
    console.assert(root.mode === "run" || new Set(root.rows.map(row => row.key)).size === root.rows.length,
      "rebuild: two rows share a key", root.mode)
  }

  function setFilter(text) {
    console.assert(typeof text === "string", "setFilter: the filter is no text", typeof text)
    if (text === ":") {
      root.clipboardRequested()
      return
    }

    const hadBinds = root.bindModes.indexOf(root.mode) >= 0
    root.copyWhenReady = false
    root.filterText = text
    root.selectedIndex = 0

    if (root.bindModes.indexOf(root.mode) >= 0 && !hadBinds) {
      root.binds = []
      root.bindsState = "loading"
      bindsProc.running = true
    }

    if (root.mode === "calc") {
      root.calcState = root.modeQuery ? "loading" : ""
      if (root.modeQuery) calcDebounce.restart()
      else calcDebounce.stop()
    }

    root.rebuild()
    // with nothing typed, ENTER goes back to the previously focused window, like alt-tab
    if (root.mode === "windows" && !root.modeQuery && root.rows.length > 1) root.selectedIndex = 1
    console.assert(root.selectedIndex === 0 || root.mode === "windows", "setFilter: the search does not start at its best row", root.selectedIndex)
    console.assert(root.mode !== "calc" || !root.modeQuery || calcDebounce.running, "setFilter: the expression is never calculated")
    console.assert(root.mode !== "calc" || root.modeQuery !== "" || !calcDebounce.running, "setFilter: an empty expression is calculated")
  }

  // one line, so a pasted multi-line selection stays one capture or command
  function paste() {
    const text = String(Quickshell.clipboardText || "").replace(/\s*\n\s*/g, " ")
    console.assert(text.indexOf("\n") < 0, "paste: the paste is more than one line", text.length)
    // ":" alone opens the clipboard plugin, never by a paste
    if (!text || root.filterText + text === ":") return
    root.setFilter(root.filterText + text)
  }

  function selectAt(index) {
    console.assert(Number.isInteger(index), "selectAt: the index is no integer", index)
    pointerGate.reset()
    root.selectedIndex = Math.max(0, Math.min(index, root.rows.length - 1))
    resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    console.assert(root.selectedIndex < Math.max(1, root.rows.length), "selectAt: past the last row", root.selectedIndex)
  }

  // inTerminal: SHIFT+ENTER, a > run command in a terminal window instead of in the background
  function activateAt(index, inTerminal) {
    console.assert(Number.isInteger(index), "activateAt: the index is no integer", index)
    if (index < 0 || index >= root.rows.length) return
    var row = root.rows[index]
    // a pending reminder only takes DEL and a keybind row is only read: ENTER on either must not close the launcher on nothing
    if (row.kind === "reminder" || row.kind === "bind") return

    if (row.kind === "app") {
      if (!root.appLibrary) return
      root.appLibrary.launch(row.payload.id, row.name)
    } else if (row.kind === "window") {
      if (!row.payload) return
      const address = row.payload.indexOf("0x") === 0 ? row.payload : "0x" + row.payload
      console.assert(/^0x[0-9a-f]+$/.test(address), "activateAt: no window address", address)
      Hyprland.dispatch("hl.dsp.focus({ window = 'address:" + address + "' })")
    } else if (row.kind === "calc") {
      if (root.calcState === "loading") root.copyWhenReady = true
      if (root.calcState !== "" || !row.payload) return
      console.assert(row.payload === root.calcResult, "activateAt: an older result is copied")
      Quickshell.execDetached(["wl-copy", "--", row.payload])
    } else if (row.kind === "run") {
      root.runRecord(row.payload)
      Quickshell.execDetached(inTerminal ? ["uwsm-app", "--", root.terminal, "sh", "-c", "--", row.payload]
        : ["uwsm-app", "--", Paths.script("run.nu"), row.payload])
    } else if (row.kind === "capture") {
      if (!row.payload) return
      // capture.nu reopens the launcher on the typed line when taskwarrior rejects it
      console.assert(row.payload[0].charAt(0) === "/", "activateAt: the script is not absolute", row.payload[0])
      Quickshell.execDetached({ command: row.payload, environment: { CAPTURE_FROM_LAUNCHER: "1" } })
    } else if (row.kind === "screen") {
      root.afterClose = row.payload
    }

    root.close()
    console.assert(!root.opened, "activateAt: the launcher stays over what it opened", row.kind)
  }

  Timer {
    id: calcDebounce
    interval: root.calcDebounceMs

    onTriggered: {
      calcProc.running = false
      // terse mode drops qalc's warnings, and a mangled input ("1+", "1/0") still exits 0 with a partial result: a verbose
      // run reports them on stderr. It never asks to update exchange rates, and the notices that leave the result whole
      // (stale rates, the assumption for an unknown) stay out. unicode off: a copied minus or exponent pastes as ASCII.
      // command[4] stays the query onExited checks
      calcProc.command = ["sh", "-c", "command -v qalc >/dev/null 2>&1 || exit " + root.exitNotFound
                          + "; timeout " + root.calcTimeoutS + " qalc -s 'upxrates 0' -s 'assumptions real' \" $1\" </dev/null"
                          + " | grep -E '^(warning|error): ' | grep -v 'exchange rates' >&2"
                          + "; exec timeout " + root.calcTimeoutS + " qalc -t -s 'unicode off' \" $1\" </dev/null", "qalc", root.modeQuery]
      console.assert(calcProc.command[4] === root.modeQuery, "calcDebounce: onExited would drop the answer", calcProc.command.length)
      calcProc.running = true
    }
  }

  Process {
    id: calcProc
    // a German LC_NUMERIC reads "1.5" as 15 and prints a decimal comma
    environment: ({ LC_ALL: "C.UTF-8" })
    stdout: StdioCollector { id: calcOut; waitForEnd: true }
    stderr: StdioCollector { id: calcMessages; waitForEnd: true }
    onExited: function(code) {
      if (root.mode !== "calc" || calcProc.command[4] !== root.modeQuery) return
      var text = String(calcOut.text || "").trim().split("\n").pop()
      var message = String(calcMessages.text || "").trim().split("\n")[0]
      // qalc says "warning" even for input it had to mangle; those results are wrong, a note on how it read the input
      // (log() as ln) leaves the result right and shows beside it
      var broken = /^error: |misplaced|division by zero|empty expression|did you mean|not a valid/i.test(message)
      root.calcState = code === root.exitNotFound ? "missing" : code !== 0 || broken || !text ? "error" : ""
      root.calcResult = root.calcState === "" ? text : ""
      console.assert(root.calcState !== "loading", "calcProc: the answer leaves the row loading", code)
      root.calcMessage = message.replace(/^(warning|error): /, "").replace(/\.$/, "")
      root.rebuild()
      if (root.copyWhenReady) {
        root.copyWhenReady = false
        root.activateAt(0)
      }
    }
  }

  Process {
    id: bindsProc
    command: ["hyprctl", "binds", "-j"]
    stdout: StdioCollector { id: bindsOut; waitForEnd: true }
    onExited: function(code) {
      // the launcher closed mid-read and stopped it: nothing failed, and nothing waits for the list
      if (!root.opened) return
      var binds = null
      try { if (code === 0) binds = JSON.parse(bindsOut.text) } catch (e) { console.warn("AppSearch: hyprctl binds not json:", e) }
      if (code !== 0) console.warn("AppSearch: hyprctl binds exited", code)
      root.binds = Array.isArray(binds) ? binds : []
      root.bindsState = Array.isArray(binds) ? "" : "error"
      if (root.bindModes.indexOf(root.mode) >= 0) root.rebuild()
    }
  }

  FileView {
    id: runHistoryFile
    path: Paths.state + "/launcher-run.json"
    atomicWrites: true
    printErrors: false

    onLoaded: {
      try {
        const list = JSON.parse(text())
        root.runHistory = Array.isArray(list) ? list.filter(function(c) { return typeof c === "string" && c }) : []
      } catch (e) {
        root.runHistory = []
      }
      if (root.opened && root.mode === "run") root.rebuild()
    }

    onLoadFailed: root.runHistory = []
  }

  Connections {
    target: panel
    function onVisibleChanged() {
      if (panel.visible || !root.afterClose) return
      console.assert(!root.opened, "onVisibleChanged: the capture catches the launcher")
      console.assert(root.afterClose[0].charAt(0) === "/", "onVisibleChanged: the script is not absolute", root.afterClose[0])
      Quickshell.execDetached(["uwsm-app", "-s", "b", "--"].concat(root.afterClose))
      root.afterClose = null
    }
  }

  Connections {
    target: TimerState
    enabled: root.opened && root.mode === "remind"
    function onReminderListChanged() { root.rebuild() }
  }

  Connections {
    target: root.appLibrary
    function onAppsChanged() { if (root.opened && root.mode === "apps") root.rebuild() }
  }

  Connections {
    target: Hyprland.toplevels
    enabled: root.opened && root.mode === "windows"
    function onValuesChanged() { root.rebuild() }
  }

  IpcHandler {
    target: "appsearch"
    function toggle(): string { root.toggle(); return "ok" }
    function open(): string {
      root.open()
      console.assert(root.opened, "open: the caller hears ok for a closed launcher")
      return "ok"
    }

    // opens on a mode: "+ " for a task, "! " for a reminder, "# " for a note
    function openWith(text: string): string {
      root.open()
      root.setFilter(text)
      root.homeText = root.mode === "apps" ? "" : text.charAt(0) + " "
      console.assert(root.filterText.indexOf(root.homeText.trim()) === 0, "openWith: ESC clears to a prefix never typed", root.homeText)
      return "ok"
    }

    function close(): string {
      root.close()
      console.assert(!root.opened, "close: the caller hears ok for an open launcher")
      return "ok"
    }
  }

  OverlayCard {
    id: panel
    open: root.opened
    name: "appsearch"
    title: root.modeTitles[root.mode]
    suffix: "[" + String(root.rows.length) + "]"
    prompt: true
    // a bare prefix leaves the line to the mode's placeholder, the one place the capture grammar is shown
    query: root.mode === "apps" || root.modeQuery ? root.filterText : ""
    placeholder: (root.mode === "apps" ? "" : root.filterText.charAt(0) + " ") + root.modePlaceholders[root.mode]
    // pending reminders and run history sit below the first row, reached only by arrowing down
    hints: reminderArm.armed ? [["Y/ENTER", "cancel"], ["N/ESC", "keep"]]
      : ((root.mode === "remind" && TimerState.reminders.length > 0) || (root.mode === "run" && root.rows.length > 1)
            ? [["^/v", "select"]] : [])
      .concat(root.modeHints[root.mode])
      .concat(root.mode === "remind" && TimerState.reminders.length > 0 ? [["DEL", "cancel pending"]] : [])
      .concat([["ESC", root.escClears ? "clear" : "close"]])
    onDismissed: root.close()

    onKeyPressed: function(event) {
      if (reminderArm.armed) {
        reminderArm.answer(event)
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Delete && root.mode === "remind") {
        const selected = root.rows[root.selectedIndex]
        if (!event.isAutoRepeat && selected && selected.kind === "reminder") reminderArm.arm(selected.payload)
      } else if ((event.key === Qt.Key_V && (event.modifiers & Qt.ControlModifier))
               || (event.key === Qt.Key_Insert && (event.modifiers & Qt.ShiftModifier))) root.paste()
      else {
        event.accepted = listKeys.handle(event)
        return
      }
      event.accepted = true
    }

    FilterListKeys {
      id: listKeys
      cursor: resultList.cursor
      index: root.selectedIndex
      filter: root.filterText
      onEscaped: root.escClears ? root.setFilter(root.homeText) : root.close()
      onStepped: function (delta) { root.selectAt(resultList.cursor.step(root.selectedIndex, delta)) }
      onJumped: function (index) { root.selectAt(index) }
      onActivated: function (modifiers) { root.activateAt(root.selectedIndex, (modifiers & Qt.ShiftModifier) !== 0) }
      onFilterCleared: root.setFilter(root.homeText)
      onFilterEdited: function (text) { root.setFilter(text) }
    }

    PointerMoveGate {
      id: pointerGate
      referenceItem: panel.card
    }

    FadedList {
      id: resultList
      readonly property int rowPitch: root.rowHeight + spacing
      readonly property int pageRows: Math.max(1, Math.floor((parent.height + spacing) / rowPitch))
      anchors.top: parent.top
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.rightMargin: gutter
      height: pageRows * rowPitch - spacing
      rowHeight: root.rowHeight
      model: ScriptModel {
        values: root.rows
        objectProp: "key"
      }

      delegate: CursorFill {
        id: rowDelegate
        required property var modelData
        required property int index
        readonly property bool selected: index === root.selectedIndex

        hasCursor: selected
        hovered: rowMouse.containsMouse
        width: ListView.view.width
        height: root.rowHeight
        opacity: panel.boot.rowOpacity(index)

        Row {
          anchors.fill: parent
          anchors.leftMargin: Style.spacing.md
          anchors.rightMargin: Style.spacing.md
          spacing: Style.spacing.md

          CursorMark {
            id: cursorMark
            anchors.verticalCenter: parent.verticalCenter
            width: Style.spacing.md
            shown: rowDelegate.selected
            horizontalAlignment: Text.AlignHCenter
          }

          Item {
            anchors.verticalCenter: parent.verticalCenter
            width: root.iconSize
            height: root.iconSize

            Image {
              id: rowIcon
              anchors.fill: parent
              visible: source !== "" && status === Image.Ready
              sourceSize.width: Math.round(root.iconSize * Screen.devicePixelRatio)
              sourceSize.height: Math.round(root.iconSize * Screen.devicePixelRatio)
              fillMode: Image.PreserveAspectFit
              asynchronous: true
              source: rowDelegate.modelData.icon
              onStatusChanged: if (status === Image.Error) root.brokenIcons[rowDelegate.modelData.icon] = true
            }

            Label {
              anchors.centerIn: parent
              visible: !rowIcon.visible
              text: rowDelegate.modelData.glyph
              color: rowDelegate.selected ? Colors.menu.selectedText : Colors.menu.text
              icon: true
              font.pixelSize: Style.font.heading
            }
          }

          Column {
            anchors.verticalCenter: parent.verticalCenter
            // a hidden description keeps its line: the name alone is centered on the icon
            anchors.verticalCenterOffset: sub.visible ? sub.height * (1 - sub.opacity) / 2 : 0
            width: parent.width - root.iconSize - cursorMark.width - keysLabel.width - parent.spacing * 3

            Label {
              width: parent.width
              textFormat: Text.StyledText
              text: rowDelegate.modelData.kind === "app"
                ? AppSearch.highlight(rowDelegate.modelData.name, root.modeQuery,
                    String(Colors.textOnRow(Colors.accent2Text, rowDelegate.selected)))
                : AppSearch.escapeHtml(rowDelegate.modelData.name)
              color: rowDelegate.selected ? Colors.menu.selectedText : Colors.menu.text
              elide: Text.ElideRight
            }

            Label {
              id: sub
              width: parent.width
              visible: text.length > 0
              text: rowDelegate.modelData.sub
              // an app's description waits for the cursor or the pointer; the other modes' lines are their content
              opacity: rowDelegate.modelData.kind !== "app" || rowDelegate.selected || rowMouse.containsMouse ? 1 : 0
              FadeBehavior on opacity {}
              color: rowDelegate.selected ? Colors.menu.selectedText : Colors.textDim
              caption: true
              elide: Text.ElideRight
            }
          }

          Label {
            id: keysLabel
            anchors.verticalCenter: parent.verticalCenter
            width: text ? implicitWidth : 0
            text: rowDelegate.modelData.keys
            color: rowDelegate.selected ? Colors.menu.selectedText : Colors.accentText
            caption: true
            font.bold: true
          }
        }

        HudFrame { shown: rowDelegate.selected }

        MouseArea {
          id: rowMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: rowDelegate.modelData.kind === "reminder" || rowDelegate.modelData.kind === "bind" ? Qt.ArrowCursor : Qt.PointingHandCursor
          onPositionChanged: function(mouse) {
            if (pointerGate.moved(rowDelegate, mouse)) root.selectedIndex = rowDelegate.index
          }
          onClicked: root.activateAt(rowDelegate.index)
        }
      }

      EmptyState {
        shown: root.rows.length === 0
        glyph: "\u{f003b}"
        text: root.mode === "keys" && root.bindsState === "loading" ? "> LOADING"
          : root.mode === "keys" && root.bindsState === "error" ? "> HYPRCTL BINDS FAILED"
          : root.modeQuery ? "> NO MATCH" : root.modeEmpty[root.mode]
      }
    }
  }
}
