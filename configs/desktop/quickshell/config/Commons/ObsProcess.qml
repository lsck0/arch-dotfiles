pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland

Singleton {
  id: root
  property bool running: false
  property bool probed: false
  property bool connected: false
  property bool outputActive: false
  // what is on screen may be on the stream; fails closed while obs runs unreachable and before the first probe
  readonly property bool live: outputActive || ((running || !probed) && !connected)
  readonly property bool listening: listenState.state === "on"
  readonly property string listenScript: listenState.path
  property var inputVolumes: ({})
  property var inputMutes: ({})
  property string errorText: ""
  // obs-status.nu's last line while connected, {} otherwise; every Obs bar widget draws from it
  property var status: ({})
  readonly property var outputFlags: ["streaming", "recording", "virtualcam", "replayBuffer"]

  // one line of obs-status.nu, also each Obs widget's cue to take its numbers
  signal statusRead(var payload)

  function statusApply(payload) {
    root.errorText = String(payload.error || "")

    if (payload.connected !== true) {
      root.statusClear()
      root.statusRead(payload)
      return
    }

    if (!root.connected) Quickshell.execDetached([root.listenScript, "reconcile"])
    // any output that shows or keeps the screen: the censor and the idle inhibit follow it, not only live and rec;
    // outputActive before connected: the other order lifts the censor for a moment on every reconnect mid-stream
    root.outputActive = root.outputFlags.some(key => payload[key] === true)
    root.connected = true
    root.inputMutes = (payload.mutes && typeof payload.mutes === "object") ? payload.mutes : ({})
    root.inputVolumes = (payload.volumes && typeof payload.volumes === "object") ? payload.volumes : ({})
    root.status = payload
    root.statusRead(payload)
  }

  function statusClear() {
    root.connected = false
    root.outputActive = false
    root.inputVolumes = ({})
    root.inputMutes = ({})
    root.status = ({})
  }

  function send(command) {
    if (!statusProc.running) return
    statusProc.write(JSON.stringify(command) + "\n")
  }

  function setInputVolume(source, value) {
    root.inputVolumes = Util.mapSet(root.inputVolumes, source, value)
    root.send({ "cmd": "setInputVolume", "source": source, "volume": value })
  }

  onRunningChanged: {
    if (root.running) return
    root.errorText = ""
    root.statusClear()
    root.statusRead({ connected: false })
  }

  function listenSet(on) {
    if (on !== root.listening) Quickshell.execDetached([root.listenScript, on ? "on" : "off"])
  }

  function probe() {
    if (!proc.running) proc.running = true
  }

  Component.onCompleted: root.probe()

  // one helper for every bar: it owns the websocket, the profile restore and the censor state
  Process {
    id: statusProc
    running: root.running
    onRunningChanged: if (!running && root.running) statusRestart.restart()
    stdinEnabled: true
    command: [Paths.barWidget("obs-status.nu")]

    stdout: SplitParser {
      onRead: function(line) {
        if (!line) return
        let payload
        try {
          payload = JSON.parse(line)
        } catch (e) {
          console.warn("obs-status: unparsable line:", line, e)
          return
        }
        root.statusApply(payload)
      }
    }

    stderr: SplitParser {
      onRead: function(line) {
        if (line) console.warn(line)
      }
    }
  }

  Timer {
    id: statusRestart
    interval: 2000
    onTriggered: statusProc.running = Qt.binding(() => root.running)
  }

  ToggleState {
    id: listenState
    script: "toggle-obs-listen.nu"
  }

  IpcHandler {
    function toggleListen(): string {
      root.listenSet(!root.listening)
      return "ok"
    }

    target: "obs"
  }

  Process {
    id: proc
    command: ["pgrep", "-x", "obs"]
    onExited: function(exitCode) {
      root.running = exitCode === 0
      root.probed = true
      if (root.running && !exitWait.running) exitWait.running = true
    }
  }

  // a closing obs drops its socket and its window well before its process is gone: the censor holds until it is
  Process {
    id: exitWait
    command: ["pidwait", "-x", "obs"]
    onExited: root.probe()
  }

  // an obs window coming up starts the probe; pidwait reports the exit, so nothing polls
  property bool windowed: false

  function hasWindow() {
    return ToplevelManager.toplevels.values.some(t => /^(com\.obsproject\.Studio|obs)$/i.test(String(t.appId || "")))
  }

  Connections {
    function onValuesChanged() {
      var shown = root.hasWindow()
      if (shown && !root.windowed && !root.running) root.probe()
      root.windowed = shown
    }

    target: ToplevelManager.toplevels
  }
}
