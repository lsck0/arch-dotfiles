pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io

// a disk change over unsaved edits is a conflict, kept until ctrl+s or ctrl+r; flush saves it to a dated copy
Singleton {
  id: root

  readonly property int saveDelayMs: 600
  readonly property string glyph: "\u{f0f6}" // fa-file-text-o, as capture.nu's notes

  property string disk: ""
  property bool loaded: false
  property string text: ""
  property bool edited: false
  // the disk text the buffer was last taken from or saved as
  property string base: ""
  // the disk text before the pending write, restored when it fails
  property string baseBeforeWrite: ""
  readonly property bool conflict: edited && disk !== base

  function edit(value) {
    console.assert(typeof value === "string", "edit: the buffer takes text, not", typeof value)
    if (value === root.text) return
    root.text = value
    root.edited = true
    saveTimer.restart()
    console.assert(saveTimer.running, "edit: an edit waits for no save")
  }

  function save() {
    saveTimer.stop()
    if (!root.loaded || !root.edited) return

    if (root.text === root.disk) {
      root.base = root.disk
      root.edited = false
      return
    }

    console.assert(root.edited, "save: about to write a buffer nobody edited")
    console.assert(root.text !== root.disk, "save: about to write what the disk holds")
    if (root.conflict) return
    root.write()
  }

  function write() {
    console.assert(root.loaded, "write: writes before the first load")
    saveTimer.stop()
    console.assert(root.text !== root.disk || root.edited, "write: nothing to write")
    root.baseBeforeWrite = root.disk
    root.disk = root.text
    root.base = root.text
    root.edited = false
    console.assert(!root.conflict, "write: a written buffer is still in conflict")
    file.setText(root.text)
  }

  // the panel closing or the shell going away: a conflicting buffer is kept as a copy, the disk text taken
  function flush() {
    root.save()
    if (!root.conflict) return
    var copy = Paths.notes.replace(/\.md$/, "") + ".conflict-" + Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss") + ".md"
    console.assert(copy !== Paths.notes, "flush: the conflict copy would overwrite the notes", copy)
    console.assert(copy.startsWith(Paths.home + "/"), "flush: the conflict copy leaves home", copy)
    console.assert(root.edited, "flush: a conflict without an edit")
    aside.path = copy
    aside.setText(root.text)
  }

  Component.onDestruction: root.flush()

  function takeDisk() {
    saveTimer.stop()
    root.edited = false
    root.base = root.disk
    root.text = root.disk
    console.assert(!root.conflict, "takeDisk: the disk text conflicts with itself")
  }

  function conflictKey(key, modifiers) {
    if (!root.conflict || !(modifiers & Qt.ControlModifier)) return false
    if (key === Qt.Key_S) root.write()
    else if (key === Qt.Key_R) root.takeDisk()
    else return false
    console.assert(!root.conflict, "conflictKey: an answered conflict is still open, key", key)
    return true
  }

  // an editor bound to the buffer takes a change made elsewhere, keeping its cursor
  function syncInto(editor) {
    console.assert(!!editor, "syncInto: no editor")
    if (editor.text === root.text) return
    var cursor = editor.cursorPosition
    editor.text = root.text
    editor.cursorPosition = Math.min(cursor, editor.length)
    console.assert(editor.cursorPosition <= editor.length,
      "syncInto: the cursor lies past the text", editor.cursorPosition)
  }

  function loadDisk(value) {
    console.assert(typeof value === "string", "loadDisk: the disk holds text, not", typeof value)
    root.disk = value
    root.loaded = true
    if (!root.edited) root.takeDisk()
    console.assert(root.edited || root.text === value, "loadDisk: an unedited buffer missed the change")
  }

  WatchedFile {
    id: file
    path: Paths.notes
    onLoaded: root.loadDisk(String(text() || ""))
    onLoadFailed: root.loadDisk("")
    onSaveFailed: error => {
      root.disk = root.baseBeforeWrite
      root.base = root.baseBeforeWrite
      root.edited = true
      console.warn("NotesState: saving " + path + " failed:", FileViewError.toString(error))
      Util.actionNotify(root.glyph, "Notes not saved", "writing " + path.replace(Paths.home, "~") + " failed")
    }
  }

  FileView {
    id: aside
    preload: false
    blockWrites: true
    printErrors: false

    onSaved: {
      root.takeDisk()
      Util.actionNotify(root.glyph, "Notes changed on disk", "your edits are in " + path.replace(Paths.home, "~"))
    }

    onSaveFailed: error => {
      console.warn("NotesState: conflict copy " + path + " failed:", FileViewError.toString(error))
      Util.actionNotify(root.glyph, "Notes conflict not saved", "your edits stay in the panel; writing " + path.replace(Paths.home, "~") + " failed")
    }
  }

  Timer {
    id: saveTimer
    interval: root.saveDelayMs
    onTriggered: root.save()
  }
}
