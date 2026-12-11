import QtQuick
import Quickshell.Io

// one toggle script's `get` state, re-read on each ToggleEvents change; an inactive reader reads nothing
QtObject {
  id: root

  required property string script
  property bool active: true
  property string state: ""
  readonly property string path: Paths.toggle(script)
  // a refresh asked for while a get runs, which may have read the old state: run once more after it
  property bool again: false
  // a run ends once it exited and its stdout finished, in either order
  property bool exited: false
  property bool streamed: false

  function refresh() {
    // exited with its stdout still to come: finish() runs it again
    if (proc.running || (exited && !streamed)) again = true
    else start()
  }

  function start() {
    exited = false
    streamed = false
    proc.running = true
  }

  function finish() {
    if (!exited || !streamed) return
    state = (output.text || "").trim()

    if (again) {
      again = false
      start()
    }
  }

  onActiveChanged: if (active) refresh()
  Component.onCompleted: if (active) refresh()

  property Process process: Process {
    id: proc
    command: [root.path, "get"]
    stdout: StdioCollector {
      id: output
      waitForEnd: true
      onStreamFinished: {
        root.streamed = true
        root.finish()
      }
    }
    onExited: {
      root.exited = true
      root.finish()
    }
  }

  property Connections events: Connections {
    target: ToggleEvents
    function onChanged(script) { if (root.active && script === root.script) root.refresh() }
  }
}
