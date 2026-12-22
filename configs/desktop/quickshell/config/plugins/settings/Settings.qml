pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Schema.js" as Schema

Item {
  id: root

  property bool opened: false
  // the window runs without the shell (settings-only.qml): closing quits it, and shell panels cannot open
  property bool standalone: false
  property bool picking: false
  // what the search field shows, as typed
  property string query: ""
  // what the sections and rows show: the query once typing pauses (searchNow), so a keystroke never waits on a search
  property string searched: ""
  readonly property int searchPauseMs: 120
  property string pane: "sections"
  // the cursor's section by id: one a search hides comes back once the search clears
  property string sectionId: Schema.togglesId
  property int rowIndex: -1
  property string expandedId: ""
  property int choiceCursor: -1
  property string choiceQuery: ""
  property string editingId: ""
  property string draft: ""

  // dot set --json as read, normalized against the connected outputs, which give the monitors editor its rows
  property var moduleData: []
  property var machineData: null
  property var outputs: []
  readonly property var modules: moduleData.map(function (m) { return Schema.moduleNormalize(m, root.outputs) })
  readonly property var machine: machineData ? Schema.moduleNormalize(machineData) : null
  // where a user option set for this machine goes: file, root or none (dot set --json's machine_store)
  property string machineStore: "none"
  // a user option's layer picked by CTRL+T or a click on its tag, by row id; unpicked, where its value sits
  property var targets: ({})
  property string modulesText: ""
  property bool loaded: false
  property string loadError: ""
  // the first answers only: a reload after a set keeps the sections it has
  readonly property bool loading: (!loaded && !loadError) || (dotStatus === null && dotStatusProc.running)
  property var toggles: []
  // the monitors editor does the monitor-scale toggle's job, which leaves the window's toggles while it shows
  readonly property var listedToggles: outputs.length === 0 ? toggles
    : toggles.filter(function (t) { return t.name !== Schema.displayToggle })
  property var busyToggles: ({})
  property var dotStatus: null
  property var driftChoice: ({})

  property var pending: ({})
  property var errors: ({})
  property var queue: []
  property var batch: ({ applied: [], failed: 0, notes: [], system: false })
  property bool systemPending: false
  // a platform key waits for a whole dot apply, both layers, not only the system one
  property bool systemFull: false
  readonly property int exitSystemPending: 3
  // what can raise a password prompt: the panel lets go of the keyboard for these only, a plain dot set keeps it
  readonly property bool promptPossible: (setProc.running && setProc.prompts) || systemApplyProc.running || toggleProc.running
    || (systemProc.running && systemProc.prompts)
  property string notice: ""
  property bool noticeIsError: false
  readonly property string syncArmedNotice: "press CTRL+SHIFT+U again to sync"
  readonly property int syncArmedMs: 3000

  readonly property string dot: Paths.bin("dot")
  // the query scored once, shared by the section counts and the rows
  readonly property var found: Schema.search(modules, listedToggles, searched, dotStatus, machine, standalone)
  readonly property var sections: Schema.sections(modules, listedToggles, searched, dotStatus, machine, found)
  readonly property int sectionIndex: {
    var at = sections.findIndex(function (s) { return s.id === root.sectionId })
    return at >= 0 ? at : Schema.selectable(sections, 0, 1)
  }
  readonly property var section: sections[sectionIndex] || null
  readonly property var rows: Schema.rows(modules, listedToggles, section ? section.id : "", searched, dotStatus, machine, found)
  readonly property string sectionDoc: section && !searched ? Schema.sectionDoc(modules, section.id) : ""
  readonly property var cursorRow: rowIndex >= 0 && rowIndex < rows.length ? rows[rowIndex] : null
  readonly property var choiceList: expandedId && cursorRow && cursorRow.id === expandedId
    ? Schema.choicesMatching(cursorRow.option, choiceQuery) : []
  readonly property var queued: Object.keys(pending).filter(function (id) { return pending[id].option.apply !== "live" })
  // the pending bar names only a cost past the apply itself (relogin, reboot), never the relink every change takes
  readonly property string queuedNeeds: {
    var needs = Schema.strongestApply(queued.map(function (id) { return root.pending[id].option }))
    return Schema.applyCosts.indexOf(needs) >= 0 ? needs : ""
  }

  // what Enter does at the cursor; a check row and a read-only option have nothing to do
  readonly property string enterHint: {
    if (root.pane !== "rows") return root.section ? "open" : ""
    if (!cursorRow) return ""
    if (cursorRow.kind === "toggle") return "toggle"
    if (cursorRow.kind === "launch") return "open"
    if (cursorRow.kind === "action") return "run"
    if (cursorRow.kind === "drift") return root.choiceOf(cursorRow)
    if (cursorRow.kind === "option" && ["fixed", "display"].indexOf(cursorRow.option.type) < 0) return root.expandedId ? "pick" : "edit"

    return ""
  }

  readonly property var hints: {
    if (discardArm.armed) return [["Y/ENTER", "discard " + root.queued.length + " changes"], ["CTRL+S", "apply"], ["N/ESC", "keep"]]
    if (resetArm.armed) return [["Y/ENTER", "reset"], ["N/ESC", "keep"]]
    var out = [["TAB", "pane"], ["TYPE", root.expandedId ? "filter" : "search"]]
    if (root.enterHint) out.push(["ENTER", root.enterHint])
    if (root.pane === "rows" && cursorRow && root.adjustable(cursorRow)) out.push(["</>", "change"])
    var optionAtCursor = root.pane === "rows" && cursorRow && cursorRow.kind === "option" ? root.ownerRow(cursorRow) : null
    if (optionAtCursor && Schema.resettable(optionAtCursor.option)) out.push(["CTRL+R", "reset"])
    if (optionAtCursor && Schema.targetable(optionAtCursor.option, root.machineStore))
      out.push(["CTRL+T", Schema.layerLabels[root.targetOf(optionAtCursor) === "platform" ? "profile" : "platform"]])
    if (optionAtCursor && optionAtCursor.option.type === "path") out.push(["CTRL+O", "browse"])
    if (queued.length > 0) out.push(["CTRL+S", "apply"], ["CTRL+Z", "revert"])
    else if (root.systemPending) out.push(["CTRL+S", root.systemFull ? "apply" : "apply system"])
    out.push(["CTRL+SHIFT+U", syncArm.armed ? "confirm sync" : "update"])
    out.push(["ESC", root.editingId || root.expandedId ? "back" : root.query ? "clear" : "close"])

    return out
  }

  onExpandedIdChanged: root.choiceQuery = ""
  onRowIndexChanged: resetArm.disarm()

  // closing the standalone window with unapplied changes asks first
  ConfirmArm {
    id: discardArm
    onConfirmed: {
      root.revertQueued()
      root.close(true)
    }
  }

  // a drift's reset overwrites a hand edit, so it asks twice; the target is the drift row's id
  ConfirmArm {
    id: resetArm
    onConfirmed: function(id) {
      var row = root.rowById(id)
      if (row) root.runSystemNow(row, "reset")
    }
  }

  // CTRL+SHIFT+U syncs only on a second press within syncArmedMs, so one stray keystroke never starts one; it arms as a
  // click does, so a press closer than clickDelayMs to the arming one is ignored
  ConfirmArm {
    id: syncArm
    onConfirmed: {
      syncDisarm.stop()
      root.update()
    }
  }

  function open() {
    panel.screen = Util.focusedScreen()
    root.opened = true
    root.expandedId = ""
    root.editingId = ""
    root.say("", false)
    syncArm.disarm()
    root.load()
    statusProc.refresh()
    dotStatusProc.refresh()
    outputsProc.refresh()
    Qt.callLater(panel.focusKeys)
  }

  // a draft left open counts as typed, as a click on another row keeps it; discard: the confirmed close of unapplied changes
  function close(discard) {
    root.endEdit(true)
    if (root.standalone && root.queued.length > 0 && !discard) {
      discardArm.arm()
      return
    }

    discardArm.disarm()
    root.expandedId = ""
    root.query = ""
    root.searchNow()
    root.opened = false
  }

  function toggle() { root.opened ? root.close() : root.open() }

  function load() {
    if (!optionsProc.running) optionsProc.running = true
  }

  function setQuery(text) {
    root.endEdit(true)
    root.expandedId = ""
    root.query = text
    searchPause.restart()
  }

  function searchNow() {
    searchPause.stop()
    if (root.searched === root.query) return
    root.searched = root.query
    root.pane = root.searched ? "rows" : root.pane
    root.selectFirstRow()
  }

  Timer {
    id: searchPause
    interval: root.searchPauseMs
    onTriggered: root.searchNow()
  }

  // what only edits the query: every other key runs a waiting search first, so it acts on the rows of what was typed
  function typing(key, text, modifiers) {
    return key === Qt.Key_Backspace || Util.isWordDelete(key, modifiers) || ((modifiers & Qt.ControlModifier) === 0 && Util.printable(text))
  }

  function selectSection(index, direction) {
    if (root.sections.length === 0) return
    var next = root.nearest(root.sections, index, direction || 1)
    if (next < 0) return
    root.sectionId = root.sections[next].id
    root.expandedId = ""
    root.selectFirstRow()
    root.reveal(sectionList, sectionFade, root.sectionIndex)
  }

  // a section picked during a search opens with the search cleared, which lists the sections it hid
  function enterSection(index) {
    if (index < 0) return
    root.sectionId = root.sections[index].id
    root.query = ""
    root.searchNow()
    root.selectSection(root.sectionIndex)
    root.pane = "rows"
  }

  function selectRow(index) {
    root.rowIndex = index
    if (index >= 0) root.reveal(rowList, rowFade, index)
  }

  function selectFirstRow() { root.selectRow(Schema.selectable(root.rows, 0, 1)) }

  // the overflow fade covers the bottom row: scroll the cursor row above it, unless that runs past the end
  function reveal(list, fade, index) {
    list.positionViewAtIndex(index, ListView.Contain)
    var item = list.itemAtIndex(index)
    if (!item || !fade.overflows) return
    var over = item.y + item.height - (list.contentY + list.height - fade.reach)
    if (over > 0) list.contentY = Math.min(list.contentY + over, list.originY + list.contentHeight - list.height)
  }

  function restoreScroll(list, y) {
    list.forceLayout()
    list.contentY = Math.max(list.originY, Math.min(y, list.originY + list.contentHeight - list.height))
  }

  // a click elsewhere keeps what the field holds: leaving a field by any way stores its draft, as Enter would
  function focusRow(index) {
    var row = root.rows[index]
    if (root.editingId && (!row || row.id !== root.editingId)) root.endEdit(true)
    root.pane = "rows"
    root.rowIndex = index
  }

  function say(text, isError) {
    root.notice = text
    root.noticeIsError = isError
  }

  // the selectable entry at index, else the next one in direction, else the next one back; -1 when there is none
  function nearest(list, index, direction) {
    var start = Math.max(0, Math.min(index, list.length - 1))
    var next = Schema.selectable(list, start, direction)
    return next >= 0 ? next : Schema.selectable(list, start, -direction)
  }

  function moveRow(delta) {
    var next = root.nearest(root.rows, root.rowIndex + delta, delta > 0 ? 1 : -1)
    if (next >= 0) root.selectRow(next)
  }

  function moveChoice(delta) {
    var count = root.choiceList.length
    if (count > 0) root.choiceCursor = (root.choiceCursor + delta + count) % count
  }

  function filterChoices(text) {
    root.choiceQuery = text
    root.choiceCursor = Math.max(0, root.choiceList.indexOf(root.valueOf(root.cursorRow)))
  }

  // one line, so a pasted multi-line selection stays one query
  function paste() {
    var text = String(Quickshell.clipboardText || "").replace(/\s*\n\s*/g, " ")
    if (!text) return
    if (root.expandedId) root.filterChoices(root.choiceQuery + text)
    else root.setQuery(root.query + text)
  }

  function update() { root.runSystem(Object.assign({ kind: "action" }, Schema.systemActions[0]), "") }

  function armOrUpdate() {
    const arming = !syncArm.armed
    syncArm.press(false)
    if (!arming) return
    root.say(root.syncArmedNotice, false)
    syncDisarm.restart()
  }

  Timer {
    id: syncDisarm
    interval: root.syncArmedMs

    onTriggered: {
      syncArm.disarm()
      if (root.notice === root.syncArmedNotice) root.notice = ""
    }
  }

  // a shell panel or picker the window opens, as its keys would; it takes the keyboard, so the window goes
  function launch(row) {
    root.close()
    Quickshell.execDetached(row.ipc ? Paths.ipcCall(row.ipc[0], row.ipc[1], row.ipc[2])
      : ["uwsm-app", "-s", "b", "--", Paths.bin(row.bin[0])].concat(row.bin.slice(1)))
  }

  function choiceOf(row) { return root.driftChoice[row.id] || Schema.driftChoices[0] }

  function runSystem(row, choice) {
    if (row.kind === "drift" && choice === "reset") resetArm.press(false, row.id)
    else root.runSystemNow(row, choice)
  }

  // a terminal action leaves the window for its terminal
  function runSystemNow(row, choice) {
    resetArm.disarm()
    var argv = Schema.systemCommand(root.dot, row, choice)

    if (row.terminal) {
      Quickshell.execDetached(Schema.terminalCommand(argv, argv.slice(1).join(" ")))
      root.close()
      return
    }

    if (systemProc.running) return
    systemProc.label = row.kind === "drift" ? choice + " " + row.target : row.name
    // dot apply --user never asks for a password; dot module reset or adopt may write a system file
    systemProc.prompts = row.kind === "drift"
    systemProc.command = argv
    systemProc.running = true
  }

  function handleKey(key, text, modifiers, autoRepeat) {
    var ctrl = (modifiers & Qt.ControlModifier) !== 0
    var row = root.pane === "rows" ? root.cursorRow : null

    // a held key repeats into the second press of an armed confirm
    if (autoRepeat && syncArm.armed) return true
    if (searchPause.running && !root.typing(key, text, modifiers)) root.searchNow()

    // an armed discard or reset takes only its answer, the discard also CTRL+S to apply instead; any other key keeps
    if (discardArm.armed) {
      if (ctrl && key === Qt.Key_S && !autoRepeat) {
        discardArm.disarm()
        root.applyQueued()
      } else {
        discardArm.answer({ key: key, isAutoRepeat: autoRepeat })
      }
      return true
    }

    if (resetArm.armed) {
      resetArm.answer({ key: key, isAutoRepeat: autoRepeat })
      return true
    }

    if (key === Qt.Key_Escape) {
      if (root.editingId) root.endEdit(false)
      else if (root.choiceQuery) root.filterChoices("")
      else if (root.expandedId) root.expandedId = ""
      else if (root.query) root.setQuery("")
      else root.close()
      return true
    }

    if (root.editingId) {
      if (key !== Qt.Key_Up && key !== Qt.Key_Down && key !== Qt.Key_Tab && key !== Qt.Key_Backtab) return false
      root.endEdit(true)
    }

    if (Util.isWordDelete(key, modifiers)) {
      if (root.expandedId) root.filterChoices(Util.wordDelete(root.choiceQuery))
      else if (root.query) root.setQuery(Util.wordDelete(root.query))
      return true
    }

    if ((ctrl && key === Qt.Key_V) || (key === Qt.Key_Insert && (modifiers & Qt.ShiftModifier))) {
      root.paste()
      return true
    }

    var step = key === Qt.Key_Up || Util.isPrev(key, modifiers) ? -1 : key === Qt.Key_Down || Util.isNext(key, modifiers) ? 1 : 0

    if (ctrl && step === 0) {
      if (key === Qt.Key_S) root.applyQueued()
      else if (key === Qt.Key_Z) root.revertQueued()
      else if (key === Qt.Key_U && (modifiers & Qt.ShiftModifier)) root.armOrUpdate()
      else if (key === Qt.Key_U && root.expandedId) root.filterChoices("")
      else if (key === Qt.Key_U) { if (root.query) root.setQuery("") }
      else if (key === Qt.Key_R && row && row.kind === "option") root.reset(row)
      else if (key === Qt.Key_T && row && row.kind === "option") root.flipTarget(row)
      else if (key === Qt.Key_O && row && row.kind === "option" && row.option.type === "path") root.browse(row)
      else return false
      return true
    }

    if (key === Qt.Key_Tab || key === Qt.Key_Backtab) {
      root.expandedId = ""
      root.pane = root.pane === "rows" ? "sections" : "rows"
      if (root.pane === "rows" && root.rowIndex < 0) root.selectFirstRow()
      return true
    }

    var pageRows = (root.pane === "sections" ? sectionCursor : rowCursor).pageRows
    var vertical = step !== 0 ? step : key === Qt.Key_PageUp ? -pageRows : key === Qt.Key_PageDown ? pageRows : 0
    var horizontal = key === Qt.Key_Left ? -1 : key === Qt.Key_Right ? 1 : 0

    if (root.pane === "sections") {
      if (vertical !== 0) root.selectSection(root.sectionIndex + vertical, vertical > 0 ? 1 : -1)
      else if (key === Qt.Key_Home) root.selectSection(0, 1)
      else if (key === Qt.Key_End) root.selectSection(root.sections.length - 1, -1)
      else if (key === Qt.Key_Right || key === Qt.Key_Return || key === Qt.Key_Enter) root.enterSection(root.sectionIndex)
      else return root.typeKey(key, text)
      return true
    }

    if (root.expandedId && row && row.id === root.expandedId) {
      if (vertical !== 0 || horizontal !== 0) root.moveChoice(vertical !== 0 ? vertical : horizontal)
      else if ((key === Qt.Key_Return || key === Qt.Key_Enter) && root.choiceList.length > 0)
        root.change(row, Schema.choicePicked(row.option, root.valueOf(row), root.choiceList[root.choiceCursor]))
      else if (key === Qt.Key_Backspace && !root.choiceQuery && row.option.type === "sequence")
        root.change(row, (root.valueOf(row) || []).slice(0, -1))
      else if (key === Qt.Key_Backspace) root.filterChoices(root.choiceQuery.slice(0, -1))
      else if (Util.printable(text)) root.filterChoices(root.choiceQuery + text)
      else return false
      return true
    }

    if (vertical !== 0) {
      root.expandedId = ""
      root.moveRow(vertical)
    } else if (horizontal !== 0) {
      if (!row || !root.adjust(row, horizontal)) {
        if (horizontal < 0) root.pane = "sections"
      }
    } else if (key === Qt.Key_Home) {
      root.selectFirstRow()
    } else if (key === Qt.Key_End) {
      root.selectRow(Schema.selectable(root.rows, root.rows.length - 1, -1))
    } else if (key === Qt.Key_Return || key === Qt.Key_Enter) {
      if (row) root.activate(row)
    } else {
      return root.typeKey(key, text)
    }

    return true
  }

  function typeKey(key, text) {
    if (key === Qt.Key_Backspace) {
      if (root.query) root.setQuery(root.query.slice(0, -1))
      return true
    }

    if (Util.printable(text)) {
      root.setQuery(root.query + text)
      return true
    }

    return false
  }

  // a monitors field reads its value out of the monitors option's, pending or saved
  function valueOf(row) {
    if (row.option.parentId) return Schema.monitorField(root.valueOf(root.ownerRow(row)), row.option)
    return row.id in root.pending ? root.pending[row.id].value : row.option.value
  }

  // the row a change, reset or layer acts on: a monitors field's is the monitors option's
  function ownerRow(row) { return row.option.parentId ? { kind: "option", id: row.option.parentId, option: row.option.parent } : row }

  function rowPending(row) {
    var owner = root.ownerRow(row)
    if (!(owner.id in root.pending)) return false
    return owner === row || !Schema.equal(root.valueOf(row), Schema.monitorField(owner.option.value, row.option))
  }

  function targetOf(row) {
    if (row.option.scope !== "user" || row.option.toggle) return ""
    return root.targets[row.id] || Schema.targetDefault(row.option)
  }

  // CTRL+T: the other layer; with a value set, that moves it there, a pending change goes there instead
  function flipTarget(row) {
    row = root.ownerRow(row)
    if (!Schema.targetable(row.option, root.machineStore)) return
    var target = root.targetOf(row) === "platform" ? "profile" : "platform"
    root.targets = Util.mapSet(root.targets, row.id, target)
    var entry = root.pending[row.id]
    if (entry && !entry.reset) {
      if (entry.move && !Schema.moves(row.option, target)) root.pending = Util.mapWithout(root.pending, row.id)
      else root.pending = Util.mapSet(root.pending, row.id, Object.assign({}, entry, { target: target }))
    } else if (Schema.moves(row.option, target)) {
      root.pending = Util.mapSet(root.pending, row.id, { value: row.option.value, option: row.option, target: target, move: true })
    } else {
      return
    }
    if (row.option.apply === "live" && row.id in root.pending) root.enqueue([row.id])
  }

  // what Left and Right change on a row; anything else, Left leaves for the sections pane; a toggle's states step
  function adjustable(row) {
    if (row.kind === "toggle" || row.kind === "drift") return true
    if (row.kind !== "option") return false
    if (row.option.type === "enum" && !Schema.segmented(row.option) && !row.option.stepped) return false
    return Schema.adjusted(row.option, root.valueOf(row), 1) !== undefined
  }

  // a switch toggle goes on with Right and off with Left, as a bool option does; a multi-state one steps to its next
  function adjust(row, direction) {
    if (!root.adjustable(row)) return false

    if (row.kind === "toggle") {
      if (!Schema.toggleIsSwitch(row.toggle) || row.toggle.on !== direction > 0) root.runToggle(row.toggle)
      return true
    }

    if (row.kind === "drift") {
      let at = Schema.driftChoices.indexOf(root.choiceOf(row))
      let n = Schema.driftChoices.length
      root.driftChoice = Util.mapSet(root.driftChoice, row.id, Schema.driftChoices[(at + direction + n) % n])
      resetArm.disarm()
      return true
    }

    root.change(row, Schema.adjusted(row.option, root.valueOf(row), direction))

    return true
  }

  function activate(row) {
    if (row.kind === "toggle") { root.runToggle(row.toggle); return }
    if (row.kind === "launch") { root.launch(row); return }
    if (row.kind === "action" || row.kind === "drift") { root.runSystem(row, root.choiceOf(row)); return }
    if (row.kind !== "option" || row.option.type === "fixed" || row.option.type === "display") return
    var option = row.option
    if (option.type === "bool") {
      root.change(row, !root.valueOf(row))
    } else if (option.type === "enum" && Schema.segmented(option)) {
      root.change(row, Schema.adjusted(option, root.valueOf(row), 1))
    } else if (option.type === "enum" || option.type === "multi" || option.type === "sequence") {
      root.expandedId = row.id
      root.choiceCursor = option.type === "sequence" ? 0 : Math.max(0, (option.choices || []).indexOf(root.valueOf(row)))
    } else {
      root.beginEdit(row)
    }
  }

  function beginEdit(row) {
    if (root.editingId === row.id) return
    root.endEdit(true)
    root.expandedId = ""
    root.focusRow(root.rows.indexOf(row))
    root.draft = Schema.toText(row.option, root.valueOf(row))
    root.editingId = row.id
  }

  function endEdit(commit) {
    if (!root.editingId) return
    var row = root.rowById(root.editingId)
    root.editingId = ""

    if (commit && row && row.option.type !== "list") {
      let value = Schema.fromText(row.option, root.draft)
      if (value !== undefined) root.change(row, value)
      else root.errors = Util.mapSet(root.errors, row.id, "not a valid " + row.option.type + ": " + root.draft)
    }

    panel.focusKeys()
  }

  function submitEdit() {
    var row = root.rowById(root.editingId)

    if (row && row.option.type === "list" && root.draft.trim() !== "") {
      let entry = Schema.listEntry(row.option, root.draft)
      if (entry === undefined) {
        root.errors = Util.mapSet(root.errors, row.id, "not a valid " + row.option.nuType + " entry: " + root.draft.trim())
        return
      }
      root.change(row, (root.valueOf(row) || []).concat([entry]))
      root.draft = ""
    } else {
      root.endEdit(true)
    }
  }

  function rowById(id) { return root.rows.find(function (r) { return r.id === id }) || null }

  function change(row, value) {
    var option = row.option
    // a multi-select stays open while its choices are switched, a sequence while picks are appended
    if (root.expandedId === row.id && option.type !== "multi" && option.type !== "sequence") root.expandedId = ""
    if (option.parentId) {
      root.errors = Util.mapWithout(root.errors, row.id)
      if (!Schema.equal(value, root.valueOf(row))) root.change(root.ownerRow(row), Schema.monitorsWith(root.valueOf(root.ownerRow(row)), option, value))
      return
    }
    if (Schema.equal(value, root.valueOf(row)) && !(row.id in root.errors)) return
    root.errors = Util.mapWithout(root.errors, row.id)
    var target = root.targetOf(row)

    if (option.apply !== "live" && Schema.equal(value, option.value) && !Schema.moves(option, target)) {
      root.pending = Util.mapWithout(root.pending, row.id)
      return
    }

    root.pending = Util.mapSet(root.pending, row.id, { value: value, option: option, target: target })
    if (option.apply === "live") root.enqueue([row.id])
  }

  function reset(row) {
    row = root.ownerRow(row)
    if (!Schema.resettable(row.option)) return
    root.errors = Util.mapWithout(root.errors, row.id)
    root.pending = Util.mapSet(root.pending, row.id, { value: row.option.default, option: row.option, reset: true })
    if (row.option.apply === "live") root.enqueue([row.id])
  }

  function applyQueued() {
    if (root.queued.length > 0) root.enqueue(root.queued)
    else if (root.systemPending) root.applySystem()
  }

  function applySystem() {
    if (!systemApplyProc.running) systemApplyProc.running = true
  }

  function revertQueued() {
    // the set already running writes its value either way: its entry stays, so setDone still records its exit
    var running = setProc.running ? setProc.id : ""
    for (let i = 0; i < root.queued.length; i++)
      if (root.queued[i] !== running) root.errors = Util.mapWithout(root.errors, root.queued[i])
    var kept = {}
    for (let id in root.pending)
      if (root.pending[id].option.apply === "live" || id === running) kept[id] = root.pending[id]
    root.pending = kept
    root.say("", false)
  }

  function browse(row) {
    root.picking = true
    pickProc.row = row
    pickProc.command = ["zenity", "--file-selection", "--filename=" + String(root.valueOf(row) || Paths.home + "/")]
    pickProc.running = true
  }

  function enqueue(ids) {
    var next = root.queue.filter(function (id) { return ids.indexOf(id) < 0 })
    root.queue = next.concat(ids)
    if (!setProc.running) root.runNext()
  }

  function runNext() {
    if (root.queue.length === 0) {
      root.finishBatch()
      return
    }

    var id = root.queue[0]
    root.queue = root.queue.slice(1)
    var entry = root.pending[id]
    if (!entry) { root.runNext(); return }
    setProc.id = id
    setProc.value = entry.value
    var option = entry.option
    // a machine layer's system part waits (exit 3): finishBatch runs it once for the whole batch, behind one prompt
    setProc.machine = !option.toggle && Schema.setTouchesMachine(root.dot, id, entry)
    // a toggle's script, or root's set where the machine's file is root's, may prompt
    setProc.prompts = !!option.toggle || option.root === true || (setProc.machine && root.machineStore === "root")
    setProc.command = option.toggle ? [Paths.toggle("toggle-" + option.toggle + ".nu"), option.set, Schema.toggleArgument(option, entry.value)]
      : Schema.setCommand(root.dot, id, entry)
    setProc.running = true
  }

  function setDone(id, value, exitCode, message, machine) {
    var entry = root.pending[id]
    if (!entry) return
    var current = entry.reset === true || Schema.equal(entry.value, value)
    if (entry.option.toggle) statusProc.refresh()

    // a user option's module waiting on its packages ends 3 as well, and no system apply settles that
    if (exitCode === root.exitSystemPending && machine) {
      root.systemPending = true
      root.batch.system = true
      if (entry.option.apply === "apply") root.systemFull = true
    }

    if (exitCode === 0 || exitCode === root.exitSystemPending) {
      entry.option.value = value
      if (current) {
        root.pending = Util.mapWithout(root.pending, id)
        root.targets = Util.mapWithout(root.targets, id)
      }
      root.batch.applied.push(entry.option)
    } else {
      root.errors = Util.mapSet(root.errors, id, message || "set exited with " + exitCode)
      root.batch.failed += 1
      if (entry.option.apply === "live" && current) root.pending = Util.mapWithout(root.pending, id)
    }
  }

  function finishBatch() {
    var done = root.batch
    root.batch = { applied: [], failed: 0, notes: [], system: false }
    root.load()
    // a system apply refreshes the System section when it ends
    if (done.system) root.applySystem()
    else if (done.applied.length > 0) dotStatusProc.run()
    if (done.applied.length === 0 && done.failed === 0 && done.notes.length === 0) return
    var parts = []

    if (done.applied.length > 0) {
      let needs = Schema.strongestApply(done.applied)
      parts.push("applied " + done.applied.length
        + (needs === "relogin" ? ", log out and back in to finish" : needs === "reboot" ? ", reboot to finish" : ""))
    }

    if (done.failed > 0) parts.push(done.failed + " failed, see the marked options")
    root.say(parts.concat(done.notes).join("; "), done.failed > 0)
  }

  // one toggle process at a time: others wait marked busy; a repeat press on the running one is ignored
  property ProcessQueue toggleQueue: ProcessQueue {
    onRunItem: function (name) {
      toggleProc.name = name
      toggleProc.command = ["uwsm-app", "-s", "b", "--", Paths.toggle("toggle-" + name + ".nu"), "toggle"]
      toggleProc.running = true
    }
  }

  function runToggle(toggle) {
    root.busyToggles = Util.mapSet(root.busyToggles, toggle.name, true)
    if ((toggleProc.running && toggle.name === toggleProc.name) || root.toggleQueue.items.indexOf(toggle.name) >= 0) return
    root.toggleQueue.enqueue(toggle.name)
  }

  function lastLine(proc) { return String(proc.errText || proc.outText || "").trim().split("\n").pop() }

  function notesOf(proc) { return Schema.notes(proc.errText).concat(Schema.notes(proc.outText)) }

  // a system run's end: its notes or its last error line, then the options and the System section read again
  function systemSay(proc, exitCode, doneText, failedLabel) {
    if (exitCode === 0 || exitCode === root.exitSystemPending) root.say([doneText].concat(root.notesOf(proc)).join("; "), false)
    else root.say(failedLabel + " failed: " + root.lastLine(proc), true)
    root.load()
    dotStatusProc.run()
  }

  CollectedProcess {
    id: optionsProc
    command: [root.dot, "set", "--json"]
    onExited: function (exitCode) {
      var data = null
      try { data = JSON.parse(optionsProc.outText) } catch (e) { data = null }
      if (exitCode !== 0 || !data || !Array.isArray(data.modules)) {
        root.loadError = String(optionsProc.errText || "").trim().split("\n")[0] || "dot set --json exited with " + exitCode
        return
      }
      root.loadError = ""
      root.loaded = true
      if (optionsProc.outText === root.modulesText) return
      root.modulesText = optionsProc.outText
      // new rows reset both lists to the top: each live set reloads, so the view would jump on every change
      var rowY = rowList.contentY
      var sectionY = sectionList.contentY
      root.machineStore = String(data.machine_store || "none")
      root.moduleData = data.modules
      root.machineData = data.platform || null
      root.restoreScroll(rowList, rowY)
      root.restoreScroll(sectionList, sectionY)
      if (root.rowIndex < 0 || root.rowIndex >= root.rows.length) root.selectFirstRow()
      else root.selectRow(root.rowIndex)
      root.reveal(sectionList, sectionFade, root.sectionIndex)
    }
  }

  CollectedProcess {
    id: setProc
    property string id: ""
    property var value
    // a toggle-backed option runs its toggle script, which may ask for root
    property bool prompts: false
    // it writes the platform's options, whose system part a 3 leaves waiting
    property bool machine: false
    onExited: function (exitCode) {
      root.batch.notes = root.batch.notes.concat(root.notesOf(setProc))
      root.setDone(setProc.id, setProc.value, exitCode, root.lastLine(setProc), setProc.machine)
      root.runNext()
    }
  }

  CollectedProcess {
    id: systemApplyProc
    command: [root.dot, "apply"].concat(root.systemFull ? [] : ["--system"])
    onExited: function (exitCode) {
      // 3: what could run did, the rest waits (a module on its packages, or a dismissed prompt); the notes say which
      var pending = exitCode === root.exitSystemPending
      var what = root.systemFull ? "machine" : "system part"
      if (exitCode === 0) {
        root.systemPending = false
        root.systemFull = false
      }
      root.systemSay(systemApplyProc, exitCode, what + (pending ? " pending" : " applied"), "apply")
    }
  }

  CollectedProcess {
    id: systemProc
    property string label: ""
    property bool prompts: false
    onExited: function (exitCode) {
      root.systemSay(systemProc, exitCode, systemProc.label + " done", systemProc.label)
    }
  }

  JsonProcess {
    id: dotStatusProc
    command: [root.dot, "status", "--json"]
    onFailed: function (error) { root.say("dot status: " + error, true) }
    onParsed: function (data) {
      if (Schema.equal(data, root.dotStatus)) return
      root.dotStatus = data
      if (root.rowIndex < 0 || root.rowIndex >= root.rows.length) root.selectFirstRow()
    }
  }

  // no Hyprland (a tty, another compositor) leaves the monitors as their json
  JsonProcess {
    id: outputsProc
    command: ["hyprctl", "monitors", "all", "-j"]
    onFailed: function (error) { root.outputs = [] }
    onParsed: function (data) {
      var next = Array.isArray(data) ? data : []
      if (!Schema.equal(next, root.outputs)) root.outputs = next
    }
  }

  CollectedProcess {
    id: toggleProc
    property string name: ""
    onExited: function (exitCode) {
      if (exitCode !== 0) root.say(toggleProc.name + " failed: " + root.lastLine(toggleProc), true)
      root.toggleQueue.done()
      statusProc.refresh()
    }
  }

  Process {
    id: pickProc
    property var row: null
    stdout: StdioCollector { id: pickOut; waitForEnd: true }
    onExited: function (exitCode) {
      root.picking = false
      var path = String(pickOut.text || "").trim()
      if (exitCode === 0 && path && pickProc.row) root.change(pickProc.row, path)
      Qt.callLater(panel.focusKeys)
    }
  }

  JsonProcess {
    id: statusProc
    command: [Paths.toggle("status.nu"), "--options"]
    onFailed: function (error) { root.say("toggle status: " + error, true) }
    onParsed: function (data) {
      // still busy: the one running and the ones waiting
      var busy = {}
      if (toggleProc.running) busy[toggleProc.name] = true
      root.toggleQueue.items.forEach(function (name) { busy[name] = true })
      root.busyToggles = busy
      var next = Array.from(data || [])
      if (!Schema.equal(next, root.toggles)) root.toggles = next
    }
  }

  Connections {
    target: ToggleEvents
    function onChanged(script) { if (root.opened) statusProc.refresh() }
  }

  // a check's level column, as wide as its widest level under the cursor mark, so the text never runs beneath it
  TextMetrics {
    id: levelColumn
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    font.bold: true
    text: "> [pending]"
  }

  IpcHandler {
    target: "settings"
    function toggle(): string { root.toggle(); return "ok" }
    function open(): string { root.open(); return "ok" }
    function close(): string { root.close(); return "ok" }
  }

  OverlayCard {
    id: panel
    open: root.opened && !root.picking
    name: "settings"
    title: "settings"
    // a run that may ask for a password holds no keyboard: the title says so in place of a fake key
    suffix: root.promptPossible ? ":: keyboard released" : ""
    prompt: true
    query: root.query
    placeholder: "search settings"
    hints: root.hints
    keyboard: !root.promptPossible
    cardWidth: Style.space(960)
    cardHeight: Style.space(640)
    onDismissed: root.close()

    onKeyPressed: function (event) { event.accepted = root.handleKey(event.key, event.text, event.modifiers, event.isAutoRepeat) }

    FadedList {
      id: sectionList
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.left: parent.left
      // the bar's gutter is kept when the list fits so the rows never jump
      width: Style.space(200) - sectionBar.gutter
      model: root.sections
      clip: true
      spacing: Style.spacing.xs
      boundsBehavior: Flickable.StopAtBounds
      ScrollBar.vertical: ListScrollBar {
        id: sectionBar
        list: sectionList
      }
      fade: sectionFade

      // dot set --json takes seconds on a slow machine: the sections still to come say so under the ones listed
      footer: Label {
        width: sectionList.width
        height: visible ? Style.row.list : 0
        visible: root.loading
        leftPadding: Style.spacing.md
        verticalAlignment: Text.AlignVCenter
        text: "> LOADING"
        dim: true
      }

      delegate: CursorFill {
        id: sectionRow
        required property var modelData
        required property int index

        readonly property bool header: modelData.kind === "header"
        readonly property bool current: !header && index === root.sectionIndex
        // the section the rows pane lists; a search lists its hits instead
        readonly property bool listed: current && !root.searched
        readonly property bool hasPending: !header && Object.keys(root.pending).some(function (id) {
          return sectionRow.modelData.members.some(function (m) { return id === m || id.indexOf(m + ".") === 0 })
        })

        width: ListView.view.width
        height: header ? Style.row.list * 0.8 + (index > 1 ? Style.spacing.sm : 0) : Style.row.list
        // lit only while this pane has the keyboard; in the rows pane only its mark and bold label stay
        hasCursor: current && root.pane === "sections"
        hovered: sectionMouse.containsMouse

        HudFrame { shown: sectionRow.hasCursor }

        SelectedMark { visible: sectionRow.listed }

        Label {
          anchors.left: parent.left
          anchors.leftMargin: Style.spacing.md
          anchors.right: count.left
          anchors.rightMargin: Style.spacing.sm
          anchors.verticalCenter: sectionRow.header ? undefined : parent.verticalCenter
          anchors.bottom: sectionRow.header ? parent.bottom : undefined
          text: sectionRow.header ? sectionRow.modelData.label
            : (sectionRow.hasCursor ? "> " : "") + sectionRow.modelData.label + (sectionRow.hasPending ? " *" : "")
          color: sectionRow.header ? Colors.textDim : sectionRow.hasCursor ? Colors.menu.selectedText : Colors.menu.text
          caption: sectionRow.header
          font.bold: sectionRow.listed || sectionRow.header
          font.capitalization: sectionRow.header ? Font.AllUppercase : Font.MixedCase
          font.letterSpacing: sectionRow.header ? Style.labelTracking : 0
          elide: Text.ElideRight
        }

        Label {
          id: count
          visible: !sectionRow.header
          anchors.right: parent.right
          anchors.rightMargin: Style.spacing.md
          anchors.verticalCenter: parent.verticalCenter
          text: String(sectionRow.modelData.count)
          dim: true
          highlighted: sectionRow.hasCursor || sectionMouse.containsMouse
          caption: true
        }

        MouseArea {
          id: sectionMouse
          anchors.fill: parent
          enabled: !sectionRow.header
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.enterSection(sectionRow.index)
        }
      }
    }

    ListFade {
      id: sectionFade
      list: sectionList
    }

    ListCursor {
      id: sectionCursor
      list: sectionList
      rowHeight: Style.row.list
    }

    Item {
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      anchors.left: sectionList.right
      anchors.leftMargin: sectionBar.gutter + Style.spacing.xl
      anchors.right: parent.right

      // a load error, else the listed module's doc under its section's title
      Label {
        id: sourceLine
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        leftPadding: Style.spacing.md
        bottomPadding: Style.spacing.sm
        visible: text !== ""
        text: root.loadError ? "x " + root.loadError : root.sectionDoc
        color: root.loadError ? Colors.urgentText : Colors.textDim
        caption: true
        wrapMode: Text.Wrap
      }

      FadedList {
        id: rowList
        anchors.top: sourceLine.visible ? sourceLine.bottom : parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.rightMargin: rowBar.gutter
        anchors.bottom: pendingBar.top
        anchors.bottomMargin: pendingBar.visible ? Style.spacing.lg : 0
        model: root.rows
        clip: true
        spacing: Style.spacing.xs
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ListScrollBar {
          id: rowBar
          list: rowList
        }
        fade: rowFade

        delegate: Item {
          id: slot
          required property var modelData
          required property int index

          readonly property bool hasCursor: root.pane === "rows" && index === root.rowIndex
          readonly property string mark: hasCursor ? "> " : "  "

          width: ListView.view.width
          height: loader.height

          Loader {
            id: loader
            width: parent.width
            sourceComponent: slot.modelData.kind === "header" ? headerRow
              : slot.modelData.kind === "check" ? checkRow
              : ["toggle", "action", "launch"].indexOf(slot.modelData.kind) >= 0 ? labelRow
              : slot.modelData.kind === "drift" ? driftRow : optionRow
          }

          // OptionRow draws its own
          HudFrame { shown: slot.hasCursor && slot.modelData.kind !== "option" }

          Component {
            id: headerRow
            PanelSectionHeader {
              text: slot.modelData.text
              suffix: slot.modelData.suffix || ""
              topPadding: slot.index > 0 ? Style.spacing.lg : Math.ceil(fontSize * 0.15)
            }
          }

          Component {
            id: labelRow
            // a toggle, an action and a launch share one label and value column
            CursorFill {
              readonly property var toggle: slot.modelData.kind === "toggle" ? slot.modelData.toggle : null
              readonly property bool busy: toggle !== null && root.busyToggles[toggle.name] === true
              readonly property bool switchShown: toggle !== null && Schema.toggleIsSwitch(toggle) && !busy
              readonly property bool valueHighlighted: slot.hasCursor || labelMouse.containsMouse

              implicitHeight: Style.row.list
              enabled: toggle !== null || slot.modelData.kind === "launch" || !systemProc.running
              opacity: enabled ? 1 : Style.emphasis.disabled
              hasCursor: slot.hasCursor
              hovered: labelMouse.containsMouse && enabled

              Label {
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.md
                anchors.right: parent.switchShown ? toggleState.left : rowValue.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                text: slot.mark + (parent.toggle ? parent.toggle.label : slot.modelData.name)
                color: slot.hasCursor ? Colors.menu.selectedText : Colors.menu.text
                font.capitalization: Font.AllUppercase
                font.letterSpacing: Style.labelTracking
                elide: Text.ElideRight
              }

              Toggle {
                id: toggleState
                visible: parent.switchShown
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                checked: parent.toggle ? parent.toggle.on : false
                interactive: false
                hasCursor: slot.hasCursor
              }

              Label {
                id: rowValue
                visible: !parent.switchShown
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                text: !parent.toggle ? slot.modelData.detail + (slot.modelData.terminal ? "  [terminal]" : "")
                  : parent.busy ? "..." : "[" + String(parent.toggle.text).toLowerCase() + "]"
                color: !parent.toggle ? (parent.valueHighlighted ? Colors.foreground : Colors.textDim)
                  : parent.toggle.state === "error" ? Colors.urgentText : Colors.accentText
                caption: true
                font.bold: parent.toggle !== null
              }

              MouseArea {
                id: labelMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.focusRow(slot.index)
                  if (parent.toggle) root.runToggle(parent.toggle)
                  else if (slot.modelData.kind === "launch") root.launch(slot.modelData)
                  else root.runSystem(slot.modelData, "")
                }
              }
            }
          }

          Component {
            id: checkRow
            CursorFill {
              readonly property var check: slot.modelData
              readonly property color levelColor: check.level === "FAIL" ? Colors.urgentText
                : check.level === "WARN" || check.level === "pending" || check.level === "todo" ? Colors.warnText
                : check.level === "ok" ? Colors.okText : Colors.accentText

              implicitHeight: Math.max(Style.row.list, checkText.implicitHeight + Style.spacing.sm * 2)
              hasCursor: slot.hasCursor
              hovered: checkMouse.containsMouse

              Label {
                id: checkLevel
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.md
                anchors.top: parent.top
                anchors.topMargin: Style.spacing.sm
                width: Math.ceil(levelColumn.advanceWidth)
                text: slot.mark + "[" + parent.check.level.toLowerCase() + "]"
                color: parent.levelColor
                caption: true
                font.bold: true
              }

              Label {
                id: checkText
                anchors.left: checkLevel.right
                anchors.leftMargin: Style.spacing.sm
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.md
                anchors.top: parent.top
                anchors.topMargin: Style.spacing.sm
                text: parent.check.name + ": " + parent.check.text
                color: slot.hasCursor ? Colors.menu.selectedText : Colors.menu.text
                wrapMode: Text.Wrap
              }

              MouseArea {
                id: checkMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.focusRow(slot.index)
              }
            }
          }

          Component {
            id: driftRow
            CursorFill {
              id: drift
              readonly property var entry: slot.modelData
              readonly property string choice: root.choiceOf(entry)
              readonly property bool confirming: resetArm.armed && resetArm.target === entry.id

              implicitHeight: driftColumn.implicitHeight + Style.spacing.sm * 2
              hasCursor: slot.hasCursor
              hovered: driftMouse.containsMouse

              MouseArea {
                id: driftMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: root.focusRow(slot.index)
              }

              Label {
                id: driftCursor
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.md
                anchors.top: driftColumn.top
                text: slot.mark
                color: Colors.accentText
              }

              Column {
                id: driftColumn
                anchors.left: driftCursor.right
                anchors.right: driftButtons.left
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xxs

                Label {
                  width: parent.width
                  text: Paths.tilde(drift.entry.target)
                  color: slot.hasCursor ? Colors.menu.selectedText : Colors.menu.text
                  elide: Text.ElideMiddle
                }

                Label {
                  width: parent.width
                  text: drift.confirming ? "> RESET?" : drift.entry.module + " :: " + drift.entry.drift
                  color: drift.confirming ? Colors.warnText
                    : slot.hasCursor || driftMouse.containsMouse ? Colors.menu.selectedText : Colors.textDim
                  caption: true
                  elide: Text.ElideRight
                }
              }

              Row {
                id: driftButtons
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.md
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xs

                Repeater {
                  model: Schema.driftChoices
                  Button {
                    required property string modelData
                    variant: "chip"
                    text: modelData
                    selected: drift.choice === modelData
                    confirming: modelData === "reset" && drift.confirming
                    enabled: !systemProc.running
                    onClicked: {
                      root.focusRow(slot.index)
                      root.driftChoice = Util.mapSet(root.driftChoice, drift.entry.id, modelData)
                      root.runSystem(drift.entry, modelData)
                    }
                  }
                }
              }
            }
          }

          Component {
            id: optionRow
            OptionRow {
              option: slot.modelData.option
              title: slot.modelData.title || ""
              doc: slot.modelData.doc || ""
              target: root.targetOf(slot.modelData)
              targetable: Schema.targetable(slot.modelData.option, root.machineStore)
              value: root.valueOf(slot.modelData)
              pending: root.rowPending(slot.modelData)
              error: root.errors[slot.modelData.id] || ""
              hasCursor: slot.hasCursor
              expanded: root.expandedId === slot.modelData.id
              choiceCursor: root.choiceCursor
              listed: root.expandedId === slot.modelData.id ? root.choiceList : []
              choiceFilter: root.expandedId === slot.modelData.id ? root.choiceQuery : ""
              editing: root.editingId === slot.modelData.id
              draft: root.draft

              onSelectRequested: root.focusRow(slot.index)
              onChangeRequested: function (picked) { root.change(slot.modelData, picked) }
              onResetRequested: root.reset(slot.modelData)
              onEditRequested: root.beginEdit(slot.modelData)
              onDraftEdited: function (text) { root.draft = text }
              onFieldLeft: if (root.editingId === slot.modelData.id) root.endEdit(true)
              onSubmitted: root.submitEdit()
              onExpandRequested: {
                root.focusRow(slot.index)
                if (root.expandedId === slot.modelData.id) root.expandedId = ""
                else root.activate(slot.modelData)
              }
              onBrowseRequested: root.browse(slot.modelData)
              onTargetRequested: root.flipTarget(slot.modelData)
            }
          }
        }

        Label {
          anchors.centerIn: parent
          visible: root.rows.length === 0
          text: root.loadError ? "> FAILED" : !root.loaded ? "> LOADING" : root.searched ? "> NO MATCH" : "> NO OPTIONS"
          dim: true
        }
      }

      ListFade {
        id: rowFade
        list: rowList
      }

      ListCursor {
        id: rowCursor
        list: rowList
        rowHeight: Style.row.list
      }

      Column {
        id: pendingBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: root.queued.length > 0 || root.notice !== "" || root.systemPending
        spacing: Style.spacing.sm

        Item {
          width: parent.width
          height: visible ? applyButton.implicitHeight : 0
          visible: root.queued.length > 0

          Label {
            anchors.left: parent.left
            anchors.right: buttons.left
            anchors.rightMargin: Style.spacing.md
            anchors.verticalCenter: parent.verticalCenter
            text: root.queued.length + " pending" + (root.queuedNeeds ? " :: " + root.queuedNeeds : "")
            color: Colors.accent2Text
            font.capitalization: Font.AllUppercase
            elide: Text.ElideRight
          }

          Row {
            id: buttons
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.spacing.sm

            Button {
              text: "revert"
              bordered: true
              onClicked: root.revertQueued()
            }

            Button {
              id: applyButton
              text: setProc.running ? "applying" : "apply"
              bordered: true
              selected: true
              onClicked: root.applyQueued()
            }
          }
        }

        Item {
          width: parent.width
          height: visible ? systemApplyButton.implicitHeight : 0
          visible: root.systemPending

          Label {
            anchors.left: parent.left
            anchors.right: systemApplyButton.left
            anchors.rightMargin: Style.spacing.md
            anchors.verticalCenter: parent.verticalCenter
            text: root.systemFull ? "APPLY PENDING" : "SYSTEM PENDING"
            color: Colors.warnText
            elide: Text.ElideRight
          }

          Button {
            id: systemApplyButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: systemApplyProc.running ? "applying" : root.systemFull ? "apply" : "apply system"
            bordered: true
            selected: true
            onClicked: root.applySystem()
          }
        }

        Label {
          width: parent.width
          visible: root.notice !== ""
          text: root.notice
          color: root.noticeIsError ? Colors.urgentText : syncArm.armed ? Colors.warnText : Colors.okText
          caption: true
          wrapMode: Text.Wrap
        }
      }
    }
  }
}
