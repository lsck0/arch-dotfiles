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
    if (value === root.text) return
    root.text = value
    root.edited = true
    saveTimer.restart()
  }

  function save() {
    saveTimer.stop()
    if (!root.loaded || !root.edited) return

    if (root.text === root.disk) {
      root.base = root.disk
      root.edited = false
      return
    }

    if (root.conflict) return
    root.write()
  }

  function write() {
    saveTimer.stop()
    root.baseBeforeWrite = root.disk
    root.disk = root.text
    root.base = root.text
    root.edited = false
    file.setText(root.text)
  }

  // the panel closing or the shell going away: a conflicting buffer is kept as a copy, the disk text taken
  function flush() {
    root.save()
    if (!root.conflict) return
    var copy = Paths.notes.replace(/\.md$/, "") + ".conflict-" + Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss") + ".md"
    aside.path = copy
    aside.setText(root.text)
  }

  Component.onDestruction: root.flush()

  function takeDisk() {
    saveTimer.stop()
    root.edited = false
    root.base = root.disk
    root.text = root.disk
  }

  function conflictKey(key, modifiers) {
    if (!root.conflict || !(modifiers & Qt.ControlModifier)) return false
    if (key === Qt.Key_S) root.write()
    else if (key === Qt.Key_R) root.takeDisk()
    else return false
    return true
  }

  // an editor bound to the buffer takes a change made elsewhere, keeping its cursor
  function syncInto(editor) {
    if (editor.text === root.text) return
    var cursor = editor.cursorPosition
    editor.text = root.text
    editor.cursorPosition = Math.min(cursor, editor.length)
  }

  function loadDisk(value) {
    root.disk = value
    root.loaded = true
    if (!root.edited) root.takeDisk()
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
