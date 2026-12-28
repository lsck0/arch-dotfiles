import QtQuick
import Quickshell.Io

// one toggle script's `get` state, re-read on each ToggleEvents change; an inactive reader reads nothing
QtObject {
  id: root

  required property string script
  property bool active: true
  property string state: ""
  // whether the switch has anything to do on this machine now
  property bool available: false
  readonly property string path: Paths.toggle(script)
  // a refresh asked for while a get runs, which may have read the old state: run once more after it
  property bool again: false
  // a run ends once it exited and its stdout finished, in either order
  property bool exited: false
  property bool streamed: false

  function refresh() {
    console.assert(root.path.startsWith("/"), "refresh: the script's path is relative", root.path)
    console.assert(root.script.endsWith(".nu"), "refresh: no nu script", root.script)
    // exited with its stdout still to come: finish() runs it again
    if (proc.running || (exited && !streamed)) again = true
    else start()
  }

  function start() {
    console.assert(!proc.running, "start: a get still runs, this one would be lost", root.script)
    console.assert(exited === streamed, "start: half of the last run is still to come", root.script)
    exited = false
    streamed = false
    proc.running = true
  }

  function finish() {
    if (!exited || !streamed) return
    console.assert(!proc.running, "finish: reads the state of a run that goes on", root.script)
    console.assert(output.waitForEnd, "finish: the state may be half an answer", root.script)
    const record = Util.parseObject(output.text)
    available = record.available === true
    state = typeof record.state === "string" ? record.state : ""

    if (again) {
      again = false
      start()
    }
  }

  onActiveChanged: if (active) refresh()
  Component.onCompleted: if (active) refresh()

  property Process process: Process {
    id: proc
    command: [root.path, "get", "--json"]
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
    function onChanged(script) {
      console.assert(typeof script === "string", "onChanged: a change without a script", script)
      console.assert(proc.command[0] === root.path, "onChanged: runs another script than it reads", proc.command[0])
      if (root.active && script === root.script) root.refresh()
    }
  }
}
